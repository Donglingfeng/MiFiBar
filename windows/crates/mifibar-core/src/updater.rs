use async_trait::async_trait;
use regex::Regex;
use serde::Deserialize;
use std::cmp::Ordering;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant, SystemTime};
use uuid::Uuid;

// MARK: - SemanticVersion

#[derive(Debug, Clone)]
pub struct SemanticVersion {
    pub components: Vec<u64>,
}

impl SemanticVersion {
    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        let body = trimmed
            .strip_prefix('v')
            .or_else(|| trimmed.strip_prefix('V'))
            .unwrap_or(trimmed);
        if body.is_empty() || body.contains('-') || body.contains('+') {
            return None;
        }
        let parts: Vec<&str> = body.split('.').collect();
        if parts.is_empty() {
            return None;
        }
        let mut nums = Vec::with_capacity(parts.len());
        for part in parts {
            if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            nums.push(part.parse::<u64>().ok()?);
        }
        Some(Self { components: nums })
    }
}

impl fmt::Display for SemanticVersion {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let s = self
            .components
            .iter()
            .map(u64::to_string)
            .collect::<Vec<_>>()
            .join(".");
        write!(f, "{s}")
    }
}

impl PartialEq for SemanticVersion {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other) == Ordering::Equal
    }
}

impl Eq for SemanticVersion {}

impl PartialOrd for SemanticVersion {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for SemanticVersion {
    fn cmp(&self, other: &Self) -> Ordering {
        let len = self.components.len().max(other.components.len());
        for idx in 0..len {
            let l = self.components.get(idx).copied().unwrap_or(0);
            let r = other.components.get(idx).copied().unwrap_or(0);
            match l.cmp(&r) {
                Ordering::Equal => continue,
                non_eq => return non_eq,
            }
        }
        Ordering::Equal
    }
}

// MARK: - Release & Update State Models

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AvailableRelease {
    pub version: String,
    pub tag_name: String,
    pub release_notes: String,
    pub html_url: String,
    pub download_urls: Vec<String>,
    pub sha256_download_urls: Vec<String>,
    pub expected_size: Option<u64>,
    pub inline_sha256_hex: Option<String>,
    pub is_prerelease: bool,
}

impl AvailableRelease {
    pub fn zip_download_urls(&self) -> &[String] {
        &self.download_urls
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum AppUpdateState {
    Idle,
    Checking,
    UpToDate {
        checked_version: String,
    },
    Available(AvailableRelease),
    Downloading {
        release: AvailableRelease,
        progress: f64,
    },
    Verifying(AvailableRelease),
    Installing(AvailableRelease),
    Failed {
        message: String,
        fallback_release: Option<AvailableRelease>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AppUpdateError {
    NetworkFailed(String),
    InvalidReleasePayload,
    MissingDownloadAsset,
    MissingDownloadAssetAtVersion(String),
    MissingChecksum,
    SizeMismatch { expected: u64, actual: u64 },
    ChecksumMismatch,
    UnpackFailed,
    InvalidAppBundle(String),
    CodesignInvalid,
    BundleNotWritable,
    WriteOperationInProgress,
    InstallerLaunchFailed,
    Cancelled,
}

impl AppUpdateError {
    pub fn error_description(&self) -> String {
        self.to_string()
    }
}

impl fmt::Display for AppUpdateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NetworkFailed(detail) => {
                if detail.is_empty() {
                    write!(f, "无法连接更新服务器，请检查网络或代理设置")
                } else {
                    write!(f, "{detail}")
                }
            }
            Self::InvalidReleasePayload => write!(f, "更新服务器返回的数据格式无效"),
            Self::MissingDownloadAsset | Self::MissingDownloadAssetAtVersion(_) => {
                write!(f, "未在最新发布中找到 Windows 安装包附件")
            }
            Self::MissingChecksum => write!(f, "未找到安装包 SHA-256 校验信息，已中止更新"),
            Self::SizeMismatch { .. } => write!(f, "安装包下载不完整，请重试"),
            Self::ChecksumMismatch => write!(f, "安装包 SHA-256 校验未通过，已放弃替换"),
            Self::UnpackFailed => write!(f, "准备更新安装包失败，请重试"),
            Self::InvalidAppBundle(reason) => write!(f, "{reason}"),
            Self::CodesignInvalid => write!(f, "新版应用签名校验未通过，已放弃替换"),
            Self::BundleNotWritable => {
                write!(f, "当前应用安装目录无写入权限，请前往下载页手动覆盖")
            }
            Self::WriteOperationInProgress => {
                write!(f, "正在执行随身 Wi-Fi 操作，请等待完成后再更新")
            }
            Self::InstallerLaunchFailed => {
                write!(f, "无法启动更新安装程序，请前往下载页手动覆盖")
            }
            Self::Cancelled => write!(f, "更新操作已取消"),
        }
    }
}

impl std::error::Error for AppUpdateError {}

// MARK: - Transport & Feed Source Traits

#[derive(Debug, Clone)]
pub struct UpdaterHttpResponse {
    pub status_code: u16,
    pub body: Vec<u8>,
}

#[async_trait]
pub trait UpdaterHttpTransport: Send + Sync {
    async fn get_data(
        &self,
        url: &str,
        accept: Option<&str>,
    ) -> Result<UpdaterHttpResponse, AppUpdateError>;

    async fn download_file(
        &self,
        url: &str,
        destination_path: &Path,
        on_progress: &(dyn Fn(f64) + Send + Sync),
    ) -> Result<u16, AppUpdateError>;
}

#[async_trait]
pub trait UpdateFeedSource: Send + Sync {
    fn name(&self) -> &str;
    async fn fetch_latest_release(
        &self,
        transport: &dyn UpdaterHttpTransport,
        include_prerelease: bool,
    ) -> Result<AvailableRelease, AppUpdateError>;

    /// Optional version-targeted lookup for single-platform hotfix mirrors (e.g. `win-v*` with `--latest=false`).
    async fn fetch_release_by_version(
        &self,
        _transport: &dyn UpdaterHttpTransport,
        _version: &str,
        _is_prerelease: bool,
    ) -> Result<Option<AvailableRelease>, AppUpdateError> {
        Ok(None)
    }
}

// MARK: - Target Platform & GitHub / CNB Sources

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UpdaterPlatform {
    WindowsX64,
    WindowsArm64,
    MacOSUniversal,
}

impl UpdaterPlatform {
    pub fn current_windows_default() -> Self {
        #[cfg(all(target_os = "windows", target_arch = "aarch64"))]
        {
            Self::WindowsArm64
        }
        #[cfg(not(all(target_os = "windows", target_arch = "aarch64")))]
        {
            Self::WindowsX64
        }
    }
}

pub struct GitHubReleaseSource {
    pub name: String,
    pub api_url: String,
    pub releases_list_url: String,
    pub platform: UpdaterPlatform,
}

impl GitHubReleaseSource {
    pub fn new(owner: &str, repo: &str, name: &str) -> Self {
        Self::with_platform(
            owner,
            repo,
            name,
            UpdaterPlatform::current_windows_default(),
        )
    }

    pub fn with_platform(
        owner: &str,
        repo: &str,
        name: &str,
        platform: UpdaterPlatform,
    ) -> Self {
        Self {
            name: name.to_string(),
            api_url: format!("https://api.github.com/repos/{owner}/{repo}/releases/latest"),
            releases_list_url: format!(
                "https://api.github.com/repos/{owner}/{repo}/releases?per_page=10"
            ),
            platform,
        }
    }

    pub fn is_standard_version_tag(raw_tag: &str) -> bool {
        let trimmed = raw_tag.trim();
        let Some(body) = trimmed
            .strip_prefix('v')
            .or_else(|| trimmed.strip_prefix('V'))
        else {
            return false;
        };
        if body.contains('-') || body.contains('+') {
            return false;
        }
        let parts: Vec<&str> = body.split('.').collect();
        if parts.len() != 3 {
            return false;
        }
        parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) && p.parse::<u64>().is_ok())
    }

    /// Parses tag for `platform`:
    /// - Windows: rejects `mac-v*`, accepts `vX.Y.Z` and `win-vX.Y.Z` (stripping `win-` prefix).
    /// - macOS: strictly accepts `vX.Y.Z` (rejecting `win-v*` and `mac-v*` unless standard).
    pub fn parse_tag_for_platform(raw_tag: &str, platform: UpdaterPlatform) -> Option<SemanticVersion> {
        let trimmed = raw_tag.trim();
        let lower = trimmed.to_ascii_lowercase();
        match platform {
            UpdaterPlatform::WindowsX64 | UpdaterPlatform::WindowsArm64 => {
                if lower.starts_with("mac-") {
                    return None;
                }
                let core = if lower.starts_with("win-") {
                    &trimmed[4..]
                } else {
                    trimmed
                };
                if !Self::is_standard_version_tag(core) {
                    return None;
                }
                SemanticVersion::parse(core)
            }
            UpdaterPlatform::MacOSUniversal => {
                if !Self::is_standard_version_tag(trimmed) {
                    return None;
                }
                SemanticVersion::parse(trimmed)
            }
        }
    }

    pub fn extract_inline_sha256(raw_digest: Option<&str>) -> Option<String> {
        let raw = raw_digest?.trim();
        if raw.is_empty() {
            return None;
        }
        let hex_part = if raw
            .as_bytes()
            .get(..7)
            .is_some_and(|p| p.eq_ignore_ascii_case(b"sha256:"))
        {
            raw.get(7..).unwrap_or("")
        } else {
            raw
        };
        Self::parse_first_sha256_token(hex_part)
    }

    pub fn parse_first_sha256_token(text: &str) -> Option<String> {
        text.split_whitespace()
            .find(|tok| tok.len() == 64 && tok.bytes().all(|b| b.is_ascii_hexdigit()))
            .map(|tok| tok.to_ascii_lowercase())
    }

    pub fn clean_release_notes(raw: &str) -> String {
        static PREVIEW_RE: OnceLock<Regex> = OnceLock::new();
        let re = PREVIEW_RE.get_or_init(|| Regex::new(r"(?i)\[(?:preview|prerelease)\]\s*").unwrap());

        let normalized = raw.replace("\r\n", "\n");
        let mut kept_lines = Vec::new();
        for line in normalized.split('\n') {
            let trimmed = line.trim_matches(|c: char| c == ' ' || c == '\t');
            if trimmed.contains("Full Changelog:") {
                continue;
            }
            let cleaned = re.replace_all(line, "");
            if !trimmed.is_empty() && cleaned.trim_matches(|c: char| c == ' ' || c == '\t').is_empty()
            {
                continue;
            }
            kept_lines.push(cleaned.into_owned());
        }
        kept_lines.join("\n").trim().to_string()
    }
}

#[derive(Deserialize)]
struct WireAsset {
    name: String,
    size: Option<u64>,
    digest: Option<String>,
    browser_download_url: String,
}

#[derive(Deserialize)]
struct WireRelease {
    tag_name: String,
    body: Option<String>,
    html_url: String,
    draft: Option<bool>,
    prerelease: Option<bool>,
    assets: Vec<WireAsset>,
}

impl GitHubReleaseSource {
    fn make_available_release(
        &self,
        wire: WireRelease,
        semver: SemanticVersion,
        is_prerelease: bool,
    ) -> Result<AvailableRelease, AppUpdateError> {
        if wire.html_url.trim().is_empty() {
            return Err(AppUpdateError::InvalidReleasePayload);
        }

        let chosen_asset: &WireAsset = match self.platform {
            UpdaterPlatform::WindowsX64 => {
                let candidates: Vec<&WireAsset> = wire
                    .assets
                    .iter()
                    .filter(|a| {
                        let lower = a.name.to_ascii_lowercase();
                        lower.ends_with(".exe")
                            && !lower.ends_with(".sha256")
                            && !lower.contains("arm64")
                    })
                    .collect();
                candidates
                    .iter()
                    .copied()
                    .find(|a| {
                        let l = a.name.to_ascii_lowercase();
                        l.contains("windows") && (l.contains("x64") || l.contains("x86_64"))
                    })
                    .or_else(|| candidates.first().copied())
                    .ok_or(AppUpdateError::MissingDownloadAsset)?
            }
            UpdaterPlatform::WindowsArm64 => {
                // Prefer native ARM64 Windows installer when published; otherwise fall back smoothly
                // to the single x64 (or generic Windows) `.exe` installer which runs natively under
                // Win11 ARM64 emulation, while still strictly excluding macOS `.zip`/`.dmg` assets.
                let exe_candidates: Vec<&WireAsset> = wire
                    .assets
                    .iter()
                    .filter(|a| {
                        let lower = a.name.to_ascii_lowercase();
                        lower.ends_with(".exe")
                            && !lower.ends_with(".sha256")
                            && !lower.contains("macos")
                    })
                    .collect();
                exe_candidates
                    .iter()
                    .copied()
                    .find(|a| {
                        let l = a.name.to_ascii_lowercase();
                        l.contains("windows") && l.contains("arm64")
                    })
                    .or_else(|| {
                        exe_candidates
                            .iter()
                            .copied()
                            .find(|a| a.name.to_ascii_lowercase().contains("arm64"))
                    })
                    .or_else(|| {
                        exe_candidates.iter().copied().find(|a| {
                            let l = a.name.to_ascii_lowercase();
                            l.contains("windows") && (l.contains("x64") || l.contains("x86_64"))
                        })
                    })
                    .or_else(|| exe_candidates.first().copied())
                    .ok_or(AppUpdateError::MissingDownloadAsset)?
            }
            UpdaterPlatform::MacOSUniversal => {
                let candidates: Vec<&WireAsset> = wire
                    .assets
                    .iter()
                    .filter(|a| {
                        let lower = a.name.to_ascii_lowercase();
                        lower.ends_with(".zip")
                            && !lower.ends_with(".sha256")
                            && !lower.contains("windows")
                            && !lower.contains("-win")
                    })
                    .collect();
                candidates
                    .iter()
                    .copied()
                    .find(|a| a.name.to_ascii_lowercase().contains("macos"))
                    .or_else(|| candidates.first().copied())
                    .ok_or(AppUpdateError::MissingDownloadAsset)?
            }
        };

        if chosen_asset.browser_download_url.trim().is_empty() {
            return Err(AppUpdateError::MissingDownloadAsset);
        }

        let exact_sha_name = format!("{}.sha256", chosen_asset.name);
        let chosen_is_arm64 = chosen_asset.name.to_ascii_lowercase().contains("arm64");
        let sha_asset = wire
            .assets
            .iter()
            .find(|a| a.name == exact_sha_name)
            .or_else(|| match self.platform {
                UpdaterPlatform::WindowsX64 => wire.assets.iter().find(|a| {
                    let l = a.name.to_ascii_lowercase();
                    l.ends_with(".exe.sha256") && !l.contains("arm64")
                }),
                UpdaterPlatform::WindowsArm64 => wire.assets.iter().find(|a| {
                    let l = a.name.to_ascii_lowercase();
                    l.ends_with(".exe.sha256") && (l.contains("arm64") == chosen_is_arm64)
                }),
                UpdaterPlatform::MacOSUniversal => {
                    wire.assets.iter().find(|a| a.name.ends_with(".zip.sha256"))
                }
            })
            .or_else(|| {
                wire.assets.iter().find(|a| {
                    let l = a.name.to_ascii_lowercase();
                    if !l.ends_with(".sha256") || l.ends_with(".dmg.sha256") {
                        return false;
                    }
                    match self.platform {
                        UpdaterPlatform::WindowsX64 => {
                            !l.ends_with(".zip.sha256")
                                && !l.contains("macos")
                                && !l.contains("arm64")
                        }
                        UpdaterPlatform::WindowsArm64 => {
                            !l.ends_with(".zip.sha256")
                                && !l.contains("macos")
                                && (l.contains("arm64") == chosen_is_arm64)
                        }
                        UpdaterPlatform::MacOSUniversal => {
                            !l.ends_with(".exe.sha256") && !l.contains("windows")
                        }
                    }
                })
            });

        let sha256_download_urls = sha_asset
            .map(|a| a.browser_download_url.trim().to_string())
            .filter(|s| !s.is_empty())
            .into_iter()
            .collect();

        let inline_sha256_hex = Self::extract_inline_sha256(chosen_asset.digest.as_deref());
        let release_notes = Self::clean_release_notes(wire.body.as_deref().unwrap_or(""));

        Ok(AvailableRelease {
            version: semver.to_string(),
            tag_name: wire.tag_name,
            release_notes,
            html_url: wire.html_url,
            download_urls: vec![chosen_asset.browser_download_url.clone()],
            sha256_download_urls,
            expected_size: chosen_asset.size,
            inline_sha256_hex,
            is_prerelease,
        })
    }
}

#[async_trait]
impl UpdateFeedSource for GitHubReleaseSource {
    fn name(&self) -> &str {
        &self.name
    }

    async fn fetch_latest_release(
        &self,
        transport: &dyn UpdaterHttpTransport,
        include_prerelease: bool,
    ) -> Result<AvailableRelease, AppUpdateError> {
        let target_url = if include_prerelease {
            &self.releases_list_url
        } else {
            &self.api_url
        };
        let resp = transport
            .get_data(target_url, Some("application/vnd.github+json"))
            .await?;

        if !(200..300).contains(&resp.status_code) {
            if resp.status_code == 403 || resp.status_code == 429 {
                return Err(AppUpdateError::NetworkFailed(format!(
                    "GitHub 接口请求受限（HTTP {}），请稍后再试",
                    resp.status_code
                )));
            }
            return Err(AppUpdateError::NetworkFailed(format!(
                "检查更新失败（HTTP {}）",
                resp.status_code
            )));
        }

        if include_prerelease {
            let list: Vec<WireRelease> = serde_json::from_slice(&resp.body)
                .map_err(|_| AppUpdateError::InvalidReleasePayload)?;
            let mut best: Option<(SemanticVersion, AvailableRelease)> = None;
            let mut highest_missing_asset_ver: Option<SemanticVersion> = None;

            for wire in list {
                if wire.draft == Some(true) {
                    continue;
                }
                let Some(semver) = Self::parse_tag_for_platform(&wire.tag_name, self.platform)
                else {
                    continue;
                };
                let is_pre = wire.prerelease == Some(true);
                match self.make_available_release(wire, semver.clone(), is_pre) {
                    Ok(candidate) => {
                        let replace = match &best {
                            Some((cur_ver, cur_rel)) => {
                                semver > *cur_ver
                                    || (semver == *cur_ver
                                        && !candidate.is_prerelease
                                        && cur_rel.is_prerelease)
                            }
                            None => true,
                        };
                        if replace {
                            best = Some((semver, candidate));
                        }
                    }
                    Err(AppUpdateError::MissingDownloadAsset) => {
                        if highest_missing_asset_ver
                            .as_ref()
                            .is_none_or(|prev| &semver > prev)
                        {
                            highest_missing_asset_ver = Some(semver);
                        }
                    }
                    Err(_) => continue,
                }
            }

            if let Some((_, rel)) = best {
                return Ok(rel);
            }
            if let Some(ver) = highest_missing_asset_ver {
                return Err(AppUpdateError::MissingDownloadAssetAtVersion(
                    ver.to_string(),
                ));
            }
            return Err(AppUpdateError::InvalidReleasePayload);
        }

        let wire: WireRelease = serde_json::from_slice(&resp.body)
            .map_err(|_| AppUpdateError::InvalidReleasePayload)?;
        if wire.draft == Some(true) || wire.prerelease == Some(true) {
            return Err(AppUpdateError::InvalidReleasePayload);
        }
        let semver = Self::parse_tag_for_platform(&wire.tag_name, self.platform)
            .ok_or(AppUpdateError::InvalidReleasePayload)?;
        match self.make_available_release(wire, semver.clone(), false) {
            Ok(rel) => Ok(rel),
            Err(AppUpdateError::MissingDownloadAsset) => Err(
                AppUpdateError::MissingDownloadAssetAtVersion(semver.to_string()),
            ),
            Err(err) => Err(err),
        }
    }

    async fn fetch_release_by_version(
        &self,
        transport: &dyn UpdaterHttpTransport,
        version: &str,
        include_prerelease: bool,
    ) -> Result<Option<AvailableRelease>, AppUpdateError> {
        let Some(target_ver) = SemanticVersion::parse(version) else {
            return Ok(None);
        };
        let resp = transport
            .get_data(&self.releases_list_url, Some("application/vnd.github+json"))
            .await?;
        if !(200..300).contains(&resp.status_code) {
            return Ok(None);
        }
        let list: Vec<WireRelease> = serde_json::from_slice(&resp.body)
            .map_err(|_| AppUpdateError::InvalidReleasePayload)?;
        let mut matched: Option<AvailableRelease> = None;
        for wire in list {
            if wire.draft == Some(true) {
                continue;
            }
            let wire_pre = wire.prerelease == Some(true);
            if !include_prerelease && wire_pre {
                continue;
            }
            let Some(semver) = Self::parse_tag_for_platform(&wire.tag_name, self.platform) else {
                continue;
            };
            if semver != target_ver {
                continue;
            }
            if let Ok(rel) = self.make_available_release(wire, semver, wire_pre) {
                if !rel.is_prerelease {
                    return Ok(Some(rel));
                }
                if matched.is_none() {
                    matched = Some(rel);
                }
            }
        }
        Ok(matched)
    }
}

pub struct StaticManifestUpdateSource {
    pub name: String,
    pub manifest_url: String,
    pub preview_manifest_url: Option<String>,
}

impl StaticManifestUpdateSource {
    pub fn new(
        name: impl Into<String>,
        manifest_url: impl Into<String>,
        preview_manifest_url: Option<String>,
    ) -> Self {
        Self {
            name: name.into(),
            manifest_url: manifest_url.into(),
            preview_manifest_url,
        }
    }

    async fn fetch_manifest(
        &self,
        url: &str,
        transport: &dyn UpdaterHttpTransport,
        allow_prerelease: bool,
    ) -> Result<AvailableRelease, AppUpdateError> {
        #[derive(Deserialize)]
        struct ManifestPayload {
            tag_name: String,
            prerelease: Option<bool>,
            release_notes: Option<String>,
            html_url: String,
            #[serde(alias = "exe_url", alias = "installer_url", alias = "download_url")]
            zip_url: String,
            sha256: String,
            size: Option<u64>,
        }

        let resp = transport.get_data(url, Some("application/json")).await?;
        if !(200..300).contains(&resp.status_code) {
            return Err(AppUpdateError::NetworkFailed(format!(
                "{} 检查更新失败（HTTP {}）",
                self.name, resp.status_code
            )));
        }

        let payload: ManifestPayload = serde_json::from_slice(&resp.body)
            .map_err(|_| AppUpdateError::InvalidReleasePayload)?;
        let raw_tag = payload.tag_name.trim();
        let tag_for_semver = if raw_tag
            .as_bytes()
            .get(..4)
            .is_some_and(|p| p.eq_ignore_ascii_case(b"win-"))
        {
            raw_tag.get(4..).unwrap_or("")
        } else {
            raw_tag
        };
        let semver = SemanticVersion::parse(tag_for_semver)
            .ok_or(AppUpdateError::InvalidReleasePayload)?;
        if payload.html_url.trim().is_empty() || payload.zip_url.trim().is_empty() {
            return Err(AppUpdateError::InvalidReleasePayload);
        }
        let sha_hex = GitHubReleaseSource::parse_first_sha256_token(&payload.sha256)
            .ok_or(AppUpdateError::InvalidReleasePayload)?;
        let is_pre = payload.prerelease == Some(true);
        if !allow_prerelease && is_pre {
            return Err(AppUpdateError::InvalidReleasePayload);
        }

        Ok(AvailableRelease {
            version: semver.to_string(),
            tag_name: payload.tag_name,
            release_notes: GitHubReleaseSource::clean_release_notes(
                payload.release_notes.as_deref().unwrap_or(""),
            ),
            html_url: payload.html_url,
            download_urls: vec![payload.zip_url],
            sha256_download_urls: Vec::new(),
            expected_size: payload.size,
            inline_sha256_hex: Some(sha_hex),
            is_prerelease: is_pre,
        })
    }
}

#[async_trait]
impl UpdateFeedSource for StaticManifestUpdateSource {
    fn name(&self) -> &str {
        &self.name
    }

    async fn fetch_latest_release(
        &self,
        transport: &dyn UpdaterHttpTransport,
        include_prerelease: bool,
    ) -> Result<AvailableRelease, AppUpdateError> {
        let Some(preview_url) = self.preview_manifest_url.as_deref().filter(|_| include_prerelease)
        else {
            return self
                .fetch_manifest(&self.manifest_url, transport, include_prerelease)
                .await;
        };

        let (preview_res, stable_res) = tokio::join!(
            self.fetch_manifest(preview_url, transport, true),
            self.fetch_manifest(&self.manifest_url, transport, true),
        );
        if matches!(preview_res, Err(AppUpdateError::Cancelled))
            || matches!(stable_res, Err(AppUpdateError::Cancelled))
        {
            return Err(AppUpdateError::Cancelled);
        }

        match (preview_res, stable_res) {
            (Ok(preview), Ok(stable)) => {
                if let (Some(p_ver), Some(s_ver)) = (
                    SemanticVersion::parse(&preview.version),
                    SemanticVersion::parse(&stable.version),
                ) {
                    if s_ver > p_ver || (s_ver == p_ver && !stable.is_prerelease) {
                        return Ok(stable);
                    }
                }
                Ok(preview)
            }
            (Ok(preview), Err(_)) => Ok(preview),
            (Err(_), Ok(stable)) => Ok(stable),
            (Err(_p_err), Err(s_err)) => Err(s_err),
        }
    }
}

// MARK: - System Proxy-Aware Reqwest Transport for AppUpdater

pub struct ReqwestUpdaterHttpTransport {
    meta_client: reqwest::Client,
    download_client: reqwest::Client,
}

impl ReqwestUpdaterHttpTransport {
    pub fn new(app_version: &str) -> Self {
        let ua = format!("MiFiBar/{app_version}");
        // Deliberately retain system HTTP/SOCKS proxies to accelerate GitHub/CNB downloads!
        let meta_client = reqwest::Client::builder()
            .user_agent(&ua)
            .connect_timeout(Duration::from_secs(8))
            .timeout(Duration::from_secs(12))
            .build()
            .expect("failed to build updater meta client");
        let download_client = reqwest::Client::builder()
            .user_agent(&ua)
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(90))
            .build()
            .expect("failed to build updater download client");
        Self {
            meta_client,
            download_client,
        }
    }
}

#[async_trait]
impl UpdaterHttpTransport for ReqwestUpdaterHttpTransport {
    async fn get_data(
        &self,
        url: &str,
        accept: Option<&str>,
    ) -> Result<UpdaterHttpResponse, AppUpdateError> {
        let mut req = self
            .meta_client
            .get(url)
            .header(reqwest::header::CACHE_CONTROL, "no-cache");
        if let Some(acc) = accept {
            req = req.header("Accept", acc);
        }
        let resp = req.send().await.map_err(|_| {
            AppUpdateError::NetworkFailed("无法连接更新源，请检查网络或代理设置".to_string())
        })?;
        let status_code = resp.status().as_u16();
        let body = resp
            .bytes()
            .await
            .map_err(|_| {
                AppUpdateError::NetworkFailed("更新服务器响应异常".to_string())
            })?
            .to_vec();
        Ok(UpdaterHttpResponse { status_code, body })
    }

    async fn download_file(
        &self,
        url: &str,
        destination_path: &Path,
        on_progress: &(dyn Fn(f64) + Send + Sync),
    ) -> Result<u16, AppUpdateError> {
        use tokio::io::AsyncWriteExt;

        let mut resp = self
            .download_client
            .get(url)
            .header(reqwest::header::CACHE_CONTROL, "no-cache")
            .send()
            .await
            .map_err(|_| {
            AppUpdateError::NetworkFailed(
                "下载安装包中断或超时，请重试或改用浏览器下载".to_string(),
            )
        })?;
        let status_code = resp.status().as_u16();
        if !(200..300).contains(&status_code) {
            return Ok(status_code);
        }
        let total_len = resp.content_length().unwrap_or(0);
        let mut written = 0u64;
        let mut last_reported_ratio = -1.0f64;
        let mut last_report_at = Instant::now();

        let mut file = tokio::fs::File::create(destination_path)
            .await
            .map_err(|_| AppUpdateError::UnpackFailed)?;

        while let Some(chunk) = resp.chunk().await.map_err(|_| {
            AppUpdateError::NetworkFailed(
                "下载安装包中断或超时，请重试或改用浏览器下载".to_string(),
            )
        })? {
            file.write_all(&chunk)
                .await
                .map_err(|_| AppUpdateError::UnpackFailed)?;
            written += chunk.len() as u64;
            if total_len > 0 {
                let ratio = ((written as f64) / (total_len as f64)).clamp(0.0, 1.0);
                let now = Instant::now();
                let should_emit = last_reported_ratio < 0.0
                    || ratio >= 1.0
                    || (ratio - last_reported_ratio).abs() >= 0.01
                    || now.duration_since(last_report_at) >= Duration::from_millis(80);
                if should_emit {
                    last_reported_ratio = ratio;
                    last_report_at = now;
                    on_progress(ratio);
                }
            }
        }
        file.flush().await.map_err(|_| AppUpdateError::UnpackFailed)?;
        Ok(status_code)
    }
}

// MARK: - Package Verification & Detached Installer Environment Abstractions

pub trait PackageVerifying: Send + Sync {
    fn verify_package(
        &self,
        installer_path: &Path,
        staging_directory: &Path,
        expected_app_id: &str,
        expected_version: &str,
    ) -> Result<PathBuf, AppUpdateError>;
}

/// Default Windows PE (`MZ`) sanity verifier after mandatory SHA-256 verification.
pub struct WindowsPePackageVerifier;

impl PackageVerifying for WindowsPePackageVerifier {
    fn verify_package(
        &self,
        installer_path: &Path,
        _staging_directory: &Path,
        _expected_app_id: &str,
        _expected_version: &str,
    ) -> Result<PathBuf, AppUpdateError> {
        use std::io::Read;
        let mut file = std::fs::File::open(installer_path).map_err(|_| AppUpdateError::UnpackFailed)?;
        let mut magic = [0u8; 2];
        if file.read_exact(&mut magic).is_err() || &magic != b"MZ" {
            return Err(AppUpdateError::InvalidAppBundle(
                "安装包不是有效的 Windows 可执行安装程序".to_string(),
            ));
        }
        Ok(installer_path.to_path_buf())
    }
}

pub trait UpdateEnvironmentProviding: Send + Sync {
    fn current_version(&self) -> &str;
    fn current_app_id(&self) -> &str;
    fn current_install_path(&self) -> PathBuf;
    fn can_update_in_place(&self) -> bool;
    fn launch_detached_installer_and_relaunch(
        &self,
        staged_installer_path: &Path,
        target_install_path: &Path,
        staging_directory: &Path,
    ) -> Result<(), AppUpdateError>;
    fn terminate_current_app(&self);
}

pub struct DefaultUpdateEnvironment {
    version: String,
    app_id: String,
    install_path: PathBuf,
    writable: bool,
}

impl DefaultUpdateEnvironment {
    pub fn new(version: impl Into<String>) -> Self {
        let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("MiFiBar.exe"));
        Self {
            version: version.into(),
            app_id: "com.mifibar.app".to_string(),
            install_path: exe,
            writable: true,
        }
    }
}

impl Default for DefaultUpdateEnvironment {
    fn default() -> Self {
        Self::new(env!("CARGO_PKG_VERSION"))
    }
}

impl UpdateEnvironmentProviding for DefaultUpdateEnvironment {
    fn current_version(&self) -> &str {
        &self.version
    }

    fn current_app_id(&self) -> &str {
        &self.app_id
    }

    fn current_install_path(&self) -> PathBuf {
        self.install_path.clone()
    }

    fn can_update_in_place(&self) -> bool {
        self.writable
    }

    fn launch_detached_installer_and_relaunch(
        &self,
        staged_installer_path: &Path,
        _target_install_path: &Path,
        _staging_directory: &Path,
    ) -> Result<(), AppUpdateError> {
        std::process::Command::new(staged_installer_path)
            .args(["/S", "/UPDATE", "/R"])
            .spawn()
            .map_err(|_| AppUpdateError::InstallerLaunchFailed)?;
        Ok(())
    }

    fn terminate_current_app(&self) {
        std::process::exit(0);
    }
}

// MARK: - AppUpdater Coordinator

#[derive(Clone)]
pub struct AppUpdater {
    sources: Vec<Arc<dyn UpdateFeedSource>>,
    transport: Arc<dyn UpdaterHttpTransport>,
    verifier: Arc<dyn PackageVerifying>,
    environment: Arc<dyn UpdateEnvironmentProviding>,
}

impl AppUpdater {
    pub const CNB_MANIFEST_URL: &'static str =
        "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/latest-windows.json";
    pub const CNB_PREVIEW_MANIFEST_URL: &'static str =
        "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/latest-windows-preview.json";

    pub fn default_sources() -> Vec<Arc<dyn UpdateFeedSource>> {
        vec![
            Arc::new(StaticManifestUpdateSource::new(
                "CNB",
                Self::CNB_MANIFEST_URL,
                Some(Self::CNB_PREVIEW_MANIFEST_URL.to_string()),
            )),
            Arc::new(GitHubReleaseSource::new("xxooioo", "MiFiBar", "GitHub")),
        ]
    }

    pub fn new(
        sources: Vec<Arc<dyn UpdateFeedSource>>,
        transport: Option<Arc<dyn UpdaterHttpTransport>>,
        verifier: Arc<dyn PackageVerifying>,
        environment: Arc<dyn UpdateEnvironmentProviding>,
    ) -> Self {
        let resolved_transport = transport.unwrap_or_else(|| {
            Arc::new(ReqwestUpdaterHttpTransport::new(
                environment.current_version(),
            ))
        });
        Self {
            sources,
            transport: resolved_transport,
            verifier,
            environment,
        }
    }

    pub fn with_defaults() -> Self {
        let env = Arc::new(DefaultUpdateEnvironment::default());
        Self::new(
            Self::default_sources(),
            None,
            Arc::new(WindowsPePackageVerifier),
            env,
        )
    }

    pub fn current_version(&self) -> &str {
        self.environment.current_version()
    }

    pub fn can_update_in_place(&self) -> bool {
        self.environment.can_update_in_place()
    }

    pub async fn check_for_updates(
        &self,
        include_prerelease: bool,
    ) -> Result<Option<AvailableRelease>, AppUpdateError> {
        let current_semver = SemanticVersion::parse(self.environment.current_version())
            .ok_or(AppUpdateError::InvalidReleasePayload)?;

        let mut last_error: Option<AppUpdateError> = None;
        for source in &self.sources {
            match source
                .fetch_latest_release(self.transport.as_ref(), include_prerelease)
                .await
            {
                Ok(candidate) => {
                    if !include_prerelease && candidate.is_prerelease {
                        continue;
                    }
                    let Some(candidate_semver) = SemanticVersion::parse(&candidate.version) else {
                        continue;
                    };
                    if candidate_semver > current_semver {
                        return Ok(Some(candidate));
                    } else {
                        return Ok(None);
                    }
                }
                Err(AppUpdateError::Cancelled) => return Err(AppUpdateError::Cancelled),
                Err(AppUpdateError::MissingDownloadAssetAtVersion(ver)) => {
                    if let Some(tag_semver) = SemanticVersion::parse(&ver) {
                        if tag_semver <= current_semver {
                            return Ok(None);
                        }
                    }
                    last_error = Some(AppUpdateError::MissingDownloadAsset);
                }
                Err(err) => {
                    last_error = Some(err);
                }
            }
        }

        if let Some(err) = last_error {
            return Err(err);
        }
        Ok(None)
    }

    /// Determines whether a freshly fetched release should supersede an older cached release snapshot.
    /// Always adopts equal-or-newer versions (newer release, preview->stable promotion, or re-uploaded asset),
    /// and also adopts an older version when it shares the exact same mutable download URL (e.g. rollback on CNB `releases`).
    pub fn should_adopt_refreshed_release(
        fresh: &AvailableRelease,
        cached: &AvailableRelease,
    ) -> bool {
        if matches!(
            (
                SemanticVersion::parse(&fresh.version),
                SemanticVersion::parse(&cached.version),
            ),
            (Some(fresh_ver), Some(cached_ver)) if fresh_ver >= cached_ver
        ) {
            return true;
        }
        !fresh.download_urls.is_empty() && fresh.download_urls == cached.download_urls
    }

    /// True when the release points to a mutable unversioned raw branch path (CNB `/-/git/raw/releases/...`)
    /// whose binary is overwritten or deleted in place whenever a subsequent release ships.
    pub fn has_mutable_download_url(release: &AvailableRelease) -> bool {
        release
            .download_urls
            .iter()
            .any(|u| u.contains("/-/git/raw/releases/"))
    }

    fn has_materially_different_package(
        fresh: &AvailableRelease,
        current: &AvailableRelease,
    ) -> bool {
        fresh.version != current.version
            || fresh.tag_name != current.tag_name
            || fresh.inline_sha256_hex != current.inline_sha256_hex
            || fresh.expected_size != current.expected_size
            || fresh.download_urls != current.download_urls
            || fresh.sha256_download_urls != current.sha256_download_urls
            || fresh.is_prerelease != current.is_prerelease
    }

    fn is_likely_stale_package_error(err: &AppUpdateError) -> bool {
        match err {
            AppUpdateError::SizeMismatch { .. }
            | AppUpdateError::ChecksumMismatch
            | AppUpdateError::InvalidAppBundle(_)
            | AppUpdateError::MissingDownloadAsset
            | AppUpdateError::MissingDownloadAssetAtVersion(_) => true,
            AppUpdateError::NetworkFailed(detail) => {
                detail.contains("HTTP 404") || detail.contains("HTTP 410")
            }
            _ => false,
        }
    }

    pub async fn download_verify_and_install(
        &self,
        release: &AvailableRelease,
        on_stage_change: &(dyn Fn(AppUpdateState) + Send + Sync),
    ) -> Result<(), AppUpdateError> {
        self.download_verify_and_install_with_options(
            release,
            release.is_prerelease,
            None,
            on_stage_change,
        )
        .await
    }

    pub async fn download_verify_and_install_with_guard(
        &self,
        release: &AvailableRelease,
        can_proceed_before_terminate: Option<&(dyn Fn() -> bool + Send + Sync)>,
        on_stage_change: &(dyn Fn(AppUpdateState) + Send + Sync),
    ) -> Result<(), AppUpdateError> {
        self.download_verify_and_install_with_options(
            release,
            release.is_prerelease,
            can_proceed_before_terminate,
            on_stage_change,
        )
        .await
    }

    pub async fn download_verify_and_install_with_options(
        &self,
        release: &AvailableRelease,
        include_prerelease: bool,
        can_proceed_before_terminate: Option<&(dyn Fn() -> bool + Send + Sync)>,
        on_stage_change: &(dyn Fn(AppUpdateState) + Send + Sync),
    ) -> Result<(), AppUpdateError> {
        if !self.environment.can_update_in_place() {
            return Err(AppUpdateError::BundleNotWritable);
        }

        let mut active_release = release.clone();
        let mut did_refresh_after_stale_error = false;

        loop {
            match self
                .perform_download_verify_and_install(
                    &active_release,
                    can_proceed_before_terminate,
                    on_stage_change,
                )
                .await
            {
                Ok(()) => return Ok(()),
                Err(AppUpdateError::Cancelled) => return Err(AppUpdateError::Cancelled),
                Err(err) => {
                    if did_refresh_after_stale_error
                        || !Self::is_likely_stale_package_error(&err)
                    {
                        return Err(err);
                    }
                    did_refresh_after_stale_error = true;
                    if let Ok(Some(refreshed)) = self.check_for_updates(include_prerelease).await {
                        let can_switch = (include_prerelease || !refreshed.is_prerelease)
                            && Self::should_adopt_refreshed_release(&refreshed, &active_release)
                            && Self::has_materially_different_package(&refreshed, &active_release);
                        if can_switch {
                            active_release = refreshed;
                            continue;
                        }
                    }
                    return Err(err);
                }
            }
        }
    }

    async fn perform_download_verify_and_install(
        &self,
        release: &AvailableRelease,
        can_proceed_before_terminate: Option<&(dyn Fn() -> bool + Send + Sync)>,
        on_stage_change: &(dyn Fn(AppUpdateState) + Send + Sync),
    ) -> Result<(), AppUpdateError> {
        let staging_dir = std::env::temp_dir().join(format!("mifibar-update-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&staging_dir).map_err(|_| AppUpdateError::UnpackFailed)?;

        struct StagingCleanup {
            dir: PathBuf,
            armed: bool,
        }
        impl Drop for StagingCleanup {
            fn drop(&mut self) {
                if self.armed {
                    let _ = std::fs::remove_dir_all(&self.dir);
                }
            }
        }
        let mut cleanup = StagingCleanup {
            dir: staging_dir.clone(),
            armed: true,
        };

        let expected_sha_hex = self.resolve_expected_sha256(release).await?;

        let pkg_path = staging_dir.join("MiFiBar-update-setup.exe");
        on_stage_change(AppUpdateState::Downloading {
            release: release.clone(),
            progress: 0.0,
        });

        let rel_clone = release.clone();
        self.download_with_fallback(release, &pkg_path, &|ratio| {
            on_stage_change(AppUpdateState::Downloading {
                release: rel_clone.clone(),
                progress: ratio,
            });
        })
        .await?;

        on_stage_change(AppUpdateState::Verifying(release.clone()));

        let pkg_path_verify = pkg_path.clone();
        let staging_dir_verify = staging_dir.clone();
        let expected_size = release.expected_size;
        let expected_sha_lower = expected_sha_hex.to_ascii_lowercase();
        let expected_app_id = self.environment.current_app_id().to_string();
        let expected_version = release.version.clone();
        let verifier = self.verifier.clone();

        let staged_target = tokio::task::spawn_blocking(move || -> Result<PathBuf, AppUpdateError> {
            use sha2::{Digest, Sha256};
            use std::io::Read;

            let meta = std::fs::metadata(&pkg_path_verify)
                .map_err(|_| AppUpdateError::UnpackFailed)?;
            let actual_size = meta.len();
            if let Some(exp) = expected_size {
                if exp > 0 && actual_size != exp {
                    return Err(AppUpdateError::SizeMismatch {
                        expected: exp,
                        actual: actual_size,
                    });
                }
            }

            let mut file = std::fs::File::open(&pkg_path_verify)
                .map_err(|_| AppUpdateError::UnpackFailed)?;
            let mut hasher = Sha256::new();
            let mut buf = [0u8; 64 * 1024];
            loop {
                let n = file.read(&mut buf).map_err(|_| AppUpdateError::UnpackFailed)?;
                if n == 0 {
                    break;
                }
                hasher.update(&buf[..n]);
            }
            let digest = hasher.finalize();
            let mut actual_digest = String::with_capacity(64);
            for b in digest {
                use std::fmt::Write;
                let _ = write!(&mut actual_digest, "{b:02x}");
            }
            if actual_digest != expected_sha_lower {
                return Err(AppUpdateError::ChecksumMismatch);
            }

            verifier.verify_package(
                &pkg_path_verify,
                &staging_dir_verify,
                &expected_app_id,
                &expected_version,
            )
        })
        .await
        .map_err(|_| AppUpdateError::Cancelled)??;

        if let Some(guard) = can_proceed_before_terminate {
            if !guard() {
                return Err(AppUpdateError::WriteOperationInProgress);
            }
        }
        on_stage_change(AppUpdateState::Installing(release.clone()));

        self.environment.launch_detached_installer_and_relaunch(
            &staged_target,
            &self.environment.current_install_path(),
            &staging_dir,
        )?;
        cleanup.armed = false;
        self.environment.terminate_current_app();
        Ok(())
    }

    async fn resolve_expected_sha256(
        &self,
        release: &AvailableRelease,
    ) -> Result<String, AppUpdateError> {
        if let Some(inline) = release.inline_sha256_hex.as_deref() {
            if let Some(valid) = GitHubReleaseSource::parse_first_sha256_token(inline) {
                return Ok(valid);
            }
        }
        for sha_url in &release.sha256_download_urls {
            if let Ok(resp) = self.transport.get_data(sha_url, Some("text/plain")).await {
                if (200..300).contains(&resp.status_code) {
                    if let Ok(text) = String::from_utf8(resp.body) {
                        if let Some(parsed) = GitHubReleaseSource::parse_first_sha256_token(&text)
                        {
                            return Ok(parsed);
                        }
                    }
                }
            }
        }
        Err(AppUpdateError::MissingChecksum)
    }

    async fn download_with_fallback(
        &self,
        release: &AvailableRelease,
        destination_path: &Path,
        on_progress: &(dyn Fn(f64) + Send + Sync),
    ) -> Result<(), AppUpdateError> {
        let mut candidate_urls = release.download_urls.clone();
        if candidate_urls.is_empty() {
            return Err(AppUpdateError::MissingDownloadAsset);
        }

        let mut last_error: Option<AppUpdateError> = None;
        let mut queried_backup_sources = false;
        let mut idx = 0usize;

        while idx < candidate_urls.len() {
            let url = candidate_urls[idx].clone();
            idx += 1;
            match self
                .transport
                .download_file(&url, destination_path, on_progress)
                .await
            {
                Ok(status) if (200..300).contains(&status) => return Ok(()),
                Ok(status) => {
                    last_error = Some(AppUpdateError::NetworkFailed(format!(
                        "下载安装包失败（HTTP {status}）"
                    )));
                }
                Err(AppUpdateError::Cancelled) => return Err(AppUpdateError::Cancelled),
                Err(err) => {
                    last_error = Some(err);
                }
            }

            if idx == candidate_urls.len() && !queried_backup_sources && self.sources.len() > 1 {
                queried_backup_sources = true;
                for source in self.sources.iter().skip(1) {
                    let mut matched_mirror: Option<AvailableRelease> = None;
                    if let Ok(mirror) = source
                        .fetch_latest_release(self.transport.as_ref(), release.is_prerelease)
                        .await
                    {
                        if mirror.version == release.version {
                            matched_mirror = Some(mirror);
                        }
                    }
                    // For single-platform stable hotfixes (`win-v*` with `--latest=false`),
                    // `/releases/latest` may lag behind `release.version`; fall back to targeted list scan.
                    if matched_mirror.is_none() {
                        if let Ok(Some(targeted)) = source
                            .fetch_release_by_version(
                                self.transport.as_ref(),
                                &release.version,
                                release.is_prerelease,
                            )
                            .await
                        {
                            matched_mirror = Some(targeted);
                        }
                    }
                    if let Some(mirror) = matched_mirror {
                        for extra_url in mirror.download_urls {
                            if !candidate_urls.contains(&extra_url) {
                                candidate_urls.push(extra_url);
                            }
                        }
                    }
                }
            }
        }

        Err(last_error
            .unwrap_or_else(|| AppUpdateError::NetworkFailed("下载安装包失败，请重试".to_string())))
    }

    /// Removes stale `mifibar-update-*` staging directories left in `%TEMP%` after previous self-updates.
    pub fn cleanup_stale_staging_dirs(max_age: Duration) {
        let temp_root = std::env::temp_dir();
        let Ok(entries) = std::fs::read_dir(&temp_root) else {
            return;
        };
        let now = SystemTime::now();
        for entry in entries.flatten() {
            let file_name = entry.file_name();
            let Some(name_str) = file_name.to_str() else {
                continue;
            };
            if !name_str.starts_with("mifibar-update-") {
                continue;
            }
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !meta.is_dir() {
                continue;
            }
            let age_ok = meta
                .modified()
                .ok()
                .and_then(|m| now.duration_since(m).ok())
                .is_some_and(|age| age >= max_age);
            if age_ok {
                let _ = std::fs::remove_dir_all(entry.path());
            }
        }
    }
}
