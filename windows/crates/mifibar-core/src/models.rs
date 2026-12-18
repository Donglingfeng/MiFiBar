use serde::de::{self, IgnoredAny, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::collections::HashSet;
use std::fmt;

// MARK: - Appearance & Accent

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AppAppearance {
    System,
    Light,
    Dark,
}

impl AppAppearance {
    pub const ALL_CASES: [Self; 3] = [Self::System, Self::Light, Self::Dark];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::System => "system",
            Self::Light => "light",
            Self::Dark => "dark",
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        match raw {
            "system" => Some(Self::System),
            "light" => Some(Self::Light),
            "dark" => Some(Self::Dark),
            _ => None,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::System => "跟随系统",
            Self::Light => "浅色",
            Self::Dark => "深色",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PresetAccent {
    Indigo,
    Blue,
    Teal,
    Green,
    Orange,
    Pink,
    Slate,
}

impl PresetAccent {
    pub const ALL_CASES: [Self; 7] = [
        Self::Indigo,
        Self::Blue,
        Self::Teal,
        Self::Green,
        Self::Orange,
        Self::Pink,
        Self::Slate,
    ];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Indigo => "indigo",
            Self::Blue => "blue",
            Self::Teal => "teal",
            Self::Green => "green",
            Self::Orange => "orange",
            Self::Pink => "pink",
            Self::Slate => "slate",
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        match raw {
            "indigo" => Some(Self::Indigo),
            "blue" => Some(Self::Blue),
            "teal" => Some(Self::Teal),
            "green" => Some(Self::Green),
            "orange" => Some(Self::Orange),
            "pink" => Some(Self::Pink),
            "slate" => Some(Self::Slate),
            _ => None,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::Indigo => "靛蓝紫",
            Self::Blue => "科技蓝",
            Self::Teal => "青绿",
            Self::Green => "翡翠绿",
            Self::Orange => "暖橙",
            Self::Pink => "玫红",
            Self::Slate => "石墨灰",
        }
    }

    pub fn light_hex(self) -> &'static str {
        match self {
            Self::Indigo => "#4F46E5",
            Self::Blue => "#2563EB",
            Self::Teal => "#0D9488",
            Self::Green => "#16A34A",
            Self::Orange => "#EA580C",
            Self::Pink => "#DB2777",
            Self::Slate => "#4B5563",
        }
    }

    pub fn dark_hex(self) -> &'static str {
        match self {
            Self::Indigo => "#6366F1",
            Self::Blue => "#3B82F6",
            Self::Teal => "#14B8A6",
            Self::Green => "#22C55E",
            Self::Orange => "#F97316",
            Self::Pink => "#EC4899",
            Self::Slate => "#9CA3AF",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MainTab {
    Overview,
    Devices,
    Sms,
    Sim,
}

impl MainTab {
    pub const ALL_CASES: [Self; 4] = [Self::Overview, Self::Devices, Self::Sms, Self::Sim];

    pub fn title(self) -> &'static str {
        match self {
            Self::Overview => "概览",
            Self::Devices => "设备",
            Self::Sms => "短信",
            Self::Sim => "切卡",
        }
    }
}

// MARK: - Domain Enums & Structs

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum SignalGrade {
    #[serde(rename = "优秀")]
    Excellent,
    #[serde(rename = "良好")]
    Good,
    #[serde(rename = "一般")]
    Fair,
    #[serde(rename = "较差")]
    Poor,
}

impl SignalGrade {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Excellent => "优秀",
            Self::Good => "良好",
            Self::Fair => "一般",
            Self::Poor => "较差",
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ThermalLevel {
    Normal,
    Warm,
    Hot,
    #[default]
    Unknown,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ZteDeviceFamily {
    #[default]
    F50Pro,
    U30Pro,
    V50,
    U30,
    M3,
    F40RedCap,
    F50,
    GenericZte,
}

impl ZteDeviceFamily {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::F50Pro => "f50Pro",
            Self::U30Pro => "u30Pro",
            Self::V50 => "v50",
            Self::U30 => "u30",
            Self::M3 => "m3",
            Self::F40RedCap => "f40RedCap",
            Self::F50 => "f50",
            Self::GenericZte => "genericZte",
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SimSlotScheme {
    #[default]
    F50ProDualPhysicalAndEsim,
    V50SinglePhysicalAndEsim,
    DualSlot01,
    SinglePhysical,
}

impl SimSlotScheme {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::F50ProDualPhysicalAndEsim => "f50ProDualPhysicalAndEsim",
            Self::V50SinglePhysicalAndEsim => "v50SinglePhysicalAndEsim",
            Self::DualSlot01 => "dualSlot01",
            Self::SinglePhysical => "singlePhysical",
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        match raw {
            "f50ProDualPhysicalAndEsim" => Some(Self::F50ProDualPhysicalAndEsim),
            "v50SinglePhysicalAndEsim" => Some(Self::V50SinglePhysicalAndEsim),
            "dualSlot01" => Some(Self::DualSlot01),
            "singlePhysical" => Some(Self::SinglePhysical),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WriteSupportTier {
    #[default]
    Verified,
    UnverifiedReadOnly,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ZteDeviceProfile {
    pub family: ZteDeviceFamily,
    pub display_name: String,
    pub sim_slot_scheme: SimSlotScheme,
    pub write_support_tier: WriteSupportTier,
    pub requires_auth_for_read: bool,
    pub default_supported_cards: Option<Vec<SimCardOption>>,
    pub probed_model_name: Option<String>,
    pub cached_hardware_version: Option<String>,
}

impl ZteDeviceProfile {
    pub fn new(
        family: ZteDeviceFamily,
        display_name: impl Into<String>,
        sim_slot_scheme: SimSlotScheme,
        write_support_tier: WriteSupportTier,
        requires_auth_for_read: bool,
        default_supported_cards: Option<Vec<SimCardOption>>,
        probed_model_name: Option<String>,
    ) -> Self {
        Self {
            family,
            display_name: display_name.into(),
            sim_slot_scheme,
            write_support_tier,
            requires_auth_for_read,
            default_supported_cards,
            probed_model_name,
            cached_hardware_version: None,
        }
    }

    pub fn with_cached_hardware_version(mut self, hw: Option<String>) -> Self {
        self.cached_hardware_version = hw.filter(|s| !s.trim().is_empty());
        self
    }

    pub fn f50_pro_default() -> Self {
        Self {
            family: ZteDeviceFamily::F50Pro,
            display_name: "F50 Pro".to_string(),
            sim_slot_scheme: SimSlotScheme::F50ProDualPhysicalAndEsim,
            write_support_tier: WriteSupportTier::Verified,
            requires_auth_for_read: false,
            default_supported_cards: None,
            probed_model_name: Some("MU3356".to_string()),
            cached_hardware_version: None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SimCardOption {
    Sim1,
    Sim2,
    EsimCM,
    EsimCT,
    EsimCU,
}

impl SimCardOption {
    pub const ALL_CASES: [Self; 5] = [
        Self::Sim1,
        Self::Sim2,
        Self::EsimCM,
        Self::EsimCT,
        Self::EsimCU,
    ];

    pub const DEFAULT_SUPPORTED_CARDS: [Self; 4] = [
        Self::Sim1,
        Self::Sim2,
        Self::EsimCT,
        Self::EsimCU,
    ];

    pub fn default_supported_cards() -> Vec<Self> {
        Self::DEFAULT_SUPPORTED_CARDS.to_vec()
    }

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Sim1 => "11",
            Self::Sim2 => "12",
            Self::EsimCM => "0",
            Self::EsimCT => "1",
            Self::EsimCU => "2",
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        match raw {
            "11" => Some(Self::Sim1),
            "12" => Some(Self::Sim2),
            "0" => Some(Self::EsimCM),
            "1" => Some(Self::EsimCT),
            "2" => Some(Self::EsimCU),
            _ => None,
        }
    }

    pub fn id(self) -> &'static str {
        self.raw_value()
    }

    pub fn short_title(self) -> &'static str {
        self.short_title_for(SimSlotScheme::F50ProDualPhysicalAndEsim)
    }

    pub fn full_title(self) -> &'static str {
        self.full_title_for(SimSlotScheme::F50ProDualPhysicalAndEsim)
    }

    pub fn is_built_in_esim(self) -> bool {
        self.is_built_in_esim_for(SimSlotScheme::F50ProDualPhysicalAndEsim)
    }

    pub fn short_title_for(self, scheme: SimSlotScheme) -> &'static str {
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim => match self {
                Self::Sim1 => "实体 SIM1",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "移动 eSIM",
                Self::EsimCT => "电信 eSIM",
                Self::EsimCU => "联通 eSIM",
            },
            SimSlotScheme::V50SinglePhysicalAndEsim => match self {
                Self::Sim1 => "外置 SIM",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "移动 eSIM",
                Self::EsimCT => "电信 eSIM",
                Self::EsimCU => "联通 eSIM",
            },
            SimSlotScheme::DualSlot01 => match self {
                Self::Sim1 => "卡槽 1",
                Self::Sim2 => "卡槽 2",
                Self::EsimCM => "移动 eSIM",
                Self::EsimCT => "电信 eSIM",
                Self::EsimCU => "联通 eSIM",
            },
            SimSlotScheme::SinglePhysical => match self {
                Self::Sim1 => "当前 SIM",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "移动 eSIM",
                Self::EsimCT => "电信 eSIM",
                Self::EsimCU => "联通 eSIM",
            },
        }
    }

    pub fn full_title_for(self, scheme: SimSlotScheme) -> &'static str {
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim => match self {
                Self::Sim1 => "实体 SIM1",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "内置移动 eSIM",
                Self::EsimCT => "内置电信 eSIM",
                Self::EsimCU => "内置联通 eSIM",
            },
            SimSlotScheme::V50SinglePhysicalAndEsim => match self {
                Self::Sim1 => "外置 SIM",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "内置移动 eSIM",
                Self::EsimCT => "内置电信 eSIM",
                Self::EsimCU => "内置联通 eSIM",
            },
            SimSlotScheme::DualSlot01 => match self {
                Self::Sim1 => "卡槽 1",
                Self::Sim2 => "卡槽 2",
                Self::EsimCM => "内置移动 eSIM",
                Self::EsimCT => "内置电信 eSIM",
                Self::EsimCU => "内置联通 eSIM",
            },
            SimSlotScheme::SinglePhysical => match self {
                Self::Sim1 => "当前 SIM",
                Self::Sim2 => "实体 SIM2",
                Self::EsimCM => "内置移动 eSIM",
                Self::EsimCT => "内置电信 eSIM",
                Self::EsimCU => "内置联通 eSIM",
            },
        }
    }

    pub fn is_built_in_esim_for(self, scheme: SimSlotScheme) -> bool {
        match scheme {
            SimSlotScheme::DualSlot01 | SimSlotScheme::SinglePhysical => false,
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                matches!(self, Self::EsimCM | Self::EsimCT | Self::EsimCU)
            }
        }
    }

    pub fn wire_slot_value(self, scheme: SimSlotScheme) -> Option<&'static str> {
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                Some(self.raw_value())
            }
            SimSlotScheme::DualSlot01 => match self {
                Self::Sim1 => Some("0"),
                Self::Sim2 => Some("1"),
                Self::EsimCM | Self::EsimCT | Self::EsimCU => Some(self.raw_value()),
            },
            SimSlotScheme::SinglePhysical => None,
        }
    }

    pub fn from_wire_slot(raw: &str, scheme: SimSlotScheme) -> Option<Self> {
        let trimmed = raw.trim();
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                Self::from_raw(trimmed)
            }
            SimSlotScheme::DualSlot01 => match trimmed {
                "0" | "11" => Some(Self::Sim1),
                "1" | "12" => Some(Self::Sim2),
                _ => None,
            },
            SimSlotScheme::SinglePhysical => Some(Self::Sim1),
        }
    }

    /// Maps `MU3353` (`USE_NEW_NV` / `simcard_active_slot_temp_web` & `SIM_SWITCH_SIMCARD` `card_index`) wire values:
    /// `"0"` = physical SIM1, `"4"` = physical SIM2, `"1"` = Telecom eSIM (CT), `"2"` = Mobile eSIM (CM), `"3"` = Unicom eSIM (CU).
    pub fn from_active_slot_temp_web(raw: &str) -> Option<Self> {
        match raw.trim() {
            "0" => Some(Self::Sim1),
            "4" => Some(Self::Sim2),
            "1" => Some(Self::EsimCT),
            "2" => Some(Self::EsimCM),
            "3" => Some(Self::EsimCU),
            _ => None,
        }
    }

    pub fn active_slot_temp_web_card_index(self) -> &'static str {
        match self {
            Self::Sim1 => "0",
            Self::Sim2 => "4",
            Self::EsimCT => "1",
            Self::EsimCM => "2",
            Self::EsimCU => "3",
        }
    }
}

impl Serialize for SimCardOption {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(self.raw_value())
    }
}

impl<'de> Deserialize<'de> for SimCardOption {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let s = String::deserialize(deserializer)?;
        Self::from_raw(&s).ok_or_else(|| de::Error::custom(format!("invalid SimCardOption: {s}")))
    }
}

fn default_device_title() -> String {
    "MiFiBar".to_string()
}
fn default_network_badge() -> String {
    "无服务".to_string()
}
fn default_ppp_status_text() -> String {
    "未连接".to_string()
}
fn default_carrier_name() -> String {
    "未知运营商".to_string()
}
fn default_em_dash() -> String {
    "—".to_string()
}
fn default_modulation_summary() -> String {
    "调制 —".to_string()
}
fn default_pci_text() -> String {
    "PCI —".to_string()
}
fn default_supported_cards_vec() -> Vec<SimCardOption> {
    SimCardOption::default_supported_cards()
}
fn default_device_display_name() -> String {
    "F50 Pro".to_string()
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OverviewSnapshot {
    #[serde(default = "default_device_title")]
    pub device_title: String,
    #[serde(default = "default_network_badge")]
    pub network_badge: String,
    #[serde(default)]
    pub primary_band: Option<String>,
    #[serde(default)]
    pub is_connected: bool,
    #[serde(default = "default_ppp_status_text")]
    pub ppp_status_text: String,
    #[serde(default = "default_carrier_name")]
    pub carrier_name: String,
    #[serde(default)]
    pub active_sim: Option<SimCardOption>,
    #[serde(rename = "signalBars4", default)]
    pub signal_bars_4: i32,
    #[serde(default)]
    pub download_mbps: Option<f64>,
    #[serde(default)]
    pub upload_mbps: Option<f64>,
    #[serde(default = "default_em_dash")]
    pub qci_summary: String,
    #[serde(default)]
    pub cpu_temp_c: Option<i32>,
    #[serde(default)]
    pub thermal_level: ThermalLevel,
    #[serde(default = "default_em_dash")]
    pub band_summary: String,
    #[serde(default)]
    pub qci_label: Option<String>,
    #[serde(default)]
    pub compact_modulation_text: Option<String>,
    #[serde(default)]
    pub rsrp: Option<f64>,
    #[serde(default)]
    pub rsrp_grade: Option<SignalGrade>,
    #[serde(default)]
    pub sinr: Option<f64>,
    #[serde(default)]
    pub sinr_grade: Option<SignalGrade>,
    #[serde(default)]
    pub rsrq: Option<f64>,
    #[serde(default)]
    pub rsrq_grade: Option<SignalGrade>,
    #[serde(default = "default_modulation_summary")]
    pub modulation_summary: String,
    #[serde(default = "default_pci_text")]
    pub pci_text: String,
    #[serde(default)]
    pub device_raw_used_bytes: u64,
    #[serde(default)]
    pub has_valid_device_raw_bytes: Option<bool>,
    #[serde(default)]
    pub unread_sms_count: usize,
    #[serde(default)]
    pub firmware_version: String,
    #[serde(default)]
    pub cr_version: String,
    #[serde(default)]
    pub hardware_version: String,
    #[serde(default)]
    pub model_name: String,
    #[serde(default)]
    pub is_dual_sim_smart_switch_on: bool,
    #[serde(default = "default_supported_cards_vec")]
    pub supported_cards: Vec<SimCardOption>,
    #[serde(default)]
    pub device_family: ZteDeviceFamily,
    #[serde(default = "default_device_display_name")]
    pub device_display_name: String,
    #[serde(default)]
    pub sim_slot_scheme: SimSlotScheme,
    #[serde(default)]
    pub write_support_tier: WriteSupportTier,
    #[serde(default)]
    pub requires_auth_for_read: bool,
    #[serde(default)]
    pub is_locked_awaiting_read_password: bool,
    #[serde(default)]
    pub read_auth_error_message: Option<String>,
    #[serde(default)]
    pub battery_percent: Option<i32>,
    #[serde(default)]
    pub is_battery_charging: bool,
}

impl Default for OverviewSnapshot {
    fn default() -> Self {
        Self {
            device_title: default_device_title(),
            network_badge: default_network_badge(),
            primary_band: None,
            is_connected: false,
            ppp_status_text: default_ppp_status_text(),
            carrier_name: default_carrier_name(),
            active_sim: None,
            signal_bars_4: 0,
            download_mbps: None,
            upload_mbps: None,
            qci_summary: default_em_dash(),
            cpu_temp_c: None,
            thermal_level: ThermalLevel::Unknown,
            band_summary: default_em_dash(),
            qci_label: None,
            compact_modulation_text: None,
            rsrp: None,
            rsrp_grade: None,
            sinr: None,
            sinr_grade: None,
            rsrq: None,
            rsrq_grade: None,
            modulation_summary: default_modulation_summary(),
            pci_text: default_pci_text(),
            device_raw_used_bytes: 0,
            has_valid_device_raw_bytes: None,
            unread_sms_count: 0,
            firmware_version: String::new(),
            cr_version: String::new(),
            hardware_version: String::new(),
            model_name: String::new(),
            is_dual_sim_smart_switch_on: false,
            supported_cards: default_supported_cards_vec(),
            device_family: ZteDeviceFamily::F50Pro,
            device_display_name: default_device_display_name(),
            sim_slot_scheme: SimSlotScheme::F50ProDualPhysicalAndEsim,
            write_support_tier: WriteSupportTier::Verified,
            requires_auth_for_read: false,
            is_locked_awaiting_read_password: false,
            read_auth_error_message: None,
            battery_percent: None,
            is_battery_charging: false,
        }
    }
}

impl OverviewSnapshot {
    pub fn top_pill_text(&self) -> String {
        if self.network_badge != "无服务" {
            if let Some(band) = self.primary_band.as_deref().map(str::trim) {
                if !band.is_empty() {
                    return format!("{} · {}", self.network_badge, band);
                }
            }
        }
        self.network_badge.clone()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConnectedDevice {
    pub id: String,
    pub display_mac: String,
    pub wire_mac: String,
    #[serde(default)]
    pub raw_wire_mac: String,
    pub name: String,
    pub ip: String,
    pub is_self: bool,
}

impl ConnectedDevice {
    pub fn new(
        id: impl Into<String>,
        display_mac: impl Into<String>,
        wire_mac: impl Into<String>,
        name: impl Into<String>,
        ip: impl Into<String>,
        is_self: bool,
    ) -> Self {
        let wire = wire_mac.into();
        Self {
            id: id.into(),
            display_mac: display_mac.into(),
            raw_wire_mac: wire.clone(),
            wire_mac: wire,
            name: name.into(),
            ip: ip.into(),
            is_self,
        }
    }

    pub fn with_raw_wire_mac(mut self, raw_wire_mac: impl Into<String>) -> Self {
        self.raw_wire_mac = raw_wire_mac.into();
        self
    }

    pub fn effective_raw_wire_mac(&self) -> &str {
        if self.raw_wire_mac.trim().is_empty() {
            &self.wire_mac
        } else {
            &self.raw_wire_mac
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BlockedDevice {
    pub id: String,
    pub display_mac: String,
    pub wire_mac: String,
    pub name: String,
}

impl BlockedDevice {
    pub fn new(
        id: impl Into<String>,
        display_mac: impl Into<String>,
        wire_mac: impl Into<String>,
        name: impl Into<String>,
    ) -> Self {
        Self {
            id: id.into(),
            display_mac: display_mac.into(),
            wire_mac: wire_mac.into(),
            name: name.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SmsTag {
    Unknown = -1,
    Read = 0,
    Unread = 1,
    Sent = 2,
    Failed = 3,
    Draft = 4,
}

impl SmsTag {
    pub fn from_code(code: i64) -> Self {
        match code {
            0 => Self::Read,
            1 => Self::Unread,
            2 => Self::Sent,
            3 => Self::Failed,
            4 => Self::Draft,
            _ => Self::Unknown,
        }
    }

    pub fn code(self) -> i32 {
        self as i32
    }

    /// Strictly limits bulk cleanup (`清空已读` / `删最早 20 条`) to explicitly recognized non-unread states.
    pub fn is_batch_deletable(self) -> bool {
        matches!(self, Self::Read | Self::Sent | Self::Failed)
    }
}

impl Serialize for SmsTag {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_i32(self.code())
    }
}

impl<'de> Deserialize<'de> for SmsTag {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let code = i64::deserialize(deserializer)?;
        Ok(Self::from_code(code))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmsItem {
    pub id: String,
    pub number: String,
    pub body: String,
    pub display_time: String,
    pub raw_date: String,
    pub tag: SmsTag,
    pub otp_code: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SimTrafficSummary {
    pub card_label: String,
    pub used_bytes: u64,
    pub daily_used_bytes: u64,
    pub device_counter_bytes: u64,
    #[serde(rename = "quotaGB", alias = "quotaGb")]
    pub quota_gb: f64,
    pub reset_day: i32,
    #[serde(rename = "usedGB", alias = "usedGb")]
    pub used_gb: f64,
    #[serde(rename = "dailyUsedGB", alias = "dailyUsedGb")]
    pub daily_used_gb: f64,
    #[serde(rename = "deviceCounterGB", alias = "deviceCounterGb")]
    pub device_counter_gb: f64,
    #[serde(rename = "remainingGB", alias = "remainingGb")]
    pub remaining_gb: f64,
    pub progress_fraction: f64,
    pub is_over_quota: bool,
    #[serde(default)]
    pub has_possible_gap: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gap_notice_text: Option<String>,
}

impl SimTrafficSummary {
    pub const BYTES_PER_GIB: f64 = 1_073_741_824.0; // 1024^3 bytes

    pub fn new(
        card_label: impl Into<String>,
        used_bytes: u64,
        daily_used_bytes: u64,
        device_counter_bytes: u64,
        quota_gb: f64,
        reset_day: i32,
    ) -> Self {
        let clean_quota = if quota_gb.is_finite() {
            quota_gb.clamp(0.0, 1_048_576.0)
        } else {
            0.0
        };
        let clean_reset_day = reset_day.clamp(1, 28);

        let used = (used_bytes as f64) / Self::BYTES_PER_GIB;
        let daily_used = (daily_used_bytes as f64) / Self::BYTES_PER_GIB;
        let dev_used = (device_counter_bytes as f64) / Self::BYTES_PER_GIB;

        let (remaining_gb, progress_fraction, is_over_quota) = if clean_quota > 0.0 {
            (
                (clean_quota - used).max(0.0),
                (used / clean_quota).clamp(0.0, 1.0),
                used > clean_quota,
            )
        } else {
            (0.0, 0.0, false)
        };

        Self {
            card_label: card_label.into(),
            used_bytes,
            daily_used_bytes,
            device_counter_bytes,
            quota_gb: clean_quota,
            reset_day: clean_reset_day,
            used_gb: used,
            daily_used_gb: daily_used,
            device_counter_gb: dev_used,
            remaining_gb,
            progress_fraction,
            is_over_quota,
            has_possible_gap: false,
            gap_notice_text: None,
        }
    }

    pub fn with_gap(
        mut self,
        has_possible_gap: bool,
        gap_notice_text: Option<String>,
    ) -> Self {
        self.has_possible_gap = has_possible_gap;
        self.gap_notice_text = if has_possible_gap {
            gap_notice_text
        } else {
            None
        };
        self
    }

    pub fn cycle_used_label(&self) -> &'static str {
        if self.reset_day == 1 {
            "本月已用"
        } else {
            "本账期已用"
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmsCounterInfo {
    pub code_units: usize,
    pub current_cap: usize,
    pub parts: usize,
    pub max_parts: usize,
    pub is_over_limit: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LocalNetworkIdentity {
    pub ipv4_addresses: HashSet<String>,
    pub mac_addresses_lower: HashSet<String>,
}

impl LocalNetworkIdentity {
    pub fn new(ipv4_addresses: HashSet<String>, mac_addresses_lower: HashSet<String>) -> Self {
        Self {
            ipv4_addresses,
            mac_addresses_lower,
        }
    }
}

// MARK: - FlexibleScalar & MAC Normalization

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct FlexibleScalar {
    pub string_value: String,
    pub is_null: bool,
}

impl FlexibleScalar {
    pub fn new(string_value: impl Into<String>, is_null: bool) -> Self {
        Self {
            string_value: string_value.into(),
            is_null,
        }
    }

    pub fn from_str_val(string_value: impl Into<String>) -> Self {
        Self {
            string_value: string_value.into(),
            is_null: false,
        }
    }

    pub fn trimmed(&self) -> &str {
        self.string_value.trim()
    }

    pub fn int_value(&self) -> Option<i64> {
        self.trimmed().parse::<i64>().ok()
    }

    pub fn uint64_value(&self) -> Option<u64> {
        let t = self.trimmed();
        if t.is_empty() {
            return None;
        }
        if let Ok(u) = t.parse::<u64>() {
            return Some(u);
        }
        if let Ok(d) = t.parse::<f64>() {
            if d >= 0.0 && d.is_finite() && d < 18_446_744_073_709_551_616.0 {
                return Some(d as u64);
            }
        }
        None
    }

    pub fn double_value(&self) -> Option<f64> {
        let t = self.trimmed();
        if t.is_empty() {
            return None;
        }
        t.parse::<f64>().ok()
    }
}

impl<'de> Deserialize<'de> for FlexibleScalar {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct FlexibleScalarVisitor;

        impl<'de> Visitor<'de> for FlexibleScalarVisitor {
            type Value = FlexibleScalar;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("a string, number, boolean, or null")
            }

            fn visit_unit<E>(self) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new("", true))
            }

            fn visit_none<E>(self) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new("", true))
            }

            fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
            where
                D: Deserializer<'de>,
            {
                deserializer.deserialize_any(self)
            }

            fn visit_bool<E>(self, v: bool) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new(if v { "1" } else { "0" }, false))
            }

            fn visit_i64<E>(self, v: i64) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new(v.to_string(), false))
            }

            fn visit_u64<E>(self, v: u64) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new(v.to_string(), false))
            }

            fn visit_f64<E>(self, v: f64) -> Result<Self::Value, E> {
                let s = if v.is_finite()
                    && v.fract() == 0.0
                    && (-9_223_372_036_854_775_808.0..9_223_372_036_854_775_808.0).contains(&v)
                {
                    (v as i64).to_string()
                } else if v.is_finite()
                    && v.fract() == 0.0
                    && (0.0..18_446_744_073_709_551_616.0).contains(&v)
                {
                    (v as u64).to_string()
                } else {
                    v.to_string()
                };
                Ok(FlexibleScalar::new(s, false))
            }

            fn visit_str<E>(self, v: &str) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new(v, false))
            }

            fn visit_string<E>(self, v: String) -> Result<Self::Value, E> {
                Ok(FlexibleScalar::new(v, false))
            }

            fn visit_seq<A>(self, mut seq: A) -> Result<Self::Value, A::Error>
            where
                A: SeqAccess<'de>,
            {
                while seq.next_element::<IgnoredAny>()?.is_some() {}
                Ok(FlexibleScalar::new("", true))
            }

            fn visit_map<M>(self, mut map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                while map.next_entry::<IgnoredAny, IgnoredAny>()?.is_some() {}
                Ok(FlexibleScalar::new("", true))
            }
        }

        deserializer.deserialize_any(FlexibleScalarVisitor)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NormalizedMac {
    pub wire_lower: String,
    pub display_upper: String,
}

pub struct MacAddressHelper;

impl MacAddressHelper {
    /// Normalizes a colon- or hyphen-separated MAC into zero-padded lowercase ("02:00:5e:10:00:01")
    /// and uppercase ("02:00:5E:10:00:01").
    pub fn normalize(raw: &str) -> Option<NormalizedMac> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        let sep = if trimmed.contains('-') { '-' } else { ':' };
        let parts: Vec<&str> = trimmed.split(sep).collect();
        if parts.len() != 6 {
            return None;
        }
        let mut bytes = [0u8; 6];
        for (i, part) in parts.iter().enumerate() {
            if !(1..=2).contains(&part.len()) {
                return None;
            }
            bytes[i] = u8::from_str_radix(part, 16).ok()?;
        }
        if bytes.iter().all(|&b| b == 0) {
            return None;
        }
        let wire_lower = format!(
            "{:02x}:{:02x}:{:02x}:{:02x}:{:02x}:{:02x}",
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
        );
        let display_upper = format!(
            "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
        );
        Some(NormalizedMac {
            wire_lower,
            display_upper,
        })
    }

    /// Validates a MAC address and returns colon-separated 2-digit octets while preserving original hex letter casing
    /// (needed for ZTE `EDIT_HOSTNAME`, because Web UI `/js/wifi/station_info.js` compares `hostNameList.mac == station.mac_addr` case-sensitively).
    pub fn normalize_preserving_case(raw: &str) -> Option<String> {
        let trimmed = raw.trim();
        Self::normalize(trimmed)?;
        let sep = if trimmed.contains('-') { '-' } else { ':' };
        let parts: Vec<&str> = trimmed.split(sep).collect();
        if parts.len() != 6 {
            return None;
        }
        let mut out = String::with_capacity(17);
        for (idx, part) in parts.iter().enumerate() {
            if idx > 0 {
                out.push(':');
            }
            if part.len() == 1 {
                out.push('0');
            }
            out.push_str(part);
        }
        Some(out)
    }
}
