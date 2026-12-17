use crate::crypto_validate::{
    CivilTimeZone, DeviceNameValidator, GatewayIPValidator, SmsComposerHelper, ZteCrypto,
    ZteDateFormatter,
};
use crate::models::{
    BlockedDevice, ConnectedDevice, FlexibleScalar, LocalNetworkIdentity, MacAddressHelper,
    OverviewSnapshot, SimCardOption, SimSlotScheme, SmsItem, WriteSupportTier, ZteDeviceFamily,
    ZteDeviceProfile,
};
use crate::parser::{
    AclWireResponse, ParseError, ParsedOverviewResult, RawStationEntry, TelemetryParser,
};
use async_trait::async_trait;
use reqwest_cookie_store::CookieStoreMutex;
use serde::Deserialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime};
use tokio::sync::watch;
use tokio::task::AbortHandle;

// MARK: - Credential Store Abstraction

pub trait CredentialStoring: Send + Sync {
    fn has_password(&self, gateway_ip: &str) -> bool;
    fn read_password(&self, gateway_ip: &str) -> Option<String>;
    fn save_password(&self, password: &str, gateway_ip: &str) -> Result<(), String>;
    fn delete_password(&self, gateway_ip: &str);
}

#[derive(Debug, Clone, Default)]
pub struct InMemoryCredentialStore {
    map: Arc<Mutex<HashMap<String, String>>>,
}

impl InMemoryCredentialStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_initial<I, K, V>(initial: I) -> Self
    where
        I: IntoIterator<Item = (K, V)>,
        K: Into<String>,
        V: Into<String>,
    {
        let mut m = HashMap::new();
        for (k, v) in initial {
            let ip = k.into().trim().to_string();
            m.insert(ip, v.into());
        }
        Self {
            map: Arc::new(Mutex::new(m)),
        }
    }
}

impl CredentialStoring for InMemoryCredentialStore {
    fn has_password(&self, gateway_ip: &str) -> bool {
        let ip = gateway_ip.trim();
        self.map
            .lock()
            .unwrap()
            .get(ip)
            .is_some_and(|p| !p.is_empty())
    }

    fn read_password(&self, gateway_ip: &str) -> Option<String> {
        let ip = gateway_ip.trim();
        self.map.lock().unwrap().get(ip).cloned()
    }

    fn save_password(&self, password: &str, gateway_ip: &str) -> Result<(), String> {
        let ip = gateway_ip.trim().to_string();
        self.map.lock().unwrap().insert(ip, password.to_string());
        Ok(())
    }

    fn delete_password(&self, gateway_ip: &str) {
        let ip = gateway_ip.trim();
        self.map.lock().unwrap().remove(ip);
    }
}

// MARK: - RouterClientError

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RouterClientError {
    InvalidGatewayIP,
    RedirectBlocked,
    HttpStatus(u16),
    NetworkFailure(String),
    NotF50Pro { found: String },
    UnverifiedModelWriteBlocked(String),
    MissingPassword,
    BadPassword { remaining_attempts: Option<i32> },
    BadPasswordRepeated,
    LockedOut { seconds: i32 },
    DuplicateUser,
    LcdBusy,
    LoginFailed,
    MissingNonce,
    WhitelistModeActive,
    BlacklistFull,
    SelfBlockForbidden,
    EsimSmsDisabled,
    SmsCapacityFull,
    InvalidRecipient,
    SmsBodyInvalid(String),
    SimSlotEmpty,
    SimPinRequired,
    WriteRejected(String),
    OperationTimedOut,
    Cancelled,
}

impl RouterClientError {
    pub fn error_description(&self) -> String {
        self.to_string()
    }

    pub fn is_foreign_gateway_error(&self) -> bool {
        matches!(
            self,
            Self::NotF50Pro { .. }
                | Self::RedirectBlocked
                | Self::HttpStatus(_)
                | Self::InvalidGatewayIP
        )
    }

    pub fn is_non_fatal_read_auth_error(&self) -> bool {
        matches!(
            self,
            Self::MissingPassword
                | Self::BadPassword { .. }
                | Self::BadPasswordRepeated
                | Self::LockedOut { .. }
                | Self::DuplicateUser
                | Self::LcdBusy
                | Self::LoginFailed
        )
    }
}

impl fmt::Display for RouterClientError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidGatewayIP => write!(f, "网关地址必须是合法的局域网私有 IPv4 地址"),
            Self::RedirectBlocked => write!(f, "检测到异常 HTTP 重定向，已安全拦截"),
            Self::HttpStatus(code) => write!(f, "网关返回 HTTP {code}"),
            Self::NetworkFailure(msg) => write!(f, "{msg}"),
            Self::NotF50Pro { found } => {
                if found.is_empty() {
                    write!(f, "未能识别到受支持的中兴随身 Wi-Fi")
                } else {
                    write!(f, "目标设备型号不受支持 ({found})")
                }
            }
            Self::UnverifiedModelWriteBlocked(model) => write!(
                f,
                "当前机型 ({model}) 未经写操作兼容认证，默认处于安全只读模式（可在设置页开启实验性写权限）"
            ),
            Self::MissingPassword => write!(f, "请先在设置页填写后台管理密码"),
            Self::BadPassword { remaining_attempts } => match remaining_attempts {
                Some(rem) => write!(f, "后台管理密码错误（剩余 {rem} 次尝试机会）"),
                None => write!(f, "后台管理密码错误，请核对后重试"),
            },
            Self::BadPasswordRepeated => {
                write!(f, "该密码刚才验证未通过，请修改后再试（已自动拦截以防锁定后台）")
            }
            Self::LockedOut { seconds } => {
                write!(f, "后台登录已进入保护冷却（约 {} 秒后再试）", (*seconds).max(1))
            }
            Self::DuplicateUser => {
                write!(f, "网页后台正在登录占用中，请先退出网页后台或稍后再试")
            }
            Self::LcdBusy => write!(f, "设备忙，请稍后再试"),
            Self::LoginFailed => write!(f, "后台登录失败，请稍后重试"),
            Self::MissingNonce => write!(f, "未能获取安全签名参数"),
            Self::WhitelistModeActive => {
                write!(f, "路由器当前处于白名单模式，已拦截修改以防误断网")
            }
            Self::BlacklistFull => write!(f, "黑名单已达 32 台设备上限"),
            Self::SelfBlockForbidden => write!(f, "禁止拉黑当前本机，防止断开管理连接"),
            Self::EsimSmsDisabled => write!(f, "当前内置 eSIM 为纯流量通道，不支持发送短信"),
            Self::SmsCapacityFull => write!(f, "设备短信存储已满，请先清理旧短信"),
            Self::InvalidRecipient => write!(f, "请输入合法的收件人号码"),
            Self::SmsBodyInvalid(msg) => write!(f, "{msg}"),
            Self::SimSlotEmpty => write!(f, "目标卡槽未检测到 SIM 卡，可点选其他卡切回"),
            Self::SimPinRequired => {
                write!(f, "目标 SIM 卡需解锁 PIN/PUK，请在网页后台处理或切回原卡")
            }
            Self::WriteRejected(msg) => write!(f, "{msg}"),
            Self::OperationTimedOut => write!(f, "等待设备响应超时，请刷新确认状态"),
            Self::Cancelled => write!(f, "请求已取消"),
        }
    }
}

impl std::error::Error for RouterClientError {}

// MARK: - Pluggable HTTP Transport & RFC 3986 `%20` Encoder

#[derive(Debug, Clone)]
pub struct RouterHttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
}

impl RouterHttpRequest {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }

    pub fn query(&self) -> &str {
        self.url
            .split_once('?')
            .map(|(_, q)| q)
            .unwrap_or("")
    }

    pub fn host(&self) -> &str {
        let without_scheme = self
            .url
            .strip_prefix("http://")
            .or_else(|| self.url.strip_prefix("https://"))
            .unwrap_or(&self.url);
        let authority = without_scheme.split('/').next().unwrap_or("");
        authority.split(':').next().unwrap_or("")
    }

    pub fn body_str(&self) -> String {
        self.body
            .as_ref()
            .map(|b| String::from_utf8_lossy(b).into_owned())
            .unwrap_or_default()
    }
}

#[derive(Debug, Clone)]
pub struct RouterHttpResponse {
    pub status_code: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl RouterHttpResponse {
    pub fn ok_json(json: impl Into<String>) -> Self {
        Self {
            status_code: 200,
            headers: Vec::new(),
            body: json.into().into_bytes(),
        }
    }

    pub fn with_status_and_headers(
        status_code: u16,
        headers: Vec<(String, String)>,
        body: impl Into<Vec<u8>>,
    ) -> Self {
        Self {
            status_code,
            headers,
            body: body.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RouterTransportError {
    Cancelled,
    ConnectionLost,
    TimedOut,
    CannotConnect,
    Router(RouterClientError),
    Other(String),
}

#[async_trait]
pub trait RouterHttpTransport: Send + Sync {
    async fn send(
        &self,
        request: RouterHttpRequest,
        is_write: bool,
    ) -> Result<RouterHttpResponse, RouterTransportError>;
    fn reset_cookies(&self);
}

pub struct Rfc3986FormEncoder;

impl Rfc3986FormEncoder {
    /// Strict RFC 3986 unreserved characters (`A-Za-z0-9-._~`). Spaces become `%20` (never `+`).
    pub fn encode_component(value: &str) -> String {
        let mut out = String::with_capacity(value.len() + 8);
        for &b in value.as_bytes() {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
                out.push(b as char);
            } else {
                use std::fmt::Write;
                let _ = write!(&mut out, "%{b:02X}");
            }
        }
        out
    }

    pub fn encode_pairs(pairs: &[(&str, &str)]) -> Vec<u8> {
        let mut joined = String::new();
        for (i, (k, v)) in pairs.iter().enumerate() {
            if i > 0 {
                joined.push('&');
            }
            joined.push_str(&Self::encode_component(k));
            joined.push('=');
            joined.push_str(&Self::encode_component(v));
        }
        joined.into_bytes()
    }
}

/// Production LAN HTTP transport:
/// - Explicit `.no_proxy()` to bypass Clash / v2rayN system proxies
/// - Shared clearable in-memory cookie jar (never touches disk)
/// - `redirect::Policy::none()` to intercept captive portals (`30x` -> `RedirectBlocked`)
/// - `pool_idle_timeout(3s)`
pub struct ReqwestRouterHttpTransport {
    cookie_jar: Arc<CookieStoreMutex>,
    read_client: reqwest::Client,
    write_client: reqwest::Client,
}

impl ReqwestRouterHttpTransport {
    pub fn new() -> Self {
        let cookie_jar = Arc::new(CookieStoreMutex::new(cookie_store::CookieStore::default()));
        let read_client = reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .pool_idle_timeout(Duration::from_secs(3))
            .connect_timeout(Duration::from_secs(4))
            .timeout(Duration::from_secs(6))
            .cookie_provider(cookie_jar.clone())
            .build()
            .expect("failed to build read reqwest client");
        let write_client = reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .pool_idle_timeout(Duration::from_secs(3))
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(25))
            .cookie_provider(cookie_jar.clone())
            .build()
            .expect("failed to build write reqwest client");
        Self {
            cookie_jar,
            read_client,
            write_client,
        }
    }
}

impl Default for ReqwestRouterHttpTransport {
    fn default() -> Self {
        Self::new()
    }
}

#[async_trait]
impl RouterHttpTransport for ReqwestRouterHttpTransport {
    async fn send(
        &self,
        request: RouterHttpRequest,
        is_write: bool,
    ) -> Result<RouterHttpResponse, RouterTransportError> {
        let client = if is_write {
            &self.write_client
        } else {
            &self.read_client
        };
        let method = reqwest::Method::from_bytes(request.method.as_bytes())
            .unwrap_or(reqwest::Method::GET);
        let is_get = method == reqwest::Method::GET;

        // Avoid emitting duplicate `Cookie:` headers when `cookie_jar` already supplies the exact `zsidn=` cookie.
        let jar_cookie_str = reqwest::Url::parse(&request.url).ok().and_then(|u| {
            use reqwest::cookie::CookieStore;
            self.cookie_jar
                .cookies(&u)
                .and_then(|hv| hv.to_str().ok().map(str::to_string))
        });

        let mut builder = client.request(method, &request.url);
        for (k, v) in &request.headers {
            if k.eq_ignore_ascii_case("cookie") {
                if let Some(jar_val) = jar_cookie_str.as_deref() {
                    if jar_val.contains(v.as_str()) {
                        continue;
                    }
                }
            }
            builder = builder.header(k.as_str(), v.as_str());
        }
        if let Some(body) = request.body {
            builder = builder.body(body);
        }

        let resp = builder.send().await.map_err(classify_reqwest_error)?;
        let status_code = resp.status().as_u16();
        let mut headers = Vec::new();
        for (k, v) in resp.headers() {
            // GET responses never inspect non-Set-Cookie headers; skip allocating them on the 2.5s hot path.
            if is_get && !k.as_str().eq_ignore_ascii_case("set-cookie") {
                continue;
            }
            if let Ok(val_str) = v.to_str() {
                headers.push((k.as_str().to_string(), val_str.to_string()));
            }
        }
        let body = resp
            .bytes()
            .await
            .map_err(classify_reqwest_error)?
            .to_vec();

        Ok(RouterHttpResponse {
            status_code,
            headers,
            body,
        })
    }

    fn reset_cookies(&self) {
        if let Ok(mut guard) = self.cookie_jar.lock() {
            guard.clear();
        }
    }
}

fn classify_reqwest_error(err: reqwest::Error) -> RouterTransportError {
    if err.is_timeout() {
        return RouterTransportError::TimedOut;
    }
    if err.is_connect() {
        return RouterTransportError::CannotConnect;
    }
    let msg = err.to_string();
    let lower = msg.to_ascii_lowercase();
    if lower.contains("10054")
        || lower.contains("10053")
        || lower.contains("connection reset")
        || lower.contains("connection aborted")
        || lower.contains("broken pipe")
        || lower.contains("incomplete message")
        || lower.contains("eof")
    {
        return RouterTransportError::ConnectionLost;
    }
    RouterTransportError::Other(msg)
}

// MARK: - RouterClient

#[derive(Debug, Clone)]
pub struct DevicesAndAclResult {
    pub online: Vec<ConnectedDevice>,
    pub blocked: Vec<BlockedDevice>,
    pub acl: AclWireResponse,
}

#[derive(Debug, Clone)]
pub struct SmsAndCapacityResult {
    pub items: Vec<SmsItem>,
    pub used: usize,
    pub total: usize,
}

struct InFlightAuthEntry {
    id: u64,
    rx: watch::Receiver<Option<Result<(String, String), RouterClientError>>>,
    tx: watch::Sender<Option<Result<(String, String), RouterClientError>>>,
    abort_handle: Option<AbortHandle>,
}

#[derive(Default)]
struct ClientState {
    session_generation: u64,
    next_auth_id: u64,
    cached_profile_by_ip: HashMap<String, ZteDeviceProfile>,
    session_cookie_header_by_ip: HashMap<String, String>,
    has_active_read_session_by_ip: HashMap<String, bool>,
    mu3353_post_auth_telemetry_empty_by_ip: HashMap<String, bool>,
    read_auth_error_latch_by_ip: HashMap<String, String>,
    rejected_password_digest_by_ip: HashMap<String, String>,
    in_flight_auth_by_ip: HashMap<String, InFlightAuthEntry>,
    ip_auth_serial_locks: HashMap<String, Arc<tokio::sync::Mutex<()>>>,
}

struct RouterClientInner {
    transport: Arc<dyn RouterHttpTransport>,
    credentials: Arc<dyn CredentialStoring>,
    poll_sleep: Duration,
    state: Mutex<ClientState>,
}

#[derive(Clone)]
pub struct RouterClient {
    inner: Arc<RouterClientInner>,
}

impl RouterClient {
    pub const DEFAULT_POLL_SLEEP_NS: u64 = 1_000_000_000; // 1.0s (matches macOS)

    pub fn new(
        transport: Arc<dyn RouterHttpTransport>,
        credentials: Arc<dyn CredentialStoring>,
        poll_sleep_ns: u64,
    ) -> Self {
        Self {
            inner: Arc::new(RouterClientInner {
                transport,
                credentials,
                poll_sleep: Duration::from_nanos(poll_sleep_ns.max(1)),
                state: Mutex::new(ClientState::default()),
            }),
        }
    }

    pub fn with_reqwest(credentials: Arc<dyn CredentialStoring>) -> Self {
        Self::new(
            Arc::new(ReqwestRouterHttpTransport::new()),
            credentials,
            Self::DEFAULT_POLL_SLEEP_NS,
        )
    }

    pub fn clear_rejected_latch(&self, ip: &str) {
        let trimmed = ip.trim();
        let mut guard = self.inner.state.lock().unwrap();
        guard.rejected_password_digest_by_ip.remove(trimmed);
        guard.read_auth_error_latch_by_ip.remove(trimmed);
    }

    pub fn clear_read_auth_latch(&self, ip: Option<&str>) {
        let mut guard = self.inner.state.lock().unwrap();
        if let Some(target) = ip {
            guard.read_auth_error_latch_by_ip.remove(target.trim());
        } else {
            guard.read_auth_error_latch_by_ip.clear();
        }
    }

    pub fn reset_session(&self) {
        self.reset_session_preserving_ip(None);
    }

    pub fn reset_session_preserving_ip(&self, preserving_ip: Option<&str>) {
        let mut guard = self.inner.state.lock().unwrap();
        if let Some(keep_ip) = preserving_ip {
            guard.cached_profile_by_ip.retain(|k, _| k == keep_ip);
            guard
                .session_cookie_header_by_ip
                .retain(|k, _| k == keep_ip);
            guard
                .has_active_read_session_by_ip
                .retain(|k, _| k == keep_ip);
            guard
                .mu3353_post_auth_telemetry_empty_by_ip
                .retain(|k, _| k == keep_ip);
            guard
                .read_auth_error_latch_by_ip
                .retain(|k, _| k == keep_ip);
            let removed_keys: Vec<String> = guard
                .in_flight_auth_by_ip
                .keys()
                .filter(|k| k.as_str() != keep_ip)
                .cloned()
                .collect();
            for k in removed_keys {
                if let Some(entry) = guard.in_flight_auth_by_ip.remove(&k) {
                    if let Some(ah) = entry.abort_handle {
                        ah.abort();
                    }
                    let _ = entry.tx.send(Some(Err(RouterClientError::Cancelled)));
                }
            }
            return;
        }

        guard.session_generation = guard.session_generation.wrapping_add(1);
        for (_, entry) in guard.in_flight_auth_by_ip.drain() {
            if let Some(ah) = entry.abort_handle {
                ah.abort();
            }
            let _ = entry.tx.send(Some(Err(RouterClientError::Cancelled)));
        }
        guard.cached_profile_by_ip.clear();
        guard.session_cookie_header_by_ip.clear();
        guard.has_active_read_session_by_ip.clear();
        guard.mu3353_post_auth_telemetry_empty_by_ip.clear();
        guard.read_auth_error_latch_by_ip.clear();
        drop(guard);

        self.inner.transport.reset_cookies();
    }

    fn cmd_list_for_profile(profile: &ZteDeviceProfile) -> &'static str {
        match profile.family {
            ZteDeviceFamily::F50Pro => {
                // Keep `MU3356` strictly on the 1-RTT `OVERVIEW_CMD_LIST` fast path; route `MU3353`
                // (F50 Pro Refresh / `BD_CNMU3353*`) through `T760_GENERIC_CMD_LIST` so fallback
                // `Z5g_*`, `wan_active_band`, `monthly_*`, and `cpu_temp` keys are queried.
                if profile
                    .probed_model_name
                    .as_deref()
                    .is_some_and(|m| m.eq_ignore_ascii_case("MU3353"))
                {
                    TelemetryParser::T760_GENERIC_CMD_LIST
                } else {
                    TelemetryParser::OVERVIEW_CMD_LIST
                }
            }
            ZteDeviceFamily::F40RedCap => TelemetryParser::F40_REDCAP_CMD_LIST,
            ZteDeviceFamily::U30Pro
            | ZteDeviceFamily::V50
            | ZteDeviceFamily::U30
            | ZteDeviceFamily::M3
            | ZteDeviceFamily::F50
            | ZteDeviceFamily::GenericZte => TelemetryParser::T760_GENERIC_CMD_LIST,
        }
    }

    fn build_common_headers(&self, ip: &str, is_post: bool) -> Vec<(String, String)> {
        let (is_f40, cookie_opt) = {
            let guard = self.inner.state.lock().unwrap();
            let is_f40 = guard
                .cached_profile_by_ip
                .get(ip)
                .is_some_and(|p| p.family == ZteDeviceFamily::F40RedCap);
            let cookie = guard
                .session_cookie_header_by_ip
                .get(ip)
                .filter(|c| !c.is_empty())
                .cloned();
            (is_f40, cookie)
        };

        let mut headers = Vec::with_capacity(6);
        headers.push(("Referer".to_string(), format!("http://{ip}/index.html")));
        if is_post {
            headers.push((
                "Content-Type".to_string(),
                "application/x-www-form-urlencoded; charset=UTF-8".to_string(),
            ));
        }
        headers.push((
            "Accept".to_string(),
            "application/json, text/javascript, */*; q=0.01".to_string(),
        ));
        headers.push(("X-Requested-With".to_string(), "XMLHttpRequest".to_string()));
        if is_f40 {
            headers.push(("Connection".to_string(), "close".to_string()));
        }
        if let Some(cookie) = cookie_opt {
            headers.push(("Cookie".to_string(), cookie));
        }
        headers
    }

    fn make_get_request(&self, ip: &str, query: &str) -> Result<RouterHttpRequest, RouterClientError> {
        if !GatewayIPValidator::is_valid_rfc1918(ip) {
            return Err(RouterClientError::InvalidGatewayIP);
        }
        Ok(RouterHttpRequest {
            method: "GET".to_string(),
            url: format!("http://{ip}/goform/goform_get_cmd_process?{query}"),
            headers: self.build_common_headers(ip, false),
            body: None,
        })
    }

    fn make_post_request(
        &self,
        ip: &str,
        pairs: &[(&str, &str)],
    ) -> Result<RouterHttpRequest, RouterClientError> {
        if !GatewayIPValidator::is_valid_rfc1918(ip) {
            return Err(RouterClientError::InvalidGatewayIP);
        }
        Ok(RouterHttpRequest {
            method: "POST".to_string(),
            url: format!("http://{ip}/goform/goform_set_cmd_process"),
            headers: self.build_common_headers(ip, true),
            body: Some(Rfc3986FormEncoder::encode_pairs(pairs)),
        })
    }

    fn check_http_status(resp: &RouterHttpResponse) -> Result<(), RouterClientError> {
        if (300..400).contains(&resp.status_code) {
            return Err(RouterClientError::RedirectBlocked);
        }
        if !(200..300).contains(&resp.status_code) {
            return Err(RouterClientError::HttpStatus(resp.status_code));
        }
        Ok(())
    }

    async fn send_get(
        &self,
        ip: &str,
        query: &str,
        is_write_context: bool,
    ) -> Result<Vec<u8>, RouterClientError> {
        for attempt in 0..2 {
            let req = self.make_get_request(ip, query)?;
            match self.inner.transport.send(req, is_write_context).await {
                Ok(resp) => {
                    Self::check_http_status(&resp)?;
                    return Ok(resp.body);
                }
                Err(RouterTransportError::Cancelled) => return Err(RouterClientError::Cancelled),
                Err(RouterTransportError::Router(e)) => return Err(e),
                Err(RouterTransportError::ConnectionLost) if attempt == 0 => continue,
                Err(
                    RouterTransportError::ConnectionLost | RouterTransportError::CannotConnect,
                ) => {
                    return Err(RouterClientError::NetworkFailure(format!(
                        "无法连接 {ip}（请检查网络连接或本地网络权限）"
                    )));
                }
                Err(RouterTransportError::TimedOut) => {
                    return Err(RouterClientError::NetworkFailure("请求超时".to_string()));
                }
                Err(RouterTransportError::Other(msg)) => {
                    return Err(RouterClientError::NetworkFailure(msg));
                }
            }
        }
        Err(RouterClientError::NetworkFailure(format!(
            "无法连接 {ip}"
        )))
    }

    async fn optional_get_propagating_cancel(
        &self,
        ip: &str,
        query: &str,
    ) -> Result<Option<Vec<u8>>, RouterClientError> {
        match self.send_get(ip, query, false).await {
            Ok(data) => Ok(Some(data)),
            Err(RouterClientError::Cancelled) => Err(RouterClientError::Cancelled),
            Err(_) => Ok(None),
        }
    }

    fn extract_zsidn_cookie(resp: &RouterHttpResponse) -> Option<String> {
        for (name, val) in &resp.headers {
            if !name.eq_ignore_ascii_case("set-cookie") {
                continue;
            }
            for seg in val.split([';', ',']) {
                let trimmed = seg.trim();
                if trimmed
                    .as_bytes()
                    .get(..6)
                    .is_some_and(|p| p.eq_ignore_ascii_case(b"zsidn="))
                {
                    let tok = trimmed.get(6..).map(str::trim).unwrap_or("");
                    if !tok.is_empty() {
                        return Some(format!("zsidn={tok}"));
                    }
                }
            }
        }
        None
    }

    fn update_cached_profile_from_snapshot(
        &self,
        ip: &str,
        parsed: &ParsedOverviewResult,
        probed_model_name: Option<String>,
    ) {
        let mut guard = self.inner.state.lock().unwrap();
        let snap = &parsed.snapshot;
        let cached_hw = if !snap.hardware_version.trim().is_empty() {
            Some(snap.hardware_version.clone())
        } else {
            guard
                .cached_profile_by_ip
                .get(ip)
                .and_then(|p| p.cached_hardware_version.clone())
        };
        guard.cached_profile_by_ip.insert(
            ip.to_string(),
            ZteDeviceProfile::new(
                snap.device_family,
                snap.device_display_name.clone(),
                snap.sim_slot_scheme,
                snap.write_support_tier,
                snap.requires_auth_for_read,
                Some(snap.supported_cards.clone()),
                probed_model_name,
            )
            .with_cached_hardware_version(cached_hw),
        );
    }

    fn evict_cached_device_state(&self, ip: &str) {
        let mut guard = self.inner.state.lock().unwrap();
        guard.cached_profile_by_ip.remove(ip);
        guard.session_cookie_header_by_ip.remove(ip);
        guard.has_active_read_session_by_ip.remove(ip);
        guard.mu3353_post_auth_telemetry_empty_by_ip.remove(ip);
        guard.read_auth_error_latch_by_ip.remove(ip);
    }

    fn parse_overview_or_evict(
        &self,
        ip: &str,
        data: &[u8],
        expected: Option<&ZteDeviceProfile>,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        match TelemetryParser::parse_overview(data, expected) {
            Ok(res) => Ok(res),
            Err(ParseError::ModelMismatch { found }) => {
                self.evict_cached_device_state(ip);
                Err(RouterClientError::NotF50Pro { found })
            }
            Err(e) => Err(RouterClientError::NetworkFailure(e.to_string())),
        }
    }

    fn is_mu3353_model(snapshot: &OverviewSnapshot, profile: Option<&ZteDeviceProfile>) -> bool {
        let family = profile.map(|p| p.family).unwrap_or(snapshot.device_family);
        if family != ZteDeviceFamily::F50Pro {
            return false;
        }
        if snapshot.model_name.eq_ignore_ascii_case("MU3353") {
            return true;
        }
        if profile
            .and_then(|p| p.probed_model_name.as_deref())
            .is_some_and(|m| m.eq_ignore_ascii_case("MU3353"))
        {
            return true;
        }
        snapshot
            .firmware_version
            .to_ascii_uppercase()
            .contains("MU3353")
    }

    fn is_mu3353_partial_read_locked(
        parsed: &ParsedOverviewResult,
        profile: Option<&ZteDeviceProfile>,
    ) -> bool {
        Self::is_mu3353_model(&parsed.snapshot, profile)
            && parsed.snapshot.active_sim.is_none()
            && parsed.rx_bytes.is_none()
            && parsed.tx_bytes.is_none()
            && parsed.snapshot.cr_version.is_empty()
    }

    async fn fetch_mu3353_post_auth_overview(
        &self,
        ip: &str,
        profile: ZteDeviceProfile,
        gen_before_auth: u64,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        let query = format!(
            "isTest=false&cmd={}&multi_data=1",
            TelemetryParser::T760_GENERIC_CMD_LIST
        );
        let retry_data = self.send_get(ip, &query, false).await?;
        let mut refined_profile = profile;
        let mut retry_parsed =
            self.parse_overview_or_evict(ip, &retry_data, Some(&refined_profile))?;

        let still_empty =
            Self::is_mu3353_partial_read_locked(&retry_parsed, Some(&refined_profile));
        if !still_empty {
            let missing_hw = refined_profile
                .cached_hardware_version
                .as_deref()
                .map(str::trim)
                .is_none_or(str::is_empty);
            if missing_hw {
                let probe_query = format!(
                    "isTest=false&cmd={}&multi_data=1",
                    TelemetryParser::PROBE_CMD_LIST
                );
                if let Some(probe_data) = self
                    .optional_get_propagating_cancel(ip, &probe_query)
                    .await?
                {
                    if let Ok(probed) = TelemetryParser::identify_profile(
                        &probe_data,
                        false,
                        Some(&refined_profile),
                    ) {
                        refined_profile = probed;
                        if let Ok(reparsed) =
                            TelemetryParser::parse_overview(&retry_data, Some(&refined_profile))
                        {
                            retry_parsed = reparsed;
                        }
                    }
                }
            }
            let same_gen = {
                let mut guard = self.inner.state.lock().unwrap();
                let ok = guard.session_generation == gen_before_auth;
                if ok {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), true);
                    guard.mu3353_post_auth_telemetry_empty_by_ip.remove(ip);
                    guard.read_auth_error_latch_by_ip.remove(ip);
                }
                ok
            };
            if same_gen {
                self.update_cached_profile_from_snapshot(
                    ip,
                    &retry_parsed,
                    refined_profile.probed_model_name.clone(),
                );
            }
        } else {
            let same_gen = {
                let mut guard = self.inner.state.lock().unwrap();
                let ok = guard.session_generation == gen_before_auth;
                if ok {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), false);
                    guard
                        .mu3353_post_auth_telemetry_empty_by_ip
                        .insert(ip.to_string(), true);
                }
                ok
            };
            if same_gen {
                self.update_cached_profile_from_snapshot(
                    ip,
                    &retry_parsed,
                    refined_profile.probed_model_name.clone(),
                );
            }
        }
        Ok(retry_parsed)
    }

    async fn maybe_unlock_mu3353_overview(
        &self,
        ip: &str,
        parsed: ParsedOverviewResult,
        profile: ZteDeviceProfile,
        allow_session_auth: bool,
        used_cookie_header: Option<String>,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        if !allow_session_auth || !Self::is_mu3353_partial_read_locked(&parsed, Some(&profile)) {
            return Ok(parsed);
        }

        enum CookieDisposition {
            SkipLatched,
            ReuseFreshCookie(u64),
            Authenticate { reset_stale_cookies: bool, gen_before_auth: u64 },
        }

        let has_saved_pwd = self
            .inner
            .credentials
            .read_password(ip)
            .is_some_and(|p| !p.is_empty());

        let disposition = {
            let mut guard = self.inner.state.lock().unwrap();
            let gen_now = guard.session_generation;
            let latched_err = guard.read_auth_error_latch_by_ip.contains_key(ip);
            let post_auth_empty = guard
                .mu3353_post_auth_telemetry_empty_by_ip
                .get(ip)
                .copied()
                .unwrap_or(false);
            if latched_err || post_auth_empty || !has_saved_pwd {
                CookieDisposition::SkipLatched
            } else {
                let serial_locked = guard
                    .ip_auth_serial_locks
                    .get(ip)
                    .is_some_and(|m| m.try_lock().is_err());
                let auth_in_flight =
                    guard.in_flight_auth_by_ip.contains_key(ip) || serial_locked;
                let current_cookie = guard.session_cookie_header_by_ip.get(ip).cloned();

                if !auth_in_flight
                    && current_cookie
                        .as_deref()
                        .is_some_and(|c| !c.is_empty())
                    && current_cookie != used_cookie_header
                {
                    CookieDisposition::ReuseFreshCookie(gen_now)
                } else {
                    let had_active = guard
                        .has_active_read_session_by_ip
                        .get(ip)
                        .copied()
                        .unwrap_or(false);
                    let should_reset = !auth_in_flight
                        && current_cookie == used_cookie_header
                        && (had_active || current_cookie.is_some());
                    if should_reset {
                        guard
                            .has_active_read_session_by_ip
                            .insert(ip.to_string(), false);
                        guard.session_cookie_header_by_ip.remove(ip);
                    }
                    CookieDisposition::Authenticate {
                        reset_stale_cookies: should_reset,
                        gen_before_auth: gen_now,
                    }
                }
            }
        };

        let gen_before_auth = match disposition {
            CookieDisposition::SkipLatched => return Ok(parsed),
            CookieDisposition::ReuseFreshCookie(gen_now) => {
                return self
                    .fetch_mu3353_post_auth_overview(ip, profile, gen_now)
                    .await;
            }
            CookieDisposition::Authenticate {
                reset_stale_cookies,
                gen_before_auth,
            } => {
                if reset_stale_cookies {
                    self.inner.transport.reset_cookies();
                }
                gen_before_auth
            }
        };

        match self.ensure_authenticated(ip, None, false).await {
            Ok(_) => {
                self.fetch_mu3353_post_auth_overview(ip, profile, gen_before_auth)
                    .await
            }
            Err(auth_err) if auth_err.is_non_fatal_read_auth_error() => {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_before_auth {
                    guard
                        .read_auth_error_latch_by_ip
                        .insert(ip.to_string(), auth_err.to_string());
                }
                Ok(parsed)
            }
            Err(e) => Err(e),
        }
    }

    // MARK: - Two-Stage Overview & F40 Reactive Session Reuse

    pub async fn fetch_overview(
        &self,
        ip: &str,
        allow_session_auth: bool,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        if !GatewayIPValidator::is_valid_rfc1918(ip) {
            return Err(RouterClientError::InvalidGatewayIP);
        }

        let (cached_opt, warm_used_cookie) = {
            let guard = self.inner.state.lock().unwrap();
            (
                guard.cached_profile_by_ip.get(ip).cloned(),
                guard.session_cookie_header_by_ip.get(ip).cloned(),
            )
        };

        if let Some(cached) = cached_opt {
            if cached.family == ZteDeviceFamily::F40RedCap {
                return self
                    .fetch_f40_overview(ip, cached, allow_session_auth, None)
                    .await;
            }
            let query = format!(
                "isTest=false&cmd={}&multi_data=1",
                Self::cmd_list_for_profile(&cached)
            );
            let data = self.send_get(ip, &query, false).await?;
            let parsed = self.parse_overview_or_evict(ip, &data, Some(&cached))?;
            let same_cmd_route = parsed.snapshot.device_family == cached.family
                && (cached.family != ZteDeviceFamily::F50Pro || {
                    let prev_is_3353 = cached
                        .probed_model_name
                        .as_deref()
                        .is_some_and(|m| m.eq_ignore_ascii_case("MU3353"));
                    let cur_is_3353 = Self::is_mu3353_model(&parsed.snapshot, None);
                    let cur_is_3356 = parsed.snapshot.model_name.eq_ignore_ascii_case("MU3356");
                    !(cur_is_3353 && !prev_is_3353) && !(cur_is_3356 && prev_is_3353)
                });
            if same_cmd_route {
                self.update_cached_profile_from_snapshot(
                    ip,
                    &parsed,
                    cached.probed_model_name.clone(),
                );
                let updated_profile = self
                    .inner
                    .state
                    .lock()
                    .unwrap()
                    .cached_profile_by_ip
                    .get(ip)
                    .cloned()
                    .unwrap_or(cached);
                if Self::is_mu3353_model(&parsed.snapshot, Some(&updated_profile)) {
                    return self
                        .maybe_unlock_mu3353_overview(
                            ip,
                            parsed,
                            updated_profile,
                            allow_session_auth,
                            warm_used_cookie,
                        )
                        .await;
                }
                return Ok(parsed);
            }
            self.evict_cached_device_state(ip);
        }

        // Cold-start first GET: always send 37-field `OVERVIEW_CMD_LIST` (1-RTT fast path for MU3356)
        let first_query = format!(
            "isTest=false&cmd={}&multi_data=1",
            TelemetryParser::OVERVIEW_CMD_LIST
        );
        let first_data = self.send_get(ip, &first_query, false).await?;

        let initial_profile = match TelemetryParser::identify_profile(&first_data, false, None) {
            Ok(p) => p,
            Err(ParseError::ModelMismatch { found }) => {
                if found.is_empty() && TelemetryParser::has_unauthenticated_zte_hint(&first_data) {
                    let probe_query = format!(
                        "isTest=false&cmd={}&multi_data=1",
                        TelemetryParser::PROBE_CMD_LIST
                    );
                    if let Ok(probe_data) = self.send_get(ip, &probe_query, false).await {
                        TelemetryParser::identify_profile(&probe_data, false, None)
                            .map_err(|e| match e {
                                ParseError::ModelMismatch { found } => {
                                    RouterClientError::NotF50Pro { found }
                                }
                                other => RouterClientError::NetworkFailure(other.to_string()),
                            })?
                    } else {
                        return Err(RouterClientError::NotF50Pro { found });
                    }
                } else {
                    return Err(RouterClientError::NotF50Pro { found });
                }
            }
            Err(e) => return Err(RouterClientError::NetworkFailure(e.to_string())),
        };

        // MU3356 1-RTT immediate return (zero regression)
        if initial_profile.family == ZteDeviceFamily::F50Pro {
            if let Ok(fast_parsed) =
                TelemetryParser::parse_overview(&first_data, Some(&initial_profile))
            {
                if fast_parsed.snapshot.model_name == "MU3356" {
                    self.inner
                        .state
                        .lock()
                        .unwrap()
                        .cached_profile_by_ip
                        .insert(ip.to_string(), initial_profile);
                    return Ok(fast_parsed);
                }
            }
        }

        let mut resolved_profile = initial_profile;
        if resolved_profile.family == ZteDeviceFamily::GenericZte {
            let probe_query = format!(
                "isTest=false&cmd={}&multi_data=1",
                TelemetryParser::PROBE_CMD_LIST
            );
            if let Ok(probe_data) = self.send_get(ip, &probe_query, false).await {
                if let Ok(refined) = TelemetryParser::identify_profile(
                    &probe_data,
                    false,
                    Some(&resolved_profile),
                ) {
                    resolved_profile = refined;
                }
            }
        }

        self.inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .insert(ip.to_string(), resolved_profile.clone());

        if resolved_profile.family == ZteDeviceFamily::F40RedCap {
            return self
                .fetch_f40_overview(ip, resolved_profile, allow_session_auth, Some(first_data))
                .await;
        }

        // Reuse `first_data` in 1-RTT when resolved profile uses `OVERVIEW_CMD_LIST` (non-`MU3353` F50 Pro).
        if Self::cmd_list_for_profile(&resolved_profile) == TelemetryParser::OVERVIEW_CMD_LIST {
            if let Ok(fast_parsed) =
                TelemetryParser::parse_overview(&first_data, Some(&resolved_profile))
            {
                self.update_cached_profile_from_snapshot(
                    ip,
                    &fast_parsed,
                    resolved_profile.probed_model_name.clone(),
                );
                return Ok(fast_parsed);
            }
        }

        let second_used_cookie = self
            .inner
            .state
            .lock()
            .unwrap()
            .session_cookie_header_by_ip
            .get(ip)
            .cloned();
        let second_query = format!(
            "isTest=false&cmd={}&multi_data=1",
            Self::cmd_list_for_profile(&resolved_profile)
        );
        let second_data = self.send_get(ip, &second_query, false).await?;
        let parsed = self.parse_overview_or_evict(ip, &second_data, Some(&resolved_profile))?;
        self.update_cached_profile_from_snapshot(
            ip,
            &parsed,
            resolved_profile.probed_model_name.clone(),
        );
        let updated_profile = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .cloned()
            .unwrap_or(resolved_profile);
        if Self::is_mu3353_model(&parsed.snapshot, Some(&updated_profile)) {
            return self
                .maybe_unlock_mu3353_overview(
                    ip,
                    parsed,
                    updated_profile,
                    allow_session_auth,
                    second_used_cookie,
                )
                .await;
        }
        Ok(parsed)
    }

    async fn fetch_f40_overview(
        &self,
        ip: &str,
        profile: ZteDeviceProfile,
        allow_session_auth: bool,
        initial_raw_data: Option<Vec<u8>>,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        const F40_STILL_LOCKED_ERR: &str =
            "后台登录验证后仍未能解锁状态，请点击刷新或在设置中重新验证密码";

        let f40_query = format!(
            "isTest=false&cmd={}&multi_data=1",
            TelemetryParser::F40_REDCAP_CMD_LIST
        );

        // Background mode: NEVER trigger LOGIN
        if !allow_session_auth {
            if let Some(raw) = initial_raw_data {
                if let Ok(parsed) = TelemetryParser::parse_overview(&raw, Some(&profile)) {
                    if parsed.snapshot.is_locked_awaiting_read_password {
                        self.inner
                            .state
                            .lock()
                            .unwrap()
                            .has_active_read_session_by_ip
                            .insert(ip.to_string(), false);
                    }
                    return Ok(parsed);
                }
            }
            let data = self.send_get(ip, &f40_query, false).await?;
            let parsed = self.parse_overview_or_evict(ip, &data, Some(&profile))?;
            if parsed.snapshot.is_locked_awaiting_read_password {
                self.inner
                    .state
                    .lock()
                    .unwrap()
                    .has_active_read_session_by_ip
                    .insert(ip.to_string(), false);
            }
            return Ok(parsed);
        }

        let (has_active_session, latched_read_err) = {
            let guard = self.inner.state.lock().unwrap();
            (
                guard
                    .has_active_read_session_by_ip
                    .get(ip)
                    .copied()
                    .unwrap_or(false),
                guard.read_auth_error_latch_by_ip.get(ip).cloned(),
            )
        };

        // If a previous foreground auth attempt failed (e.g. DuplicateUser / LcdBusy / still-locked),
        // avoid hammering `POST LOGIN` every 2.5s until manual refresh / credential update / reopen.
        if let Some(latched_msg) = latched_read_err {
            let gen_at_start = self.inner.state.lock().unwrap().session_generation;
            let data = match initial_raw_data {
                Some(raw) => raw,
                None => self.send_get(ip, &f40_query, false).await?,
            };
            let mut parsed = self.parse_overview_or_evict(ip, &data, Some(&profile))?;
            if parsed.snapshot.is_locked_awaiting_read_password {
                parsed.snapshot.read_auth_error_message = Some(latched_msg);
            } else {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_at_start {
                    guard.read_auth_error_latch_by_ip.remove(ip);
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), true);
                }
                drop(guard);
                self.update_cached_profile_from_snapshot(
                    ip,
                    &parsed,
                    profile.probed_model_name.clone(),
                );
            }
            return Ok(parsed);
        }

        if has_active_session {
            let data = self.send_get(ip, &f40_query, false).await?;
            let mut parsed = self.parse_overview_or_evict(ip, &data, Some(&profile))?;
            if !parsed.snapshot.is_locked_awaiting_read_password {
                self.update_cached_profile_from_snapshot(
                    ip,
                    &parsed,
                    profile.probed_model_name.clone(),
                );
                return Ok(parsed);
            }

            // Reactive cookie expiry re-login: clear both manual zsidn header AND underlying cookie jar first.
            let gen_before_reauth = {
                let mut guard = self.inner.state.lock().unwrap();
                guard
                    .has_active_read_session_by_ip
                    .insert(ip.to_string(), false);
                guard.session_cookie_header_by_ip.remove(ip);
                guard.session_generation
            };
            self.inner.transport.reset_cookies();

            if !self
                .inner
                .credentials
                .read_password(ip)
                .is_some_and(|p| !p.is_empty())
            {
                return Ok(parsed);
            }

            match self.ensure_authenticated(ip, None, false).await {
                Ok(_) => {
                    let mut guard = self.inner.state.lock().unwrap();
                    if guard.session_generation == gen_before_reauth {
                        guard
                            .has_active_read_session_by_ip
                            .insert(ip.to_string(), true);
                    }
                }
                Err(auth_err) if auth_err.is_non_fatal_read_auth_error() => {
                    let msg = auth_err.to_string();
                    {
                        let mut guard = self.inner.state.lock().unwrap();
                        if guard.session_generation == gen_before_reauth {
                            guard
                                .read_auth_error_latch_by_ip
                                .insert(ip.to_string(), msg.clone());
                        }
                    }
                    parsed.snapshot.read_auth_error_message = Some(msg);
                    return Ok(parsed);
                }
                Err(e) => return Err(e),
            }

            let retry_data = self.send_get(ip, &f40_query, false).await?;
            let mut retry_parsed = self.parse_overview_or_evict(ip, &retry_data, Some(&profile))?;
            if !retry_parsed.snapshot.is_locked_awaiting_read_password {
                let same_gen =
                    self.inner.state.lock().unwrap().session_generation == gen_before_reauth;
                if same_gen {
                    self.update_cached_profile_from_snapshot(
                        ip,
                        &retry_parsed,
                        profile.probed_model_name.clone(),
                    );
                }
            } else {
                // Login returned ok but read remained locked -> reset active flag & latch to block 2.5s LOGIN loop.
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_before_reauth {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), false);
                    guard.session_cookie_header_by_ip.remove(ip);
                    guard
                        .read_auth_error_latch_by_ip
                        .insert(ip.to_string(), F40_STILL_LOCKED_ERR.to_string());
                }
                retry_parsed.snapshot.read_auth_error_message =
                    Some(F40_STILL_LOCKED_ERR.to_string());
            }
            return Ok(retry_parsed);
        }

        // Foreground without active session yet
        let has_saved_pwd = self
            .inner
            .credentials
            .read_password(ip)
            .is_some_and(|p| !p.is_empty());

        if !has_saved_pwd {
            let gen_at_start = self.inner.state.lock().unwrap().session_generation;
            let data = if let Some(raw) = initial_raw_data {
                match self.send_get(ip, &f40_query, false).await {
                    Ok(d) => d,
                    Err(RouterClientError::Cancelled) => return Err(RouterClientError::Cancelled),
                    Err(_) => raw,
                }
            } else {
                self.send_get(ip, &f40_query, false).await?
            };
            let parsed = self.parse_overview_or_evict(ip, &data, Some(&profile))?;
            if !parsed.snapshot.is_locked_awaiting_read_password {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_at_start {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), true);
                }
            }
            return Ok(parsed);
        }

        let gen_before_auth = self.inner.state.lock().unwrap().session_generation;
        match self.ensure_authenticated(ip, None, false).await {
            Ok(_) => {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_before_auth {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), true);
                }
            }
            Err(auth_err) if auth_err.is_non_fatal_read_auth_error() => {
                let msg = auth_err.to_string();
                {
                    let mut guard = self.inner.state.lock().unwrap();
                    if guard.session_generation == gen_before_auth {
                        guard
                            .read_auth_error_latch_by_ip
                            .insert(ip.to_string(), msg.clone());
                    }
                }
                let fallback_data = match initial_raw_data {
                    Some(d) => d,
                    None => self.send_get(ip, &f40_query, false).await?,
                };
                let mut locked = self.parse_overview_or_evict(ip, &fallback_data, Some(&profile))?;
                locked.snapshot.is_locked_awaiting_read_password = true;
                locked.snapshot.read_auth_error_message = Some(msg);
                return Ok(locked);
            }
            Err(e) => return Err(e),
        }

        let data = self.send_get(ip, &f40_query, false).await?;
        let mut parsed = self.parse_overview_or_evict(ip, &data, Some(&profile))?;
        if !parsed.snapshot.is_locked_awaiting_read_password {
            self.update_cached_profile_from_snapshot(
                ip,
                &parsed,
                profile.probed_model_name.clone(),
            );
        } else {
            let mut guard = self.inner.state.lock().unwrap();
            if guard.session_generation == gen_before_auth {
                guard
                    .has_active_read_session_by_ip
                    .insert(ip.to_string(), false);
                guard.session_cookie_header_by_ip.remove(ip);
                guard
                    .read_auth_error_latch_by_ip
                    .insert(ip.to_string(), F40_STILL_LOCKED_ERR.to_string());
            }
            parsed.snapshot.read_auth_error_message = Some(F40_STILL_LOCKED_ERR.to_string());
        }
        Ok(parsed)
    }

    pub async fn verify_gateway_and_optional_auth(
        &self,
        ip: &str,
        explicit_password: Option<&str>,
        allow_unverified_writes: bool,
    ) -> Result<ParsedOverviewResult, RouterClientError> {
        self.clear_read_auth_latch(Some(ip));
        let has_explicit = explicit_password.is_some_and(|p| !p.is_empty());
        let overview = self.fetch_overview(ip, !has_explicit).await?;
        if let Some(pwd) = explicit_password.filter(|p| !p.is_empty()) {
            let gen_before_auth = self.inner.state.lock().unwrap().session_generation;
            self.ensure_authenticated(ip, Some(pwd), allow_unverified_writes)
                .await?;
            let profile_opt = {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == gen_before_auth {
                    guard.read_auth_error_latch_by_ip.remove(ip.trim());
                    guard.mu3353_post_auth_telemetry_empty_by_ip.remove(ip.trim());
                }
                guard.cached_profile_by_ip.get(ip).cloned()
            };
            if overview.snapshot.is_locked_awaiting_read_password {
                return self.fetch_overview(ip, true).await;
            }
            if Self::is_mu3353_partial_read_locked(&overview, profile_opt.as_ref()) {
                if let Some(profile) = profile_opt {
                    return self
                        .fetch_mu3353_post_auth_overview(ip, profile, gen_before_auth)
                        .await;
                }
            }
        }
        Ok(overview)
    }

    pub async fn fetch_devices_and_acl(
        &self,
        ip: &str,
        raw_stations: &[RawStationEntry],
        user_ip_addr: &str,
        local_identity: &LocalNetworkIdentity,
    ) -> Result<DevicesAndAclResult, RouterClientError> {
        let is_f40 = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .is_some_and(|p| p.family == ZteDeviceFamily::F40RedCap);

        let host_query = "isTest=false&cmd=hostNameList";
        let acl_query = "isTest=false&cmd=queryDeviceAccessControlList";

        let (h_data, a_data) = if is_f40 {
            let h = self.optional_get_propagating_cancel(ip, host_query).await?;
            let a = self.optional_get_propagating_cancel(ip, acl_query).await?;
            (h, a)
        } else {
            tokio::try_join!(
                self.optional_get_propagating_cancel(ip, host_query),
                self.optional_get_propagating_cancel(ip, acl_query)
            )?
        };

        let host_map = h_data
            .as_deref()
            .map(TelemetryParser::parse_host_name_map)
            .unwrap_or_default();
        let acl = a_data
            .as_deref()
            .and_then(AclWireResponse::from_json_slice)
            .unwrap_or_default();
        let blocked = TelemetryParser::parse_blacklist_entries(&acl, &host_map);
        let active_blocked_macs: HashSet<String> = if acl.acl_mode == "2" {
            blocked.iter().map(|b| b.wire_mac.clone()).collect()
        } else {
            HashSet::new()
        };
        let online = TelemetryParser::parse_connected_devices(
            raw_stations,
            &host_map,
            user_ip_addr,
            &local_identity.ipv4_addresses,
            &local_identity.mac_addresses_lower,
        )
        .into_iter()
        .filter(|d| d.is_self || !active_blocked_macs.contains(&d.wire_mac))
        .collect();

        Ok(DevicesAndAclResult {
            online,
            blocked,
            acl,
        })
    }

    pub async fn fetch_sms_and_capacity(
        &self,
        ip: &str,
        now: SystemTime,
        tz: CivilTimeZone,
    ) -> Result<SmsAndCapacityResult, RouterClientError> {
        let is_f40 = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .is_some_and(|p| p.family == ZteDeviceFamily::F40RedCap);

        let sms_query = "isTest=false&cmd=sms_data_total&page=0&data_per_page=500&mem_store=1&tags=10&order_by=order%20by%20id%20desc";
        let cap_query = "isTest=false&cmd=sms_capacity_info";

        let (l_data, c_data) = if is_f40 {
            let l = self.send_get(ip, sms_query, false).await?;
            let c = self.optional_get_propagating_cancel(ip, cap_query).await?;
            (l, c)
        } else {
            tokio::try_join!(
                self.send_get(ip, sms_query, false),
                self.optional_get_propagating_cancel(ip, cap_query)
            )?
        };

        let items = TelemetryParser::parse_sms_list(&l_data, now, tz);
        let (used, total) = c_data
            .as_deref()
            .and_then(TelemetryParser::parse_sms_capacity)
            .unwrap_or((items.len(), 150));

        Ok(SmsAndCapacityResult {
            used: used.max(items.len()),
            total,
            items,
        })
    }

    fn is_diagnostic_value_empty(val: &Value) -> bool {
        match val {
            Value::Null => true,
            Value::String(s) => s.trim().is_empty(),
            Value::Array(arr) => arr.is_empty(),
            Value::Object(map) => map.is_empty(),
            Value::Bool(_) | Value::Number(_) => false,
        }
    }

    fn merge_diagnostic_json(
        incoming: serde_json::Map<String, Value>,
        target: &mut serde_json::Map<String, Value>,
    ) {
        for (k, v) in incoming {
            let should_insert = match target.get(&k) {
                Some(existing) => {
                    Self::is_diagnostic_value_empty(existing)
                        && !Self::is_diagnostic_value_empty(&v)
                }
                None => true,
            };
            if should_insert {
                target.insert(k, v);
            }
        }
    }

    pub async fn fetch_redacted_diagnostic_json(&self, ip: &str) -> Result<String, RouterClientError> {
        let target_cmd = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .map(Self::cmd_list_for_profile)
            .unwrap_or(TelemetryParser::T760_GENERIC_CMD_LIST);

        let main_query = format!("isTest=false&cmd={target_cmd}&multi_data=1");
        let main_data = self.send_get(ip, &main_query, false).await?;

        let merged_bytes = if let Ok(Value::Object(mut combined)) =
            serde_json::from_slice::<Value>(&main_data)
        {
            let all_lists = [
                TelemetryParser::OVERVIEW_CMD_LIST,
                TelemetryParser::T760_GENERIC_CMD_LIST,
                TelemetryParser::PROBE_CMD_LIST,
                TelemetryParser::DIAGNOSTIC_RADIO_TRAFFIC_CMD_LIST,
                TelemetryParser::DIAGNOSTIC_SIM_EXTRA_CMD_LIST,
            ];
            for extra_cmd in all_lists {
                if extra_cmd == target_cmd {
                    continue;
                }
                let extra_query = format!("isTest=false&cmd={extra_cmd}&multi_data=1");
                if let Some(extra_data) = self
                    .optional_get_propagating_cancel(ip, &extra_query)
                    .await?
                {
                    if let Ok(Value::Object(extra_obj)) =
                        serde_json::from_slice::<Value>(&extra_data)
                    {
                        Self::merge_diagnostic_json(extra_obj, &mut combined);
                    }
                }
            }
            serde_json::to_vec(&Value::Object(combined)).unwrap_or(main_data)
        } else {
            main_data
        };

        TelemetryParser::redact_diagnostic_payload(&merged_bytes)
            .ok_or_else(|| RouterClientError::NetworkFailure("无法解析设备诊断数据".to_string()))
    }

    // MARK: - Single-Flight Authentication & Signed Writes

    fn get_ip_serial_lock(&self, ip: &str) -> Arc<tokio::sync::Mutex<()>> {
        let mut guard = self.inner.state.lock().unwrap();
        guard
            .ip_auth_serial_locks
            .entry(ip.to_string())
            .or_insert_with(|| Arc::new(tokio::sync::Mutex::new(())))
            .clone()
    }

    pub async fn ensure_authenticated(
        &self,
        ip: &str,
        override_password: Option<&str>,
        allow_unverified_writes: bool,
    ) -> Result<(String, String), RouterClientError> {
        if !GatewayIPValidator::is_valid_rfc1918(ip) {
            return Err(RouterClientError::InvalidGatewayIP);
        }

        if let Some(pwd) = override_password {
            let ip_lock = self.get_ip_serial_lock(ip);
            let _serial = ip_lock.lock().await;
            let expected_gen = self.inner.state.lock().unwrap().session_generation;
            return self
                .perform_ensure_authenticated(ip, Some(pwd), allow_unverified_writes, expected_gen)
                .await;
        }

        // Coalesce concurrent `override_password == None` auth requests per IP
        let maybe_rx_or_spawn = {
            let mut guard = self.inner.state.lock().unwrap();
            if let Some(existing) = guard.in_flight_auth_by_ip.get(ip) {
                if !allow_unverified_writes {
                    if let Some(prof) = guard.cached_profile_by_ip.get(ip) {
                        if prof.write_support_tier == WriteSupportTier::UnverifiedReadOnly {
                            return Err(RouterClientError::UnverifiedModelWriteBlocked(
                                prof.display_name.clone(),
                            ));
                        }
                    }
                }
                Ok(existing.rx.clone())
            } else {
                guard.next_auth_id = guard.next_auth_id.wrapping_add(1);
                let id = guard.next_auth_id;
                let expected_gen = guard.session_generation;
                let (tx, rx) = watch::channel(None);
                guard.in_flight_auth_by_ip.insert(
                    ip.to_string(),
                    InFlightAuthEntry {
                        id,
                        rx: rx.clone(),
                        tx: tx.clone(),
                        abort_handle: None,
                    },
                );
                Err((id, expected_gen, tx, rx))
            }
        };

        let mut rx = match maybe_rx_or_spawn {
            Ok(rx) => rx,
            Err((id, expected_gen, tx, rx)) => {
                let client = self.clone();
                let ip_owned = ip.to_string();
                let handle = tokio::spawn(async move {
                    let ip_lock = client.get_ip_serial_lock(&ip_owned);
                    let _serial = ip_lock.lock().await;
                    let res = client
                        .perform_ensure_authenticated(
                            &ip_owned,
                            None,
                            allow_unverified_writes,
                            expected_gen,
                        )
                        .await;
                    let _ = tx.send(Some(res));
                    let mut guard = client.inner.state.lock().unwrap();
                    if guard.in_flight_auth_by_ip.get(&ip_owned).map(|e| e.id) == Some(id) {
                        guard.in_flight_auth_by_ip.remove(&ip_owned);
                    }
                });
                {
                    let mut guard = self.inner.state.lock().unwrap();
                    let same_gen = guard.session_generation == expected_gen;
                    if let Some(entry) = guard.in_flight_auth_by_ip.get_mut(ip) {
                        if entry.id == id && same_gen {
                            entry.abort_handle = Some(handle.abort_handle());
                        } else {
                            handle.abort();
                        }
                    } else if rx.borrow().is_none() {
                        handle.abort();
                    }
                }
                rx
            }
        };

        loop {
            if let Some(res) = rx.borrow().clone() {
                return res;
            }
            if rx.changed().await.is_err() {
                if let Some(res) = rx.borrow().clone() {
                    return res;
                }
                return Err(RouterClientError::Cancelled);
            }
        }
    }

    async fn perform_ensure_authenticated(
        &self,
        ip: &str,
        override_password: Option<&str>,
        allow_unverified_writes: bool,
        expected_gen: u64,
    ) -> Result<(String, String), RouterClientError> {
        #[derive(Deserialize)]
        struct PreAuthWire {
            wa_inner_version: Option<FlexibleScalar>,
            cr_version: Option<FlexibleScalar>,
            loginfo: Option<FlexibleScalar>,
            login_lock_time: Option<FlexibleScalar>,
            psw_fail_num_str: Option<FlexibleScalar>,
        }

        let pre_query = "isTest=false&cmd=model_name,device_market_name,wa_inner_version,cr_version,loginfo,login_lock_time,psw_fail_num_str&multi_data=1";
        let pre_data = self.send_get(ip, pre_query, true).await?;
        let pre: PreAuthWire = serde_json::from_slice(&pre_data)
            .map_err(|_| RouterClientError::NetworkFailure("无法解析鉴权状态".to_string()))?;

        let cached_fb = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .cloned();
        let profile = TelemetryParser::identify_profile(&pre_data, true, cached_fb.as_ref())
            .map_err(|e| match e {
                ParseError::ModelMismatch { found } => RouterClientError::NotF50Pro { found },
                _ => RouterClientError::NetworkFailure("无法解析鉴权状态".to_string()),
            })?;

        if profile.write_support_tier == WriteSupportTier::UnverifiedReadOnly
            && !allow_unverified_writes
        {
            return Err(RouterClientError::UnverifiedModelWriteBlocked(
                profile.display_name,
            ));
        }

        let mut wa = pre
            .wa_inner_version
            .as_ref()
            .map(|s| s.trimmed().to_string())
            .unwrap_or_default();
        let mut cr = pre
            .cr_version
            .as_ref()
            .map(|s| s.trimmed().to_string())
            .unwrap_or_default();
        let loginfo = pre.loginfo.as_ref().map(|s| s.trimmed()).unwrap_or("");

        if override_password.is_none() && loginfo.eq_ignore_ascii_case("ok") {
            if profile.family == ZteDeviceFamily::F40RedCap {
                let mut guard = self.inner.state.lock().unwrap();
                if guard.session_generation == expected_gen {
                    guard
                        .has_active_read_session_by_ip
                        .insert(ip.to_string(), true);
                }
            }
            return Ok((wa, cr));
        }

        let password = override_password
            .map(str::to_string)
            .or_else(|| self.inner.credentials.read_password(ip))
            .filter(|p| !p.is_empty())
            .ok_or(RouterClientError::MissingPassword)?;

        let pwd_digest = ZteCrypto::sha256_upper_hex(&password);
        {
            let guard = self.inner.state.lock().unwrap();
            if guard.rejected_password_digest_by_ip.get(ip) == Some(&pwd_digest) {
                return Err(RouterClientError::BadPasswordRepeated);
            }
        }

        let lock_sec = pre
            .login_lock_time
            .as_ref()
            .and_then(|s| s.int_value())
            .unwrap_or(0) as i32;
        let rem_attempts = pre
            .psw_fail_num_str
            .as_ref()
            .map(|s| s.trimmed())
            .filter(|s| !s.is_empty())
            .unwrap_or("5");
        if lock_sec > 0 || rem_attempts == "0" {
            return Err(RouterClientError::LockedOut {
                seconds: lock_sec.max(60),
            });
        }

        #[derive(Deserialize)]
        struct LdWire {
            #[serde(rename = "LD")]
            ld: Option<FlexibleScalar>,
        }
        let ld_data = self.send_get(ip, "isTest=false&cmd=LD", true).await?;
        let ld_wire: LdWire =
            serde_json::from_slice(&ld_data).map_err(|_| RouterClientError::MissingNonce)?;
        let ld = ld_wire
            .ld
            .as_ref()
            .map(|s| s.trimmed())
            .filter(|s| !s.is_empty())
            .ok_or(RouterClientError::MissingNonce)?
            .to_string();

        let login_digest = ZteCrypto::login_password_digest(&password, &ld);
        let post_req = self.make_post_request(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "LOGIN"),
                ("password", &login_digest),
            ],
        )?;
        let post_resp = match self.inner.transport.send(post_req, true).await {
            Ok(r) => {
                Self::check_http_status(&r)?;
                r
            }
            Err(RouterTransportError::Cancelled) => return Err(RouterClientError::Cancelled),
            Err(RouterTransportError::Router(e)) => return Err(e),
            Err(RouterTransportError::TimedOut) => {
                return Err(RouterClientError::NetworkFailure("登录请求超时".to_string()))
            }
            Err(_) => {
                return Err(RouterClientError::NetworkFailure(format!(
                    "无法连接 {ip}"
                )))
            }
        };

        #[derive(Deserialize)]
        struct ResultWire {
            result: Option<FlexibleScalar>,
        }
        let login_res: ResultWire = serde_json::from_slice(&post_resp.body)
            .map_err(|_| RouterClientError::LoginFailed)?;
        let code = login_res.result.as_ref().map(|s| s.trimmed()).unwrap_or("");

        match code {
            "0" | "4" => {
                let zsidn_opt = Self::extract_zsidn_cookie(&post_resp);
                {
                    let mut guard = self.inner.state.lock().unwrap();
                    guard.rejected_password_digest_by_ip.remove(ip);
                    if guard.session_generation == expected_gen {
                        guard.read_auth_error_latch_by_ip.remove(ip);
                        if let Some(zsidn) = zsidn_opt {
                            guard
                                .session_cookie_header_by_ip
                                .insert(ip.to_string(), zsidn);
                        }
                        if profile.family == ZteDeviceFamily::F40RedCap {
                            guard
                                .has_active_read_session_by_ip
                                .insert(ip.to_string(), true);
                        }
                    }
                }
                if wa.is_empty() || cr.is_empty() {
                    #[derive(Deserialize)]
                    struct VerWire {
                        wa_inner_version: Option<FlexibleScalar>,
                        cr_version: Option<FlexibleScalar>,
                    }
                    if let Ok(ver_data) = self
                        .send_get(ip, "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1", true)
                        .await
                    {
                        if let Ok(vw) = serde_json::from_slice::<VerWire>(&ver_data) {
                            let refreshed_wa = vw
                                .wa_inner_version
                                .map(|s| s.trimmed().to_string())
                                .unwrap_or_default();
                            let refreshed_cr = vw
                                .cr_version
                                .map(|s| s.trimmed().to_string())
                                .unwrap_or_default();
                            if !refreshed_wa.is_empty() {
                                wa = refreshed_wa;
                            }
                            if !refreshed_cr.is_empty() {
                                cr = refreshed_cr;
                            }
                        }
                    }
                }
                Ok((wa, cr))
            }
            "3" => {
                self.inner
                    .state
                    .lock()
                    .unwrap()
                    .rejected_password_digest_by_ip
                    .insert(ip.to_string(), pwd_digest);

                #[derive(Deserialize)]
                struct FailWire {
                    psw_fail_num_str: Option<FlexibleScalar>,
                    login_lock_time: Option<FlexibleScalar>,
                }
                if let Ok(fail_data) = self
                    .send_get(
                        ip,
                        "isTest=false&cmd=psw_fail_num_str,login_lock_time&multi_data=1",
                        true,
                    )
                    .await
                {
                    if let Ok(fw) = serde_json::from_slice::<FailWire>(&fail_data) {
                        let upd_lock = fw
                            .login_lock_time
                            .as_ref()
                            .and_then(|s| s.int_value())
                            .unwrap_or(0) as i32;
                        let rem = fw
                            .psw_fail_num_str
                            .as_ref()
                            .map(|s| s.trimmed())
                            .unwrap_or("");
                        if upd_lock > 0 || rem == "0" {
                            return Err(RouterClientError::LockedOut {
                                seconds: upd_lock.max(60),
                            });
                        }
                        return Err(RouterClientError::BadPassword {
                            remaining_attempts: rem.parse::<i32>().ok(),
                        });
                    }
                }
                Err(RouterClientError::BadPassword {
                    remaining_attempts: None,
                })
            }
            "2" => Err(RouterClientError::DuplicateUser),
            "5" => Err(RouterClientError::LcdBusy),
            _ => Err(RouterClientError::LoginFailed),
        }
    }

    async fn execute_signed_write(
        &self,
        ip: &str,
        pairs: &[(&str, &str)],
        allow_unverified_writes: bool,
        tolerate_disconnect_reset: bool,
    ) -> Result<(), RouterClientError> {
        let (wa, cr) = self
            .ensure_authenticated(ip, None, allow_unverified_writes)
            .await?;
        if wa.is_empty() {
            return Err(RouterClientError::MissingNonce);
        }

        #[derive(Deserialize)]
        struct RdWire {
            #[serde(rename = "RD")]
            rd: Option<FlexibleScalar>,
        }
        let rd_data = self.send_get(ip, "isTest=false&cmd=RD", true).await?;
        let rd_wire: RdWire =
            serde_json::from_slice(&rd_data).map_err(|_| RouterClientError::MissingNonce)?;
        let rd = rd_wire
            .rd
            .as_ref()
            .map(|s| s.trimmed())
            .filter(|s| !s.is_empty())
            .ok_or(RouterClientError::MissingNonce)?;

        let ad = ZteCrypto::write_ad_signature(&wa, &cr, rd);
        let mut full_pairs: Vec<(&str, &str)> = pairs.to_vec();
        full_pairs.push(("AD", &ad));

        let req = self.make_post_request(ip, &full_pairs)?;
        let resp = match self.inner.transport.send(req, true).await {
            Ok(r) => {
                Self::check_http_status(&r)?;
                r
            }
            Err(RouterTransportError::Cancelled) => return Err(RouterClientError::Cancelled),
            Err(RouterTransportError::Router(e)) => return Err(e),
            Err(RouterTransportError::ConnectionLost | RouterTransportError::TimedOut)
                if tolerate_disconnect_reset =>
            {
                return Ok(());
            }
            Err(RouterTransportError::TimedOut) => return Err(RouterClientError::OperationTimedOut),
            Err(RouterTransportError::Other(msg)) => {
                return Err(RouterClientError::NetworkFailure(msg))
            }
            Err(_) => {
                return Err(RouterClientError::NetworkFailure(format!(
                    "写操作连接失败 ({ip})"
                )))
            }
        };

        #[derive(Deserialize)]
        struct ResultWire {
            result: Option<FlexibleScalar>,
        }
        let parsed: ResultWire = serde_json::from_slice(&resp.body)
            .map_err(|_| RouterClientError::WriteRejected("无法解析设备操作结果".to_string()))?;
        let res_lower = parsed
            .result
            .as_ref()
            .map(|s| s.trimmed().to_ascii_lowercase())
            .unwrap_or_default();
        if matches!(res_lower.as_str(), "success" | "0" | "true") {
            Ok(())
        } else {
            let shown = if res_lower.is_empty() {
                "unknown"
            } else {
                &res_lower
            };
            Err(RouterClientError::WriteRejected(format!(
                "设备拒绝了该操作 ({shown})"
            )))
        }
    }

    // MARK: - Device, Blacklist, SMS & SIM Operations

    pub async fn rename_device(
        &self,
        ip: &str,
        wire_mac: &str,
        new_name: &str,
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        let valid_name = DeviceNameValidator::validate(new_name)
            .map_err(|e| RouterClientError::WriteRejected(e.to_string()))?;
        let norm = MacAddressHelper::normalize(wire_mac)
            .ok_or_else(|| RouterClientError::WriteRejected("无效的设备 MAC 地址".to_string()))?;

        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "EDIT_HOSTNAME"),
                ("mac", &norm.wire_lower),
                ("hostname", &valid_name),
            ],
            allow_unverified_writes,
            false,
        )
        .await
    }

    fn parse_paired_acl(mac_list: &str, name_list: &str) -> Vec<(String, String)> {
        if mac_list.trim().is_empty() {
            return Vec::new();
        }
        let mut mac_parts: Vec<&str> = mac_list.split(';').collect();
        if mac_parts.last() == Some(&"") {
            mac_parts.pop();
        }
        let name_parts: Vec<&str> = name_list.split(';').collect();

        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for (idx, raw_mac) in mac_parts.into_iter().enumerate() {
            let Some(norm) = MacAddressHelper::normalize(raw_mac.trim()) else {
                continue;
            };
            if !seen.insert(norm.wire_lower.clone()) {
                continue;
            }
            let raw_name = name_parts.get(idx).copied().unwrap_or("");
            let clean_name = DeviceNameValidator::sanitize_for_blacklist(raw_name);
            out.push((norm.wire_lower, clean_name));
        }
        out
    }

    fn format_paired_acl(pairs: &[(String, String)]) -> (String, String) {
        if pairs.is_empty() {
            return (String::new(), String::new());
        }
        let mut macs = String::new();
        let mut names = String::new();
        for (m, n) in pairs {
            macs.push_str(m);
            macs.push(';');
            names.push_str(n);
            names.push(';');
        }
        (macs, names)
    }

    pub async fn block_device(
        &self,
        ip: &str,
        device: &ConnectedDevice,
        user_ip_addr: &str,
        local_identity: &LocalNetworkIdentity,
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        let norm = MacAddressHelper::normalize(&device.wire_mac)
            .ok_or_else(|| RouterClientError::WriteRejected("无效的设备 MAC 地址".to_string()))?;

        if device.is_self
            || local_identity.mac_addresses_lower.contains(&norm.wire_lower)
            || (!device.ip.is_empty()
                && device.ip != "—"
                && local_identity.ipv4_addresses.contains(&device.ip))
            || (!user_ip_addr.is_empty() && device.ip == user_ip_addr)
        {
            return Err(RouterClientError::SelfBlockForbidden);
        }

        let needs_read_auth = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .is_some_and(|p| p.requires_auth_for_read);
        if needs_read_auth {
            self.ensure_authenticated(ip, None, allow_unverified_writes)
                .await?;
        }

        let acl_data = self
            .send_get(ip, "isTest=false&cmd=queryDeviceAccessControlList", true)
            .await?;
        let acl = AclWireResponse::from_json_slice(&acl_data)
            .filter(|a| a.has_complete_fields && matches!(a.acl_mode.as_str(), "0" | "1" | "2"))
            .ok_or_else(|| {
                RouterClientError::NetworkFailure(
                    "无法读取完整的访问控制列表，已中止修改".to_string(),
                )
            })?;

        if acl.acl_mode == "1" {
            return Err(RouterClientError::WhitelistModeActive);
        }

        let mut pairs = Self::parse_paired_acl(&acl.black_mac_list, &acl.black_name_list);
        let sanitized_name = DeviceNameValidator::sanitize_for_blacklist(&device.name);
        if let Some(existing) = pairs.iter_mut().find(|(m, _)| m == &norm.wire_lower) {
            existing.1 = sanitized_name;
        } else {
            if pairs.len() >= 32 {
                return Err(RouterClientError::BlacklistFull);
            }
            pairs.push((norm.wire_lower, sanitized_name));
        }

        let (new_mac_str, new_name_str) = Self::format_paired_acl(&pairs);
        let tolerate_reset = acl.acl_mode == "0";

        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "setDeviceAccessControlList"),
                ("AclMode", "2"),
                ("WhiteMacList", &acl.white_mac_list),
                ("WhiteNameList", &acl.white_name_list),
                ("BlackMacList", &new_mac_str),
                ("BlackNameList", &new_name_str),
            ],
            allow_unverified_writes,
            tolerate_reset,
        )
        .await
    }

    pub async fn unblock_device(
        &self,
        ip: &str,
        wire_mac: &str,
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        let norm = MacAddressHelper::normalize(wire_mac)
            .ok_or_else(|| RouterClientError::WriteRejected("无效的设备 MAC 地址".to_string()))?;

        let needs_read_auth = self
            .inner
            .state
            .lock()
            .unwrap()
            .cached_profile_by_ip
            .get(ip)
            .is_some_and(|p| p.requires_auth_for_read);
        if needs_read_auth {
            self.ensure_authenticated(ip, None, allow_unverified_writes)
                .await?;
        }

        let acl_data = self
            .send_get(ip, "isTest=false&cmd=queryDeviceAccessControlList", true)
            .await?;
        let acl = AclWireResponse::from_json_slice(&acl_data)
            .filter(|a| a.has_complete_fields && matches!(a.acl_mode.as_str(), "0" | "1" | "2"))
            .ok_or_else(|| {
                RouterClientError::NetworkFailure(
                    "无法读取完整的访问控制列表，已中止修改".to_string(),
                )
            })?;

        if acl.acl_mode == "1" {
            return Err(RouterClientError::WhitelistModeActive);
        }

        let mut pairs = Self::parse_paired_acl(&acl.black_mac_list, &acl.black_name_list);
        pairs.retain(|(m, _)| m != &norm.wire_lower);

        // Keep AclMode="2" even when BlackMacList becomes "" so hostapd never reloads Wi-Fi!
        let (new_mac_str, new_name_str) = Self::format_paired_acl(&pairs);
        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "setDeviceAccessControlList"),
                ("AclMode", "2"),
                ("WhiteMacList", &acl.white_mac_list),
                ("WhiteNameList", &acl.white_name_list),
                ("BlackMacList", &new_mac_str),
                ("BlackNameList", &new_name_str),
            ],
            allow_unverified_writes,
            false,
        )
        .await
    }

    fn clean_sms_ids<I, S>(ids: I) -> Vec<String>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for raw in ids {
            let trimmed = raw
                .as_ref()
                .trim_matches(|c: char| c.is_whitespace() || c == ';');
            if !trimmed.is_empty() && seen.insert(trimmed.to_string()) {
                out.push(trimmed.to_string());
            }
        }
        out
    }

    pub async fn mark_sms_read(
        &self,
        ip: &str,
        id: &str,
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        self.mark_sms_read_batch(ip, &[id], allow_unverified_writes)
            .await
    }

    pub async fn mark_sms_read_batch<S: AsRef<str>>(
        &self,
        ip: &str,
        ids: &[S],
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        let clean = Self::clean_sms_ids(ids);
        if clean.is_empty() {
            return Ok(());
        }
        let msg_id = format!("{};", clean.join(";"));
        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "SET_MSG_READ"),
                ("msg_id", &msg_id),
                ("tag", "0"),
            ],
            allow_unverified_writes,
            false,
        )
        .await
    }

    pub async fn delete_sms(
        &self,
        ip: &str,
        id: &str,
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        self.delete_sms_batch(ip, &[id], allow_unverified_writes)
            .await
    }

    pub async fn delete_sms_batch<S: AsRef<str>>(
        &self,
        ip: &str,
        ids: &[S],
        allow_unverified_writes: bool,
    ) -> Result<(), RouterClientError> {
        let clean = Self::clean_sms_ids(ids);
        if clean.is_empty() {
            return Ok(());
        }
        let msg_id = format!("{};", clean.join(";"));
        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "DELETE_SMS"),
                ("msg_id", &msg_id),
                ("notCallback", "true"),
            ],
            allow_unverified_writes,
            false,
        )
        .await?;

        let timeout_sec = if clean.len() > 20 { 30.0 } else { 15.0 };
        self.poll_sms_command_status(ip, 6, timeout_sec, "短信删除失败")
            .await
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn send_sms(
        &self,
        ip: &str,
        recipient: &str,
        body: &str,
        active_sim: Option<SimCardOption>,
        scheme: SimSlotScheme,
        sms_used: usize,
        sms_total: usize,
        allow_unverified_writes: bool,
        now: SystemTime,
        tz: CivilTimeZone,
    ) -> Result<(), RouterClientError> {
        let effective_sim = if scheme == SimSlotScheme::SinglePhysical {
            active_sim.or(Some(SimCardOption::Sim1))
        } else {
            active_sim
        };
        if let Some(sim) = effective_sim {
            if sim.is_built_in_esim_for(scheme) {
                return Err(RouterClientError::EsimSmsDisabled);
            }
        }

        let clean_to = recipient.trim();
        if !SmsComposerHelper::is_valid_recipient(clean_to) {
            return Err(RouterClientError::InvalidRecipient);
        }
        if body.trim().is_empty() {
            return Err(RouterClientError::SmsBodyInvalid(
                "短信内容不能为空".to_string(),
            ));
        }
        if SmsComposerHelper::counter_info(body).is_over_limit {
            return Err(RouterClientError::SmsBodyInvalid(
                "短信内容超出 5 条长短信上限（最多 335 字符）".to_string(),
            ));
        }
        if sms_total > 0 && sms_used >= sms_total {
            return Err(RouterClientError::SmsCapacityFull);
        }

        let hex_body = SmsComposerHelper::encode_unicode_hex(body);
        let sms_time = ZteDateFormatter::make_send_sms_time_string(now, tz);

        let mut pairs: Vec<(&str, &str)> = vec![
            ("isTest", "false"),
            ("goformId", "SEND_SMS"),
            ("notCallback", "true"),
            ("Number", clean_to),
            ("sms_time", &sms_time),
            ("MessageBody", &hex_body),
            ("ID", "-1"),
            ("encode_type", "UNICODE"),
        ];
        if let Some(wire_slot) = effective_sim.and_then(|sim| sim.wire_slot_value(scheme)) {
            pairs.push(("sim_slot", wire_slot));
        }

        self.execute_signed_write(ip, &pairs, allow_unverified_writes, false)
            .await?;
        self.poll_sms_command_status(ip, 4, 35.0, "短信发送失败")
            .await
    }

    async fn poll_sms_command_status(
        &self,
        ip: &str,
        sms_cmd: u8,
        max_seconds: f64,
        fail_msg: &str,
    ) -> Result<(), RouterClientError> {
        #[derive(Deserialize)]
        struct SmsStatusWire {
            sms_cmd_status_result: Option<FlexibleScalar>,
        }

        let deadline = Instant::now() + Duration::from_secs_f64(max_seconds.max(0.5));
        let query = format!("isTest=false&cmd=sms_cmd_status_info&sms_cmd={sms_cmd}");
        while Instant::now() < deadline {
            tokio::time::sleep(self.inner.poll_sleep).await;
            if let Ok(data) = self.send_get(ip, &query, true).await {
                if let Ok(w) = serde_json::from_slice::<SmsStatusWire>(&data) {
                    match w
                        .sms_cmd_status_result
                        .as_ref()
                        .map(|s| s.trimmed())
                        .unwrap_or("")
                    {
                        "3" => return Ok(()),
                        "2" => return Err(RouterClientError::WriteRejected(fail_msg.to_string())),
                        _ => {}
                    }
                }
            }
        }
        Err(RouterClientError::OperationTimedOut)
    }

    pub async fn switch_sim(
        &self,
        ip: &str,
        target: SimCardOption,
        scheme: SimSlotScheme,
        allow_unverified_writes: bool,
        max_seconds: f64,
    ) -> Result<(), RouterClientError> {
        let expected_wire_slot = target.wire_slot_value(scheme).ok_or_else(|| {
            RouterClientError::WriteRejected("当前单卡机型不支持切换卡槽".to_string())
        })?;

        self.execute_signed_write(
            ip,
            &[
                ("isTest", "false"),
                ("goformId", "SET_SIM_SLOT"),
                ("sim_slot", expected_wire_slot),
                ("notCallback", "true"),
            ],
            allow_unverified_writes,
            false,
        )
        .await?;

        #[derive(Deserialize)]
        struct SwitchResWire {
            switch_sim_result: Option<FlexibleScalar>,
        }

        let phase1_deadline = Instant::now() + Duration::from_secs_f64(max_seconds.max(0.5));
        let mut phase1_done = false;
        while Instant::now() < phase1_deadline {
            tokio::time::sleep(self.inner.poll_sleep).await;
            if let Ok(data) = self
                .send_get(ip, "isTest=false&cmd=switch_sim_result", true)
                .await
            {
                if let Ok(w) = serde_json::from_slice::<SwitchResWire>(&data) {
                    match w
                        .switch_sim_result
                        .as_ref()
                        .map(|s| s.trimmed())
                        .unwrap_or("")
                    {
                        "0" => {
                            phase1_done = true;
                            break;
                        }
                        "2" => {
                            return Err(RouterClientError::WriteRejected(
                                "切卡指令执行失败".to_string(),
                            ));
                        }
                        _ => {}
                    }
                }
            }
        }
        if !phase1_done {
            return Err(RouterClientError::OperationTimedOut);
        }

        #[derive(Deserialize)]
        struct SimSwitchPollWire {
            mc_modem_main_state: Option<FlexibleScalar>,
            modem_main_state: Option<FlexibleScalar>,
            sim_slot: Option<FlexibleScalar>,
        }

        let phase2_deadline =
            Instant::now() + Duration::from_secs_f64(max_seconds.clamp(0.5, 20.0));
        let mut consecutive_empty_hits = 0usize;
        // Exact field order keeps `mc_modem_main_state,sim_slot` substring intact while querying both state keys.
        let poll_query =
            "isTest=false&cmd=mc_modem_main_state,sim_slot,modem_main_state&multi_data=1";

        while Instant::now() < phase2_deadline {
            tokio::time::sleep(self.inner.poll_sleep).await;
            let Ok(data) = self.send_get(ip, poll_query, true).await else {
                consecutive_empty_hits = 0;
                continue;
            };
            let Ok(w) = serde_json::from_slice::<SimSwitchPollWire>(&data) else {
                consecutive_empty_hits = 0;
                continue;
            };
            let slot = w.sim_slot.as_ref().map(|s| s.trimmed()).unwrap_or("");
            if !slot.is_empty() && slot != expected_wire_slot {
                consecutive_empty_hits = 0;
                continue;
            }
            let mc = w
                .mc_modem_main_state
                .as_ref()
                .map(|s| s.trimmed())
                .unwrap_or("");
            let leg = w
                .modem_main_state
                .as_ref()
                .map(|s| s.trimmed())
                .unwrap_or("");
            let st = if !mc.is_empty() { mc } else { leg }.to_ascii_lowercase();

            match st.as_str() {
                "modem_init_complete" => return Ok(()),
                "modem_sim_undetected" | "modem_undetected" | "modem_sim_destroy" => {
                    consecutive_empty_hits += 1;
                    if consecutive_empty_hits >= 2 {
                        return Err(RouterClientError::SimSlotEmpty);
                    }
                }
                "modem_waitpin" | "modem_waitpuk" | "modem_imsi_waitnck" => {
                    return Err(RouterClientError::SimPinRequired);
                }
                _ => {
                    consecutive_empty_hits = 0;
                }
            }
        }

        Err(RouterClientError::OperationTimedOut)
    }
}
