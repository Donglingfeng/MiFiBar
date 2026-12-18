use crate::crypto_validate::{CivilTimeZone, DeviceNameValidator, GatewayIPValidator, ZteCrypto};
use crate::ledger::{
    time_interval_since, LedgerBatchSnapshot, PreferencesStore, TrafficLedgerStore,
};
use crate::models::{
    AppAppearance, BlockedDevice, ConnectedDevice, LocalNetworkIdentity, MainTab,
    OverviewSnapshot, PresetAccent, SimCardOption, SimSlotScheme, SimTrafficSummary, SmsItem,
    SmsTag,
};
use crate::parser::{ParsedOverviewResult, RawStationEntry, TelemetryParser};
use crate::router_client::{CredentialStoring, RouterClient, RouterClientError};
use crate::updater::{AppUpdateError, AppUpdateState, AppUpdater, AvailableRelease};
use chrono::Duration as ChronoDuration;
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::sync::{Arc, Mutex, Weak};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::watch;
use tokio::task::AbortHandle;

// MARK: - Login Item / Startup Registration Abstraction

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LoginItemStatus {
    NotRegistered,
    Enabled,
    RequiresApproval,
    NotFound,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LoginItemError {
    pub code: i32,
    pub message: String,
}

impl LoginItemError {
    pub fn new(code: i32, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl fmt::Display for LoginItemError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for LoginItemError {}

pub trait LoginItemControlling: Send + Sync {
    fn is_translocated_or_read_only_volume(&self) -> bool;
    fn status(&self) -> LoginItemStatus;
    fn register(&self) -> Result<(), LoginItemError>;
    fn unregister(&self) -> Result<(), LoginItemError>;
    fn open_system_settings_login_items(&self);
}

#[derive(Debug)]
struct InMemoryLoginItemInner {
    current_status: LoginItemStatus,
    simulated_translocated: bool,
    post_register_status: LoginItemStatus,
    register_error: Option<LoginItemError>,
    clear_error_on_unregister: bool,
}

#[derive(Clone)]
pub struct InMemoryLoginItemController {
    inner: Arc<Mutex<InMemoryLoginItemInner>>,
}

impl InMemoryLoginItemController {
    pub fn new(initial_status: LoginItemStatus, simulated_translocated: bool) -> Self {
        Self {
            inner: Arc::new(Mutex::new(InMemoryLoginItemInner {
                current_status: initial_status,
                simulated_translocated,
                post_register_status: LoginItemStatus::Enabled,
                register_error: None,
                clear_error_on_unregister: false,
            })),
        }
    }

    pub fn set_status(&self, new_status: LoginItemStatus) {
        self.inner.lock().unwrap().current_status = new_status;
    }

    pub fn set_simulated_translocated(&self, translocated: bool) {
        self.inner.lock().unwrap().simulated_translocated = translocated;
    }

    pub fn set_post_register_status(&self, status: LoginItemStatus) {
        self.inner.lock().unwrap().post_register_status = status;
    }

    pub fn set_register_error(&self, error: Option<LoginItemError>) {
        self.inner.lock().unwrap().register_error = error;
    }

    pub fn set_clear_error_on_unregister(&self, clear: bool) {
        self.inner.lock().unwrap().clear_error_on_unregister = clear;
    }
}

impl Default for InMemoryLoginItemController {
    fn default() -> Self {
        Self::new(LoginItemStatus::NotFound, false)
    }
}

impl LoginItemControlling for InMemoryLoginItemController {
    fn is_translocated_or_read_only_volume(&self) -> bool {
        self.inner.lock().unwrap().simulated_translocated
    }

    fn status(&self) -> LoginItemStatus {
        self.inner.lock().unwrap().current_status
    }

    fn register(&self) -> Result<(), LoginItemError> {
        let mut guard = self.inner.lock().unwrap();
        let post = guard.post_register_status;
        if let Some(err) = guard.register_error.clone() {
            guard.current_status = post;
            return Err(err);
        }
        guard.current_status = post;
        Ok(())
    }

    fn unregister(&self) -> Result<(), LoginItemError> {
        let mut guard = self.inner.lock().unwrap();
        guard.current_status = LoginItemStatus::NotRegistered;
        if guard.clear_error_on_unregister {
            guard.register_error = None;
            guard.post_register_status = LoginItemStatus::Enabled;
        }
        Ok(())
    }

    fn open_system_settings_login_items(&self) {}
}

// MARK: - Zero-Packet Gateway Route Monitor & Platform Hooks

pub type RouterIpsHook = Arc<dyn Fn() -> Vec<String> + Send + Sync>;
pub type ReachableHook = Arc<dyn Fn(&str) -> bool + Send + Sync>;
pub type LocalIdentityHook = Arc<dyn Fn() -> LocalNetworkIdentity + Send + Sync>;
pub type GatewayMacHook = Arc<dyn Fn(&str) -> Option<String> + Send + Sync>;
pub type RouteEventCallback = Arc<dyn Fn() + Send + Sync>;

struct RouteMonitorInner {
    router_ips_override: Option<RouterIpsHook>,
    reachable_override: Option<ReachableHook>,
    local_identity_override: Option<LocalIdentityHook>,
    fresh_local_identity_override: Option<LocalIdentityHook>,
    gateway_mac_override: Option<GatewayMacHook>,
    on_network_change: Option<RouteEventCallback>,
    on_will_sleep: Option<RouteEventCallback>,
    on_sleep_or_wake: Option<RouteEventCallback>,
}

#[derive(Clone)]
pub struct GatewayRouteMonitor {
    inner: Arc<Mutex<RouteMonitorInner>>,
}

impl GatewayRouteMonitor {
    pub fn new(
        router_ips_override: Option<RouterIpsHook>,
        reachable_override: Option<ReachableHook>,
    ) -> Self {
        Self {
            inner: Arc::new(Mutex::new(RouteMonitorInner {
                router_ips_override,
                reachable_override,
                local_identity_override: None,
                fresh_local_identity_override: None,
                gateway_mac_override: None,
                on_network_change: None,
                on_will_sleep: None,
                on_sleep_or_wake: None,
            })),
        }
    }

    pub fn with_local_identity_override(
        self,
        local_identity_override: Arc<dyn Fn() -> LocalNetworkIdentity + Send + Sync>,
    ) -> Self {
        self.inner.lock().unwrap().local_identity_override = Some(local_identity_override);
        self
    }

    pub fn with_fresh_local_identity_override(
        self,
        fresh_local_identity_override: Arc<dyn Fn() -> LocalNetworkIdentity + Send + Sync>,
    ) -> Self {
        self.inner.lock().unwrap().fresh_local_identity_override =
            Some(fresh_local_identity_override);
        self
    }

    pub fn with_gateway_mac_override(self, gateway_mac_override: GatewayMacHook) -> Self {
        self.inner.lock().unwrap().gateway_mac_override = Some(gateway_mac_override);
        self
    }

    pub fn set_on_network_change(&self, cb: Option<Arc<dyn Fn() + Send + Sync>>) {
        self.inner.lock().unwrap().on_network_change = cb;
    }

    pub fn set_on_will_sleep(&self, cb: Option<Arc<dyn Fn() + Send + Sync>>) {
        self.inner.lock().unwrap().on_will_sleep = cb;
    }

    pub fn set_on_sleep_or_wake(&self, cb: Option<Arc<dyn Fn() + Send + Sync>>) {
        self.inner.lock().unwrap().on_sleep_or_wake = cb;
    }

    pub fn trigger_network_change(&self) {
        let cb = self.inner.lock().unwrap().on_network_change.clone();
        if let Some(cb) = cb {
            cb();
        }
    }

    pub fn trigger_will_sleep(&self) {
        let cb = self.inner.lock().unwrap().on_will_sleep.clone();
        if let Some(cb) = cb {
            cb();
        }
    }

    pub fn trigger_sleep_or_wake(&self) {
        let cb = self.inner.lock().unwrap().on_sleep_or_wake.clone();
        if let Some(cb) = cb {
            cb();
        }
    }

    pub fn start(&self) {}

    pub fn stop(&self) {
        let mut guard = self.inner.lock().unwrap();
        guard.on_network_change = None;
        guard.on_will_sleep = None;
        guard.on_sleep_or_wake = None;
    }

    pub fn check_reachable(&self, gateway_ip: &str) -> bool {
        if !GatewayIPValidator::is_valid_rfc1918(gateway_ip) {
            return false;
        }
        let cb = self.inner.lock().unwrap().reachable_override.clone();
        if let Some(cb) = cb {
            return cb(gateway_ip);
        }
        false
    }

    pub fn active_router_ips(&self) -> Vec<String> {
        let cb = self.inner.lock().unwrap().router_ips_override.clone();
        if let Some(cb) = cb {
            return cb();
        }
        Vec::new()
    }

    pub fn active_local_identity(&self) -> LocalNetworkIdentity {
        let cb = self.inner.lock().unwrap().local_identity_override.clone();
        if let Some(cb) = cb {
            return cb();
        }
        LocalNetworkIdentity::default()
    }

    /// Always fetches an uncached live local network identity (used by `block_device` self-block protection).
    pub fn fresh_local_identity(&self) -> LocalNetworkIdentity {
        let (fresh_cb, cached_cb) = {
            let g = self.inner.lock().unwrap();
            (
                g.fresh_local_identity_override.clone(),
                g.local_identity_override.clone(),
            )
        };
        if let Some(cb) = fresh_cb {
            return cb();
        }
        if let Some(cb) = cached_cb {
            return cb();
        }
        LocalNetworkIdentity::default()
    }

    /// Zero-packet OS ARP cache lookup for `gateway_ip` returning normalized lowercase MAC (`"5c:ff:a9:73:05:15"`).
    pub fn lookup_gateway_mac(&self, gateway_ip: &str) -> Option<String> {
        if !GatewayIPValidator::is_valid_rfc1918(gateway_ip) {
            return None;
        }
        let cb = self.inner.lock().unwrap().gateway_mac_override.clone();
        cb.and_then(|f| f(gateway_ip))
    }
}

impl Default for GatewayRouteMonitor {
    fn default() -> Self {
        Self::new(None, None)
    }
}

pub trait PlatformHooks: Send + Sync {
    fn copy_to_clipboard(&self, text: &str);
    fn open_external_url(&self, url: &str);
}

#[derive(Clone, Default)]
pub struct InMemoryPlatformHooks {
    copied: Arc<Mutex<Vec<String>>>,
    opened_urls: Arc<Mutex<Vec<String>>>,
}

impl InMemoryPlatformHooks {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn last_copied(&self) -> Option<String> {
        self.copied.lock().unwrap().last().cloned()
    }

    pub fn opened_urls(&self) -> Vec<String> {
        self.opened_urls.lock().unwrap().clone()
    }
}

impl PlatformHooks for InMemoryPlatformHooks {
    fn copy_to_clipboard(&self, text: &str) {
        self.copied.lock().unwrap().push(text.to_string());
    }

    fn open_external_url(&self, url: &str) {
        self.opened_urls.lock().unwrap().push(url.to_string());
    }
}

// MARK: - BackgroundSamplingConfig

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BackgroundSamplingConfig {
    pub is_enabled: bool,
    pub periodic_interval: f64,
    pub periodic_leeway_seconds: u64,
    pub settle_delay_nanoseconds: u64,
    pub drop_confirm_delay_nanoseconds: u64,
}

impl BackgroundSamplingConfig {
    pub fn new(
        is_enabled: bool,
        periodic_interval: f64,
        periodic_leeway_seconds: u64,
        settle_delay_nanoseconds: u64,
        drop_confirm_delay_nanoseconds: u64,
    ) -> Self {
        Self {
            is_enabled,
            periodic_interval: periodic_interval.max(1.0),
            periodic_leeway_seconds,
            settle_delay_nanoseconds,
            drop_confirm_delay_nanoseconds,
        }
    }

    pub fn production() -> Self {
        Self::new(
            std::env::var_os("MIFIBAR_SMOKE_EXIT_AFTER").is_none(),
            300.0,
            30,
            3_000_000_000,
            3_000_000_000,
        )
    }

    pub fn disabled() -> Self {
        Self::new(false, 300.0, 30, 3_000_000_000, 3_000_000_000)
    }
}

impl Default for BackgroundSamplingConfig {
    fn default() -> Self {
        Self::disabled()
    }
}

// MARK: - Persistence Keys

pub mod pref_keys {
    pub const APPEARANCE: &str = "com.mifibar.pref.appearance";
    pub const PRESET_ACCENT: &str = "com.mifibar.pref.presetAccent";
    pub const CUSTOM_ACCENT_HEX: &str = "com.mifibar.pref.customAccentHex";
    pub const GATEWAY_IP: &str = "com.mifibar.pref.gatewayIP";
    pub const GATEWAY_MANUALLY_PINNED: &str = "com.mifibar.pref.gatewayManuallyPinned";
    pub const AUTO_HIDE: &str = "com.mifibar.pref.autoHide";
    pub const AUTO_CHECK_UPDATES: &str = "com.mifibar.pref.autoCheckUpdates";
    pub const INCLUDE_PRERELEASE_UPDATES: &str = "com.mifibar.pref.includePrereleaseUpdates";
    pub const ALLOW_UNVERIFIED_WRITES: &str = "com.mifibar.pref.allowUnverifiedWrites";
    pub const LAST_UPDATE_CHECK_TIMESTAMP: &str = "com.mifibar.pref.lastUpdateCheckTimestamp";
    pub const SUPPORTED_CARDS: &str = "com.mifibar.pref.supportedCards";
    pub const SIM_SLOT_SCHEME: &str = "com.mifibar.pref.simSlotScheme";
    pub const CACHED_SNAPSHOT: &str = "com.mifibar.cache.snapshot";
    pub const CACHED_SNAPSHOT_IP: &str = "com.mifibar.cache.snapshotIP";
    pub const CACHED_DEVICE_SCOPE: &str = "com.mifibar.cache.deviceScope";
    pub const SMS_DRAFT_RECIPIENT: &str = "com.mifibar.draft.smsRecipient";
    pub const SMS_DRAFT_BODY: &str = "com.mifibar.draft.smsBody";
}

// MARK: - MiFiViewModel State & Engine

#[derive(Clone)]
struct ActiveCellRadioCache {
    identity: String,
    primary_band: Option<String>,
    fallback_band_token: Option<String>,
    bandwidth_token: Option<String>,
    pci_text: String,
    qci_label: Option<String>,
    modulation_summary: Option<String>,
    compact_modulation_text: Option<String>,
    modulation_captured_at: Option<SystemTime>,
    sinr: Option<f64>,
    sinr_grade: Option<crate::models::SignalGrade>,
    sinr_rsrp_at_capture: Option<f64>,
    sinr_captured_at: Option<SystemTime>,
    rsrq: Option<f64>,
    rsrq_grade: Option<crate::models::SignalGrade>,
    rsrq_rsrp_at_capture: Option<f64>,
    rsrq_captured_at: Option<SystemTime>,
}

struct InFlightPollEntry {
    id: u64,
    includes_details: bool,
    is_post_write: bool,
    abort_handle: AbortHandle,
    done_rx: watch::Receiver<bool>,
    done_tx: watch::Sender<bool>,
}

struct InFlightBgEntry {
    id: u64,
    abort_handle: AbortHandle,
    done_rx: watch::Receiver<bool>,
    done_tx: watch::Sender<bool>,
}

struct ViewModelState {
    appearance: AppAppearance,
    preset_accent: PresetAccent,
    custom_accent_hex: Option<String>,
    gateway_ip: String,
    launch_at_login: bool,
    auto_hide_when_disconnected: bool,
    auto_check_updates: bool,
    include_prerelease_updates: bool,
    allow_unverified_zte_writes: bool,
    is_exporting_diagnostic: bool,
    needs_login_item_approval: bool,
    launch_at_login_sync_revision: u64,

    selected_tab: MainTab,
    is_settings_open: bool,
    is_popover_open: bool,
    is_online: bool,
    is_connecting: bool,
    is_on_target_network: bool,
    is_initial_bootstrap_pending: bool,
    has_poll_failed_in_current_epoch: bool,
    snapshot: Option<OverviewSnapshot>,
    online_devices: Vec<ConnectedDevice>,
    blocked_devices: Vec<BlockedDevice>,
    acl_mode: String,
    sms_items: Vec<SmsItem>,
    sms_used_count: usize,
    sms_total_capacity: usize,
    is_write_busy: bool,
    switching_target_sim: Option<SimCardOption>,
    toast_text: Option<String>,
    toast_shows_open_settings: bool,
    last_toast_duration_seconds: f64,
    connection_feedback_text: Option<String>,
    connection_feedback_is_error: bool,
    update_state: AppUpdateState,
    sms_draft_recipient: String,
    sms_draft_body: String,

    last_persisted_supported_cards_raw: Option<Vec<String>>,
    last_persisted_sim_slot_scheme_raw: Option<String>,
    last_persisted_cached_snapshot: Option<OverviewSnapshot>,
    last_persisted_cached_snapshot_ip: Option<String>,
    pending_cached_snapshot_to_flush: Option<(OverviewSnapshot, String)>,
    last_cached_snapshot_persisted_at: Option<SystemTime>,

    last_raw_stations: Vec<RawStationEntry>,
    last_user_ip_addr: String,
    last_active_cell_radio: Option<ActiveCellRadioCache>,
    last_device_scope_context: Option<(String, String, String)>,
    last_observed_router_ips: Vec<String>,
    session_epoch: u64,
    popover_close_generation: u64,
    credential_mutation_epoch: u64,
    overview_request_seq: u64,
    last_applied_overview_seq: u64,
    last_synced_sms_epoch: Option<u64>,
    next_task_id: u64,

    has_completed_launch_update_check: bool,
    last_silent_update_failure_at: Option<SystemTime>,
    grace_deadline: Option<SystemTime>,
    is_in_grace_period: bool,

    is_system_sleeping: bool,
    is_foreign_gateway_in_current_epoch: bool,
    consecutive_background_failures: usize,

    // Task abort handles
    poll_loop_abort: Option<(u64, AbortHandle)>,
    in_flight_poll: Option<InFlightPollEntry>,
    active_tab_detail_abort: Option<(u64, AbortHandle)>,
    toast_dismiss_abort: Option<(u64, AbortHandle)>,
    grace_timer_abort: Option<(u64, AbortHandle)>,
    update_action_generation: u64,
    update_action_abort: Option<(u64, AbortHandle)>,
    auto_update_check_abort: Option<(u64, AbortHandle)>,
    periodic_update_loop_abort: Option<(u64, AbortHandle)>,
    bg_periodic_abort: Option<(u64, AbortHandle)>,
    bg_midnight_abort: Option<(u64, AbortHandle)>,
    bg_settle_abort: Option<(u64, AbortHandle)>,
    bg_drop_confirm_abort: Option<(u64, AbortHandle)>,
    bg_in_flight: Option<InFlightBgEntry>,
}

struct ViewModelInner {
    prefs: Arc<dyn PreferencesStore>,
    credentials: Arc<dyn CredentialStoring>,
    router_client: RouterClient,
    ledger_store: TrafficLedgerStore,
    route_monitor: GatewayRouteMonitor,
    login_items: Arc<dyn LoginItemControlling>,
    app_updater: AppUpdater,
    platform_hooks: Arc<dyn PlatformHooks>,
    background_sampling: BackgroundSamplingConfig,
    now_provider: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    rt_handle: Mutex<Option<tokio::runtime::Handle>>,
    on_state_changed: Mutex<Option<Arc<dyn Fn() + Send + Sync>>>,
    state: Mutex<ViewModelState>,
}

/// Atomic UI snapshot exported under a single `ViewModelState` + single `TrafficLedgerStore` lock.
#[derive(Debug, Clone)]
pub struct ViewStateSnapshot {
    pub appearance: AppAppearance,
    pub preset_accent: PresetAccent,
    pub custom_accent_hex: Option<String>,
    pub gateway_ip: String,
    pub launch_at_login: bool,
    pub needs_login_item_approval: bool,
    pub auto_hide_when_disconnected: bool,
    pub auto_check_updates: bool,
    pub include_prerelease_updates: bool,
    pub allow_unverified_zte_writes: bool,
    pub is_exporting_diagnostic: bool,

    pub selected_tab: MainTab,
    pub is_settings_open: bool,
    pub is_online: bool,
    pub is_connecting: bool,
    pub is_on_target_network: bool,
    pub is_initial_bootstrap_pending: bool,
    pub is_write_busy: bool,
    pub switching_target_sim: Option<SimCardOption>,

    pub snapshot: Option<OverviewSnapshot>,
    pub current_sim_slot_scheme: SimSlotScheme,
    pub supported_cards: Vec<SimCardOption>,
    pub supports_sim_switching: bool,
    pub ledger: LedgerBatchSnapshot,

    pub online_devices: Vec<ConnectedDevice>,
    pub blocked_devices: Vec<BlockedDevice>,
    pub acl_mode: String,

    pub sms_items: Vec<SmsItem>,
    pub sms_used_count: usize,
    pub sms_total_capacity: usize,
    pub unread_sms_list_count: usize,
    pub deletable_sms_count: usize,
    pub oldest_20_deletable_count: usize,
    pub sms_draft_recipient: String,
    pub sms_draft_body: String,

    pub toast_text: Option<String>,
    pub toast_shows_open_settings: bool,
    pub connection_feedback_text: Option<String>,
    pub connection_feedback_is_error: bool,
    pub footer_status_text: String,

    pub app_version: String,
    pub can_perform_in_place_update: bool,
    pub has_available_update_badge: bool,
    pub update_state: AppUpdateState,
}

impl Drop for ViewModelInner {
    fn drop(&mut self) {
        if let Ok(mut g) = self.state.lock() {
            for (_, ah) in [
                g.poll_loop_abort.take(),
                g.active_tab_detail_abort.take(),
                g.toast_dismiss_abort.take(),
                g.grace_timer_abort.take(),
                g.update_action_abort.take(),
                g.auto_update_check_abort.take(),
                g.periodic_update_loop_abort.take(),
                g.bg_periodic_abort.take(),
                g.bg_midnight_abort.take(),
                g.bg_settle_abort.take(),
                g.bg_drop_confirm_abort.take(),
            ]
            .into_iter()
            .flatten()
            {
                ah.abort();
            }
            if let Some(p) = g.in_flight_poll.take() {
                p.abort_handle.abort();
            }
            if let Some(b) = g.bg_in_flight.take() {
                b.abort_handle.abort();
            }
        }
    }
}

#[derive(Clone)]
pub struct MiFiViewModel {
    inner: Arc<ViewModelInner>,
}

pub struct MiFiViewModelOptions {
    pub route_monitor: GatewayRouteMonitor,
    pub login_items: Arc<dyn LoginItemControlling>,
    pub app_updater: AppUpdater,
    pub platform_hooks: Arc<dyn PlatformHooks>,
    pub background_sampling: BackgroundSamplingConfig,
    pub now_provider: Arc<dyn Fn() -> SystemTime + Send + Sync>,
}

impl Default for MiFiViewModelOptions {
    fn default() -> Self {
        Self {
            route_monitor: GatewayRouteMonitor::default(),
            login_items: Arc::new(InMemoryLoginItemController::default()),
            app_updater: AppUpdater::with_defaults(),
            platform_hooks: Arc::new(InMemoryPlatformHooks::new()),
            background_sampling: BackgroundSamplingConfig::disabled(),
            now_provider: Arc::new(SystemTime::now),
        }
    }
}

impl MiFiViewModel {
    pub const DEFAULT_GATEWAY_IP: &'static str = "192.168.0.1";
    pub const CACHED_SNAPSHOT_COALESCE_INTERVAL: f64 = 60.0;
    pub const AUTO_UPDATE_CHECK_INTERVAL: f64 = 24.0 * 3600.0;
    pub const DEFAULT_TOAST_DURATION: f64 = 2.6;
    pub const ACTION_TOAST_DURATION: f64 = 3.0;
    pub const CNB_REPOSITORY_URL: &'static str = "https://cnb.cool/xxooioo/MiFiBar";
    pub const GITHUB_REPOSITORY_URL: &'static str = "https://github.com/xxooioo/MiFiBar";
    pub const DEFAULT_RELEASES_URL: &'static str =
        "https://cnb.cool/xxooioo/MiFiBar/-/releases/latest";

    pub fn new(
        prefs: Arc<dyn PreferencesStore>,
        credentials: Arc<dyn CredentialStoring>,
        router_client: RouterClient,
        ledger_store: TrafficLedgerStore,
        options: MiFiViewModelOptions,
    ) -> Self {
        let appearance = prefs
            .get_string(pref_keys::APPEARANCE)
            .as_deref()
            .and_then(AppAppearance::from_raw)
            .unwrap_or(AppAppearance::System);
        let preset_accent = prefs
            .get_string(pref_keys::PRESET_ACCENT)
            .as_deref()
            .and_then(PresetAccent::from_raw)
            .unwrap_or(PresetAccent::Indigo);
        let custom_accent_hex = prefs.get_string(pref_keys::CUSTOM_ACCENT_HEX);

        let gateway_ip = if let Some(stored_ip) = prefs
            .get_string(pref_keys::GATEWAY_IP)
            .filter(|s| GatewayIPValidator::is_valid_rfc1918(s))
        {
            stored_ip
        } else if let Some(last_ip) = prefs
            .get_string(pref_keys::CACHED_SNAPSHOT_IP)
            .filter(|s| GatewayIPValidator::is_valid_rfc1918(s))
        {
            prefs.set_string(pref_keys::GATEWAY_IP, &last_ip);
            last_ip
        } else {
            Self::DEFAULT_GATEWAY_IP.to_string()
        };

        let auto_hide = prefs.get_bool(pref_keys::AUTO_HIDE).unwrap_or(false);
        let auto_check_updates = prefs
            .get_bool(pref_keys::AUTO_CHECK_UPDATES)
            .unwrap_or(false);
        let include_prerelease = prefs
            .get_bool(pref_keys::INCLUDE_PRERELEASE_UPDATES)
            .unwrap_or(false);
        let allow_unverified = prefs
            .get_bool(pref_keys::ALLOW_UNVERIFIED_WRITES)
            .unwrap_or(false);
        let launch_at_login = options.login_items.status() == LoginItemStatus::Enabled;

        let sms_draft_recipient = prefs
            .get_string(pref_keys::SMS_DRAFT_RECIPIENT)
            .unwrap_or_default();
        let sms_draft_body = prefs
            .get_string(pref_keys::SMS_DRAFT_BODY)
            .unwrap_or_default();

        let last_persisted_supported_cards_raw = prefs.get_string_array(pref_keys::SUPPORTED_CARDS);
        let last_persisted_sim_slot_scheme_raw = prefs.get_string(pref_keys::SIM_SLOT_SCHEME);
        let last_persisted_cached_snapshot_ip = prefs.get_string(pref_keys::CACHED_SNAPSHOT_IP);

        let snapshot = if last_persisted_cached_snapshot_ip.as_deref() == Some(gateway_ip.as_str())
        {
            prefs
                .get_bytes(pref_keys::CACHED_SNAPSHOT)
                .and_then(|b| serde_json::from_slice::<OverviewSnapshot>(&b).ok())
                .map(|mut s| {
                    s.download_mbps = None;
                    s.upload_mbps = None;
                    s.read_auth_error_message = None;
                    s
                })
        } else {
            None
        };
        let last_persisted_cached_snapshot = snapshot.clone();
        let mut last_device_scope_context: Option<(String, String, String)> = None;
        if let Some(ref cached) = snapshot {
            if let Some(saved_scope) = prefs
                .get_string(pref_keys::CACHED_DEVICE_SCOPE)
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
            {
                // View-only scope switch for offline display; NEVER claim `legacy_owner_device_scope` or probe ARP before real HTTP confirmation.
                ledger_store.set_active_device_scope(Some(&saved_scope), false);
                last_device_scope_context = Some((
                    gateway_ip.clone(),
                    Self::model_scope_token(cached),
                    saved_scope,
                ));
            }
        }

        let state = ViewModelState {
            appearance,
            preset_accent,
            custom_accent_hex,
            gateway_ip,
            launch_at_login,
            auto_hide_when_disconnected: auto_hide,
            auto_check_updates,
            include_prerelease_updates: include_prerelease,
            allow_unverified_zte_writes: allow_unverified,
            is_exporting_diagnostic: false,
            needs_login_item_approval: false,
            launch_at_login_sync_revision: 0,

            selected_tab: MainTab::Overview,
            is_settings_open: false,
            is_popover_open: false,
            is_online: false,
            is_connecting: false,
            is_on_target_network: true,
            is_initial_bootstrap_pending: false,
            has_poll_failed_in_current_epoch: false,
            snapshot,
            online_devices: Vec::new(),
            blocked_devices: Vec::new(),
            acl_mode: "2".to_string(),
            sms_items: Vec::new(),
            sms_used_count: 0,
            sms_total_capacity: 150,
            is_write_busy: false,
            switching_target_sim: None,
            toast_text: None,
            toast_shows_open_settings: false,
            last_toast_duration_seconds: 0.0,
            connection_feedback_text: None,
            connection_feedback_is_error: false,
            update_state: AppUpdateState::Idle,
            sms_draft_recipient,
            sms_draft_body,

            last_persisted_supported_cards_raw,
            last_persisted_sim_slot_scheme_raw,
            last_persisted_cached_snapshot,
            last_persisted_cached_snapshot_ip,
            pending_cached_snapshot_to_flush: None,
            last_cached_snapshot_persisted_at: None,

            last_raw_stations: Vec::new(),
            last_user_ip_addr: String::new(),
            last_active_cell_radio: None,
            last_device_scope_context,
            last_observed_router_ips: Vec::new(),
            session_epoch: 0,
            popover_close_generation: 0,
            credential_mutation_epoch: 0,
            overview_request_seq: 0,
            last_applied_overview_seq: 0,
            last_synced_sms_epoch: None,
            next_task_id: 0,

            has_completed_launch_update_check: false,
            last_silent_update_failure_at: None,
            grace_deadline: None,
            is_in_grace_period: false,

            is_system_sleeping: false,
            is_foreign_gateway_in_current_epoch: false,
            consecutive_background_failures: 0,

            poll_loop_abort: None,
            in_flight_poll: None,
            active_tab_detail_abort: None,
            toast_dismiss_abort: None,
            grace_timer_abort: None,
            update_action_generation: 0,
            update_action_abort: None,
            auto_update_check_abort: None,
            periodic_update_loop_abort: None,
            bg_periodic_abort: None,
            bg_midnight_abort: None,
            bg_settle_abort: None,
            bg_drop_confirm_abort: None,
            bg_in_flight: None,
        };

        Self {
            inner: Arc::new(ViewModelInner {
                prefs,
                credentials,
                router_client,
                ledger_store,
                route_monitor: options.route_monitor,
                login_items: options.login_items,
                app_updater: options.app_updater,
                platform_hooks: options.platform_hooks,
                background_sampling: options.background_sampling,
                now_provider: options.now_provider,
                rt_handle: Mutex::new(tokio::runtime::Handle::try_current().ok()),
                on_state_changed: Mutex::new(None),
                state: Mutex::new(state),
            }),
        }
    }

    fn spawn_task<F>(&self, fut: F)
    where
        F: std::future::Future<Output = ()> + Send + 'static,
    {
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            handle.spawn(fut);
        } else if let Some(handle) = self.inner.rt_handle.lock().unwrap().clone() {
            handle.spawn(fut);
        }
    }

    fn from_weak(weak: &Weak<ViewModelInner>) -> Option<Self> {
        weak.upgrade().map(|inner| Self { inner })
    }

    pub fn set_on_state_changed(&self, cb: Option<Arc<dyn Fn() + Send + Sync>>) {
        *self.inner.on_state_changed.lock().unwrap() = cb;
    }

    fn notify_changed(&self) {
        let cb = self.inner.on_state_changed.lock().unwrap().clone();
        if let Some(cb) = cb {
            cb();
        }
    }

    fn now(&self) -> SystemTime {
        (self.inner.now_provider)()
    }

    fn alloc_id(state: &mut ViewModelState) -> u64 {
        state.next_task_id = state.next_task_id.wrapping_add(1);
        state.next_task_id
    }

    // MARK: - State Getters & Setters

    pub fn appearance(&self) -> AppAppearance {
        self.inner.state.lock().unwrap().appearance
    }

    pub fn preset_accent(&self) -> PresetAccent {
        self.inner.state.lock().unwrap().preset_accent
    }

    pub fn custom_accent_hex(&self) -> Option<String> {
        self.inner.state.lock().unwrap().custom_accent_hex.clone()
    }

    pub fn gateway_ip(&self) -> String {
        self.inner.state.lock().unwrap().gateway_ip.clone()
    }

    pub fn launch_at_login(&self) -> bool {
        self.inner.state.lock().unwrap().launch_at_login
    }

    pub fn auto_hide_when_disconnected(&self) -> bool {
        self.inner.state.lock().unwrap().auto_hide_when_disconnected
    }

    pub fn auto_check_updates(&self) -> bool {
        self.inner.state.lock().unwrap().auto_check_updates
    }

    pub fn include_prerelease_updates(&self) -> bool {
        self.inner.state.lock().unwrap().include_prerelease_updates
    }

    pub fn allow_unverified_zte_writes(&self) -> bool {
        self.inner.state.lock().unwrap().allow_unverified_zte_writes
    }

    pub fn is_exporting_diagnostic(&self) -> bool {
        self.inner.state.lock().unwrap().is_exporting_diagnostic
    }

    pub fn needs_login_item_approval(&self) -> bool {
        self.inner.state.lock().unwrap().needs_login_item_approval
    }

    pub fn launch_at_login_sync_revision(&self) -> u64 {
        self.inner
            .state
            .lock()
            .unwrap()
            .launch_at_login_sync_revision
    }

    pub fn selected_tab(&self) -> MainTab {
        self.inner.state.lock().unwrap().selected_tab
    }

    pub fn set_selected_tab(&self, tab: MainTab) {
        let (changed, should_refresh) = {
            let mut g = self.inner.state.lock().unwrap();
            let changed = g.selected_tab != tab;
            if changed {
                g.selected_tab = tab;
            }
            (changed, changed && g.is_popover_open && g.is_online)
        };
        if changed {
            self.notify_changed();
        }
        if should_refresh {
            let vm = self.clone();
            self.spawn_task(async move {
                vm.refresh_active_tab_details().await;
            });
        }
    }

    pub fn is_settings_open(&self) -> bool {
        self.inner.state.lock().unwrap().is_settings_open
    }

    pub fn set_is_settings_open(&self, open: bool) {
        let changed = {
            let mut g = self.inner.state.lock().unwrap();
            let mut ch = g.is_settings_open != open;
            g.is_settings_open = open;
            if open && g.toast_shows_open_settings {
                if let Some((_, ah)) = g.toast_dismiss_abort.take() {
                    ah.abort();
                }
                g.toast_text = None;
                g.toast_shows_open_settings = false;
                ch = true;
            }
            ch
        };
        if changed {
            self.notify_changed();
        }
    }

    pub fn is_popover_open(&self) -> bool {
        self.inner.state.lock().unwrap().is_popover_open
    }

    pub fn is_online(&self) -> bool {
        self.inner.state.lock().unwrap().is_online
    }

    pub fn is_connecting(&self) -> bool {
        self.inner.state.lock().unwrap().is_connecting
    }

    pub fn set_is_connecting(&self, connecting: bool) {
        self.inner.state.lock().unwrap().is_connecting = connecting;
        self.notify_changed();
    }

    pub fn is_on_target_network(&self) -> bool {
        self.inner.state.lock().unwrap().is_on_target_network
    }

    pub fn is_initial_bootstrap_pending(&self) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .is_initial_bootstrap_pending
    }

    pub fn has_poll_failed_in_current_epoch(&self) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .has_poll_failed_in_current_epoch
    }

    pub fn snapshot(&self) -> Option<OverviewSnapshot> {
        self.inner.state.lock().unwrap().snapshot.clone()
    }

    pub fn signal_bars_4(&self) -> i32 {
        self.inner
            .state
            .lock()
            .unwrap()
            .snapshot
            .as_ref()
            .map(|s| s.signal_bars_4.clamp(0, 4))
            .unwrap_or(4)
    }

    /// Single-lock, zero-allocation tray visual state `(should_show, is_online, signal_bars_4)`.
    pub fn tray_visual_state(&self) -> (bool, bool, i32) {
        let g = self.inner.state.lock().unwrap();
        let should_show = !g.auto_hide_when_disconnected
            || g.is_popover_open
            || g.is_write_busy
            || g.is_in_grace_period
            || g.is_on_target_network;
        let bars = g
            .snapshot
            .as_ref()
            .map(|s| s.signal_bars_4.clamp(0, 4))
            .unwrap_or(4);
        (should_show, g.is_online, bars)
    }

    /// Exports an atomic UI state snapshot under a single `ViewModelState` lock + single `TrafficLedgerStore` lock,
    /// computing SMS counts in one pass with zero extra `Vec<SmsItem>` clones.
    pub fn export_view_state_snapshot(&self) -> ViewStateSnapshot {
        let (
            appearance,
            preset_accent,
            custom_accent_hex,
            gateway_ip,
            launch_at_login,
            needs_login_item_approval,
            auto_hide_when_disconnected,
            auto_check_updates,
            include_prerelease_updates,
            allow_unverified_zte_writes,
            is_exporting_diagnostic,
            selected_tab,
            is_settings_open,
            is_online,
            is_connecting,
            is_on_target_network,
            is_initial_bootstrap_pending,
            is_write_busy,
            switching_target_sim,
            snapshot,
            current_sim_slot_scheme,
            supported_cards,
            supports_sim_switching,
            live_active_raw_bytes,
            online_devices,
            blocked_devices,
            acl_mode,
            sms_items,
            sms_used_count,
            sms_total_capacity,
            unread_sms_list_count,
            deletable_sms_count,
            sms_draft_recipient,
            sms_draft_body,
            toast_text,
            toast_shows_open_settings,
            connection_feedback_text,
            connection_feedback_is_error,
            footer_status_text,
            has_available_update_badge,
            update_state,
        ) = {
            let g = self.inner.state.lock().unwrap();
            let scheme = self.current_sim_slot_scheme_locked(&g);
            let cards = self.supported_cards_locked(&g);
            let supports_sim_switching =
                scheme != SimSlotScheme::SinglePhysical && cards.len() > 1;
            let live_raw = if g.is_online {
                g.snapshot.as_ref().and_then(|s| {
                    if s.has_valid_device_raw_bytes == Some(false) {
                        None
                    } else {
                        Some(s.device_raw_used_bytes)
                    }
                })
            } else {
                None
            };

            let mut unread_count = 0usize;
            let mut deletable_count = 0usize;
            for item in &g.sms_items {
                if item.tag == SmsTag::Unread {
                    unread_count += 1;
                }
                if item.tag.is_batch_deletable() {
                    deletable_count += 1;
                }
            }

            let footer = if let Some(target) = g.switching_target_sim {
                format!("正在切换至 {}…", target.short_title_for(scheme))
            } else if g.is_write_busy {
                "正在执行操作…".to_string()
            } else if g.is_connecting && !g.is_online {
                "正在同步…".to_string()
            } else if !g.is_online {
                "未连接到设备".to_string()
            } else {
                String::new()
            };

            let has_badge = matches!(
                g.update_state,
                AppUpdateState::Available(_)
                    | AppUpdateState::Downloading { .. }
                    | AppUpdateState::Verifying(_)
                    | AppUpdateState::Installing(_)
                    | AppUpdateState::Failed {
                        fallback_release: Some(_),
                        ..
                    }
            );

            (
                g.appearance,
                g.preset_accent,
                g.custom_accent_hex.clone(),
                g.gateway_ip.clone(),
                g.launch_at_login,
                g.needs_login_item_approval,
                g.auto_hide_when_disconnected,
                g.auto_check_updates,
                g.include_prerelease_updates,
                g.allow_unverified_zte_writes,
                g.is_exporting_diagnostic,
                g.selected_tab,
                g.is_settings_open,
                g.is_online,
                g.is_connecting,
                g.is_on_target_network,
                g.is_initial_bootstrap_pending,
                g.is_write_busy,
                g.switching_target_sim,
                g.snapshot.clone(),
                scheme,
                cards,
                supports_sim_switching,
                live_raw,
                g.online_devices.clone(),
                g.blocked_devices.clone(),
                g.acl_mode.clone(),
                g.sms_items.clone(),
                g.sms_used_count,
                g.sms_total_capacity,
                unread_count,
                deletable_count,
                g.sms_draft_recipient.clone(),
                g.sms_draft_body.clone(),
                g.toast_text.clone(),
                g.toast_shows_open_settings,
                g.connection_feedback_text.clone(),
                g.connection_feedback_is_error,
                footer,
                has_badge,
                g.update_state.clone(),
            )
        };

        let active_sim = snapshot.as_ref().and_then(|s| s.active_sim);
        let ledger = self.inner.ledger_store.batch_ui_snapshot(
            &supported_cards,
            current_sim_slot_scheme,
            active_sim,
            live_active_raw_bytes,
            self.now(),
        );

        ViewStateSnapshot {
            appearance,
            preset_accent,
            custom_accent_hex,
            gateway_ip,
            launch_at_login,
            needs_login_item_approval,
            auto_hide_when_disconnected,
            auto_check_updates,
            include_prerelease_updates,
            allow_unverified_zte_writes,
            is_exporting_diagnostic,
            selected_tab,
            is_settings_open,
            is_online,
            is_connecting,
            is_on_target_network,
            is_initial_bootstrap_pending,
            is_write_busy,
            switching_target_sim,
            snapshot,
            current_sim_slot_scheme,
            supported_cards,
            supports_sim_switching,
            ledger,
            online_devices,
            blocked_devices,
            acl_mode,
            sms_items,
            sms_used_count,
            sms_total_capacity,
            unread_sms_list_count,
            deletable_sms_count,
            oldest_20_deletable_count: deletable_sms_count.min(20),
            sms_draft_recipient,
            sms_draft_body,
            toast_text,
            toast_shows_open_settings,
            connection_feedback_text,
            connection_feedback_is_error,
            footer_status_text,
            app_version: self.inner.app_updater.current_version().to_string(),
            can_perform_in_place_update: self.inner.app_updater.can_update_in_place(),
            has_available_update_badge,
            update_state,
        }
    }

    pub fn online_devices(&self) -> Vec<ConnectedDevice> {
        self.inner.state.lock().unwrap().online_devices.clone()
    }

    pub fn blocked_devices(&self) -> Vec<BlockedDevice> {
        self.inner.state.lock().unwrap().blocked_devices.clone()
    }

    pub fn acl_mode(&self) -> String {
        self.inner.state.lock().unwrap().acl_mode.clone()
    }

    pub fn sms_items(&self) -> Vec<SmsItem> {
        self.inner.state.lock().unwrap().sms_items.clone()
    }

    pub fn sms_used_count(&self) -> usize {
        self.inner.state.lock().unwrap().sms_used_count
    }

    pub fn sms_total_capacity(&self) -> usize {
        self.inner.state.lock().unwrap().sms_total_capacity
    }

    pub fn is_write_busy(&self) -> bool {
        self.inner.state.lock().unwrap().is_write_busy
    }

    pub fn set_is_write_busy(&self, busy: bool) {
        self.inner.state.lock().unwrap().is_write_busy = busy;
        self.notify_changed();
    }

    pub fn is_write_locked(&self) -> bool {
        self.is_write_busy()
    }

    pub fn switching_target_sim(&self) -> Option<SimCardOption> {
        self.inner.state.lock().unwrap().switching_target_sim
    }

    pub fn toast_text(&self) -> Option<String> {
        self.inner.state.lock().unwrap().toast_text.clone()
    }

    pub fn toast_shows_open_settings(&self) -> bool {
        self.inner.state.lock().unwrap().toast_shows_open_settings
    }

    pub fn last_toast_duration_seconds(&self) -> f64 {
        self.inner.state.lock().unwrap().last_toast_duration_seconds
    }

    pub fn connection_feedback_text(&self) -> Option<String> {
        self.inner
            .state
            .lock()
            .unwrap()
            .connection_feedback_text
            .clone()
    }

    pub fn connection_feedback_is_error(&self) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .connection_feedback_is_error
    }

    pub fn update_state(&self) -> AppUpdateState {
        self.inner.state.lock().unwrap().update_state.clone()
    }

    pub fn sms_draft_recipient(&self) -> String {
        self.inner.state.lock().unwrap().sms_draft_recipient.clone()
    }

    pub fn set_sms_draft_recipient(&self, val: impl Into<String>) {
        let v = val.into();
        let changed = {
            let mut g = self.inner.state.lock().unwrap();
            if g.sms_draft_recipient == v {
                false
            } else {
                g.sms_draft_recipient = v.clone();
                true
            }
        };
        if changed {
            self.inner
                .prefs
                .set_string(pref_keys::SMS_DRAFT_RECIPIENT, &v);
            self.notify_changed();
        }
    }

    pub fn sms_draft_body(&self) -> String {
        self.inner.state.lock().unwrap().sms_draft_body.clone()
    }

    pub fn set_sms_draft_body(&self, val: impl Into<String>) {
        let v = val.into();
        let changed = {
            let mut g = self.inner.state.lock().unwrap();
            if g.sms_draft_body == v {
                false
            } else {
                g.sms_draft_body = v.clone();
                true
            }
        };
        if changed {
            self.inner.prefs.set_string(pref_keys::SMS_DRAFT_BODY, &v);
            self.notify_changed();
        }
    }

    /// Updates recipient and body together, firing at most one `notify_changed()` (and zero if unchanged).
    pub fn set_sms_draft(&self, recipient: impl Into<String>, body: impl Into<String>) {
        let r = recipient.into();
        let b = body.into();
        let (r_changed, b_changed) = {
            let mut g = self.inner.state.lock().unwrap();
            let rc = g.sms_draft_recipient != r;
            let bc = g.sms_draft_body != b;
            if rc {
                g.sms_draft_recipient = r.clone();
            }
            if bc {
                g.sms_draft_body = b.clone();
            }
            (rc, bc)
        };
        if r_changed {
            self.inner
                .prefs
                .set_string(pref_keys::SMS_DRAFT_RECIPIENT, &r);
        }
        if b_changed {
            self.inner.prefs.set_string(pref_keys::SMS_DRAFT_BODY, &b);
        }
        if r_changed || b_changed {
            self.notify_changed();
        }
    }

    // MARK: - Computed Properties

    fn current_sim_slot_scheme_locked(&self, g: &ViewModelState) -> SimSlotScheme {
        if let Some(scheme) = g.snapshot.as_ref().map(|s| s.sim_slot_scheme) {
            return scheme;
        }
        if let Some(saved) = self
            .inner
            .prefs
            .get_string(pref_keys::SIM_SLOT_SCHEME)
            .as_deref()
            .and_then(SimSlotScheme::from_raw)
        {
            return saved;
        }
        SimSlotScheme::F50ProDualPhysicalAndEsim
    }

    fn supported_cards_locked(&self, g: &ViewModelState) -> Vec<SimCardOption> {
        if let Some(cards) = g
            .snapshot
            .as_ref()
            .map(|s| &s.supported_cards)
            .filter(|c| !c.is_empty())
        {
            return cards.clone();
        }
        if let Some(saved) = self.inner.prefs.get_string_array(pref_keys::SUPPORTED_CARDS) {
            let decoded: Vec<SimCardOption> = saved
                .iter()
                .filter_map(|s| SimCardOption::from_raw(s))
                .collect();
            if !decoded.is_empty() {
                return decoded;
            }
        }
        SimCardOption::default_supported_cards()
    }

    fn supports_sim_switching_locked(&self, g: &ViewModelState) -> bool {
        let scheme = self.current_sim_slot_scheme_locked(g);
        let cards = self.supported_cards_locked(g);
        scheme != SimSlotScheme::SinglePhysical && cards.len() > 1
    }

    pub fn current_sim_slot_scheme(&self) -> SimSlotScheme {
        let g = self.inner.state.lock().unwrap();
        self.current_sim_slot_scheme_locked(&g)
    }

    pub fn supported_cards(&self) -> Vec<SimCardOption> {
        let g = self.inner.state.lock().unwrap();
        self.supported_cards_locked(&g)
    }

    pub fn supports_sim_switching(&self) -> bool {
        let g = self.inner.state.lock().unwrap();
        self.supports_sim_switching_locked(&g)
    }

    pub fn footer_status_text(&self) -> String {
        let g = self.inner.state.lock().unwrap();
        let scheme = self.current_sim_slot_scheme_locked(&g);
        if let Some(target) = g.switching_target_sim {
            return format!("正在切换至 {}…", target.short_title_for(scheme));
        }
        if g.is_write_busy {
            return "正在执行操作…".to_string();
        }
        if g.is_connecting && !g.is_online {
            return "正在同步…".to_string();
        }
        if !g.is_online {
            return "未连接到设备".to_string();
        }
        String::new()
    }

    pub fn should_show_status_item(&self) -> bool {
        let g = self.inner.state.lock().unwrap();
        !g.auto_hide_when_disconnected
            || g.is_popover_open
            || g.is_write_busy
            || g.is_in_grace_period
            || g.is_on_target_network
    }

    pub fn last_offline_traffic_hint(&self) -> String {
        let (cards, scheme, active_sim) = {
            let g = self.inner.state.lock().unwrap();
            (
                self.supported_cards_locked(&g),
                self.current_sim_slot_scheme_locked(&g),
                g.snapshot.as_ref().and_then(|s| s.active_sim),
            )
        };
        self.inner
            .ledger_store
            .last_offline_hint(&cards, scheme, active_sim, self.now())
    }

    // MARK: - Persistence Coalescing

    fn is_snapshot_core_metadata_equal(a: &OverviewSnapshot, b: &OverviewSnapshot) -> bool {
        a.device_title == b.device_title
            && a.model_name == b.model_name
            && a.device_family == b.device_family
            && a.device_display_name == b.device_display_name
            && a.firmware_version == b.firmware_version
            && a.cr_version == b.cr_version
            && a.hardware_version == b.hardware_version
            && a.carrier_name == b.carrier_name
            && a.network_badge == b.network_badge
            && a.is_connected == b.is_connected
            && a.ppp_status_text == b.ppp_status_text
            && a.active_sim == b.active_sim
            && a.sim_slot_scheme == b.sim_slot_scheme
            && a.supported_cards == b.supported_cards
            && a.write_support_tier == b.write_support_tier
            && a.requires_auth_for_read == b.requires_auth_for_read
            && a.is_locked_awaiting_read_password == b.is_locked_awaiting_read_password
            && a.battery_percent.is_some() == b.battery_percent.is_some()
    }

    fn is_mu3353_snapshot(snap: &OverviewSnapshot) -> bool {
        snap.model_name.eq_ignore_ascii_case("MU3353")
            || snap.firmware_version.to_ascii_uppercase().contains("MU3353")
    }

    fn model_scope_token(snap: &OverviewSnapshot) -> String {
        let model_token = snap.model_name.trim().to_uppercase();
        if model_token.is_empty() {
            snap.device_family.raw_value().to_string()
        } else {
            model_token
        }
    }

    fn sync_ledger_device_scope(&self, snap: &OverviewSnapshot, ip: &str) {
        let model_token = Self::model_scope_token(snap);
        let fallback_model_scope = format!("model:{model_token}@{ip}");
        let scope = if let Some(hw_mac) = self
            .inner
            .route_monitor
            .lookup_gateway_mac(ip)
            .map(|m| m.trim().to_ascii_lowercase())
            .filter(|m| !m.is_empty())
        {
            let mac_scope = format!("mac:{}", ZteCrypto::short_card_hash(&hw_mac));
            self.inner
                .ledger_store
                .migrate_device_scope_if_needed(&fallback_model_scope, &mac_scope);
            mac_scope
        } else {
            let sticky_mac = self
                .inner
                .state
                .lock()
                .unwrap()
                .last_device_scope_context
                .as_ref()
                .filter(|(prev_ip, prev_model, prev_scope)| {
                    prev_ip == ip && prev_model == &model_token && prev_scope.starts_with("mac:")
                })
                .map(|(_, _, prev_scope)| prev_scope.clone());
            sticky_mac.unwrap_or(fallback_model_scope)
        };

        self.inner.state.lock().unwrap().last_device_scope_context =
            Some((ip.to_string(), model_token, scope.clone()));
        let is_mu3353 = Self::is_mu3353_snapshot(snap);
        self.inner
            .ledger_store
            .set_active_device_scope(Some(&scope), !is_mu3353);
        if self
            .inner
            .prefs
            .get_string(pref_keys::CACHED_DEVICE_SCOPE)
            .as_deref()
            != Some(scope.as_str())
        {
            self.inner
                .prefs
                .set_string(pref_keys::CACHED_DEVICE_SCOPE, &scope);
        }
    }

    fn persist_snapshot_metadata_and_cache(
        &self,
        snap: &OverviewSnapshot,
        ip: &str,
        persist_snapshot: bool,
        force_snapshot_flush: bool,
    ) {
        let card_strs: Vec<String> = snap
            .supported_cards
            .iter()
            .map(|c| c.raw_value().to_string())
            .collect();
        let scheme_raw = snap.sim_slot_scheme.raw_value().to_string();

        let (write_cards, write_scheme, snapshot_to_write) = {
            let mut g = self.inner.state.lock().unwrap();
            let write_cards = g.last_persisted_supported_cards_raw.as_ref() != Some(&card_strs);
            if write_cards {
                g.last_persisted_supported_cards_raw = Some(card_strs.clone());
            }
            let write_scheme =
                g.last_persisted_sim_slot_scheme_raw.as_deref() != Some(scheme_raw.as_str());
            if write_scheme {
                g.last_persisted_sim_slot_scheme_raw = Some(scheme_raw.clone());
            }

            let snapshot_to_write = if !persist_snapshot {
                None
            } else {
                let mut cacheable = snap.clone();
                cacheable.download_mbps = None;
                cacheable.upload_mbps = None;

                if g.last_persisted_cached_snapshot.as_ref() == Some(&cacheable)
                    && g.last_persisted_cached_snapshot_ip.as_deref() == Some(ip)
                {
                    g.pending_cached_snapshot_to_flush = None;
                    None
                } else {
                    let structural_changed = match (
                        &g.last_persisted_cached_snapshot,
                        g.last_persisted_cached_snapshot_ip.as_deref(),
                    ) {
                        (Some(prev), Some(prev_ip)) if prev_ip == ip => {
                            !Self::is_snapshot_core_metadata_equal(prev, &cacheable)
                        }
                        _ => true,
                    };

                    let now = self.now();
                    let interval_elapsed = match g.last_cached_snapshot_persisted_at {
                        Some(last_at) => {
                            time_interval_since(now, last_at).abs()
                                >= Self::CACHED_SNAPSHOT_COALESCE_INTERVAL
                        }
                        None => true,
                    };

                    if force_snapshot_flush || structural_changed || interval_elapsed {
                        if let Ok(encoded) = serde_json::to_vec(&cacheable) {
                            g.last_persisted_cached_snapshot = Some(cacheable);
                            g.last_persisted_cached_snapshot_ip = Some(ip.to_string());
                            g.last_cached_snapshot_persisted_at = Some(now);
                            g.pending_cached_snapshot_to_flush = None;
                            Some(encoded)
                        } else {
                            None
                        }
                    } else {
                        g.pending_cached_snapshot_to_flush = Some((cacheable, ip.to_string()));
                        None
                    }
                }
            };

            (write_cards, write_scheme, snapshot_to_write)
        };

        if write_cards {
            self.inner
                .prefs
                .set_string_array(pref_keys::SUPPORTED_CARDS, &card_strs);
        }
        if write_scheme {
            self.inner
                .prefs
                .set_string(pref_keys::SIM_SLOT_SCHEME, &scheme_raw);
        }
        if let Some(encoded) = snapshot_to_write {
            self.inner
                .prefs
                .set_bytes(pref_keys::CACHED_SNAPSHOT, &encoded);
            self.inner
                .prefs
                .set_string(pref_keys::CACHED_SNAPSHOT_IP, ip);
        }
    }

    /// Flushes any coalesced snapshot cache or idle traffic-ledger timestamp update to `PreferencesStore`.
    pub fn flush_pending_persistence(&self) {
        let now = self.now();
        let pending_encoded = {
            let mut g = self.inner.state.lock().unwrap();
            let pending = g.pending_cached_snapshot_to_flush.take();
            if let Some((snap, ip)) = pending {
                let changed = g.last_persisted_cached_snapshot.as_ref() != Some(&snap)
                    || g.last_persisted_cached_snapshot_ip.as_deref() != Some(ip.as_str());
                if changed {
                    if let Ok(encoded) = serde_json::to_vec(&snap) {
                        g.last_persisted_cached_snapshot = Some(snap);
                        g.last_persisted_cached_snapshot_ip = Some(ip.clone());
                        g.last_cached_snapshot_persisted_at = Some(now);
                        Some((encoded, ip))
                    } else {
                        None
                    }
                } else {
                    None
                }
            } else {
                None
            }
        };
        if let Some((encoded, ip)) = pending_encoded {
            self.inner
                .prefs
                .set_bytes(pref_keys::CACHED_SNAPSHOT, &encoded);
            self.inner
                .prefs
                .set_string(pref_keys::CACHED_SNAPSHOT_IP, &ip);
        }
        self.inner.ledger_store.flush_if_needed(now);
    }

    // MARK: - Monitoring & Network Lifecycle

    pub fn start_monitoring(&self) {
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            *self.inner.rt_handle.lock().unwrap() = Some(handle);
        }

        let ip = self.gateway_ip();
        let reachable = self.inner.route_monitor.check_reachable(&ip);
        let routers = self.inner.route_monitor.active_router_ips();
        {
            let mut g = self.inner.state.lock().unwrap();
            g.is_on_target_network = reachable;
            g.last_observed_router_ips = routers;
        }

        let weak_net = Arc::downgrade(&self.inner);
        self.inner
            .route_monitor
            .set_on_network_change(Some(Arc::new(move || {
                if let Some(vm) = Self::from_weak(&weak_net) {
                    let vm_task = vm.clone();
                    vm.spawn_task(async move {
                        vm_task.handle_network_environment_change();
                    });
                }
            })));

        let weak_sleep = Arc::downgrade(&self.inner);
        self.inner
            .route_monitor
            .set_on_will_sleep(Some(Arc::new(move || {
                if let Some(vm) = Self::from_weak(&weak_sleep) {
                    vm.flush_pending_persistence();
                    let vm_task = vm.clone();
                    vm.spawn_task(async move {
                        {
                            let mut g = vm_task.inner.state.lock().unwrap();
                            g.is_system_sleeping = true;
                            g.session_epoch = g.session_epoch.wrapping_add(1);
                            g.is_foreign_gateway_in_current_epoch = false;
                            g.consecutive_background_failures = 0;
                            g.last_active_cell_radio = None;
                        }
                        vm_task.disarm_background_sampling(true);
                        vm_task.flush_pending_persistence();
                        vm_task.inner.router_client.reset_session();
                        vm_task.notify_changed();
                    });
                }
            })));

        let weak_wake = Arc::downgrade(&self.inner);
        self.inner
            .route_monitor
            .set_on_sleep_or_wake(Some(Arc::new(move || {
                if let Some(vm) = Self::from_weak(&weak_wake) {
                    let vm_task = vm.clone();
                    vm.spawn_task(async move {
                        vm_task
                            .inner
                            .ledger_store
                            .refresh_system_time_zone_if_following();
                        let ip = vm_task.gateway_ip();
                        let routers = vm_task.inner.route_monitor.active_router_ips();
                        let reachable = vm_task.inner.route_monitor.check_reachable(&ip);
                        let is_open = {
                            let mut g = vm_task.inner.state.lock().unwrap();
                            g.is_system_sleeping = false;
                            g.session_epoch = g.session_epoch.wrapping_add(1);
                            g.is_foreign_gateway_in_current_epoch = false;
                            g.consecutive_background_failures = 0;
                            g.last_active_cell_radio = None;
                            g.has_poll_failed_in_current_epoch = false;
                            g.last_observed_router_ips = routers;
                            g.is_on_target_network = reachable;
                            g.is_popover_open
                        };
                        vm_task.inner.router_client.reset_session();
                        if is_open {
                            vm_task.refresh_now().await;
                        } else {
                            vm_task.reconcile_background_sampling_schedule(true);
                            // Always re-arm midnight timer on wake even if PBT_APMSUSPEND was skipped (Modern Standby).
                            if vm_task.can_schedule_background_sampling() {
                                vm_task.arm_midnight_boundary_timer(vm_task.now());
                            }
                        }
                        vm_task.trigger_auto_update_check_if_due();
                        vm_task.notify_changed();
                    });
                }
            })));

        self.inner.route_monitor.start();

        if std::env::var_os("MIFIBAR_SMOKE_EXIT_AFTER").is_none() {
            self.start_periodic_auto_update_schedule_if_needed();
            self.trigger_auto_update_check_if_due();
        }
        self.reconcile_background_sampling_schedule(true);
        self.notify_changed();
    }

    pub fn notify_system_clock_or_timezone_changed(&self) {
        self.inner
            .ledger_store
            .refresh_system_time_zone_if_following();
        if self.can_schedule_background_sampling() {
            self.arm_midnight_boundary_timer(self.now());
        }
        if self.is_popover_open() {
            self.notify_changed();
        }
    }

    fn handle_network_environment_change(&self) {
        let ip = self.gateway_ip();
        let reachable = self.inner.route_monitor.check_reachable(&ip);
        let current_routers = self.inner.route_monitor.active_router_ips();

        let (route_changed, was_on_target, is_open, is_write_busy, is_pinned) = {
            let mut g = self.inner.state.lock().unwrap();
            let changed =
                (reachable != g.is_on_target_network) || (current_routers != g.last_observed_router_ips);
            if !changed {
                return;
            }
            let prev_target = g.is_on_target_network;
            g.last_observed_router_ips = current_routers.clone();
            g.has_poll_failed_in_current_epoch = false;
            g.is_foreign_gateway_in_current_epoch = false;
            g.consecutive_background_failures = 0;
            if !g.is_write_busy {
                g.session_epoch = g.session_epoch.wrapping_add(1);
                g.last_active_cell_radio = None;
            }
            (
                changed,
                prev_target,
                g.is_popover_open,
                g.is_write_busy,
                self.inner
                    .prefs
                    .get_bool(pref_keys::GATEWAY_MANUALLY_PINNED)
                    .unwrap_or(false),
            )
        };
        let _ = route_changed;

        if !is_write_busy {
            self.inner.router_client.reset_session();
        }

        if reachable {
            self.cancel_grace_period();
            self.inner.state.lock().unwrap().is_on_target_network = true;
            self.notify_changed();
            if is_open {
                let vm = self.clone();
                tokio::spawn(async move {
                    vm.refresh_now().await;
                });
            } else {
                self.reconcile_background_sampling_schedule(true);
            }
        } else {
            self.disarm_background_sampling(true);
            if was_on_target {
                self.extend_grace_period(10.0);
            }
            {
                let mut g = self.inner.state.lock().unwrap();
                g.is_on_target_network = false;
                g.is_initial_bootstrap_pending = false;
                if !g.is_popover_open {
                    g.is_online = false;
                }
            }
            self.notify_changed();
            if is_open && !is_pinned && !current_routers.is_empty() {
                let vm = self.clone();
                tokio::spawn(async move {
                    vm.refresh_now().await;
                });
            }
        }
    }

    fn cancel_grace_period(&self) {
        let mut g = self.inner.state.lock().unwrap();
        if let Some((_, ah)) = g.grace_timer_abort.take() {
            ah.abort();
        }
        g.grace_deadline = None;
        g.is_in_grace_period = false;
    }

    fn extend_grace_period(&self, seconds: f64) {
        let clamped = seconds.max(1.0);
        let candidate = SystemTime::now() + Duration::from_secs_f64(clamped);
        let id = {
            let mut g = self.inner.state.lock().unwrap();
            if g.is_in_grace_period {
                if let Some(existing_dl) = g.grace_deadline {
                    if candidate <= existing_dl {
                        return;
                    }
                }
            }
            if let Some((_, ah)) = g.grace_timer_abort.take() {
                ah.abort();
            }
            g.grace_deadline = Some(candidate);
            g.is_in_grace_period = true;
            Self::alloc_id(&mut g)
        };

        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs_f64(clamped)).await;
            let Some(vm) = Self::from_weak(&weak) else {
                return;
            };
            let ip = {
                let mut g = vm.inner.state.lock().unwrap();
                if g.grace_timer_abort.as_ref().map(|(tid, _)| *tid) != Some(id) {
                    return;
                }
                g.grace_timer_abort = None;
                g.grace_deadline = None;
                g.is_in_grace_period = false;
                if g.is_on_target_network {
                    None
                } else {
                    Some(g.gateway_ip.clone())
                }
            };
            if let Some(ip) = ip {
                if vm.inner.route_monitor.check_reachable(&ip) {
                    let routers = vm.inner.route_monitor.active_router_ips();
                    {
                        let mut g = vm.inner.state.lock().unwrap();
                        g.last_observed_router_ips = routers;
                        g.has_poll_failed_in_current_epoch = false;
                        g.is_foreign_gateway_in_current_epoch = false;
                        g.consecutive_background_failures = 0;
                        g.is_on_target_network = true;
                    }
                    vm.reconcile_background_sampling_schedule(true);
                }
            }
            vm.notify_changed();
        });

        let mut g = self.inner.state.lock().unwrap();
        if g.is_in_grace_period && g.grace_timer_abort.is_none() {
            g.grace_timer_abort = Some((id, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    // MARK: - Background Traffic & Signal Sampling (Single-IP, Zero-Auth, Midnight-Exact)

    fn has_prior_router_history_locked(&self, g: &ViewModelState) -> bool {
        g.snapshot.is_some()
            || self.inner.prefs.get_string(pref_keys::CACHED_SNAPSHOT_IP).is_some()
            || self.inner.ledger_store.recorded_last_active_sim().is_some()
            || self
                .inner
                .prefs
                .get_bool(pref_keys::GATEWAY_MANUALLY_PINNED)
                .unwrap_or(false)
    }

    fn can_schedule_background_sampling_locked(&self, g: &ViewModelState) -> bool {
        self.inner.background_sampling.is_enabled
            && !g.is_system_sleeping
            && !g.is_popover_open
            && g.is_on_target_network
            && !g.is_foreign_gateway_in_current_epoch
            && self.has_prior_router_history_locked(g)
            && g.snapshot.as_ref().map(|s| s.requires_auth_for_read) != Some(true)
    }

    pub fn can_schedule_background_sampling(&self) -> bool {
        let g = self.inner.state.lock().unwrap();
        self.can_schedule_background_sampling_locked(&g)
    }

    /// Computes the next upcoming `23:59:55` (pre-midnight tail checkpoint) or `00:00:02` (post-midnight rollover anchor)
    /// in `tz`'s local civil time.
    pub fn next_midnight_boundary_sample_date(
        reference_date: SystemTime,
        tz: CivilTimeZone,
    ) -> SystemTime {
        let dt = tz.to_datetime(reference_date);
        let date_naive = dt.date_naive();
        let today_start = tz
            .make_time(
                chrono::Datelike::year(&date_naive),
                chrono::Datelike::month(&date_naive),
                chrono::Datelike::day(&date_naive),
                0,
                0,
                0,
            )
            .unwrap_or(reference_date);
        let post_midnight_today = today_start + Duration::from_secs(2);
        if time_interval_since(reference_date, post_midnight_today) < 0.0 {
            return post_midnight_today;
        }

        let tomorrow_naive = date_naive
            .checked_add_signed(ChronoDuration::days(1))
            .unwrap_or(date_naive);
        let tomorrow_start = tz
            .make_time(
                chrono::Datelike::year(&tomorrow_naive),
                chrono::Datelike::month(&tomorrow_naive),
                chrono::Datelike::day(&tomorrow_naive),
                0,
                0,
                0,
            )
            .unwrap_or_else(|| today_start + Duration::from_secs(86_400));

        let pre_midnight_tonight = tomorrow_start
            .checked_sub(Duration::from_secs(5))
            .unwrap_or(tomorrow_start);
        if time_interval_since(reference_date, pre_midnight_tonight) < 0.0 {
            return pre_midnight_tonight;
        }
        tomorrow_start + Duration::from_secs(2)
    }

    fn cancel_active_background_sample_requests(&self) {
        let mut g = self.inner.state.lock().unwrap();
        if let Some((_, ah)) = g.bg_settle_abort.take() {
            ah.abort();
        }
        if let Some((_, ah)) = g.bg_drop_confirm_abort.take() {
            ah.abort();
        }
        if let Some(bg) = g.bg_in_flight.take() {
            bg.abort_handle.abort();
            let _ = bg.done_tx.send(true);
        }
    }

    fn disarm_background_sampling(&self, cancel_in_flight: bool) {
        let mut g = self.inner.state.lock().unwrap();
        for (_, ah) in [
            g.bg_periodic_abort.take(),
            g.bg_midnight_abort.take(),
            g.bg_settle_abort.take(),
            g.bg_drop_confirm_abort.take(),
        ]
        .into_iter()
        .flatten()
        {
            ah.abort();
        }
        if cancel_in_flight {
            if let Some(bg) = g.bg_in_flight.take() {
                bg.abort_handle.abort();
                let _ = bg.done_tx.send(true);
            }
        }
    }

    fn reconcile_background_sampling_schedule(&self, trigger_initial_settle_sample: bool) {
        let (need_periodic, need_midnight, periodic_id, settle_id) = {
            let mut g = self.inner.state.lock().unwrap();
            if !self.can_schedule_background_sampling_locked(&g) {
                drop(g);
                self.disarm_background_sampling(false);
                return;
            }
            let need_p = g.bg_periodic_abort.is_none();
            let need_m = g.bg_midnight_abort.is_none();
            let pid = if need_p {
                Some(Self::alloc_id(&mut g))
            } else {
                None
            };
            let sid = if trigger_initial_settle_sample {
                if let Some((_, ah)) = g.bg_settle_abort.take() {
                    ah.abort();
                }
                Some(Self::alloc_id(&mut g))
            } else {
                None
            };
            (need_p, need_m, pid, sid)
        };

        if need_periodic {
            if let Some(pid) = periodic_id {
                let interval = Duration::from_secs_f64(self.inner.background_sampling.periodic_interval);
                let weak = Arc::downgrade(&self.inner);
                let handle = tokio::spawn(async move {
                    loop {
                        tokio::time::sleep(interval).await;
                        let Some(vm) = Self::from_weak(&weak) else {
                            break;
                        };
                        vm.perform_background_traffic_sample(false).await;
                    }
                });
                let mut g = self.inner.state.lock().unwrap();
                if self.can_schedule_background_sampling_locked(&g) && g.bg_periodic_abort.is_none()
                {
                    g.bg_periodic_abort = Some((pid, handle.abort_handle()));
                } else {
                    handle.abort();
                }
            }
        }

        if need_midnight {
            self.arm_midnight_boundary_timer(self.now());
        }

        if let Some(sid) = settle_id {
            let delay_ns = self.inner.background_sampling.settle_delay_nanoseconds;
            let weak = Arc::downgrade(&self.inner);
            let handle = tokio::spawn(async move {
                if delay_ns > 0 {
                    tokio::time::sleep(Duration::from_nanos(delay_ns)).await;
                }
                let Some(vm) = Self::from_weak(&weak) else {
                    return;
                };
                {
                    let mut g = vm.inner.state.lock().unwrap();
                    if g.bg_settle_abort.as_ref().map(|(id, _)| *id) == Some(sid) {
                        g.bg_settle_abort = None;
                    }
                }
                vm.perform_background_traffic_sample(false).await;
            });
            let mut g = self.inner.state.lock().unwrap();
            if self.can_schedule_background_sampling_locked(&g) {
                if let Some((_, old)) = g.bg_settle_abort.replace((sid, handle.abort_handle())) {
                    old.abort();
                }
            } else {
                handle.abort();
            }
        }
    }

    fn arm_midnight_boundary_timer(&self, reference_date: SystemTime) {
        let mid_id = {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.bg_midnight_abort.take() {
                ah.abort();
            }
            if !self.can_schedule_background_sampling_locked(&g) {
                return;
            }
            Self::alloc_id(&mut g)
        };

        let tz = self.inner.ledger_store.time_zone();
        let target_date = Self::next_midnight_boundary_sample_date(reference_date, tz);
        let seconds_from_now = time_interval_since(target_date, self.now()).max(0.05);

        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs_f64(seconds_from_now)).await;
            let Some(vm) = Self::from_weak(&weak) else {
                return;
            };
            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.bg_midnight_abort.as_ref().map(|(id, _)| *id) != Some(mid_id) {
                    return;
                }
                g.bg_midnight_abort = None;
            }
            let now_before = vm.now();
            if time_interval_since(now_before, target_date) < 0.0 {
                vm.arm_midnight_boundary_timer(now_before);
                return;
            }
            vm.perform_background_traffic_sample(true).await;
            let intended_next = Self::next_midnight_boundary_sample_date(
                target_date + Duration::from_millis(500),
                vm.inner.ledger_store.time_zone(),
            );
            let now_after = vm.now();
            let since_next = time_interval_since(now_after, intended_next);
            if (0.0..25.0).contains(&since_next) {
                vm.perform_background_traffic_sample(true).await;
                let after_rollover =
                    max_system_time(vm.now(), intended_next + Duration::from_millis(500));
                vm.arm_midnight_boundary_timer(after_rollover);
            } else {
                let next_ref = max_system_time(now_after, target_date + Duration::from_millis(500));
                vm.arm_midnight_boundary_timer(next_ref);
            }
        });

        let mut g = self.inner.state.lock().unwrap();
        if self.can_schedule_background_sampling_locked(&g) && g.bg_midnight_abort.is_none() {
            g.bg_midnight_abort = Some((mid_id, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    fn schedule_background_drop_confirmation_if_needed(&self) {
        let cid = {
            let mut g = self.inner.state.lock().unwrap();
            if !self.can_schedule_background_sampling_locked(&g)
                || g.bg_drop_confirm_abort.is_some()
            {
                return;
            }
            Self::alloc_id(&mut g)
        };

        let delay_ns = self.inner.background_sampling.drop_confirm_delay_nanoseconds;
        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            if delay_ns > 0 {
                tokio::time::sleep(Duration::from_nanos(delay_ns)).await;
            }
            let Some(vm) = Self::from_weak(&weak) else {
                return;
            };
            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.bg_drop_confirm_abort.as_ref().map(|(id, _)| *id) == Some(cid) {
                    g.bg_drop_confirm_abort = None;
                }
            }
            vm.perform_background_traffic_sample(false).await;
        });

        let mut g = self.inner.state.lock().unwrap();
        if self.can_schedule_background_sampling_locked(&g) && g.bg_drop_confirm_abort.is_none() {
            g.bg_drop_confirm_abort = Some((cid, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    pub async fn perform_background_traffic_sample(&self, wait_for_in_flight: bool) {
        if wait_for_in_flight {
            let maybe_rx = self
                .inner
                .state
                .lock()
                .unwrap()
                .bg_in_flight
                .as_ref()
                .map(|e| e.done_rx.clone());
            if let Some(mut rx) = maybe_rx {
                while !*rx.borrow() {
                    if rx.changed().await.is_err() {
                        break;
                    }
                }
            }
        }

        let ip_to_check = self.gateway_ip();
        if !self.inner.route_monitor.check_reachable(&ip_to_check) {
            return;
        }

        let (bg_id, epoch, ip, done_tx, mut done_rx) = {
            let mut g = self.inner.state.lock().unwrap();
            if g.is_system_sleeping
                || g.is_popover_open
                || g.is_write_busy
                || g.switching_target_sim.is_some()
                || g.in_flight_poll.is_some()
                || g.bg_in_flight.is_some()
                || !g.is_on_target_network
                || g.is_foreign_gateway_in_current_epoch
                || !self.has_prior_router_history_locked(&g)
                || g.gateway_ip != ip_to_check
            {
                return;
            }
            let id = Self::alloc_id(&mut g);
            let epoch = g.session_epoch;
            let ip = g.gateway_ip.clone();
            let (tx, rx) = watch::channel(false);
            (id, epoch, ip, tx, rx)
        };

        let vm = self.clone();
        let tx_task = done_tx.clone();
        let handle = tokio::spawn(async move {
            let res = vm.inner.router_client.fetch_overview(&ip, false).await;
            match res {
                Ok(parsed) => {
                    let should_apply = {
                        let g = vm.inner.state.lock().unwrap();
                        epoch == g.session_epoch
                            && ip == g.gateway_ip
                            && !g.is_system_sleeping
                            && !g.is_popover_open
                            && !g.is_write_busy
                            && g.switching_target_sim.is_none()
                    };
                    if should_apply {
                        if parsed.snapshot.requires_auth_for_read {
                            {
                                let mut g = vm.inner.state.lock().unwrap();
                                if g.snapshot.is_none() {
                                    g.snapshot = Some(parsed.snapshot.clone());
                                } else if let Some(s) = g.snapshot.as_mut() {
                                    s.requires_auth_for_read = true;
                                }
                            }
                            vm.persist_snapshot_metadata_and_cache(
                                &parsed.snapshot,
                                &ip,
                                false,
                                false,
                            );
                            vm.disarm_background_sampling(false);
                            vm.notify_changed();
                        } else {
                            let now = vm.now();
                            let merged_snap = {
                                let mut g = vm.inner.state.lock().unwrap();
                                let mut m = Self::merge_same_cell_idle_radio(
                                    &mut g.last_active_cell_radio,
                                    parsed.snapshot.clone(),
                                    parsed.radio_cell_identity.as_deref(),
                                    now,
                                );
                                m.download_mbps = None;
                                m.upload_mbps = None;
                                m
                            };

                            vm.sync_ledger_device_scope(&merged_snap, &ip);
                            vm.inner.ledger_store.ingest_reading(
                                merged_snap.active_sim,
                                &parsed.sim_iccid,
                                &parsed.modem_main_state,
                                false,
                                parsed.rx_bytes,
                                parsed.tx_bytes,
                                parsed.monthly_time_seconds,
                                merged_snap.sim_slot_scheme,
                                now,
                            );
                            // Always flush background checkpoints (especially 23:59:55 / 00:00:02 midnight boundaries) immediately
                            vm.inner.ledger_store.flush_if_needed(now);

                            {
                                let mut g = vm.inner.state.lock().unwrap();
                                g.consecutive_background_failures = 0;
                                g.is_foreign_gateway_in_current_epoch = false;
                                g.has_poll_failed_in_current_epoch = false;
                                g.is_online = true;
                                g.is_on_target_network = true;
                                g.snapshot = Some(merged_snap.clone());
                                g.last_raw_stations = parsed.raw_stations;
                                g.last_user_ip_addr = parsed.user_ip_addr;
                            }

                            vm.persist_snapshot_metadata_and_cache(&merged_snap, &ip, true, true);

                            if vm.inner.ledger_store.has_pending_drop_confirmation(
                                merged_snap.active_sim,
                                merged_snap.sim_slot_scheme,
                            ) {
                                vm.schedule_background_drop_confirmation_if_needed();
                            }
                            vm.notify_changed();
                        }
                    }
                }
                Err(RouterClientError::Cancelled) => {}
                Err(err) => {
                    let is_foreign = err.is_foreign_gateway_error();
                    let mut should_disarm = false;
                    {
                        let mut g = vm.inner.state.lock().unwrap();
                        if epoch == g.session_epoch && ip == g.gateway_ip && !g.is_popover_open {
                            if is_foreign {
                                g.is_foreign_gateway_in_current_epoch = true;
                                g.has_poll_failed_in_current_epoch = true;
                                g.is_online = false;
                                g.last_active_cell_radio = None;
                                should_disarm = true;
                            } else {
                                g.consecutive_background_failures += 1;
                                if g.consecutive_background_failures >= 2 {
                                    g.has_poll_failed_in_current_epoch = true;
                                    g.is_online = false;
                                    g.last_active_cell_radio = None;
                                }
                            }
                        }
                    }
                    if should_disarm {
                        vm.disarm_background_sampling(false);
                    }
                    vm.notify_changed();
                }
            }

            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.bg_in_flight.as_ref().map(|e| e.id) == Some(bg_id) {
                    g.bg_in_flight = None;
                }
            }
            let _ = tx_task.send(true);
        });

        {
            let mut g = self.inner.state.lock().unwrap();
            if !*done_rx.borrow() && !g.is_popover_open {
                g.bg_in_flight = Some(InFlightBgEntry {
                    id: bg_id,
                    abort_handle: handle.abort_handle(),
                    done_rx: done_rx.clone(),
                    done_tx,
                });
            } else if !*done_rx.borrow() {
                handle.abort();
                let _ = done_tx.send(true);
            }
        }

        while !*done_rx.borrow() {
            if done_rx.changed().await.is_err() {
                break;
            }
        }
    }

    // MARK: - Popover Open / Close & High-Frequency Foreground Polling

    pub fn popover_did_open(&self) {
        {
            let g = self.inner.state.lock().unwrap();
            if g.is_popover_open {
                return;
            }
        }
        self.disarm_background_sampling(true);
        self.inner.router_client.clear_read_auth_latch(None);
        self.sync_launch_at_login_from_system();

        let ip = self.gateway_ip();
        let reachable = self.inner.route_monitor.check_reachable(&ip);
        {
            let mut g = self.inner.state.lock().unwrap();
            g.is_popover_open = true;
            g.last_synced_sms_epoch = None;
            g.is_on_target_network = reachable;
            if let Some(snap) = g.snapshot.as_mut() {
                snap.download_mbps = None;
                snap.upload_mbps = None;
            }
            if !g.is_online {
                g.is_initial_bootstrap_pending =
                    reachable && g.snapshot.is_some() && !g.has_poll_failed_in_current_epoch;
                g.is_connecting = true;
            } else {
                g.is_initial_bootstrap_pending = false;
            }
        }

        self.start_open_popover_polling();
        self.trigger_auto_update_check_if_due();
        self.notify_changed();
    }

    pub fn popover_did_close(&self) {
        let (active_sim, scheme) = {
            let mut g = self.inner.state.lock().unwrap();
            g.is_popover_open = false;
            g.is_connecting = false;
            g.is_initial_bootstrap_pending = false;
            g.popover_close_generation = g.popover_close_generation.wrapping_add(1);

            if let Some((_, ah)) = g.poll_loop_abort.take() {
                ah.abort();
            }
            if g.in_flight_poll.as_ref().is_some_and(|p| !p.is_post_write) {
                if let Some(p) = g.in_flight_poll.take() {
                    p.abort_handle.abort();
                    let _ = p.done_tx.send(true);
                }
            }
            if let Some((_, ah)) = g.active_tab_detail_abort.take() {
                ah.abort();
            }

            if !g.is_on_target_network && g.switching_target_sim.is_none() && !g.is_write_busy {
                g.is_online = false;
            }
            if let Some(snap) = g.snapshot.as_mut() {
                snap.download_mbps = None;
                snap.upload_mbps = None;
            }
            (
                g.snapshot.as_ref().and_then(|s| s.active_sim),
                self.current_sim_slot_scheme_locked(&g),
            )
        };

        self.flush_pending_persistence();
        self.reconcile_background_sampling_schedule(false);
        if self
            .inner
            .ledger_store
            .has_pending_drop_confirmation(active_sim, scheme)
        {
            self.schedule_background_drop_confirmation_if_needed();
        }
        self.notify_changed();
    }

    fn start_open_popover_polling(&self) {
        let loop_id = {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.poll_loop_abort.take() {
                ah.abort();
            }
            Self::alloc_id(&mut g)
        };

        // Start tick 0 immediately so concurrent callers right after `popover_did_open()` coalesce cleanly
        let first_poll = self.start_or_join_poll_cycle(true, false);
        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            first_poll.await;
            let mut tick_index: u64 = 1;
            loop {
                tokio::time::sleep(Duration::from_nanos(2_500_000_000)).await;
                let Some(vm) = Self::from_weak(&weak) else {
                    break;
                };
                if !vm.is_popover_open() {
                    break;
                }
                if !vm.is_write_busy() {
                    let fetch_all = tick_index.is_multiple_of(2);
                    vm.perform_poll_cycle(fetch_all, false).await;
                }
                tick_index = tick_index.wrapping_add(1);
            }
        });

        let mut g = self.inner.state.lock().unwrap();
        if g.is_popover_open && g.poll_loop_abort.is_none() {
            g.poll_loop_abort = Some((loop_id, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    pub async fn refresh_now(&self) {
        self.inner.router_client.clear_read_auth_latch(None);
        self.inner.state.lock().unwrap().last_synced_sms_epoch = None;
        self.perform_poll_cycle(true, false).await;
    }

    async fn refresh_after_write(&self, include_tab_details: bool) {
        self.inner.state.lock().unwrap().last_synced_sms_epoch = None;
        self.perform_poll_cycle(include_tab_details, true).await;
    }

    fn start_or_join_poll_cycle(
        &self,
        include_tab_details: bool,
        supersede_in_flight: bool,
    ) -> impl std::future::Future<Output = ()> {
        enum PollPlan {
            Skip,
            WaitExisting {
                rx: watch::Receiver<bool>,
                existing_had_details: bool,
                epoch_at_wait: u64,
                close_gen_at_wait: u64,
            },
            WaitNew {
                rx: watch::Receiver<bool>,
            },
        }

        let plan = {
            let mut g = self.inner.state.lock().unwrap();
            if !supersede_in_flight && g.is_write_busy {
                PollPlan::Skip
            } else {
                if supersede_in_flight {
                    if let Some(p) = g.in_flight_poll.take() {
                        p.abort_handle.abort();
                        let _ = p.done_tx.send(true);
                    }
                    g.overview_request_seq = g.overview_request_seq.wrapping_add(1);
                    g.last_applied_overview_seq = g.overview_request_seq;
                }
                if let Some(existing) = g.in_flight_poll.as_ref() {
                    PollPlan::WaitExisting {
                        rx: existing.done_rx.clone(),
                        existing_had_details: existing.includes_details,
                        epoch_at_wait: g.session_epoch,
                        close_gen_at_wait: g.popover_close_generation,
                    }
                } else {
                    g.overview_request_seq = g.overview_request_seq.wrapping_add(1);
                    let req_seq = g.overview_request_seq;
                    let close_gen = g.popover_close_generation;
                    let poll_id = Self::alloc_id(&mut g);
                    let (done_tx, done_rx) = watch::channel(false);

                    let vm_task = self.clone();
                    let tx_task = done_tx.clone();
                    let handle = tokio::spawn(async move {
                        vm_task
                            .execute_single_poll_cycle(
                                include_tab_details,
                                supersede_in_flight,
                                req_seq,
                                close_gen,
                            )
                            .await;
                        {
                            let mut g = vm_task.inner.state.lock().unwrap();
                            if g.in_flight_poll.as_ref().map(|p| p.id) == Some(poll_id) {
                                g.in_flight_poll = None;
                            }
                        }
                        let _ = tx_task.send(true);
                    });

                    if !*done_rx.borrow() {
                        g.in_flight_poll = Some(InFlightPollEntry {
                            id: poll_id,
                            includes_details: include_tab_details,
                            is_post_write: supersede_in_flight,
                            abort_handle: handle.abort_handle(),
                            done_rx: done_rx.clone(),
                            done_tx,
                        });
                    }
                    PollPlan::WaitNew { rx: done_rx }
                }
            }
        };

        let vm = self.clone();
        async move {
            match plan {
                PollPlan::Skip => {}
                PollPlan::WaitExisting {
                    mut rx,
                    existing_had_details,
                    epoch_at_wait,
                    close_gen_at_wait,
                } => {
                    while !*rx.borrow() {
                        if rx.changed().await.is_err() {
                            break;
                        }
                    }
                    if include_tab_details && !existing_had_details {
                        let details_ctx = {
                            let g = vm.inner.state.lock().unwrap();
                            if g.is_online
                                && !g.is_write_busy
                                && epoch_at_wait == g.session_epoch
                                && close_gen_at_wait == g.popover_close_generation
                            {
                                Some((
                                    g.gateway_ip.clone(),
                                    g.last_raw_stations.clone(),
                                    g.last_user_ip_addr.clone(),
                                    g.snapshot
                                        .as_ref()
                                        .map(|s| s.unread_sms_count)
                                        .unwrap_or(0),
                                ))
                            } else {
                                None
                            }
                        };
                        if let Some((ip, stations, user_ip, unread)) = details_ctx {
                            vm.sync_poll_details(
                                &ip,
                                &stations,
                                &user_ip,
                                unread,
                                true,
                                true,
                                false,
                                epoch_at_wait,
                                close_gen_at_wait,
                            )
                            .await;
                        }
                    }
                }
                PollPlan::WaitNew { mut rx } => {
                    while !*rx.borrow() {
                        if rx.changed().await.is_err() {
                            break;
                        }
                    }
                }
            }
        }
    }

    async fn perform_poll_cycle(&self, include_tab_details: bool, supersede_in_flight: bool) {
        self.start_or_join_poll_cycle(include_tab_details, supersede_in_flight)
            .await;
    }

    async fn execute_single_poll_cycle(
        &self,
        include_tab_details: bool,
        is_post_write: bool,
        req_seq: u64,
        close_gen: u64,
    ) {
        let (epoch, initial_ip, connecting_changed) = {
            let mut g = self.inner.state.lock().unwrap();
            let mut ch = false;
            if !g.is_online && !g.is_connecting {
                g.is_connecting = true;
                ch = true;
            }
            (g.session_epoch, g.gateway_ip.clone(), ch)
        };
        if connecting_changed {
            self.notify_changed();
        }

        match self
            .fetch_overview_with_auto_discovery(&initial_ip, epoch)
            .await
        {
            Ok((resolved_ip, parsed)) => {
                let now = self.now();
                let apply_outcome = {
                    let mut g = self.inner.state.lock().unwrap();
                    if epoch != g.session_epoch
                        || resolved_ip != g.gateway_ip
                        || (!is_post_write && close_gen != g.popover_close_generation)
                        || req_seq <= g.last_applied_overview_seq
                    {
                        if !g.is_popover_open {
                            g.is_connecting = false;
                            g.is_initial_bootstrap_pending = false;
                        }
                        None
                    } else {
                        g.last_applied_overview_seq = req_seq;
                        let mut merged = Self::merge_same_cell_idle_radio(
                            &mut g.last_active_cell_radio,
                            parsed.snapshot.clone(),
                            parsed.radio_cell_identity.as_deref(),
                            now,
                        );
                        if !g.is_popover_open {
                            merged.download_mbps = None;
                            merged.upload_mbps = None;
                        }
                        let is_switching = g.switching_target_sim.is_some();
                        Some((merged, is_switching, g.is_popover_open))
                    }
                };

                let Some((merged_snap, is_switching, _was_open)) = apply_outcome else {
                    self.notify_changed();
                    return;
                };

                self.sync_ledger_device_scope(&merged_snap, &resolved_ip);
                self.inner.ledger_store.ingest_reading(
                    merged_snap.active_sim,
                    &parsed.sim_iccid,
                    &parsed.modem_main_state,
                    is_switching,
                    parsed.rx_bytes,
                    parsed.tx_bytes,
                    parsed.monthly_time_seconds,
                    merged_snap.sim_slot_scheme,
                    now,
                );

                let (still_open_for_bg, run_details, stations_changed) = {
                    let mut g = self.inner.state.lock().unwrap();
                    g.is_connecting = false;
                    g.is_initial_bootstrap_pending = false;
                    g.has_poll_failed_in_current_epoch = false;
                    g.is_foreign_gateway_in_current_epoch = false;
                    g.consecutive_background_failures = 0;
                    g.is_online = true;
                    g.is_on_target_network = true;
                    g.snapshot = Some(merged_snap.clone());
                    if !self.supports_sim_switching_locked(&g) && g.selected_tab == MainTab::Sim {
                        g.selected_tab = MainTab::Overview;
                    }
                    let st_changed = g.last_raw_stations != parsed.raw_stations
                        || g.last_user_ip_addr != parsed.user_ip_addr;
                    g.last_raw_stations = parsed.raw_stations.clone();
                    g.last_user_ip_addr = parsed.user_ip_addr.clone();
                    (
                        g.is_popover_open,
                        close_gen == g.popover_close_generation,
                        st_changed,
                    )
                };

                // Cache snapshot & hardware-supported SIM slots (coalesced >=60s for volatile telemetry to avoid 2.5s disk write amplification).
                self.persist_snapshot_metadata_and_cache(
                    &merged_snap,
                    &resolved_ip,
                    true,
                    !still_open_for_bg,
                );

                if !still_open_for_bg {
                    self.inner.ledger_store.flush_if_needed(now);
                    self.reconcile_background_sampling_schedule(false);
                }
                self.notify_changed();

                if run_details {
                    self.sync_poll_details(
                        &resolved_ip,
                        &parsed.raw_stations,
                        &parsed.user_ip_addr,
                        merged_snap.unread_sms_count,
                        include_tab_details,
                        stations_changed,
                        is_post_write,
                        epoch,
                        close_gen,
                    )
                    .await;
                }
            }
            Err(RouterClientError::Cancelled) => {
                let mut g = self.inner.state.lock().unwrap();
                if !g.is_popover_open {
                    g.is_connecting = false;
                    g.is_initial_bootstrap_pending = false;
                }
                drop(g);
                self.notify_changed();
            }
            Err(err) => {
                let mut disarm = false;
                {
                    let mut g = self.inner.state.lock().unwrap();
                    if epoch != g.session_epoch
                        || (!is_post_write && close_gen != g.popover_close_generation)
                        || req_seq <= g.last_applied_overview_seq
                    {
                        if !g.is_popover_open {
                            g.is_connecting = false;
                            g.is_initial_bootstrap_pending = false;
                        }
                    } else {
                        g.is_connecting = false;
                        g.is_initial_bootstrap_pending = false;
                        if g.switching_target_sim.is_none() {
                            g.has_poll_failed_in_current_epoch = true;
                            g.is_online = false;
                            g.last_active_cell_radio = None;
                            if err.is_foreign_gateway_error() {
                                g.is_foreign_gateway_in_current_epoch = true;
                                disarm = true;
                            }
                        }
                    }
                }
                if disarm {
                    self.disarm_background_sampling(false);
                }
                self.notify_changed();
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn sync_poll_details(
        &self,
        ip: &str,
        raw_stations: &[RawStationEntry],
        user_ip_addr: &str,
        unread_sms_count: usize,
        include_tab_details: bool,
        stations_changed: bool,
        is_post_write: bool,
        epoch: u64,
        close_gen: u64,
    ) {
        let (fetch_devs, is_mu3353_without_inline_stations, selected_tab, has_cached_devices) = {
            let g = self.inner.state.lock().unwrap();
            let is_mu3353 = g
                .snapshot
                .as_ref()
                .is_some_and(Self::is_mu3353_snapshot);
            let is_mu3353_read_locked = is_mu3353
                && g.snapshot
                    .as_ref()
                    .and_then(|s| s.read_auth_error_message.as_deref())
                    .is_some_and(|m| !m.is_empty());
            if epoch != g.session_epoch
                || close_gen != g.popover_close_generation
                || (!is_post_write && g.is_write_busy)
                || g.snapshot
                    .as_ref()
                    .is_some_and(|s| s.is_locked_awaiting_read_password)
                || is_mu3353_read_locked
            {
                return;
            }
            let mu3353_no_inline = is_mu3353 && raw_stations.is_empty();
            let fetch_devs = g.selected_tab == MainTab::Devices
                || (include_tab_details && (g.online_devices.is_empty() || mu3353_no_inline));
            (
                fetch_devs,
                mu3353_no_inline,
                g.selected_tab,
                !g.online_devices.is_empty(),
            )
        };

        let mut any_changed = false;
        if fetch_devs {
            let local_id = self.inner.route_monitor.active_local_identity();
            if let Ok(dev_res) = self
                .inner
                .router_client
                .fetch_devices_and_acl(ip, raw_stations, user_ip_addr, &local_id)
                .await
            {
                let mut g = self.inner.state.lock().unwrap();
                if epoch == g.session_epoch && close_gen == g.popover_close_generation {
                    let new_acl_mode = if dev_res.acl.acl_mode.is_empty() {
                        "2".to_string()
                    } else {
                        dev_res.acl.acl_mode
                    };
                    if g.online_devices != dev_res.online
                        || g.blocked_devices != dev_res.blocked
                        || g.acl_mode != new_acl_mode
                    {
                        g.online_devices = dev_res.online;
                        g.blocked_devices = dev_res.blocked;
                        g.acl_mode = new_acl_mode;
                        any_changed = true;
                    }
                }
            }
        } else if !is_mu3353_without_inline_stations && (stations_changed || !has_cached_devices) {
            let local_id = self.inner.route_monitor.active_local_identity();
            let mut g = self.inner.state.lock().unwrap();
            if epoch == g.session_epoch && close_gen == g.popover_close_generation {
                let active_blocked: HashSet<String> = if g.acl_mode == "2" {
                    g.blocked_devices.iter().map(|b| b.wire_mac.clone()).collect()
                } else {
                    HashSet::new()
                };
                let overrides: HashMap<String, String> = g
                    .online_devices
                    .iter()
                    .map(|d| (d.wire_mac.clone(), d.name.clone()))
                    .collect();
                let new_online: Vec<ConnectedDevice> = TelemetryParser::parse_connected_devices(
                    raw_stations,
                    &overrides,
                    user_ip_addr,
                    &local_id.ipv4_addresses,
                    &local_id.mac_addresses_lower,
                )
                .into_iter()
                .filter(|d| d.is_self || !active_blocked.contains(&d.wire_mac))
                .collect();
                if g.online_devices != new_online {
                    g.online_devices = new_online;
                    any_changed = true;
                }
            }
        }

        let need_sms = {
            let g = self.inner.state.lock().unwrap();
            if epoch != g.session_epoch || close_gen != g.popover_close_generation {
                return;
            }
            let local_unread = g
                .sms_items
                .iter()
                .filter(|s| s.tag == SmsTag::Unread)
                .count();
            let sms_needs_sync = (g.sms_items.is_empty() && unread_sms_count > 0)
                || (!g.sms_items.is_empty() && local_unread != unread_sms_count)
                || (g.last_synced_sms_epoch != Some(epoch));
            selected_tab == MainTab::Sms || (include_tab_details && sms_needs_sync)
        };

        if need_sms {
            let now = self.now();
            let tz = self.inner.ledger_store.time_zone();
            if let Ok(sms_res) = self
                .inner
                .router_client
                .fetch_sms_and_capacity(ip, now, tz)
                .await
            {
                let mut g = self.inner.state.lock().unwrap();
                if epoch == g.session_epoch && close_gen == g.popover_close_generation {
                    g.last_synced_sms_epoch = Some(epoch);
                    if g.sms_items != sms_res.items
                        || g.sms_used_count != sms_res.used
                        || g.sms_total_capacity != sms_res.total
                    {
                        g.sms_items = sms_res.items;
                        g.sms_used_count = sms_res.used;
                        g.sms_total_capacity = sms_res.total;
                        any_changed = true;
                    }
                }
            }
        }
        if any_changed {
            self.notify_changed();
        }
    }

    async fn fetch_overview_with_auto_discovery(
        &self,
        initial_ip: &str,
        epoch: u64,
    ) -> Result<(String, ParsedOverviewResult), RouterClientError> {
        let is_pinned = self
            .inner
            .prefs
            .get_bool(pref_keys::GATEWAY_MANUALLY_PINNED)
            .unwrap_or(false);
        let skip_discovery = {
            let g = self.inner.state.lock().unwrap();
            is_pinned || g.switching_target_sim.is_some() || g.is_write_busy
        };
        if skip_discovery {
            let res = self.inner.router_client.fetch_overview(initial_ip, true).await?;
            return Ok((initial_ip.to_string(), res));
        }

        let active_routers: Vec<String> = self
            .inner
            .route_monitor
            .active_router_ips()
            .into_iter()
            .filter(|r| r != initial_ip)
            .collect();

        let candidates: Vec<String> = if active_routers.is_empty() {
            vec![initial_ip.to_string()]
        } else if self.inner.route_monitor.check_reachable(initial_ip) {
            let mut v = vec![initial_ip.to_string()];
            v.extend(active_routers);
            v
        } else {
            let mut v = active_routers;
            v.push(initial_ip.to_string());
            v
        };

        let mut last_error: Option<RouterClientError> = None;
        for candidate in candidates {
            if self.inner.state.lock().unwrap().session_epoch != epoch {
                return Err(RouterClientError::Cancelled);
            }
            match self.inner.router_client.fetch_overview(&candidate, true).await {
                Ok(res) => {
                    let adopted = {
                        let mut g = self.inner.state.lock().unwrap();
                        if candidate != g.gateway_ip && g.session_epoch == epoch {
                            Self::reset_gateway_runtime_state_locked(&mut g);
                            g.gateway_ip = candidate.clone();
                            true
                        } else {
                            false
                        }
                    };
                    if adopted {
                        self.inner
                            .ledger_store
                            .set_active_device_scope(None, false);
                        self.inner
                            .router_client
                            .reset_session_preserving_ip(Some(&candidate));
                        self.inner
                            .prefs
                            .set_string(pref_keys::GATEWAY_IP, &candidate);
                        let reach = self.inner.route_monitor.check_reachable(&candidate);
                        self.inner.state.lock().unwrap().is_on_target_network = reach;
                    }
                    return Ok((candidate, res));
                }
                Err(RouterClientError::Cancelled) => return Err(RouterClientError::Cancelled),
                Err(err) => {
                    last_error = Some(err);
                }
            }
        }

        Err(last_error
            .unwrap_or_else(|| RouterClientError::NetworkFailure(format!("无法连接 {initial_ip}"))))
    }

    fn reset_gateway_runtime_state_locked(g: &mut ViewModelState) {
        g.is_online = false;
        g.is_connecting = false;
        g.is_initial_bootstrap_pending = false;
        g.has_poll_failed_in_current_epoch = false;
        g.is_foreign_gateway_in_current_epoch = false;
        g.consecutive_background_failures = 0;
        g.snapshot = None;
        g.online_devices.clear();
        g.blocked_devices.clear();
        g.acl_mode = "2".to_string();
        g.sms_items.clear();
        g.sms_used_count = 0;
        g.sms_total_capacity = 150;
        g.last_synced_sms_epoch = None;
        g.last_raw_stations.clear();
        g.last_user_ip_addr.clear();
        g.last_active_cell_radio = None;
        g.last_device_scope_context = None;
    }

    // MARK: - Same-Cell RRC-Idle Carry-Forward

    fn split_band_summary(summary: &str) -> (Option<String>, Option<String>) {
        if summary.is_empty() || summary == "—" {
            return (None, None);
        }
        let parts: Vec<&str> = summary.split(" · ").collect();
        if parts.len() == 2 {
            (Some(parts[0].to_string()), Some(parts[1].to_string()))
        } else {
            (Some(summary.to_string()), None)
        }
    }

    fn base_anchor_band_combo(
        band_token: Option<&str>,
        primary_band: Option<&str>,
    ) -> Option<String> {
        let Some(token) = band_token.filter(|s| !s.is_empty()) else {
            return primary_band.map(str::to_string);
        };
        let parts: Vec<&str> = token.split('+').collect();
        let first_lte = parts.iter().copied().find(|p| p.starts_with('B'));
        let first_nr = parts.iter().copied().find(|p| p.starts_with('N'));
        match (first_lte, first_nr) {
            (Some(lte), Some(nr)) => Some(format!("{lte}+{nr}")),
            (Some(lte), None) => Some(lte.to_string()),
            (None, Some(nr)) => Some(nr.to_string()),
            (None, None) => primary_band.or(Some(token)).map(str::to_string),
        }
    }

    fn merge_same_cell_idle_radio(
        slot: &mut Option<ActiveCellRadioCache>,
        incoming: OverviewSnapshot,
        cell_identity: Option<&str>,
        now: SystemTime,
    ) -> OverviewSnapshot {
        let Some(identity) = cell_identity.filter(|_| incoming.network_badge != "无服务") else {
            *slot = None;
            return incoming;
        };

        let (in_band, in_bw) = Self::split_band_summary(&incoming.band_summary);
        let mut merged = incoming.clone();

        if let Some(cache) = slot.as_ref().filter(|c| c.identity == identity).cloned() {
            if merged.primary_band.is_none() {
                merged.primary_band = cache.primary_band.clone();
            }
            if in_band.is_none() {
                if let Some(ref fb_band) = cache.fallback_band_token {
                    if let Some(ref bw) = cache.bandwidth_token {
                        merged.band_summary = format!("{fb_band} · {bw}");
                    } else {
                        merged.band_summary = fb_band.clone();
                    }
                }
            } else if let (Some(ref live_band), None, Some(ref bw)) =
                (&in_band, &in_bw, &cache.bandwidth_token)
            {
                merged.band_summary = format!("{live_band} · {bw}");
            }

            if merged.pci_text == "PCI —" && cache.pci_text != "PCI —" {
                merged.pci_text = cache.pci_text.clone();
            }
            if merged.qci_label.is_none() {
                if let Some(ref qci) = cache.qci_label {
                    merged.qci_label = Some(qci.clone());
                }
            }
            if let Some(mod_at) = cache.modulation_captured_at {
                if time_interval_since(now, mod_at) <= 60.0 {
                    if merged.compact_modulation_text.is_none() {
                        if let Some(ref cm) = cache.compact_modulation_text {
                            merged.compact_modulation_text = Some(cm.clone());
                        }
                    }
                    if merged.modulation_summary == "调制 —"
                        || merged.modulation_summary.is_empty()
                    {
                        if let Some(ref ms) = cache.modulation_summary {
                            merged.modulation_summary = ms.clone();
                        }
                    }
                }
            }
            if merged.sinr.is_none() {
                if let (Some(cached_sinr), Some(cap_at)) = (cache.sinr, cache.sinr_captured_at) {
                    if time_interval_since(now, cap_at) <= 60.0 {
                        let drift_ok = match (merged.rsrp, cache.sinr_rsrp_at_capture) {
                            (Some(cur_r), Some(prev_r)) => (cur_r - prev_r).abs() <= 10.0,
                            _ => true,
                        };
                        if drift_ok {
                            merged.sinr = Some(cached_sinr);
                            merged.sinr_grade = cache.sinr_grade;
                        }
                    }
                }
            }
            if merged.rsrq.is_none() {
                if let (Some(cached_rsrq), Some(cap_at)) = (cache.rsrq, cache.rsrq_captured_at) {
                    if time_interval_since(now, cap_at) <= 60.0 {
                        let drift_ok = match (merged.rsrp, cache.rsrq_rsrp_at_capture) {
                            (Some(cur_r), Some(prev_r)) => (cur_r - prev_r).abs() <= 10.0,
                            _ => true,
                        };
                        if drift_ok {
                            merged.rsrq = Some(cached_rsrq);
                            merged.rsrq_grade = cache.rsrq_grade;
                        }
                    }
                }
            }

            let mut updated = cache.clone();
            if let Some(ref live_primary) = incoming.primary_band {
                updated.primary_band = Some(live_primary.clone());
            }
            if let Some(anchor_combo) = Self::base_anchor_band_combo(
                in_band.as_deref(),
                incoming.primary_band.as_deref(),
            ) {
                if incoming.network_badge == "5G NSA"
                    && !anchor_combo.contains('+')
                    && cache
                        .fallback_band_token
                        .as_deref()
                        .is_some_and(|p| p.contains('+'))
                {
                    let prev_combo = cache.fallback_band_token.clone().unwrap();
                    updated.fallback_band_token = Some(prev_combo.clone());
                    if let Some(ref prev_primary) = cache.primary_band {
                        if prev_primary.starts_with('N') {
                            updated.primary_band = Some(prev_primary.clone());
                            merged.primary_band = Some(prev_primary.clone());
                        }
                    }
                    if in_bw.is_none() {
                        if let Some(ref bw) = cache.bandwidth_token {
                            merged.band_summary = format!("{prev_combo} · {bw}");
                        } else {
                            merged.band_summary = prev_combo;
                        }
                    }
                } else {
                    updated.fallback_band_token = Some(anchor_combo);
                }
            }
            if let Some(live_bw) = in_bw {
                updated.bandwidth_token = Some(live_bw);
            }
            if incoming.pci_text != "PCI —" {
                updated.pci_text = incoming.pci_text.clone();
            }
            if let Some(qci) = incoming.qci_label {
                updated.qci_label = Some(qci);
            }
            if let Some(cm) = incoming.compact_modulation_text {
                updated.compact_modulation_text = Some(cm);
                updated.modulation_summary = Some(incoming.modulation_summary);
                updated.modulation_captured_at = Some(now);
            }
            if let Some(s) = incoming.sinr {
                updated.sinr = Some(s);
                updated.sinr_grade = incoming.sinr_grade;
                updated.sinr_rsrp_at_capture = incoming.rsrp;
                updated.sinr_captured_at = Some(now);
            }
            if let Some(q) = incoming.rsrq {
                updated.rsrq = Some(q);
                updated.rsrq_grade = incoming.rsrq_grade;
                updated.rsrq_rsrp_at_capture = incoming.rsrp;
                updated.rsrq_captured_at = Some(now);
            }
            *slot = Some(updated);
        } else {
            let has_mod = incoming.compact_modulation_text.is_some();
            let has_sinr = incoming.sinr.is_some();
            let has_rsrq = incoming.rsrq.is_some();
            *slot = Some(ActiveCellRadioCache {
                identity: identity.to_string(),
                primary_band: incoming.primary_band.clone(),
                fallback_band_token: Self::base_anchor_band_combo(
                    in_band.as_deref(),
                    incoming.primary_band.as_deref(),
                ),
                bandwidth_token: in_bw,
                pci_text: incoming.pci_text,
                qci_label: incoming.qci_label,
                modulation_summary: if has_mod {
                    Some(incoming.modulation_summary)
                } else {
                    None
                },
                compact_modulation_text: incoming.compact_modulation_text,
                modulation_captured_at: if has_mod { Some(now) } else { None },
                sinr: incoming.sinr,
                sinr_grade: incoming.sinr_grade,
                sinr_rsrp_at_capture: if has_sinr { incoming.rsrp } else { None },
                sinr_captured_at: if has_sinr { Some(now) } else { None },
                rsrq: incoming.rsrq,
                rsrq_grade: incoming.rsrq_grade,
                rsrq_rsrp_at_capture: if has_rsrq { incoming.rsrp } else { None },
                rsrq_captured_at: if has_rsrq { Some(now) } else { None },
            });
        }

        merged
    }

    async fn refresh_active_tab_details(&self) {
        let (tid, ip, epoch, close_gen, tab, stations, user_ip) = {
            let mut g = self.inner.state.lock().unwrap();
            let is_mu3353_read_locked = g
                .snapshot
                .as_ref()
                .is_some_and(Self::is_mu3353_snapshot)
                && g.snapshot
                    .as_ref()
                    .and_then(|s| s.read_auth_error_message.as_deref())
                    .is_some_and(|m| !m.is_empty());
            if !g.is_online
                || g.is_write_busy
                || g.snapshot
                    .as_ref()
                    .is_some_and(|s| s.is_locked_awaiting_read_password)
                || is_mu3353_read_locked
            {
                return;
            }
            if let Some((_, ah)) = g.active_tab_detail_abort.take() {
                ah.abort();
            }
            let tid = Self::alloc_id(&mut g);
            (
                tid,
                g.gateway_ip.clone(),
                g.session_epoch,
                g.popover_close_generation,
                g.selected_tab,
                g.last_raw_stations.clone(),
                g.last_user_ip_addr.clone(),
            )
        };

        let vm = self.clone();
        let handle = tokio::spawn(async move {
            match tab {
                MainTab::Devices => {
                    let local_id = vm.inner.route_monitor.active_local_identity();
                    if let Ok(res) = vm
                        .inner
                        .router_client
                        .fetch_devices_and_acl(&ip, &stations, &user_ip, &local_id)
                        .await
                    {
                        let mut g = vm.inner.state.lock().unwrap();
                        if g.is_online
                            && epoch == g.session_epoch
                            && close_gen == g.popover_close_generation
                        {
                            g.online_devices = res.online;
                            g.blocked_devices = res.blocked;
                            g.acl_mode = if res.acl.acl_mode.is_empty() {
                                "2".to_string()
                            } else {
                                res.acl.acl_mode
                            };
                        }
                    }
                }
                MainTab::Sms => {
                    let now = vm.now();
                    let tz = vm.inner.ledger_store.time_zone();
                    if let Ok(res) = vm
                        .inner
                        .router_client
                        .fetch_sms_and_capacity(&ip, now, tz)
                        .await
                    {
                        let mut g = vm.inner.state.lock().unwrap();
                        if g.is_online
                            && epoch == g.session_epoch
                            && close_gen == g.popover_close_generation
                        {
                            g.last_synced_sms_epoch = Some(epoch);
                            g.sms_items = res.items;
                            g.sms_used_count = res.used;
                            g.sms_total_capacity = res.total;
                        }
                    }
                }
                MainTab::Overview | MainTab::Sim => {}
            }
            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.active_tab_detail_abort.as_ref().map(|(id, _)| *id) == Some(tid) {
                    g.active_tab_detail_abort = None;
                }
            }
            vm.notify_changed();
        });

        let ah = handle.abort_handle();
        {
            let mut g = self.inner.state.lock().unwrap();
            if g.active_tab_detail_abort.is_none() {
                g.active_tab_detail_abort = Some((tid, ah));
            } else {
                handle.abort();
                return;
            }
        }
        let _ = handle.await;
    }

    // MARK: - Toast, Appearance & Preferences

    pub fn open_web_admin(&self) {
        let ip = self.gateway_ip();
        if !GatewayIPValidator::is_valid_rfc1918(&ip) {
            self.show_toast("当前网关地址无效", false, None);
            return;
        }
        self.inner
            .platform_hooks
            .open_external_url(&format!("http://{ip}"));
    }

    pub fn show_toast(
        &self,
        message: impl Into<String>,
        open_settings_action: bool,
        duration_seconds: Option<f64>,
    ) {
        let msg = message.into();
        let seconds = duration_seconds
            .unwrap_or(if open_settings_action {
                Self::ACTION_TOAST_DURATION
            } else {
                Self::DEFAULT_TOAST_DURATION
            })
            .max(1.0);

        let tid = {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.toast_dismiss_abort.take() {
                ah.abort();
            }
            g.toast_shows_open_settings = open_settings_action;
            g.toast_text = Some(msg);
            g.last_toast_duration_seconds = seconds;
            Self::alloc_id(&mut g)
        };
        self.notify_changed();

        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs_f64(seconds)).await;
            let Some(vm) = Self::from_weak(&weak) else {
                return;
            };
            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.toast_dismiss_abort.as_ref().map(|(id, _)| *id) == Some(tid) {
                    g.toast_dismiss_abort = None;
                    g.toast_text = None;
                    g.toast_shows_open_settings = false;
                }
            }
            vm.notify_changed();
        });

        let mut g = self.inner.state.lock().unwrap();
        if g.toast_text.is_some() && g.toast_dismiss_abort.is_none() {
            g.toast_dismiss_abort = Some((tid, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    pub fn clear_toast(&self) {
        let mut g = self.inner.state.lock().unwrap();
        if let Some((_, ah)) = g.toast_dismiss_abort.take() {
            ah.abort();
        }
        g.toast_text = None;
        g.toast_shows_open_settings = false;
        drop(g);
        self.notify_changed();
    }

    pub fn clear_connection_feedback(&self) {
        let mut g = self.inner.state.lock().unwrap();
        g.connection_feedback_text = None;
        g.connection_feedback_is_error = false;
        drop(g);
        self.notify_changed();
    }

    pub fn set_appearance(&self, mode: AppAppearance) {
        self.inner.state.lock().unwrap().appearance = mode;
        self.inner
            .prefs
            .set_string(pref_keys::APPEARANCE, mode.raw_value());
        self.notify_changed();
    }

    pub fn select_preset_accent(&self, accent: PresetAccent) {
        {
            let mut g = self.inner.state.lock().unwrap();
            g.preset_accent = accent;
            g.custom_accent_hex = None;
        }
        self.inner
            .prefs
            .set_string(pref_keys::PRESET_ACCENT, accent.raw_value());
        self.inner.prefs.remove(pref_keys::CUSTOM_ACCENT_HEX);
        self.notify_changed();
    }

    pub fn select_custom_accent(&self, hex: &str) {
        let cleaned = hex.trim();
        if cleaned.is_empty() {
            return;
        }
        let upper = cleaned.to_uppercase();
        let formatted = if upper.starts_with('#') {
            upper
        } else {
            format!("#{upper}")
        };
        self.inner.state.lock().unwrap().custom_accent_hex = Some(formatted.clone());
        self.inner
            .prefs
            .set_string(pref_keys::CUSTOM_ACCENT_HEX, &formatted);
        self.notify_changed();
    }

    pub fn sync_launch_at_login_from_system(&self) {
        let st = self.inner.login_items.status();
        let changed = {
            let mut g = self.inner.state.lock().unwrap();
            let prev_login = g.launch_at_login;
            let prev_approval = g.needs_login_item_approval;
            match st {
                LoginItemStatus::Enabled => {
                    g.needs_login_item_approval = false;
                    g.launch_at_login = true;
                }
                LoginItemStatus::NotRegistered => {
                    g.needs_login_item_approval = false;
                    g.launch_at_login = false;
                }
                LoginItemStatus::RequiresApproval => {
                    g.launch_at_login = false;
                }
                LoginItemStatus::NotFound => {}
            }
            g.launch_at_login != prev_login || g.needs_login_item_approval != prev_approval
        };
        if changed {
            self.notify_changed();
        }
    }

    pub fn set_launch_at_login(&self, enabled: bool) -> bool {
        if enabled {
            if self.inner.login_items.is_translocated_or_read_only_volume() {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    g.launch_at_login = false;
                    g.launch_at_login_sync_revision =
                        g.launch_at_login_sync_revision.wrapping_add(1);
                }
                self.show_toast("请先完成正常安装后再开启开机自启", false, None);
                return false;
            }

            let mut reg_error: Option<LoginItemError> = None;
            if self.inner.login_items.status() != LoginItemStatus::Enabled {
                if let Err(err) = self.inner.login_items.register() {
                    if err.code == 12 && self.inner.login_items.status() != LoginItemStatus::Enabled
                    {
                        let _ = self.inner.login_items.unregister();
                        if let Err(retry_err) = self.inner.login_items.register() {
                            reg_error = Some(retry_err);
                        }
                    } else {
                        reg_error = Some(err);
                    }
                }
            }

            let post_status = self.inner.login_items.status();
            if post_status == LoginItemStatus::Enabled
                || (post_status == LoginItemStatus::NotFound && reg_error.is_none())
            {
                let mut g = self.inner.state.lock().unwrap();
                g.needs_login_item_approval = false;
                g.launch_at_login = true;
                drop(g);
                self.notify_changed();
                true
            } else {
                let toast_msg = {
                    let mut g = self.inner.state.lock().unwrap();
                    g.launch_at_login = false;
                    g.launch_at_login_sync_revision =
                        g.launch_at_login_sync_revision.wrapping_add(1);
                    if post_status == LoginItemStatus::RequiresApproval
                        || reg_error.as_ref().is_some_and(|e| e.code == 11)
                    {
                        g.needs_login_item_approval = true;
                        None
                    } else {
                        g.needs_login_item_approval = false;
                        let detail = reg_error
                            .as_ref()
                            .map(|e| e.message.as_str())
                            .unwrap_or("系统未允许注册开机启动项");
                        Some(format!("无法开启登录时自动启动：{detail}"))
                    }
                };
                if let Some(msg) = toast_msg {
                    self.show_toast(msg, false, None);
                } else {
                    self.notify_changed();
                }
                false
            }
        } else {
            let _ = self.inner.login_items.unregister();
            if self.inner.login_items.status() != LoginItemStatus::Enabled {
                let mut g = self.inner.state.lock().unwrap();
                g.launch_at_login = false;
                g.needs_login_item_approval = false;
                drop(g);
                self.notify_changed();
                true
            } else {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    g.launch_at_login = true;
                    g.launch_at_login_sync_revision =
                        g.launch_at_login_sync_revision.wrapping_add(1);
                }
                self.show_toast("无法取消开机登录项，请在系统设置中移除", false, None);
                false
            }
        }
    }

    pub fn dismiss_login_item_approval_banner(&self) {
        self.inner.state.lock().unwrap().needs_login_item_approval = false;
        if self.inner.login_items.status() == LoginItemStatus::RequiresApproval {
            let _ = self.inner.login_items.unregister();
        }
        self.notify_changed();
    }

    pub fn set_auto_hide(&self, enabled: bool) {
        if enabled {
            let ip = self.gateway_ip();
            let reachable = self.inner.route_monitor.check_reachable(&ip);
            {
                let mut g = self.inner.state.lock().unwrap();
                g.auto_hide_when_disconnected = true;
                g.is_on_target_network = reachable;
            }
            self.inner.prefs.set_bool(pref_keys::AUTO_HIDE, true);
            if !reachable {
                self.show_toast("当前未连接设备，关闭面板后图标将自动隐藏", false, None);
            } else {
                self.notify_changed();
            }
        } else {
            self.cancel_grace_period();
            self.inner.state.lock().unwrap().auto_hide_when_disconnected = false;
            self.inner.prefs.set_bool(pref_keys::AUTO_HIDE, false);
            self.notify_changed();
        }
    }

    pub fn open_login_items_system_settings(&self) {
        self.inner.login_items.open_system_settings_login_items();
    }

    pub fn set_allow_unverified_zte_writes(&self, enabled: bool) {
        self.inner.state.lock().unwrap().allow_unverified_zte_writes = enabled;
        self.inner
            .prefs
            .set_bool(pref_keys::ALLOW_UNVERIFIED_WRITES, enabled);
        self.notify_changed();
    }

    pub async fn copy_diagnostic_snapshot(&self) {
        {
            let mut g = self.inner.state.lock().unwrap();
            if g.is_exporting_diagnostic {
                return;
            }
            g.is_exporting_diagnostic = true;
        }
        self.notify_changed();

        let ip = self.gateway_ip();
        let res = self
            .inner
            .router_client
            .fetch_redacted_diagnostic_json(&ip)
            .await;

        self.inner.state.lock().unwrap().is_exporting_diagnostic = false;
        match res {
            Ok(json) => {
                self.inner.platform_hooks.copy_to_clipboard(&json);
                self.show_toast("已复制脱敏适配快照到剪贴板", false, None);
            }
            Err(err) => {
                self.show_toast(format!("复制快照失败：{err}"), false, None);
            }
        }
    }

    // MARK: - Quota & Traffic Ledger

    pub fn preferred_quota_sim(&self) -> SimCardOption {
        let (cards, scheme, active) = {
            let g = self.inner.state.lock().unwrap();
            (
                self.supported_cards_locked(&g),
                self.current_sim_slot_scheme_locked(&g),
                g.snapshot.as_ref().and_then(|s| s.active_sim),
            )
        };
        if let Some(act) = active.filter(|a| cards.contains(a)) {
            return act;
        }
        if let Some(rec) = self
            .inner
            .ledger_store
            .recorded_last_active_sim()
            .filter(|r| cards.contains(r))
        {
            return rec;
        }
        if let Some(with_rec) = cards
            .iter()
            .copied()
            .find(|&c| self.inner.ledger_store.has_record(c, scheme))
        {
            return with_rec;
        }
        if cards.contains(&SimCardOption::Sim2) {
            SimCardOption::Sim2
        } else {
            cards.first().copied().unwrap_or(SimCardOption::Sim2)
        }
    }

    fn valid_online_raw_bytes(&self, card: SimCardOption) -> Option<u64> {
        let g = self.inner.state.lock().unwrap();
        if !g.is_online {
            return None;
        }
        let snap = g.snapshot.as_ref()?;
        if snap.active_sim != Some(card) || snap.has_valid_device_raw_bytes == Some(false) {
            return None;
        }
        Some(snap.device_raw_used_bytes)
    }

    pub fn traffic_summary(&self, card: Option<SimCardOption>) -> SimTrafficSummary {
        let target = card.unwrap_or_else(|| self.preferred_quota_sim());
        let live_raw = self.valid_online_raw_bytes(target);
        let scheme = self.current_sim_slot_scheme();
        self.inner
            .ledger_store
            .summary(Some(target), scheme, live_raw, self.now())
    }

    pub fn total_today_traffic_used_gb(&self) -> f64 {
        let (cards, scheme) = {
            let g = self.inner.state.lock().unwrap();
            (
                self.supported_cards_locked(&g),
                self.current_sim_slot_scheme_locked(&g),
            )
        };
        self.inner
            .ledger_store
            .total_today_used_gb(&cards, scheme, self.now())
    }

    pub fn total_traffic_used_gb(&self) -> f64 {
        let (cards, scheme) = {
            let g = self.inner.state.lock().unwrap();
            (
                self.supported_cards_locked(&g),
                self.current_sim_slot_scheme_locked(&g),
            )
        };
        self.inner
            .ledger_store
            .total_current_month_used_gb(&cards, scheme, self.now())
    }

    pub fn save_local_quota(&self, card: SimCardOption, quota_gb: f64, reset_day: i32) {
        let clamped_day = reset_day.clamp(1, 28);
        let clamped_quota = if quota_gb.is_finite() {
            quota_gb.clamp(0.0, TrafficLedgerStore::MAX_SUPPORTED_GB)
        } else {
            0.0
        };
        let clean_quota = (clamped_quota * 10.0).round() / 10.0;
        let scheme = self.current_sim_slot_scheme();
        let title = card.short_title_for(scheme);
        self.inner
            .ledger_store
            .save_quota(card, scheme, clean_quota, clamped_day, self.now());

        if clean_quota > 0.0 {
            let q_text = if (clean_quota.round() - clean_quota).abs() < 0.001 {
                format!("{clean_quota:.0}")
            } else {
                format!("{clean_quota:.1}")
            };
            self.show_toast(
                format!("已保存 {title} 套餐：{q_text} GB，每月 {clamped_day} 日清零"),
                false,
                None,
            );
        } else {
            self.show_toast(
                format!("已将 {title} 设为不限套餐（每月 {clamped_day} 日清零）"),
                false,
                None,
            );
        }
    }

    pub fn calibrate_local_usage(&self, card: SimCardOption, used_gb: f64) {
        let clean_used = if used_gb.is_finite() {
            used_gb.clamp(0.0, TrafficLedgerStore::MAX_SUPPORTED_GB)
        } else {
            0.0
        };
        let (is_active, scheme) = {
            let g = self.inner.state.lock().unwrap();
            (
                g.is_online && g.snapshot.as_ref().and_then(|s| s.active_sim) == Some(card),
                self.current_sim_slot_scheme_locked(&g),
            )
        };
        let title = card.short_title_for(scheme);
        let live_raw = self.valid_online_raw_bytes(card);
        let now = self.now();
        self.inner.ledger_store.calibrate_usage(
            card,
            scheme,
            clean_used,
            live_raw,
            is_active,
            now,
        );
        let updated = self
            .inner
            .ledger_store
            .summary(Some(card), scheme, None, now);
        self.show_toast(
            format!(
                "已将 {title} {}校准为 {clean_used:.2} GB",
                updated.cycle_used_label()
            ),
            false,
            None,
        );
    }

    pub fn reset_local_usage(&self, card: SimCardOption) {
        let (is_active, scheme) = {
            let g = self.inner.state.lock().unwrap();
            (
                g.is_online && g.snapshot.as_ref().and_then(|s| s.active_sim) == Some(card),
                self.current_sim_slot_scheme_locked(&g),
            )
        };
        let title = card.short_title_for(scheme);
        let live_raw = self.valid_online_raw_bytes(card);
        self.inner
            .ledger_store
            .reset_usage(card, scheme, live_raw, is_active, self.now());
        self.show_toast(format!("已归零 {title} 本地流量统计"), false, None);
    }

    pub fn dismiss_traffic_gap_warning(&self, card: SimCardOption) {
        let scheme = {
            let g = self.inner.state.lock().unwrap();
            self.current_sim_slot_scheme_locked(&g)
        };
        let title = card.short_title_for(scheme);
        self.inner
            .ledger_store
            .dismiss_gap_warning(card, scheme, self.now());
        self.show_toast(format!("已忽略 {title} 本账期漏记提示"), false, None);
    }

    // MARK: - Connection & OTA Guard

    pub fn has_saved_password(&self, ip: &str) -> bool {
        let trimmed = ip.trim();
        if !GatewayIPValidator::is_valid_rfc1918(trimmed) {
            return false;
        }
        self.inner.credentials.has_password(trimmed)
    }

    fn strip_password_newlines(raw: &str) -> &str {
        raw.trim_matches(|c: char| {
            matches!(
                c,
                '\r' | '\n' | '\u{000B}' | '\u{000C}' | '\u{0085}' | '\u{2028}' | '\u{2029}'
            )
        })
    }

    pub async fn save_and_test_connection(
        &self,
        gateway_ip_raw: &str,
        password: Option<&str>,
    ) -> bool {
        let trimmed_ip = gateway_ip_raw.trim();
        {
            let mut g = self.inner.state.lock().unwrap();
            if g.is_write_busy {
                g.connection_feedback_is_error = true;
                g.connection_feedback_text = Some("正在执行操作，请稍候再试".to_string());
                drop(g);
                self.notify_changed();
                return false;
            }
            if !GatewayIPValidator::is_valid_rfc1918(trimmed_ip) {
                g.connection_feedback_is_error = true;
                g.connection_feedback_text = Some(RouterClientError::InvalidGatewayIP.to_string());
                drop(g);
                self.notify_changed();
                return false;
            }
            g.is_write_busy = true;
        }
        self.cancel_active_background_sample_requests();
        self.extend_grace_period(30.0);
        self.notify_changed();

        struct BusyResetGuard {
            vm: MiFiViewModel,
        }
        impl Drop for BusyResetGuard {
            fn drop(&mut self) {
                self.vm.inner.state.lock().unwrap().is_write_busy = false;
                self.vm.extend_grace_period(15.0);
                self.vm.notify_changed();
            }
        }
        let _busy_guard = BusyResetGuard { vm: self.clone() };

        // Preserve leading/trailing spaces in passwords; only strip newline characters!
        let cleaned_pwd = password.map(Self::strip_password_newlines);
        let has_new_pwd = cleaned_pwd.is_some_and(|p| !p.is_empty());

        let (cred_epoch_at_start, ip_changed, auto_hide, allow_exp) = {
            let mut g = self.inner.state.lock().unwrap();
            let changed = trimmed_ip != g.gateway_ip;
            if changed {
                g.session_epoch = g.session_epoch.wrapping_add(1);
                if let Some(p) = g.in_flight_poll.take() {
                    p.abort_handle.abort();
                    let _ = p.done_tx.send(true);
                }
                if let Some((_, ah)) = g.active_tab_detail_abort.take() {
                    ah.abort();
                }
                Self::reset_gateway_runtime_state_locked(&mut g);
                g.gateway_ip = trimmed_ip.to_string();
            }
            (
                g.credential_mutation_epoch,
                changed,
                g.auto_hide_when_disconnected,
                g.allow_unverified_zte_writes,
            )
        };

        if ip_changed {
            self.inner
                .ledger_store
                .set_active_device_scope(None, false);
            self.inner.router_client.reset_session();
            let reach = self.inner.route_monitor.check_reachable(trimmed_ip);
            self.inner.state.lock().unwrap().is_on_target_network = reach;
            if auto_hide && !reach {
                self.extend_grace_period(10.0);
            }
            self.inner
                .prefs
                .set_bool(pref_keys::GATEWAY_MANUALLY_PINNED, true);
        }
        self.inner
            .prefs
            .set_string(pref_keys::GATEWAY_IP, trimmed_ip);

        let explicit_pwd = if has_new_pwd {
            cleaned_pwd.map(str::to_string)
        } else {
            None
        };
        let client = self.inner.router_client.clone();
        let ip_owned = trimmed_ip.to_string();
        let verify_res = tokio::spawn(async move {
            client
                .verify_gateway_and_optional_auth(
                    &ip_owned,
                    explicit_pwd.as_deref(),
                    allow_exp,
                )
                .await
        })
        .await;

        let parsed = match verify_res {
            Ok(Ok(p)) => p,
            Ok(Err(err)) => {
                let mut disarm = false;
                {
                    let mut g = self.inner.state.lock().unwrap();
                    if !g.is_popover_open
                        && trimmed_ip == g.gateway_ip
                        && err.is_foreign_gateway_error()
                    {
                        g.is_foreign_gateway_in_current_epoch = true;
                        g.has_poll_failed_in_current_epoch = true;
                        disarm = true;
                    }
                    g.connection_feedback_is_error = true;
                    g.connection_feedback_text = Some(err.to_string());
                }
                if disarm {
                    self.disarm_background_sampling(false);
                }
                return false;
            }
            Err(_) => {
                let mut g = self.inner.state.lock().unwrap();
                g.connection_feedback_is_error = true;
                g.connection_feedback_text = Some("连接验证已取消".to_string());
                return false;
            }
        };

        if has_new_pwd {
            let pwd = cleaned_pwd.unwrap();
            let epoch_now = self.inner.state.lock().unwrap().credential_mutation_epoch;
            if epoch_now != cred_epoch_at_start {
                let mut g = self.inner.state.lock().unwrap();
                g.connection_feedback_is_error = true;
                g.connection_feedback_text = Some("密码保存已取消".to_string());
                return false;
            }
            if let Err(save_err) = self.inner.credentials.save_password(pwd, trimmed_ip) {
                let mut g = self.inner.state.lock().unwrap();
                g.connection_feedback_is_error = true;
                g.connection_feedback_text = Some(save_err);
                return false;
            }
            self.inner.router_client.clear_rejected_latch(trimmed_ip);
        }

        self.sync_ledger_device_scope(&parsed.snapshot, trimmed_ip);
        self.persist_snapshot_metadata_and_cache(&parsed.snapshot, trimmed_ip, false, false);

        let is_open = {
            let mut g = self.inner.state.lock().unwrap();
            g.snapshot = Some(parsed.snapshot.clone());
            if !self.supports_sim_switching_locked(&g) && g.selected_tab == MainTab::Sim {
                g.selected_tab = MainTab::Overview;
            }
            g.is_online = true;
            g.is_connecting = false;
            g.is_popover_open
        };

        self.refresh_after_write(is_open).await;

        let label_model = if !parsed.snapshot.device_display_name.is_empty() {
            &parsed.snapshot.device_display_name
        } else {
            &parsed.snapshot.model_name
        };
        let success_msg = if has_new_pwd {
            "密码验证通过并已保存".to_string()
        } else {
            format!("网关连接验证通过 ({label_model})")
        };
        {
            let mut g = self.inner.state.lock().unwrap();
            g.connection_feedback_is_error = false;
            g.connection_feedback_text = Some(success_msg);
        }
        true
    }

    pub fn clear_saved_password(&self, target_ip: Option<&str>) {
        if self.is_write_locked() {
            self.show_toast("正在执行操作，请稍候", false, None);
            return;
        }
        let ip = target_ip
            .map(str::trim)
            .map(str::to_string)
            .unwrap_or_else(|| self.gateway_ip());
        if ip.is_empty() {
            return;
        }

        let (is_current, needs_read_auth) = {
            let mut g = self.inner.state.lock().unwrap();
            g.credential_mutation_epoch = g.credential_mutation_epoch.wrapping_add(1);
            g.connection_feedback_text = None;
            g.connection_feedback_is_error = false;
            let is_cur = ip == g.gateway_ip;
            let needs_auth = is_cur
                && g.snapshot
                    .as_ref()
                    .is_some_and(|s| s.requires_auth_for_read || Self::is_mu3353_snapshot(s));
            (is_cur, needs_auth)
        };

        self.inner.credentials.delete_password(&ip);
        self.inner.router_client.clear_rejected_latch(&ip);
        if is_current {
            self.inner.router_client.reset_session();
            if needs_read_auth {
                let vm = self.clone();
                tokio::spawn(async move {
                    vm.refresh_after_write(false).await;
                });
            }
        }
        self.show_toast(format!("已清除 {ip} 保存的管理密码"), false, None);
    }

    // MARK: - Protected Write Actions

    async fn run_protected_write<F, Fut>(&self, operation: F) -> Result<(), RouterClientError>
    where
        F: FnOnce() -> Fut + Send + 'static,
        Fut: std::future::Future<Output = Result<(), RouterClientError>> + Send + 'static,
    {
        {
            let mut g = self.inner.state.lock().unwrap();
            if g.is_write_busy {
                return Err(RouterClientError::WriteRejected(
                    "正在执行上一项操作，请稍候".to_string(),
                ));
            }
            g.is_write_busy = true;
        }
        self.cancel_active_background_sample_requests();
        self.extend_grace_period(45.0);
        self.notify_changed();

        struct BusyGuard {
            vm: MiFiViewModel,
        }
        impl Drop for BusyGuard {
            fn drop(&mut self) {
                self.vm.inner.state.lock().unwrap().is_write_busy = false;
                self.vm.extend_grace_period(15.0);
                self.vm.notify_changed();
            }
        }
        let _guard = BusyGuard { vm: self.clone() };

        tokio::spawn(async move { operation().await })
            .await
            .map_err(|_| RouterClientError::Cancelled)?
    }

    fn handle_write_error(&self, error: RouterClientError) {
        let is_settings_open = self.is_settings_open();
        let msg = error.to_string();
        match error {
            RouterClientError::MissingPassword => {
                self.show_toast("请先填写后台管理密码", !is_settings_open, None);
            }
            RouterClientError::BadPassword { .. } | RouterClientError::BadPasswordRepeated => {
                self.show_toast("密码已修改，请在设置中更新", !is_settings_open, None);
            }
            RouterClientError::UnverifiedModelWriteBlocked(_) => {
                self.show_toast(
                    msg,
                    !is_settings_open,
                    Some(Self::ACTION_TOAST_DURATION),
                );
            }
            RouterClientError::DuplicateUser => {
                self.show_toast(
                    "网页后台正在登录使用中，请退出网页后再操作",
                    false,
                    Some(Self::ACTION_TOAST_DURATION),
                );
            }
            RouterClientError::SimSlotEmpty | RouterClientError::SimPinRequired => {
                self.show_toast(msg, false, Some(Self::ACTION_TOAST_DURATION));
            }
            RouterClientError::Cancelled => {}
            _ => {
                self.show_toast(msg, false, None);
            }
        }
    }

    pub async fn rename_device(&self, device: &ConnectedDevice, new_name: &str) -> bool {
        let valid_name = match DeviceNameValidator::validate(new_name) {
            Ok(v) => v,
            Err(err) => {
                self.show_toast(err.to_string(), false, None);
                return false;
            }
        };

        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();
        let wire_mac = device.wire_mac.clone();
        let raw_wire_mac = device.effective_raw_wire_mac().to_string();
        let v_clone = valid_name.clone();

        match self
            .run_protected_write(move || async move {
                client
                    .rename_device_with_raw_mac(
                        &ip,
                        &wire_mac,
                        Some(&raw_wire_mac),
                        &v_clone,
                        allow_exp,
                    )
                    .await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    if let Some(d) = g.online_devices.iter_mut().find(|d| d.id == device.id) {
                        d.name = valid_name.clone();
                    }
                }
                self.refresh_active_tab_details().await;
                self.show_toast(format!("已重命名为「{valid_name}」"), false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn block_device(&self, device: &ConnectedDevice) -> bool {
        if device.is_self {
            self.show_toast(RouterClientError::SelfBlockForbidden.to_string(), false, None);
            return false;
        }
        let (ip, user_ip, allow_exp) = {
            let g = self.inner.state.lock().unwrap();
            (
                g.gateway_ip.clone(),
                g.last_user_ip_addr.clone(),
                g.allow_unverified_zte_writes,
            )
        };
        let local_id = self.inner.route_monitor.fresh_local_identity();
        let client = self.inner.router_client.clone();
        let dev_clone = device.clone();

        match self
            .run_protected_write(move || async move {
                client
                    .block_device(&ip, &dev_clone, &user_ip, &local_id, allow_exp)
                    .await
            })
            .await
        {
            Ok(()) => {
                let is_open = self.is_popover_open();
                self.refresh_after_write(is_open).await;
                self.show_toast(format!("已将「{}」加入黑名单", device.name), false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn unblock_device(&self, device: &BlockedDevice) -> bool {
        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();
        let wire_mac = device.wire_mac.clone();

        match self
            .run_protected_write(move || async move {
                client.unblock_device(&ip, &wire_mac, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                let is_open = self.is_popover_open();
                self.refresh_after_write(is_open).await;
                self.show_toast(format!("已将「{}」移出黑名单", device.name), false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn mark_sms_read(&self, item: &SmsItem) {
        if item.tag != SmsTag::Unread || self.is_write_locked() {
            return;
        }
        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();
        let id = item.id.clone();

        match self
            .run_protected_write(move || async move {
                client.mark_sms_read(&ip, &id, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    if let Some(m) = g.sms_items.iter_mut().find(|m| m.id == item.id) {
                        m.tag = SmsTag::Read;
                    }
                    if let Some(s) = g.snapshot.as_mut() {
                        s.unread_sms_count = s.unread_sms_count.saturating_sub(1);
                    }
                }
                self.show_toast("已标记为已读", false, None);
            }
            Err(err) => {
                self.handle_write_error(err);
            }
        }
    }

    pub async fn copy_otp(&self, item: &SmsItem, code: &str) {
        self.inner.platform_hooks.copy_to_clipboard(code);

        let ip = self.gateway_ip();
        if item.tag != SmsTag::Unread || self.is_write_locked() || !self.has_saved_password(&ip) {
            self.show_toast(format!("已复制验证码 {code}"), false, None);
            return;
        }

        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();
        let id = item.id.clone();
        match self
            .run_protected_write(move || async move {
                client.mark_sms_read(&ip, &id, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    if let Some(m) = g.sms_items.iter_mut().find(|m| m.id == item.id) {
                        m.tag = SmsTag::Read;
                    }
                    if let Some(s) = g.snapshot.as_mut() {
                        s.unread_sms_count = s.unread_sms_count.saturating_sub(1);
                    }
                }
                self.show_toast(format!("已复制验证码 {code} 并同步标已读"), false, None);
            }
            Err(_) => {
                self.show_toast(format!("已复制验证码 {code}"), false, None);
            }
        }
    }

    pub fn unread_sms_items(&self) -> Vec<SmsItem> {
        self.inner
            .state
            .lock()
            .unwrap()
            .sms_items
            .iter()
            .filter(|s| s.tag == SmsTag::Unread)
            .cloned()
            .collect()
    }

    pub fn non_unread_sms_items(&self) -> Vec<SmsItem> {
        self.inner
            .state
            .lock()
            .unwrap()
            .sms_items
            .iter()
            .filter(|s| s.tag.is_batch_deletable())
            .cloned()
            .collect()
    }

    pub fn oldest_non_unread_sms_items(&self, limit: usize) -> Vec<SmsItem> {
        if limit == 0 {
            return Vec::new();
        }
        let candidates = self.non_unread_sms_items();
        let start = candidates.len().saturating_sub(limit);
        candidates[start..].to_vec()
    }

    pub async fn mark_all_sms_read(&self) -> bool {
        let unread: Vec<SmsItem> = self
            .unread_sms_items()
            .into_iter()
            .filter(|s| !s.id.trim().is_empty())
            .collect();
        if unread.is_empty() {
            return true;
        }
        let ids: Vec<String> = unread.into_iter().map(|s| s.id).collect();
        let id_set: HashSet<String> = ids.iter().cloned().collect();
        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();

        match self
            .run_protected_write(move || async move {
                client.mark_sms_read_batch(&ip, &ids, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    for m in &mut g.sms_items {
                        if id_set.contains(&m.id) {
                            m.tag = SmsTag::Read;
                        }
                    }
                    if let Some(s) = g.snapshot.as_mut() {
                        s.unread_sms_count = 0;
                    }
                }
                self.refresh_active_tab_details().await;
                self.show_toast(format!("已将 {} 条短信标为已读", id_set.len()), false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn delete_sms(&self, item: &SmsItem) -> bool {
        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();
        let id = item.id.clone();

        match self
            .run_protected_write(move || async move {
                client.delete_sms(&ip, &id, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    g.sms_items.retain(|m| m.id != item.id);
                    g.sms_used_count = g.sms_used_count.saturating_sub(1);
                    if item.tag == SmsTag::Unread {
                        if let Some(s) = g.snapshot.as_mut() {
                            s.unread_sms_count = s.unread_sms_count.saturating_sub(1);
                        }
                    }
                    g.last_synced_sms_epoch = None;
                }
                self.refresh_active_tab_details().await;
                self.show_toast("已删除短信", false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn delete_sms_batch(&self, items: &[SmsItem]) -> bool {
        let valid_ids: Vec<String> = items
            .iter()
            .filter(|s| s.tag.is_batch_deletable() && !s.id.trim().is_empty())
            .map(|s| s.id.clone())
            .collect();
        if valid_ids.is_empty() {
            return true;
        }
        let id_set: HashSet<String> = valid_ids.iter().cloned().collect();
        let ip = self.gateway_ip();
        let allow_exp = self.allow_unverified_zte_writes();
        let client = self.inner.router_client.clone();

        match self
            .run_protected_write(move || async move {
                client.delete_sms_batch(&ip, &valid_ids, allow_exp).await
            })
            .await
        {
            Ok(()) => {
                {
                    let mut g = self.inner.state.lock().unwrap();
                    g.sms_items.retain(|m| !id_set.contains(&m.id));
                    g.sms_used_count = g.sms_used_count.saturating_sub(id_set.len());
                    g.last_synced_sms_epoch = None;
                }
                self.refresh_active_tab_details().await;
                self.show_toast(format!("已清理 {} 条短信", id_set.len()), false, None);
                true
            }
            Err(err) => {
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn send_sms(&self, recipient: &str, body: &str) -> bool {
        let (active_sim, scheme, allow_exp, used, total, ip, sub_rcpt_draft, sub_body_draft) = {
            let g = self.inner.state.lock().unwrap();
            (
                g.snapshot.as_ref().and_then(|s| s.active_sim),
                self.current_sim_slot_scheme_locked(&g),
                g.allow_unverified_zte_writes,
                g.sms_used_count,
                g.sms_total_capacity,
                g.gateway_ip.clone(),
                g.sms_draft_recipient.clone(),
                g.sms_draft_body.clone(),
            )
        };
        let now = self.now();
        let tz = self.inner.ledger_store.time_zone();
        let client = self.inner.router_client.clone();
        let rcpt_owned = recipient.to_string();
        let body_owned = body.to_string();

        match self
            .run_protected_write(move || async move {
                client
                    .send_sms(
                        &ip,
                        &rcpt_owned,
                        &body_owned,
                        active_sim,
                        scheme,
                        used,
                        total,
                        allow_exp,
                        now,
                        tz,
                    )
                    .await
            })
            .await
        {
            Ok(()) => {
                let (clear_rcpt, clear_body, is_open) = {
                    let g = self.inner.state.lock().unwrap();
                    (
                        g.sms_draft_recipient == sub_rcpt_draft,
                        g.sms_draft_body == sub_body_draft,
                        g.is_popover_open,
                    )
                };
                if clear_rcpt {
                    self.set_sms_draft_recipient("");
                }
                if clear_body {
                    self.set_sms_draft_body("");
                }
                self.refresh_after_write(is_open).await;
                self.show_toast(format!("短信已发送至 {}", recipient.trim()), false, None);
                true
            }
            Err(err) => {
                self.refresh_active_tab_details().await;
                self.handle_write_error(err);
                false
            }
        }
    }

    pub async fn switch_sim(&self, target: SimCardOption) -> bool {
        let (ip, scheme, allow_exp) = {
            let mut g = self.inner.state.lock().unwrap();
            if g.snapshot.as_ref().and_then(|s| s.active_sim) == Some(target) {
                return true;
            }
            if g.is_write_busy {
                drop(g);
                self.show_toast("正在执行操作，请稍候", false, None);
                return false;
            }
            g.is_write_busy = true;
            g.switching_target_sim = Some(target);
            g.last_active_cell_radio = None;
            (
                g.gateway_ip.clone(),
                self.current_sim_slot_scheme_locked(&g),
                g.allow_unverified_zte_writes,
            )
        };
        self.cancel_active_background_sample_requests();
        self.extend_grace_period(60.0);
        self.notify_changed();

        struct SwitchGuard {
            vm: MiFiViewModel,
        }
        impl Drop for SwitchGuard {
            fn drop(&mut self) {
                {
                    let mut g = self.vm.inner.state.lock().unwrap();
                    g.switching_target_sim = None;
                    g.is_write_busy = false;
                }
                self.vm.extend_grace_period(15.0);
                self.vm.notify_changed();
            }
        }
        let _guard = SwitchGuard { vm: self.clone() };

        let client = self.inner.router_client.clone();
        let res = tokio::spawn(async move {
            client
                .switch_sim(&ip, target, scheme, allow_exp, 45.0)
                .await
        })
        .await;

        self.inner.state.lock().unwrap().switching_target_sim = None;
        let is_open = self.is_popover_open();
        match res {
            Ok(Ok(())) => {
                self.refresh_after_write(is_open).await;
                let updated_scheme = self.current_sim_slot_scheme();
                self.show_toast(
                    format!("已切换至 {}", target.short_title_for(updated_scheme)),
                    false,
                    None,
                );
                true
            }
            Ok(Err(err)) => {
                self.refresh_after_write(is_open).await;
                self.handle_write_error(err);
                false
            }
            Err(_) => false,
        }
    }

    // MARK: - In-App Self-Updater Orchestration

    pub fn current_app_version(&self) -> String {
        self.inner.app_updater.current_version().to_string()
    }

    pub fn can_perform_in_place_update(&self) -> bool {
        self.inner.app_updater.can_update_in_place()
    }

    pub fn has_available_update_badge(&self) -> bool {
        let g = self.inner.state.lock().unwrap();
        matches!(
            g.update_state,
            AppUpdateState::Available(_)
                | AppUpdateState::Downloading { .. }
                | AppUpdateState::Verifying(_)
                | AppUpdateState::Installing(_)
                | AppUpdateState::Failed {
                    fallback_release: Some(_),
                    ..
                }
        )
    }

    pub fn is_auto_update_check_in_flight(&self) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .auto_update_check_abort
            .is_some()
    }

    pub fn set_auto_check_updates(&self, enabled: bool) {
        self.inner.state.lock().unwrap().auto_check_updates = enabled;
        self.inner
            .prefs
            .set_bool(pref_keys::AUTO_CHECK_UPDATES, enabled);
        if enabled {
            self.start_periodic_auto_update_schedule_if_needed();
            self.trigger_auto_update_check_if_due();
        } else {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.periodic_update_loop_abort.take() {
                ah.abort();
            }
            if let Some((_, ah)) = g.auto_update_check_abort.take() {
                ah.abort();
            }
        }
        self.notify_changed();
    }

    pub fn set_include_prerelease_updates(&self, enabled: bool) {
        let was_enabled = {
            let mut g = self.inner.state.lock().unwrap();
            let prev = g.include_prerelease_updates;
            g.include_prerelease_updates = enabled;
            prev
        };
        self.inner
            .prefs
            .set_bool(pref_keys::INCLUDE_PRERELEASE_UPDATES, enabled);

        {
            let mut g = self.inner.state.lock().unwrap();
            if was_enabled && !enabled {
                if let Some((_, ah)) = g.auto_update_check_abort.take() {
                    ah.abort();
                }
                let should_reset = match &g.update_state {
                    AppUpdateState::Available(rel) if rel.is_prerelease => true,
                    AppUpdateState::Failed {
                        fallback_release: Some(rel),
                        ..
                    } if rel.is_prerelease => true,
                    AppUpdateState::UpToDate { .. } => true,
                    _ => false,
                };
                if should_reset {
                    g.update_state = AppUpdateState::Idle;
                }
            } else if !was_enabled
                && enabled
                && matches!(g.update_state, AppUpdateState::UpToDate { .. })
            {
                g.update_state = AppUpdateState::Idle;
            }
        }
        self.notify_changed();
    }

    pub fn start_periodic_auto_update_schedule_if_needed(&self) {
        let pid = {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.periodic_update_loop_abort.take() {
                ah.abort();
            }
            if !g.auto_check_updates {
                return;
            }
            Self::alloc_id(&mut g)
        };

        let sleep_dur = Duration::from_secs_f64(Self::AUTO_UPDATE_CHECK_INTERVAL);
        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            loop {
                tokio::time::sleep(sleep_dur).await;
                let Some(vm) = Self::from_weak(&weak) else {
                    break;
                };
                if !vm.auto_check_updates() {
                    break;
                }
                vm.trigger_auto_update_check_if_due();
            }
        });

        let mut g = self.inner.state.lock().unwrap();
        if g.auto_check_updates && g.periodic_update_loop_abort.is_none() {
            g.periodic_update_loop_abort = Some((pid, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    pub fn trigger_auto_update_check_if_due(&self) {
        let now = self.now();
        let last_checked = self
            .inner
            .prefs
            .get_f64(pref_keys::LAST_UPDATE_CHECK_TIMESTAMP)
            .unwrap_or(0.0);
        let now_unix = now
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs_f64();

        let (aid, include_pre) = {
            let mut g = self.inner.state.lock().unwrap();
            if !g.auto_check_updates || g.auto_update_check_abort.is_some() {
                return;
            }
            match g.update_state {
                AppUpdateState::Checking
                | AppUpdateState::Downloading { .. }
                | AppUpdateState::Verifying(_)
                | AppUpdateState::Installing(_) => return,
                AppUpdateState::Idle
                | AppUpdateState::UpToDate { .. }
                | AppUpdateState::Available(_)
                | AppUpdateState::Failed { .. } => {}
            }
            if g.has_completed_launch_update_check
                && last_checked > 0.0
                && (now_unix - last_checked) < Self::AUTO_UPDATE_CHECK_INTERVAL
            {
                return;
            }
            if let Some(last_fail) = g.last_silent_update_failure_at {
                if time_interval_since(now, last_fail) < 60.0 {
                    return;
                }
            }
            let aid = Self::alloc_id(&mut g);
            (aid, g.include_prerelease_updates)
        };

        let updater = self.inner.app_updater.clone();
        let weak = Arc::downgrade(&self.inner);
        let handle = tokio::spawn(async move {
            let res = updater.check_for_updates(include_pre).await;
            let Some(vm) = Self::from_weak(&weak) else {
                return;
            };
            let finished_now = vm.now();
            let finished_unix = finished_now
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs_f64();

            let mut persist_ts = false;
            {
                let mut g = vm.inner.state.lock().unwrap();
                if g.auto_update_check_abort.as_ref().map(|(id, _)| *id) == Some(aid) {
                    g.auto_update_check_abort = None;
                }
                match res {
                    Ok(candidate) => {
                        g.has_completed_launch_update_check = true;
                        g.last_silent_update_failure_at = None;
                        persist_ts = true;
                        let allow_pre = g.include_prerelease_updates;
                        let current_state = g.update_state.clone();
                        match current_state {
                            AppUpdateState::Checking
                            | AppUpdateState::Downloading { .. }
                            | AppUpdateState::Verifying(_)
                            | AppUpdateState::Installing(_) => {}
                            AppUpdateState::Idle
                            | AppUpdateState::UpToDate { .. }
                            | AppUpdateState::Failed {
                                fallback_release: None,
                                ..
                            } => {
                                if let Some(rel) =
                                    candidate.filter(|r| allow_pre || !r.is_prerelease)
                                {
                                    g.update_state = AppUpdateState::Available(rel);
                                }
                            }
                            AppUpdateState::Available(existing) => match candidate {
                                Some(rel) if allow_pre || !rel.is_prerelease => {
                                    if AppUpdater::should_adopt_refreshed_release(&rel, &existing) {
                                        g.update_state = AppUpdateState::Available(rel);
                                    }
                                }
                                None if AppUpdater::has_mutable_download_url(&existing) => {
                                    g.update_state = AppUpdateState::Idle;
                                }
                                _ => {}
                            },
                            AppUpdateState::Failed {
                                fallback_release: Some(existing),
                                ..
                            } => match candidate {
                                Some(rel) if allow_pre || !rel.is_prerelease => {
                                    if AppUpdater::should_adopt_refreshed_release(&rel, &existing)
                                        && rel != existing
                                    {
                                        g.update_state = AppUpdateState::Available(rel);
                                    }
                                }
                                None if AppUpdater::has_mutable_download_url(&existing) => {
                                    g.update_state = AppUpdateState::Idle;
                                }
                                _ => {}
                            },
                        }
                    }
                    Err(AppUpdateError::Cancelled) => {}
                    Err(_) => {
                        g.last_silent_update_failure_at = Some(finished_now);
                    }
                }
            }
            if persist_ts {
                vm.inner
                    .prefs
                    .set_f64(pref_keys::LAST_UPDATE_CHECK_TIMESTAMP, finished_unix);
            }
            vm.notify_changed();
        });

        let mut g = self.inner.state.lock().unwrap();
        if g.auto_check_updates && g.auto_update_check_abort.is_none() {
            g.auto_update_check_abort = Some((aid, handle.abort_handle()));
        } else {
            handle.abort();
        }
    }

    pub async fn check_for_updates(&self) {
        let (uid, action_gen, include_pre) = {
            let mut g = self.inner.state.lock().unwrap();
            if matches!(
                g.update_state,
                AppUpdateState::Checking
                    | AppUpdateState::Downloading { .. }
                    | AppUpdateState::Verifying(_)
                    | AppUpdateState::Installing(_)
            ) {
                return;
            }
            if let Some((_, ah)) = g.auto_update_check_abort.take() {
                ah.abort();
            }
            if let Some((_, ah)) = g.update_action_abort.take() {
                ah.abort();
            }
            g.update_action_generation = g.update_action_generation.wrapping_add(1);
            let action_gen = g.update_action_generation;
            g.update_state = AppUpdateState::Checking;
            (Self::alloc_id(&mut g), action_gen, g.include_prerelease_updates)
        };
        self.notify_changed();

        let updater = self.inner.app_updater.clone();
        let vm = self.clone();
        let handle = tokio::spawn(async move {
            let res = updater.check_for_updates(include_pre).await;
            let now_unix = vm
                .now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs_f64();
            let mut persist_ts = false;
            let should_notify = {
                let mut g = vm.inner.state.lock().unwrap();
                if g.update_action_abort.as_ref().map(|(id, _)| *id) == Some(uid) {
                    g.update_action_abort = None;
                }
                if g.update_action_generation != action_gen {
                    false
                } else {
                    match res {
                        Ok(Some(rel)) if g.include_prerelease_updates || !rel.is_prerelease => {
                            g.has_completed_launch_update_check = true;
                            g.last_silent_update_failure_at = None;
                            g.update_state = AppUpdateState::Available(rel);
                            persist_ts = true;
                        }
                        Ok(_) => {
                            g.has_completed_launch_update_check = true;
                            g.last_silent_update_failure_at = None;
                            g.update_state = AppUpdateState::UpToDate {
                                checked_version: updater.current_version().to_string(),
                            };
                            persist_ts = true;
                        }
                        Err(AppUpdateError::Cancelled) => {
                            if matches!(g.update_state, AppUpdateState::Checking) {
                                g.update_state = AppUpdateState::Idle;
                            }
                        }
                        Err(err) => {
                            g.update_state = AppUpdateState::Failed {
                                message: err.to_string(),
                                fallback_release: None,
                            };
                        }
                    }
                    true
                }
            };
            if persist_ts {
                vm.inner
                    .prefs
                    .set_f64(pref_keys::LAST_UPDATE_CHECK_TIMESTAMP, now_unix);
            }
            if should_notify {
                vm.notify_changed();
            }
        });

        {
            let mut g = self.inner.state.lock().unwrap();
            if g.update_action_generation == action_gen {
                if !handle.is_finished() {
                    g.update_action_abort = Some((uid, handle.abort_handle()));
                }
            } else {
                handle.abort();
                return;
            }
        }
        let _ = handle.await;
    }

    pub async fn install_available_update(&self) {
        let target_release = {
            let g = self.inner.state.lock().unwrap();
            match &g.update_state {
                AppUpdateState::Available(rel) => rel.clone(),
                AppUpdateState::Failed {
                    fallback_release: Some(rel),
                    ..
                } => rel.clone(),
                _ => return,
            }
        };

        if self.is_write_locked() {
            self.show_toast(AppUpdateError::WriteOperationInProgress.to_string(), false, None);
            return;
        }

        if !self.inner.app_updater.can_update_in_place() {
            self.inner.state.lock().unwrap().update_state = AppUpdateState::Failed {
                message: AppUpdateError::BundleNotWritable.to_string(),
                fallback_release: Some(target_release),
            };
            self.notify_changed();
            return;
        }

        let (uid, action_gen, include_pre) = {
            let mut g = self.inner.state.lock().unwrap();
            if let Some((_, ah)) = g.auto_update_check_abort.take() {
                ah.abort();
            }
            if let Some((_, ah)) = g.update_action_abort.take() {
                ah.abort();
            }
            g.update_action_generation = g.update_action_generation.wrapping_add(1);
            let action_gen = g.update_action_generation;
            g.update_state = AppUpdateState::Downloading {
                release: target_release.clone(),
                progress: 0.0,
            };
            (Self::alloc_id(&mut g), action_gen, g.include_prerelease_updates)
        };
        self.notify_changed();

        let updater = self.inner.app_updater.clone();
        let vm = self.clone();
        let active_release = Arc::new(Mutex::new(target_release));
        let handle = tokio::spawn(async move {
            // Re-fetch latest manifest before downloading so stale cached releases
            // (especially CNB's mutable unversioned package URLs) seamlessly upgrade.
            match updater.check_for_updates(include_pre).await {
                Ok(refreshed) => {
                    let now_unix = vm
                        .now()
                        .duration_since(UNIX_EPOCH)
                        .unwrap_or_default()
                        .as_secs_f64();
                    let mut should_notify_refresh = false;
                    let mut became_up_to_date = false;
                    let current_cached = active_release.lock().unwrap().clone();
                    let mut replacement_release: Option<AvailableRelease> = None;
                    {
                        let mut g = vm.inner.state.lock().unwrap();
                        if g.update_action_generation != action_gen {
                            if g.update_action_abort.as_ref().map(|(id, _)| *id) == Some(uid) {
                                g.update_action_abort = None;
                            }
                            return;
                        }
                        g.has_completed_launch_update_check = true;
                        g.last_silent_update_failure_at = None;
                        let allow_pre = g.include_prerelease_updates;
                        match refreshed {
                            Some(fresh)
                                if (allow_pre || !fresh.is_prerelease)
                                    && AppUpdater::should_adopt_refreshed_release(
                                        &fresh,
                                        &current_cached,
                                    ) =>
                            {
                                replacement_release = Some(fresh.clone());
                                g.update_state = AppUpdateState::Downloading {
                                    release: fresh,
                                    progress: 0.0,
                                };
                                should_notify_refresh = true;
                            }
                            None if AppUpdater::has_mutable_download_url(&current_cached) => {
                                if g.update_action_abort.as_ref().map(|(id, _)| *id) == Some(uid) {
                                    g.update_action_abort = None;
                                }
                                g.update_state = AppUpdateState::UpToDate {
                                    checked_version: updater.current_version().to_string(),
                                };
                                became_up_to_date = true;
                                should_notify_refresh = true;
                            }
                            _ => {}
                        }
                    }
                    if let Some(fresh) = replacement_release {
                        *active_release.lock().unwrap() = fresh;
                    }
                    vm.inner
                        .prefs
                        .set_f64(pref_keys::LAST_UPDATE_CHECK_TIMESTAMP, now_unix);
                    if should_notify_refresh {
                        vm.notify_changed();
                    }
                    if became_up_to_date {
                        return;
                    }
                }
                Err(AppUpdateError::Cancelled) => {
                    let fallback = active_release.lock().unwrap().clone();
                    let should_notify = {
                        let mut g = vm.inner.state.lock().unwrap();
                        if g.update_action_abort.as_ref().map(|(id, _)| *id) == Some(uid) {
                            g.update_action_abort = None;
                        }
                        if g.update_action_generation == action_gen {
                            g.update_state = AppUpdateState::Available(fallback);
                            true
                        } else {
                            false
                        }
                    };
                    if should_notify {
                        vm.notify_changed();
                    }
                    return;
                }
                Err(_) => {
                    // Metadata endpoint transiently failed; still attempt installing `active_release`
                    // (integrity remains enforced by mandatory SHA-256 + package verification).
                }
            }

            let effective_include_pre = {
                let g = vm.inner.state.lock().unwrap();
                if g.update_action_generation != action_gen {
                    return;
                }
                g.include_prerelease_updates
            };
            let release_to_install = active_release.lock().unwrap().clone();

            let vm_guard = vm.clone();
            let can_proceed = move || {
                let g = vm_guard.inner.state.lock().unwrap();
                g.update_action_generation == action_gen && !g.is_write_busy
            };
            let vm_stage = vm.clone();
            let active_release_cb = active_release.clone();
            let last_prog = Arc::new(Mutex::new((String::new(), -1.0f64, Instant::now())));
            let res = updater
                .download_verify_and_install_with_options(
                    &release_to_install,
                    effective_include_pre,
                    Some(&can_proceed),
                    &move |stage| {
                        if let AppUpdateState::Downloading { release, progress } = &stage {
                            let mut lp = last_prog.lock().unwrap();
                            let now = Instant::now();
                            let should_emit = lp.1 < 0.0
                                || lp.0 != release.version
                                || *progress >= 1.0
                                || (*progress - lp.1).abs() >= 0.01
                                || now.duration_since(lp.2) >= Duration::from_millis(80);
                            if !should_emit {
                                return;
                            }
                            *lp = (release.version.clone(), *progress, now);
                        }
                        let stage_release = match &stage {
                            AppUpdateState::Downloading { release, .. }
                            | AppUpdateState::Verifying(release)
                            | AppUpdateState::Installing(release) => Some(release.clone()),
                            _ => None,
                        };
                        let accepted = {
                            let mut g = vm_stage.inner.state.lock().unwrap();
                            if g.update_action_generation != action_gen {
                                false
                            } else {
                                g.update_state = stage;
                                true
                            }
                        };
                        if !accepted {
                            return;
                        }
                        if let Some(rel) = stage_release {
                            *active_release_cb.lock().unwrap() = rel;
                        }
                        vm_stage.notify_changed();
                    },
                )
                .await;

            let final_release = active_release.lock().unwrap().clone();
            let should_notify = {
                let mut g = vm.inner.state.lock().unwrap();
                if g.update_action_abort.as_ref().map(|(id, _)| *id) == Some(uid) {
                    g.update_action_abort = None;
                }
                if g.update_action_generation != action_gen {
                    false
                } else {
                    match res {
                        Ok(()) => {}
                        Err(AppUpdateError::Cancelled) => {
                            g.update_state = AppUpdateState::Available(final_release);
                        }
                        Err(err) => {
                            g.update_state = AppUpdateState::Failed {
                                message: err.to_string(),
                                fallback_release: Some(final_release),
                            };
                        }
                    }
                    true
                }
            };
            if should_notify {
                vm.notify_changed();
            }
        });

        {
            let mut g = self.inner.state.lock().unwrap();
            if g.update_action_generation == action_gen {
                if !handle.is_finished() {
                    g.update_action_abort = Some((uid, handle.abort_handle()));
                }
            } else {
                handle.abort();
                return;
            }
        }
        let _ = handle.await;
    }

    pub fn cancel_update_download(&self) {
        let mut g = self.inner.state.lock().unwrap();
        g.update_action_generation = g.update_action_generation.wrapping_add(1);
        if let Some((_, ah)) = g.update_action_abort.take() {
            ah.abort();
        }
        match g.update_state.clone() {
            AppUpdateState::Downloading { release, .. } | AppUpdateState::Verifying(release) => {
                g.update_state = AppUpdateState::Available(release);
            }
            AppUpdateState::Checking => {
                g.update_state = AppUpdateState::Idle;
            }
            _ => {}
        }
        drop(g);
        self.notify_changed();
    }

    pub fn open_update_release_page(&self, explicit_url: Option<&str>) {
        let target = if let Some(u) = explicit_url {
            u.to_string()
        } else {
            let g = self.inner.state.lock().unwrap();
            match &g.update_state {
                AppUpdateState::Available(rel)
                | AppUpdateState::Downloading { release: rel, .. }
                | AppUpdateState::Verifying(rel)
                | AppUpdateState::Installing(rel)
                | AppUpdateState::Failed {
                    fallback_release: Some(rel),
                    ..
                } => rel.html_url.clone(),
                _ => Self::DEFAULT_RELEASES_URL.to_string(),
            }
        };
        self.inner.platform_hooks.open_external_url(&target);
    }

    pub fn open_external_url(&self, url: &str) {
        self.inner.platform_hooks.open_external_url(url);
    }
}

fn max_system_time(a: SystemTime, b: SystemTime) -> SystemTime {
    if time_interval_since(a, b) >= 0.0 {
        a
    } else {
        b
    }
}
