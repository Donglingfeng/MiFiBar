use crate::crypto_validate::{CivilTimeZone, OtpExtractor, ZteCrypto, ZteDateFormatter};
use crate::models::{
    BlockedDevice, ConnectedDevice, FlexibleScalar, MacAddressHelper, OverviewSnapshot,
    SignalGrade, SimCardOption, SimSlotScheme, SmsItem, SmsTag, ThermalLevel, WriteSupportTier,
    ZteDeviceFamily, ZteDeviceProfile,
};
use base64::Engine;
use serde::de::{self, IgnoredAny, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer};
use serde_json::Value;
use std::cmp::Ordering;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt;
use std::time::SystemTime;

#[derive(Debug, Clone, PartialEq)]
pub struct ParsedOverviewResult {
    pub snapshot: OverviewSnapshot,
    pub modem_main_state: String,
    pub sim_iccid: String,
    pub rx_bytes: Option<u64>,
    pub tx_bytes: Option<u64>,
    pub monthly_time_seconds: Option<u64>,
    pub user_ip_addr: String,
    pub raw_stations: Vec<RawStationEntry>,
    pub radio_cell_identity: Option<String>,
    pub loginfo: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawStationEntry {
    pub mac_addr: Option<FlexibleScalar>,
    pub hostname: Option<FlexibleScalar>,
    pub ip_addr: Option<FlexibleScalar>,
}

fn pick_first_non_empty_scalar(
    primary: Option<FlexibleScalar>,
    fallbacks: [Option<FlexibleScalar>; 2],
) -> Option<FlexibleScalar> {
    if let Some(ref p) = primary {
        if !p.trimmed().is_empty() {
            return primary;
        }
    }
    let mut first_present = primary;
    for candidate in fallbacks {
        if let Some(ref c) = candidate {
            if !c.trimmed().is_empty() {
                return candidate;
            }
            if first_present.is_none() {
                first_present = candidate;
            }
        }
    }
    first_present
}

fn deserialize_station_map<'de, M>(mut map: M) -> Result<RawStationEntry, M::Error>
where
    M: MapAccess<'de>,
{
    let mut mac_addr = None;
    let mut alt_mac = None;
    let mut hostname = None;
    let mut alt_host_name = None;
    let mut alt_device_name = None;
    let mut ip_addr = None;
    let mut alt_ip = None;
    while let Some(k) = map.next_key::<String>()? {
        match k.as_str() {
            "mac_addr" => mac_addr = Some(map.next_value::<FlexibleScalar>()?),
            "mac" => alt_mac = Some(map.next_value::<FlexibleScalar>()?),
            "hostname" => hostname = Some(map.next_value::<FlexibleScalar>()?),
            "host_name" => alt_host_name = Some(map.next_value::<FlexibleScalar>()?),
            "device_name" => alt_device_name = Some(map.next_value::<FlexibleScalar>()?),
            "ip_addr" => ip_addr = Some(map.next_value::<FlexibleScalar>()?),
            "ip" => alt_ip = Some(map.next_value::<FlexibleScalar>()?),
            _ => {
                let _ = map.next_value::<IgnoredAny>()?;
            }
        }
    }
    Ok(RawStationEntry {
        mac_addr: pick_first_non_empty_scalar(mac_addr, [alt_mac, None]),
        hostname: pick_first_non_empty_scalar(hostname, [alt_host_name, alt_device_name]),
        ip_addr: pick_first_non_empty_scalar(ip_addr, [alt_ip, None]),
    })
}

impl<'de> Deserialize<'de> for RawStationEntry {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct StationEntryVisitor;
        impl<'de> Visitor<'de> for StationEntryVisitor {
            type Value = RawStationEntry;
            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a station entry object")
            }
            fn visit_map<M>(self, map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                deserialize_station_map(map)
            }
        }
        deserializer.deserialize_map(StationEntryVisitor)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ParseError {
    InvalidJson,
    ModelMismatch { found: String },
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidJson => write!(f, "无法解析设备响应数据"),
            Self::ModelMismatch { found } => {
                if found.is_empty() {
                    write!(f, "未能识别到受支持的中兴随身 Wi-Fi")
                } else {
                    write!(f, "目标网关型号不受支持 ({found})")
                }
            }
        }
    }
}

impl std::error::Error for ParseError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AclWireResponse {
    pub acl_mode: String,
    pub white_mac_list: String,
    pub white_name_list: String,
    pub black_mac_list: String,
    pub black_name_list: String,
    pub has_complete_fields: bool,
}

impl Default for AclWireResponse {
    fn default() -> Self {
        Self {
            acl_mode: "0".to_string(),
            white_mac_list: String::new(),
            white_name_list: String::new(),
            black_mac_list: String::new(),
            black_name_list: String::new(),
            has_complete_fields: false,
        }
    }
}

impl AclWireResponse {
    pub fn from_json_slice(data: &[u8]) -> Option<Self> {
        #[derive(Deserialize)]
        struct Wire {
            #[serde(rename = "AclMode")]
            acl_mode: Option<FlexibleScalar>,
            #[serde(rename = "WhiteMacList")]
            white_mac_list: Option<FlexibleScalar>,
            #[serde(rename = "WhiteNameList")]
            white_name_list: Option<FlexibleScalar>,
            #[serde(rename = "BlackMacList")]
            black_mac_list: Option<FlexibleScalar>,
            #[serde(rename = "BlackNameList")]
            black_name_list: Option<FlexibleScalar>,
        }

        let w: Wire = serde_json::from_slice(data).ok()?;
        let fields = [
            &w.acl_mode,
            &w.white_mac_list,
            &w.white_name_list,
            &w.black_mac_list,
            &w.black_name_list,
        ];
        let has_complete = fields.iter().all(|f| matches!(f, Some(s) if !s.is_null));
        Some(Self {
            acl_mode: w
                .acl_mode
                .map(|s| s.trimmed().to_string())
                .unwrap_or_default(),
            white_mac_list: w
                .white_mac_list
                .map(|s| s.string_value)
                .unwrap_or_default(),
            white_name_list: w
                .white_name_list
                .map(|s| s.string_value)
                .unwrap_or_default(),
            black_mac_list: w
                .black_mac_list
                .map(|s| s.string_value)
                .unwrap_or_default(),
            black_name_list: w
                .black_name_list
                .map(|s| s.string_value)
                .unwrap_or_default(),
            has_complete_fields: has_complete,
        })
    }
}

struct StationListField(Option<Vec<RawStationEntry>>);

impl<'de> Deserialize<'de> for StationListField {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct StationListVisitor;

        impl<'de> Visitor<'de> for StationListVisitor {
            type Value = StationListField;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("an optional array of station entries")
            }

            fn visit_seq<A>(self, mut seq: A) -> Result<Self::Value, A::Error>
            where
                A: SeqAccess<'de>,
            {
                struct LenientStation(Option<RawStationEntry>);
                impl<'de> Deserialize<'de> for LenientStation {
                    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
                    where
                        D: Deserializer<'de>,
                    {
                        struct LenientStationVisitor;
                        impl<'de> Visitor<'de> for LenientStationVisitor {
                            type Value = LenientStation;
                            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                                f.write_str("a station object or ignored value")
                            }
                            fn visit_map<M>(self, map: M) -> Result<Self::Value, M::Error>
                            where
                                M: MapAccess<'de>,
                            {
                                Ok(LenientStation(Some(deserialize_station_map(map)?)))
                            }
                            fn visit_unit<E>(self) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_none<E>(self) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_some<D>(self, d: D) -> Result<Self::Value, D::Error>
                            where
                                D: Deserializer<'de>,
                            {
                                d.deserialize_any(self)
                            }
                            fn visit_bool<E>(self, _: bool) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_i64<E>(self, _: i64) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_u64<E>(self, _: u64) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_f64<E>(self, _: f64) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_str<E>(self, _: &str) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_string<E>(self, _: String) -> Result<Self::Value, E> {
                                Ok(LenientStation(None))
                            }
                            fn visit_seq<S>(self, mut s: S) -> Result<Self::Value, S::Error>
                            where
                                S: SeqAccess<'de>,
                            {
                                while s.next_element::<IgnoredAny>()?.is_some() {}
                                Ok(LenientStation(None))
                            }
                        }
                        deserializer.deserialize_any(LenientStationVisitor)
                    }
                }

                let mut entries = Vec::with_capacity(seq.size_hint().unwrap_or(0));
                while let Some(LenientStation(item)) = seq.next_element::<LenientStation>()? {
                    if let Some(entry) = item {
                        entries.push(entry);
                    }
                }
                Ok(StationListField(Some(entries)))
            }

            fn visit_unit<E>(self) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_none<E>(self) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
            where
                D: Deserializer<'de>,
            {
                deserializer.deserialize_any(self)
            }
            fn visit_bool<E>(self, _: bool) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_i64<E>(self, _: i64) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_u64<E>(self, _: u64) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_f64<E>(self, _: f64) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_str<E>(self, _: &str) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_string<E>(self, _: String) -> Result<Self::Value, E> {
                Ok(StationListField(None))
            }
            fn visit_map<M>(self, mut map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                while map.next_entry::<IgnoredAny, IgnoredAny>()?.is_some() {}
                Ok(StationListField(None))
            }
        }

        deserializer.deserialize_any(StationListVisitor)
    }
}

enum NetworkInfoField {
    Map(HashMap<String, FlexibleScalar>),
    Scalar(FlexibleScalar),
}

impl<'de> Deserialize<'de> for NetworkInfoField {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct NetInfoVisitor;

        impl<'de> Visitor<'de> for NetInfoVisitor {
            type Value = NetworkInfoField;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a network_information object or scalar")
            }

            fn visit_map<M>(self, mut map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                let mut out = HashMap::with_capacity(map.size_hint().unwrap_or(0));
                while let Some((k, v)) = map.next_entry::<String, FlexibleScalar>()? {
                    out.insert(k, v);
                }
                Ok(NetworkInfoField::Map(out))
            }

            fn visit_unit<E>(self) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new("", true)))
            }
            fn visit_none<E>(self) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new("", true)))
            }
            fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
            where
                D: Deserializer<'de>,
            {
                deserializer.deserialize_any(self)
            }
            fn visit_bool<E>(self, v: bool) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(
                    if v { "1" } else { "0" },
                    false,
                )))
            }
            fn visit_i64<E>(self, v: i64) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(
                    v.to_string(),
                    false,
                )))
            }
            fn visit_u64<E>(self, v: u64) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(
                    v.to_string(),
                    false,
                )))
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
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(s, false)))
            }
            fn visit_str<E>(self, v: &str) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(v, false)))
            }
            fn visit_string<E>(self, v: String) -> Result<Self::Value, E> {
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new(v, false)))
            }
            fn visit_seq<A>(self, mut seq: A) -> Result<Self::Value, A::Error>
            where
                A: SeqAccess<'de>,
            {
                while seq.next_element::<IgnoredAny>()?.is_some() {}
                Ok(NetworkInfoField::Scalar(FlexibleScalar::new("", true)))
            }
        }

        deserializer.deserialize_any(NetInfoVisitor)
    }
}

struct OverviewWirePayload {
    station_list: Option<Vec<RawStationEntry>>,
    lan_station_list: Option<Vec<RawStationEntry>>,
    network_information: Option<HashMap<String, FlexibleScalar>>,
    scalars: HashMap<String, FlexibleScalar>,
}

impl<'de> Deserialize<'de> for OverviewWirePayload {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct OverviewPayloadVisitor;

        impl<'de> Visitor<'de> for OverviewPayloadVisitor {
            type Value = OverviewWirePayload;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a JSON object containing router overview telemetry")
            }

            fn visit_map<M>(self, mut map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                let mut station_list = None;
                let mut lan_station_list = None;
                let mut network_information = None;
                let mut scalars = HashMap::with_capacity(map.size_hint().unwrap_or(32));

                while let Some(k) = map.next_key::<String>()? {
                    match k.as_str() {
                        "station_list" => {
                            station_list = map.next_value::<StationListField>()?.0;
                        }
                        "lan_station_list" => {
                            lan_station_list = map.next_value::<StationListField>()?.0;
                        }
                        "network_information" => match map.next_value::<NetworkInfoField>()? {
                            NetworkInfoField::Map(net_map) => {
                                network_information = Some(net_map);
                            }
                            NetworkInfoField::Scalar(sc) => {
                                scalars.insert(k, sc);
                            }
                        },
                        _ => {
                            let sc = map.next_value::<FlexibleScalar>()?;
                            scalars.insert(k, sc);
                        }
                    }
                }

                Ok(OverviewWirePayload {
                    station_list,
                    lan_station_list,
                    network_information,
                    scalars,
                })
            }
        }

        deserializer.deserialize_map(OverviewPayloadVisitor).map_err(de::Error::custom)
    }
}

impl OverviewWirePayload {
    fn from_slice(data: &[u8]) -> Result<Self, ParseError> {
        serde_json::from_slice::<Self>(data).map_err(|_| ParseError::InvalidJson)
    }

    fn scalar(&self, key: &str) -> Option<&FlexibleScalar> {
        if let Some(v) = self.scalars.get(key) {
            if !v.trimmed().is_empty() {
                return Some(v);
            }
        }
        self.network_information
            .as_ref()
            .and_then(|m| m.get(key))
            .or_else(|| self.scalars.get(key))
    }

    fn string(&self, key: &str) -> &str {
        self.scalar(key).map(|s| s.trimmed()).unwrap_or("")
    }

    fn has_key(&self, key: &str) -> bool {
        self.scalars.contains_key(key)
            || self
                .network_information
                .as_ref()
                .is_some_and(|m| m.contains_key(key))
    }

    fn merged_stations(&self) -> Vec<RawStationEntry> {
        let primary = self.station_list.clone().unwrap_or_default();
        let secondary = self.lan_station_list.clone().unwrap_or_default();
        if secondary.is_empty() {
            return primary;
        }
        let mut seen_macs = HashSet::new();
        let mut merged = Vec::with_capacity(primary.len() + secondary.len());
        for entry in primary.into_iter().chain(secondary) {
            let raw_mac = entry
                .mac_addr
                .as_ref()
                .map(|s| s.trimmed())
                .unwrap_or("");
            if let Some(norm) = MacAddressHelper::normalize(raw_mac) {
                if !seen_macs.insert(norm.wire_lower) {
                    continue;
                }
            }
            merged.push(entry);
        }
        merged
    }
}

struct ParsedRadioMetrics {
    badge: String,
    is_no_service: bool,
    primary_band: Option<String>,
    band_summary: String,
    qci_label: Option<String>,
    qci_summary: String,
    compact_modulation_text: Option<String>,
    modulation_summary: String,
    pci_text: String,
    rsrp: Option<f64>,
    rsrp_grade: Option<SignalGrade>,
    sinr: Option<f64>,
    sinr_grade: Option<SignalGrade>,
    rsrq: Option<f64>,
    rsrq_grade: Option<SignalGrade>,
    cell_identity: Option<String>,
}

pub struct TelemetryParser;

impl TelemetryParser {
    /// Original 37-field `MU3356` fast-path command list (`641` bytes) — kept byte-for-byte identical for 1-RTT zero regression.
    pub const OVERVIEW_CMD_LIST: &'static str = "network_information,Lte_ca_status,Nr_ca_status,qci_4g,qci_5g,ul_qam_4g,dl_qam_4g,ul_qam_5g,dl_qam_5g,network_type,ppp_status,network_signalbar,network_provider_fullname,flux_realtime_rx_thrpt,flux_realtime_tx_thrpt,sim_slot,sim_iccid,mc_modem_main_state,sms_unread_num,cpu_temperature,dl_ambr,ul_ambr,flux_monthly_rx_bytes,flux_monthly_tx_bytes,flux_monthly_time,wa_inner_version,cr_version,hardware_version,model_name,dual_sim_smart_switch,dual_sim_support,is_support_psim,is_support_esim_cm,is_support_esim_ct,is_support_esim_cu,user_ip_addr,station_list";

    pub const F50_PRO_OVERVIEW_CMD_LIST: &'static str = Self::OVERVIEW_CMD_LIST;

    /// Compact 17-field capability probe (`<= 280` bytes) for ambiguous non-`MU3356` ZTE models.
    pub const PROBE_CMD_LIST: &'static str = "model_name,device_market_name,wa_inner_version,cr_version,hardware_version,imei,network_type,ppp_status,mc_modem_main_state,modem_main_state,sim_slot,dual_sim_support,is_support_psim,is_support_esim_cm,is_support_esim_ct,is_support_esim_cu,battery_exist";

    /// Generic T760 multi-model command list (`38` fields, `609` bytes <= GoAhead 1KB limit).
    /// NEVER request top-level `nr_rsrp`, `nr_rsrq`, or `Nr_snr` here.
    pub const T760_GENERIC_CMD_LIST: &'static str = "network_information,Z5g_rsrp,Z5g_rsrq,Z5g_SINR,wan_active_band,Lte_ca_status,Nr_ca_status,network_type,ppp_status,network_signalbar,network_provider_fullname,flux_realtime_rx_thrpt,flux_realtime_tx_thrpt,realtime_rx_thrpt,realtime_tx_thrpt,flux_monthly_rx_bytes,flux_monthly_tx_bytes,flux_monthly_time,monthly_rx_bytes,monthly_tx_bytes,monthly_time,sim_slot,sim_iccid,mc_modem_main_state,modem_main_state,sms_unread_num,cpu_temperature,cpu_temp,battery_exist,battery_charging,battery_value,battery_vol_percent,wa_inner_version,cr_version,model_name,user_ip_addr,station_list,lan_station_list";

    /// ASR1903 5G RedCap (`F40` / `MU3650` / `U25S`) command list (`38` fields, `584` bytes).
    pub const F40_REDCAP_CMD_LIST: &'static str = "model_name,device_market_name,wa_inner_version,cr_version,dual_sim_support,imei,network_information,network_type,ppp_status,network_signalbar,network_provider_fullname,wan_active_band,Z5g_rsrp,Z5g_rsrq,Z5g_SINR,lte_rsrp,lte_rsrq,lte_snr,flux_realtime_rx_thrpt,flux_realtime_tx_thrpt,realtime_rx_thrpt,realtime_tx_thrpt,flux_monthly_rx_bytes,flux_monthly_tx_bytes,flux_monthly_time,monthly_rx_bytes,monthly_tx_bytes,monthly_time,sim_slot,sim_iccid,mc_modem_main_state,modem_main_state,sms_unread_num,cpu_temperature,battery_exist,battery_charging,battery_value,station_list";

    /// F50 Pro Refresh (`MU3353` / `ufi/MU3353` `USE_NEW_NV` + `IS_SUPPORT_RED_ENCRYPT`) command list (`38` fields, `624` bytes <= 680 budget).
    /// Queries `Operator`, `simcard_active_slot_temp_web`, `usim_esim_type`, `ThermSensorTemp_0`, `sms_dev_unread_num`, `sms_sim_unread_num`, `network_Z5g_CELLINFO_band`, `bandwidth`, `nr5g_nsa_bandwidth`, `network_lte_rsrp`, and `ppp_5g_*_qam`.
    pub const MU3353_CMD_LIST: &'static str = "model_name,wa_inner_version,cr_version,hardware_version,network_type,ppp_status,mc_modem_main_state,network_signalbar,network_provider_fullname,Operator,simcard_active_slot_temp_web,usim_esim_type,sim_smart_switch_enabled,sim_iccid,ThermSensorTemp_0,flux_realtime_rx_thrpt,flux_realtime_tx_thrpt,flux_monthly_rx_bytes,flux_monthly_tx_bytes,flux_monthly_time,sms_dev_unread_num,sms_sim_unread_num,Z5g_rsrp,Z5g_rsrq,Z5g_SINR,network_Z5g_CELLINFO_band,network_Z5g_CELL_ID,nr_multi_ca_scell_info,bandwidth,nr5g_nsa_bandwidth,network_lte_rsrp,lte_rsrq,network_sinr,wan_active_band,ppp_qci,ppp_5g_dl_qam,ppp_5g_ul_qam,user_ip_addr";

    /// Diagnostic-only supplementary radio, traffic, and thermal fields (`34` fields, `<= 580` bytes).
    /// NEVER request top-level `nr_rsrp`, `nr_rsrq`, or `Nr_snr` here (old F50 signal-blanking guard).
    pub const DIAGNOSTIC_RADIO_TRAFFIC_CMD_LIST: &'static str = "Z5g_pci,Z5g_sinr,Z5g_snr,network_Z5g_CELLINFO_band,nr5g_action_band,nr5g_pci,nr5g_rsrp,nr5g_rsrq,nr5g_snr,nr5g_sinr,lte_rsrp,network_lte_rsrp,lte_rsrq,lte_snr,network_sinr,lte_pci,lte_ca_pcell_band,network_provider,Operator,realtime_rx_bytes,realtime_tx_bytes,realtime_time,flux_realtime_rx_bytes,flux_realtime_tx_bytes,flux_realtime_time,total_rx_bytes,total_tx_bytes,flux_total_rx_bytes,flux_total_tx_bytes,ThermSensorTemp_0,wifi_chip_temp,pm_sensor_mdm,pm_modem_5g,modem_temp";

    /// Diagnostic-only supplementary SIM slot, eSIM, thermal, auth-state, and daily/total traffic fields (`29` fields, `<= 510` bytes).
    pub const DIAGNOSTIC_SIM_EXTRA_CMD_LIST: &'static str = "simcard_active_slot_temp_web,usim_esim_type,sim_smart_switch_enabled,cur_sim_slot,sim_select,sim_card_type,sim_card_slot,current_sim_slot,active_sim_slot,sim_status,sim_slot_status,dual_sim_slot,esim_status,esim_card_slot,esim_switch,sim_esim_switch,sim_modes,sim_switch_status,sim_type,simcard_roam,psim_select,chip_select,device_temp,soc_temp,thermal_temp,flux_daily_rx_bytes,flux_daily_tx_bytes,flux_monthly_total_bytes,loginfo";

    const FOREIGN_VENDOR_SUBSTRINGS: [&'static str; 24] = [
        "TP-LINK", "TPLINK", "ASUS", "NETGEAR", "HUAWEI", "HONOR", "XIAOMI", "REDMI",
        "MERCURY", "TENDA", "OPENWRT", "LEDE", "MIKROTIK", "UBNT", "UBIQUITI", "CISCO",
        "LINKSYS", "DLINK", "D-LINK", "H3C", "RUIJIE", "ARUBA", "PHICOMM", "SYNOLOGY",
    ];

    const FOREIGN_MODEL_PREFIXES: [&'static str; 7] = [
        "AX", "AC", "RT-", "TL-", "DIR-", "WNDR", "GL-",
    ];

    fn is_explicit_foreign_router_model(upper_model: &str) -> bool {
        if upper_model.is_empty() {
            return false;
        }
        Self::FOREIGN_VENDOR_SUBSTRINGS
            .iter()
            .any(|sub| upper_model.contains(sub))
            || Self::FOREIGN_MODEL_PREFIXES
                .iter()
                .any(|pfx| upper_model.starts_with(pfx))
    }

    pub fn has_unauthenticated_zte_hint(data: &[u8]) -> bool {
        let Ok(wire) = OverviewWirePayload::from_slice(data) else {
            return false;
        };
        !wire.string("wa_inner_version").is_empty() || !wire.string("cr_version").is_empty()
    }

    pub fn identify_profile(
        data: &[u8],
        allow_auth_subset: bool,
        fallback_profile: Option<&ZteDeviceProfile>,
    ) -> Result<ZteDeviceProfile, ParseError> {
        let wire = OverviewWirePayload::from_slice(data)?;
        Self::identify_profile_from_wire(&wire, allow_auth_subset, fallback_profile)
    }

    fn identify_profile_from_wire(
        wire: &OverviewWirePayload,
        allow_auth_subset: bool,
        fallback_profile: Option<&ZteDeviceProfile>,
    ) -> Result<ZteDeviceProfile, ParseError> {
        let model_name = wire.string("model_name");
        let upper_model = model_name.to_uppercase();
        let market_name = wire.string("device_market_name");
        let upper_market = market_name.to_uppercase();
        let wa_version = wire.string("wa_inner_version");
        let upper_wa = wa_version.to_uppercase();
        let cr_version = wire.string("cr_version");
        let upper_cr = cr_version.to_uppercase();
        let hw_version = wire.string("hardware_version");
        let resolved_hw = if !hw_version.is_empty() {
            Some(hw_version.to_string())
        } else {
            fallback_profile.and_then(|p| p.cached_hardware_version.clone())
        };
        let imei = wire.string("imei");

        // Step 0: MU3356 fast-path absolute priority
        if model_name == "MU3356" {
            let cards = Self::resolve_supported_cards(
                wire,
                ZteDeviceFamily::F50Pro,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                fallback_profile.and_then(|p| p.default_supported_cards.as_deref()),
            );
            return Ok(ZteDeviceProfile::new(
                ZteDeviceFamily::F50Pro,
                "F50 Pro",
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                WriteSupportTier::Verified,
                false,
                Some(cards),
                Some("MU3356".to_string()),
            )
            .with_cached_hardware_version(resolved_hw));
        }

        // Step 1: Reject explicit foreign routers & contradictory spoofed model names
        if Self::is_explicit_foreign_router_model(&upper_model) {
            return Err(ParseError::ModelMismatch {
                found: model_name.to_string(),
            });
        }
        if !upper_model.is_empty()
            && (upper_wa.contains("F50PRO") || upper_cr.contains("MU3356"))
            && upper_model != "MU3356"
            && upper_model != "MU3353"
            && !upper_model.contains("F50")
        {
            return Err(ParseError::ModelMismatch {
                found: model_name.to_string(),
            });
        }

        // Step 2: Match 7 verified ZTE families (longest prefix first: F50Pro > F50, U30Pro > U30)
        let matched: Option<(ZteDeviceFamily, String, bool)> = if upper_model == "MU3353"
            || upper_market.contains("F50 PRO")
            || upper_market.contains("F50PRO")
            || upper_wa.contains("F50PRO")
            || upper_wa.contains("MU3356")
            || upper_wa.contains("MU3353")
            || upper_cr.contains("MU3356")
            || upper_cr.contains("MU3353")
        {
            Some((ZteDeviceFamily::F50Pro, "F50 Pro".to_string(), false))
        } else if upper_model == "MU5358"
            || upper_model == "MU5353"
            || upper_model == "U5353"
            || upper_market.contains("U30 PRO")
            || upper_market.contains("U30PRO")
            || upper_wa.contains("U30PRO")
            || upper_wa.contains("MU5358")
            || upper_wa.contains("MU5353")
            || upper_wa.contains("U5353")
        {
            Some((ZteDeviceFamily::U30Pro, "U30 Pro".to_string(), false))
        } else if upper_model == "MU3351"
            || upper_market == "V50"
            || upper_market.contains("ZTE V50")
            || upper_wa.starts_with("V50")
            || upper_wa.contains("_V50")
            || upper_wa.contains("MU3351")
        {
            Some((ZteDeviceFamily::V50, "V50".to_string(), false))
        } else if upper_model == "MU5350"
            || upper_market == "U30"
            || upper_market.contains("U30 AIR")
            || upper_market.contains("U30AIR")
            || upper_market == "U20"
            || upper_wa.starts_with("U30")
            || upper_wa.contains("_U30")
            || upper_wa.starts_with("U20")
            || upper_wa.contains("_U20")
            || upper_wa.contains("MU5350")
        {
            let disp = if upper_market.contains("AIR") || upper_wa.contains("AIR") {
                "U30 Air"
            } else if upper_market.contains("U20")
                || upper_wa.starts_with("U20")
                || upper_wa.contains("_U20")
            {
                "U20"
            } else {
                "U30"
            };
            Some((ZteDeviceFamily::U30, disp.to_string(), false))
        } else if upper_model == "MU5352"
            || upper_market == "M3"
            || market_name.contains("流量大师")
            || upper_wa.starts_with("MU5352")
            || upper_wa.contains("_MU5352")
            || upper_wa.starts_with("M3")
            || upper_wa.contains("_M3")
        {
            Some((ZteDeviceFamily::M3, "M3".to_string(), false))
        } else if upper_model == "MU3650"
            || upper_market == "F40"
            || upper_market == "U25S"
            || upper_market.contains("F40")
            || upper_market.contains("U25S")
            || upper_wa.contains("F40")
            || upper_wa.contains("MU3650")
            || upper_wa.contains("U25S")
        {
            let disp = if upper_market.contains("U25S") || upper_wa.contains("U25S") {
                "U25S"
            } else {
                "F40"
            };
            Some((ZteDeviceFamily::F40RedCap, disp.to_string(), true))
        } else if upper_model == "MU300"
            || upper_market == "F50"
            || upper_wa.starts_with("F50")
            || upper_wa.contains("_F50")
            || upper_wa.contains("MU300")
        {
            Some((ZteDeviceFamily::F50, "F50".to_string(), false))
        } else {
            None
        };

        if let Some((family, display_name, req_read_auth)) = matched {
            let fb_scheme = fallback_profile
                .filter(|p| p.family == family)
                .map(|p| p.sim_slot_scheme);
            let fb_cards = fallback_profile
                .filter(|p| p.family == family)
                .and_then(|p| p.default_supported_cards.as_deref());
            let scheme = Self::resolve_sim_slot_scheme(wire, family, fb_scheme);
            let cards = Self::resolve_supported_cards(wire, family, scheme, fb_cards);
            let probed = if !model_name.is_empty() {
                Some(model_name.to_string())
            } else if upper_wa.contains("MU3353") || upper_cr.contains("MU3353") {
                Some("MU3353".to_string())
            } else if upper_wa.contains("MU3356") || upper_cr.contains("MU3356") {
                Some("MU3356".to_string())
            } else {
                fallback_profile.and_then(|p| p.probed_model_name.clone())
            };
            return Ok(ZteDeviceProfile::new(
                family,
                display_name,
                scheme,
                WriteSupportTier::Verified,
                req_read_auth,
                Some(cards),
                probed,
            )
            .with_cached_hardware_version(resolved_hw));
        }

        // Step 3a: Auth subset fallback
        if allow_auth_subset
            && model_name.is_empty()
            && market_name.is_empty()
            && wa_version.is_empty()
        {
            if let Some(fp) = fallback_profile {
                return Ok(fp.clone().with_cached_hardware_version(resolved_hw));
            }
        }

        // Step 3b: Strict /goform/ identity + state fingerprint check (captive portal defense)
        let has_zte_identity =
            !wa_version.is_empty() || !model_name.is_empty() || !market_name.is_empty();
        let has_zte_state = if allow_auth_subset {
            wire.has_key("loginfo")
                || wire.has_key("login_lock_time")
                || wire.has_key("psw_fail_num_str")
                || fallback_profile.is_some()
        } else {
            wire.has_key("ppp_status")
                || wire.has_key("network_type")
                || wire.has_key("mc_modem_main_state")
                || wire.has_key("modem_main_state")
                || wire.has_key("sim_slot")
                || !imei.is_empty()
                || wire.has_key("LD")
                || wire.has_key("loginfo")
        };

        if !(has_zte_identity && has_zte_state) {
            let found = if !model_name.is_empty() {
                model_name.to_string()
            } else {
                market_name.to_string()
            };
            return Err(ParseError::ModelMismatch { found });
        }

        // Step 3c: Preserve verified family discovered via probeCmdList when subsequent t760GenericCmdList omits device_market_name
        if !allow_auth_subset {
            if let Some(fp) = fallback_profile {
                if fp.family != ZteDeviceFamily::GenericZte
                    && !wire.has_key("device_market_name")
                    && fp.probed_model_name.as_deref().unwrap_or("") == model_name
                {
                    let scheme =
                        Self::resolve_sim_slot_scheme(wire, fp.family, Some(fp.sim_slot_scheme));
                    let cards = Self::resolve_supported_cards(
                        wire,
                        fp.family,
                        scheme,
                        fp.default_supported_cards.as_deref(),
                    );
                    let probed = if !model_name.is_empty() {
                        Some(model_name.to_string())
                    } else {
                        fp.probed_model_name.clone()
                    };
                    return Ok(ZteDeviceProfile::new(
                        fp.family,
                        fp.display_name.clone(),
                        scheme,
                        fp.write_support_tier,
                        fp.requires_auth_for_read,
                        Some(cards),
                        probed,
                    )
                    .with_cached_hardware_version(resolved_hw));
                }
            }
        }

        // Step 4: Generic ZTE fallback (experimental read-only by default)
        let generic_name = if !market_name.is_empty() {
            market_name
        } else if !model_name.is_empty() {
            model_name
        } else {
            wa_version
        };
        let fb_scheme = fallback_profile
            .filter(|p| p.family == ZteDeviceFamily::GenericZte)
            .map(|p| p.sim_slot_scheme);
        let fb_cards = fallback_profile
            .filter(|p| p.family == ZteDeviceFamily::GenericZte)
            .and_then(|p| p.default_supported_cards.as_deref());
        let scheme = Self::resolve_sim_slot_scheme(wire, ZteDeviceFamily::GenericZte, fb_scheme);
        let cards =
            Self::resolve_supported_cards(wire, ZteDeviceFamily::GenericZte, scheme, fb_cards);
        let probed = if !model_name.is_empty() {
            Some(model_name.to_string())
        } else {
            fallback_profile.and_then(|p| p.probed_model_name.clone())
        };

        Ok(ZteDeviceProfile::new(
            ZteDeviceFamily::GenericZte,
            generic_name,
            scheme,
            WriteSupportTier::UnverifiedReadOnly,
            false,
            Some(cards),
            probed,
        )
        .with_cached_hardware_version(resolved_hw))
    }

    fn parse_usim_esim_type_cards(raw: &str) -> Option<Vec<SimCardOption>> {
        let trimmed = raw.trim().to_lowercase();
        if trimmed.is_empty() {
            return None;
        }
        let tokens: HashSet<&str> = trimmed
            .split(|c: char| !c.is_alphanumeric())
            .filter(|s| !s.is_empty())
            .collect();
        if tokens.is_empty() {
            return None;
        }

        let mut cards = Vec::new();
        if tokens.contains("usim1")
            || tokens.contains("sim1")
            || tokens.contains("psim")
            || tokens.contains("psim1")
        {
            cards.push(SimCardOption::Sim1);
        }
        if tokens.contains("usim2") || tokens.contains("sim2") || tokens.contains("psim2") {
            cards.push(SimCardOption::Sim2);
        } else if tokens.contains("usim") && !tokens.contains("usim1") {
            // `home.js` treats bare `"usim"` as keeping both `#UsimDiv` and `#Usim2Div`
            if !cards.contains(&SimCardOption::Sim1) {
                cards.push(SimCardOption::Sim1);
            }
            if !cards.contains(&SimCardOption::Sim2) {
                cards.push(SimCardOption::Sim2);
            }
        }
        if tokens.contains("cm") || tokens.contains("esimcm") {
            cards.push(SimCardOption::EsimCM);
        }
        if tokens.contains("ct") || tokens.contains("esimct") {
            cards.push(SimCardOption::EsimCT);
        }
        if tokens.contains("cu") || tokens.contains("esimcu") {
            cards.push(SimCardOption::EsimCU);
        }
        if cards.is_empty() {
            None
        } else {
            Some(cards)
        }
    }

    fn resolve_sim_slot_scheme(
        wire: &OverviewWirePayload,
        family: ZteDeviceFamily,
        fallback_scheme: Option<SimSlotScheme>,
    ) -> SimSlotScheme {
        let sim_slot = wire.string("sim_slot");
        let temp_web_slot = wire.string("simcard_active_slot_temp_web");
        let usim_esim_cards = Self::parse_usim_esim_type_cards(wire.string("usim_esim_type"));
        let dual_sim = wire.string("dual_sim_support");
        let has_any_esim = wire.string("is_support_esim_cm") == "1"
            || wire.string("is_support_esim_ct") == "1"
            || wire.string("is_support_esim_cu") == "1"
            || usim_esim_cards.as_ref().is_some_and(|cards| {
                cards.iter().any(|c| {
                    matches!(
                        c,
                        SimCardOption::EsimCM | SimCardOption::EsimCT | SimCardOption::EsimCU
                    )
                })
            });
        let is_live_11_or_12 = sim_slot == "11" || sim_slot == "12" || temp_web_slot == "4";
        let has_explicit_cap_keys = !dual_sim.is_empty()
            || !wire.string("is_support_psim").is_empty()
            || !wire.string("is_support_esim_cm").is_empty()
            || !wire.string("is_support_esim_ct").is_empty()
            || !wire.string("is_support_esim_cu").is_empty()
            || usim_esim_cards.is_some();

        if family == ZteDeviceFamily::V50 {
            let has_sim2 = sim_slot == "12"
                || temp_web_slot == "4"
                || usim_esim_cards
                    .as_ref()
                    .is_some_and(|cards| cards.contains(&SimCardOption::Sim2));
            return if has_sim2 {
                SimSlotScheme::F50ProDualPhysicalAndEsim
            } else {
                SimSlotScheme::V50SinglePhysicalAndEsim
            };
        }
        if let Some(ref cards) = usim_esim_cards {
            if family == ZteDeviceFamily::F50Pro || cards.contains(&SimCardOption::Sim2) {
                return SimSlotScheme::F50ProDualPhysicalAndEsim;
            }
            if has_any_esim {
                return SimSlotScheme::V50SinglePhysicalAndEsim;
            }
            return if cards.len() > 1 {
                SimSlotScheme::DualSlot01
            } else {
                SimSlotScheme::SinglePhysical
            };
        }
        if family == ZteDeviceFamily::F50Pro || is_live_11_or_12 || has_any_esim {
            return SimSlotScheme::F50ProDualPhysicalAndEsim;
        }
        if !has_explicit_cap_keys {
            if let Some(fb) = fallback_scheme {
                return fb;
            }
        }
        match family {
            ZteDeviceFamily::F50Pro => SimSlotScheme::F50ProDualPhysicalAndEsim,
            ZteDeviceFamily::V50 => SimSlotScheme::V50SinglePhysicalAndEsim,
            ZteDeviceFamily::F50 => SimSlotScheme::SinglePhysical,
            ZteDeviceFamily::U30Pro
            | ZteDeviceFamily::U30
            | ZteDeviceFamily::M3
            | ZteDeviceFamily::F40RedCap
            | ZteDeviceFamily::GenericZte => {
                if dual_sim == "1" {
                    SimSlotScheme::DualSlot01
                } else {
                    SimSlotScheme::SinglePhysical
                }
            }
        }
    }

    fn resolve_supported_cards(
        wire: &OverviewWirePayload,
        family: ZteDeviceFamily,
        scheme: SimSlotScheme,
        fallback_cards: Option<&[SimCardOption]>,
    ) -> Vec<SimCardOption> {
        let sim_slot_raw = wire.string("sim_slot");
        let active_sim = SimCardOption::from_wire_slot(sim_slot_raw, scheme).or_else(|| {
            if sim_slot_raw.is_empty() {
                SimCardOption::from_active_slot_temp_web(
                    wire.string("simcard_active_slot_temp_web"),
                )
            } else {
                None
            }
        });
        if scheme != SimSlotScheme::SinglePhysical && scheme != SimSlotScheme::DualSlot01 {
            if let Some(mut usim_esim_cards) =
                Self::parse_usim_esim_type_cards(wire.string("usim_esim_type"))
            {
                if let Some(act) = active_sim {
                    if !usim_esim_cards.contains(&act) {
                        usim_esim_cards.push(act);
                    }
                }
                return usim_esim_cards;
            }
        }
        let psim_flag = wire.string("is_support_psim");
        let cm_flag = wire.string("is_support_esim_cm");
        let ct_flag = wire.string("is_support_esim_ct");
        let cu_flag = wire.string("is_support_esim_cu");
        let has_explicit_caps = !psim_flag.is_empty()
            || !cm_flag.is_empty()
            || !ct_flag.is_empty()
            || !cu_flag.is_empty();

        match scheme {
            SimSlotScheme::SinglePhysical => vec![SimCardOption::Sim1],
            SimSlotScheme::DualSlot01 => vec![SimCardOption::Sim1, SimCardOption::Sim2],
            SimSlotScheme::V50SinglePhysicalAndEsim => {
                if !has_explicit_caps {
                    if let Some(fb) = fallback_cards.filter(|c| !c.is_empty()) {
                        let mut cards = fb.to_vec();
                        if let Some(act) = active_sim {
                            if !cards.contains(&act) {
                                cards.push(act);
                            }
                        }
                        return cards;
                    }
                }
                let mut cards = Vec::new();
                if psim_flag != "0" {
                    cards.push(SimCardOption::Sim1);
                }
                if !cm_flag.is_empty() || !ct_flag.is_empty() || !cu_flag.is_empty() {
                    if cm_flag == "1" {
                        cards.push(SimCardOption::EsimCM);
                    }
                    if ct_flag == "1" {
                        cards.push(SimCardOption::EsimCT);
                    }
                    if cu_flag == "1" {
                        cards.push(SimCardOption::EsimCU);
                    }
                } else {
                    cards.extend([
                        SimCardOption::EsimCM,
                        SimCardOption::EsimCT,
                        SimCardOption::EsimCU,
                    ]);
                }
                if let Some(act) = active_sim {
                    if !cards.contains(&act) {
                        cards.push(act);
                    }
                }
                if cards.is_empty() {
                    vec![
                        SimCardOption::Sim1,
                        SimCardOption::EsimCM,
                        SimCardOption::EsimCT,
                        SimCardOption::EsimCU,
                    ]
                } else {
                    cards
                }
            }
            SimSlotScheme::F50ProDualPhysicalAndEsim => {
                if !has_explicit_caps {
                    if let Some(fb) = fallback_cards.filter(|c| !c.is_empty()) {
                        let mut cards = fb.to_vec();
                        if let Some(act) = active_sim {
                            if !cards.contains(&act) {
                                cards.push(act);
                            }
                        }
                        return cards;
                    }
                }
                let mut cards = Vec::new();
                if psim_flag.is_empty() || psim_flag == "1" {
                    cards.push(SimCardOption::Sim1);
                    cards.push(SimCardOption::Sim2);
                }
                if !cm_flag.is_empty() || !ct_flag.is_empty() || !cu_flag.is_empty() {
                    if cm_flag == "1" {
                        cards.push(SimCardOption::EsimCM);
                    }
                    if ct_flag == "1" {
                        cards.push(SimCardOption::EsimCT);
                    }
                    if cu_flag == "1" {
                        cards.push(SimCardOption::EsimCU);
                    }
                } else if family == ZteDeviceFamily::F50Pro {
                    cards.push(SimCardOption::EsimCT);
                    cards.push(SimCardOption::EsimCU);
                }
                if let Some(act) = active_sim {
                    if !cards.contains(&act) {
                        cards.push(act);
                    }
                }
                if cards.is_empty() {
                    if family == ZteDeviceFamily::F50Pro {
                        SimCardOption::default_supported_cards()
                    } else {
                        vec![SimCardOption::Sim1, SimCardOption::Sim2]
                    }
                } else {
                    cards
                }
            }
        }
    }

    pub fn parse_overview(
        data: &[u8],
        expected_profile: Option<&ZteDeviceProfile>,
    ) -> Result<ParsedOverviewResult, ParseError> {
        let wire = OverviewWirePayload::from_slice(data)?;
        let model_name = wire.string("model_name");

        // Path A: MU3356 1-RTT zero-regression fast path
        if model_name == "MU3356" {
            let sim_slot_raw = wire.string("sim_slot");
            let active_sim = SimCardOption::from_raw(sim_slot_raw);
            let carrier_name = Self::normalize_carrier_name(wire.string("network_provider_fullname"));
            let (is_connected, ppp_text) =
                Self::format_ppp_status(&wire.string("ppp_status").to_lowercase());
            let radio = Self::parse_radio_metrics(&wire, true);
            let signal_bars_4 = if radio.is_no_service {
                0
            } else {
                let raw_bars = wire
                    .scalar("network_signalbar")
                    .and_then(|s| s.int_value())
                    .unwrap_or(0);
                Self::map_signal_bars_to_4(raw_bars)
            };

            let rx_thrpt = wire
                .scalar("flux_realtime_rx_thrpt")
                .and_then(|s| s.double_value())
                .unwrap_or(0.0);
            let tx_thrpt = wire
                .scalar("flux_realtime_tx_thrpt")
                .and_then(|s| s.double_value())
                .unwrap_or(0.0);
            let dl_mbps = (rx_thrpt * 8.0 / 1_000_000.0).max(0.0);
            let ul_mbps = (tx_thrpt * 8.0 / 1_000_000.0).max(0.0);

            let cpu_temp_c = Self::parse_valid_temperature(wire.string("cpu_temperature"));
            let thermal_level = Self::classify_thermal(cpu_temp_c);

            let rx_monthly = wire
                .scalar("flux_monthly_rx_bytes")
                .and_then(|s| s.uint64_value());
            let tx_monthly = wire
                .scalar("flux_monthly_tx_bytes")
                .and_then(|s| s.uint64_value());
            let (has_valid_raw_bytes, raw_total_bytes) = match (rx_monthly, tx_monthly) {
                (Some(rx), Some(tx)) => (true, rx.wrapping_add(tx)),
                _ => (false, 0),
            };

            let unread_legacy = wire
                .scalar("sms_unread_num")
                .and_then(|s| s.int_value())
                .unwrap_or(0);
            let unread_dev = wire
                .scalar("sms_dev_unread_num")
                .and_then(|s| s.int_value())
                .unwrap_or(0);
            let unread_sim = wire
                .scalar("sms_sim_unread_num")
                .and_then(|s| s.int_value())
                .unwrap_or(0);
            let unread_sms = unread_legacy.max(unread_dev + unread_sim).max(0) as usize;
            let is_smart_switch = wire.string("dual_sim_smart_switch") == "1";
            let supported_cards = Self::resolve_supported_cards(
                &wire,
                ZteDeviceFamily::F50Pro,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
            );

            let radio_cell_identity = radio
                .cell_identity
                .map(|cid| format!("{sim_slot_raw}|{}|{cid}", radio.badge));

            let snapshot = OverviewSnapshot {
                device_title: "MiFiBar".to_string(),
                network_badge: radio.badge,
                primary_band: radio.primary_band,
                is_connected,
                ppp_status_text: ppp_text,
                carrier_name,
                active_sim,
                signal_bars_4,
                download_mbps: Some(dl_mbps),
                upload_mbps: Some(ul_mbps),
                qci_summary: radio.qci_summary,
                cpu_temp_c,
                thermal_level,
                band_summary: radio.band_summary,
                qci_label: radio.qci_label,
                compact_modulation_text: radio.compact_modulation_text,
                rsrp: radio.rsrp,
                rsrp_grade: radio.rsrp_grade,
                sinr: radio.sinr,
                sinr_grade: radio.sinr_grade,
                rsrq: radio.rsrq,
                rsrq_grade: radio.rsrq_grade,
                modulation_summary: radio.modulation_summary,
                pci_text: radio.pci_text,
                device_raw_used_bytes: raw_total_bytes,
                has_valid_device_raw_bytes: Some(has_valid_raw_bytes),
                unread_sms_count: unread_sms,
                firmware_version: wire.string("wa_inner_version").to_string(),
                cr_version: wire.string("cr_version").to_string(),
                hardware_version: wire.string("hardware_version").to_string(),
                model_name: "MU3356".to_string(),
                is_dual_sim_smart_switch_on: is_smart_switch,
                supported_cards,
                device_family: ZteDeviceFamily::F50Pro,
                device_display_name: "F50 Pro".to_string(),
                sim_slot_scheme: SimSlotScheme::F50ProDualPhysicalAndEsim,
                write_support_tier: WriteSupportTier::Verified,
                requires_auth_for_read: false,
                is_locked_awaiting_read_password: false,
                read_auth_error_message: None,
                battery_percent: None,
                is_battery_charging: false,
            };

            return Ok(ParsedOverviewResult {
                snapshot,
                modem_main_state: wire.string("mc_modem_main_state").to_string(),
                sim_iccid: wire.string("sim_iccid").to_string(),
                rx_bytes: rx_monthly,
                tx_bytes: tx_monthly,
                monthly_time_seconds: wire
                    .scalar("flux_monthly_time")
                    .and_then(|s| s.uint64_value()),
                user_ip_addr: wire.string("user_ip_addr").to_string(),
                raw_stations: wire.station_list.unwrap_or_default(),
                radio_cell_identity,
                loginfo: String::new(),
            });
        }

        // Path B: Multi-model path
        let profile = Self::identify_profile_from_wire(&wire, false, expected_profile)?;
        let scheme = profile.sim_slot_scheme;
        let cards = profile
            .default_supported_cards
            .clone()
            .unwrap_or_else(|| Self::resolve_supported_cards(&wire, profile.family, scheme, None));
        let market_name = wire.string("device_market_name");
        let effective_model_name = if !model_name.is_empty() {
            model_name.to_string()
        } else if !market_name.is_empty() {
            market_name.to_string()
        } else {
            profile.display_name.clone()
        };
        let sim_slot_raw = wire.string("sim_slot");
        let active_sim = SimCardOption::from_wire_slot(sim_slot_raw, scheme).or_else(|| {
            if sim_slot_raw.is_empty() {
                SimCardOption::from_active_slot_temp_web(
                    wire.string("simcard_active_slot_temp_web"),
                )
            } else {
                None
            }
        });

        // F40 locked-awaiting-read-password state
        if profile.requires_auth_for_read
            && wire.string("network_type").is_empty()
            && wire.string("ppp_status").is_empty()
        {
            let snapshot = OverviewSnapshot {
                device_title: "MiFiBar".to_string(),
                network_badge: "无服务".to_string(),
                primary_band: None,
                is_connected: false,
                ppp_status_text: "需验证管理密码".to_string(),
                carrier_name: "需登录读取状态".to_string(),
                active_sim,
                signal_bars_4: 0,
                download_mbps: None,
                upload_mbps: None,
                qci_summary: "—".to_string(),
                cpu_temp_c: None,
                thermal_level: ThermalLevel::Unknown,
                band_summary: "—".to_string(),
                qci_label: None,
                compact_modulation_text: None,
                rsrp: None,
                rsrp_grade: None,
                sinr: None,
                sinr_grade: None,
                rsrq: None,
                rsrq_grade: None,
                modulation_summary: "调制 —".to_string(),
                pci_text: "PCI —".to_string(),
                device_raw_used_bytes: 0,
                has_valid_device_raw_bytes: Some(false),
                unread_sms_count: 0,
                firmware_version: wire.string("wa_inner_version").to_string(),
                cr_version: wire.string("cr_version").to_string(),
                hardware_version: {
                    let hw = wire.string("hardware_version");
                    if !hw.is_empty() {
                        hw.to_string()
                    } else {
                        profile.cached_hardware_version.clone().unwrap_or_default()
                    }
                },
                model_name: effective_model_name,
                is_dual_sim_smart_switch_on: false,
                supported_cards: cards,
                device_family: profile.family,
                device_display_name: profile.display_name,
                sim_slot_scheme: scheme,
                write_support_tier: profile.write_support_tier,
                requires_auth_for_read: true,
                is_locked_awaiting_read_password: true,
                read_auth_error_message: None,
                battery_percent: None,
                is_battery_charging: false,
            };
            return Ok(ParsedOverviewResult {
                snapshot,
                modem_main_state: String::new(),
                sim_iccid: String::new(),
                rx_bytes: None,
                tx_bytes: None,
                monthly_time_seconds: None,
                user_ip_addr: wire.string("user_ip_addr").to_string(),
                raw_stations: Vec::new(),
                radio_cell_identity: None,
                loginfo: String::new(),
            });
        }

        let carrier_name = Self::resolve_carrier_name(
            wire.string("network_provider_fullname"),
            wire.string("Operator"),
        );
        let (is_connected, ppp_text) =
            Self::format_ppp_status(&wire.string("ppp_status").to_lowercase());
        let radio = Self::parse_radio_metrics(&wire, false);
        let signal_bars_4 = if radio.is_no_service {
            0
        } else {
            let raw_bars = wire
                .scalar("network_signalbar")
                .and_then(|s| s.int_value())
                .unwrap_or(0);
            Self::map_signal_bars_to_4(raw_bars)
        };

        let rx_thrpt = wire
            .scalar("flux_realtime_rx_thrpt")
            .and_then(|s| s.double_value())
            .or_else(|| wire.scalar("realtime_rx_thrpt").and_then(|s| s.double_value()))
            .unwrap_or(0.0);
        let tx_thrpt = wire
            .scalar("flux_realtime_tx_thrpt")
            .and_then(|s| s.double_value())
            .or_else(|| wire.scalar("realtime_tx_thrpt").and_then(|s| s.double_value()))
            .unwrap_or(0.0);
        let dl_mbps = (rx_thrpt * 8.0 / 1_000_000.0).max(0.0);
        let ul_mbps = (tx_thrpt * 8.0 / 1_000_000.0).max(0.0);

        let cpu_temp_c = Self::parse_multi_model_temperature(wire.string("cpu_temperature"))
            .or_else(|| Self::parse_multi_model_temperature(wire.string("cpu_temp")))
            .or_else(|| Self::parse_multi_model_temperature(wire.string("ThermSensorTemp_0")));
        let thermal_level = Self::classify_thermal(cpu_temp_c);

        let rx_monthly = wire
            .scalar("flux_monthly_rx_bytes")
            .and_then(|s| s.uint64_value())
            .or_else(|| wire.scalar("monthly_rx_bytes").and_then(|s| s.uint64_value()));
        let tx_monthly = wire
            .scalar("flux_monthly_tx_bytes")
            .and_then(|s| s.uint64_value())
            .or_else(|| wire.scalar("monthly_tx_bytes").and_then(|s| s.uint64_value()));
        let monthly_time = wire
            .scalar("flux_monthly_time")
            .and_then(|s| s.uint64_value())
            .or_else(|| wire.scalar("monthly_time").and_then(|s| s.uint64_value()));
        let (has_valid_raw_bytes, raw_total_bytes) = match (rx_monthly, tx_monthly) {
            (Some(rx), Some(tx)) => (true, rx.wrapping_add(tx)),
            _ => (false, 0),
        };

        let unread_legacy = wire
            .scalar("sms_unread_num")
            .and_then(|s| s.int_value())
            .unwrap_or(0);
        let unread_dev = wire
            .scalar("sms_dev_unread_num")
            .and_then(|s| s.int_value())
            .unwrap_or(0);
        let unread_sim = wire
            .scalar("sms_sim_unread_num")
            .and_then(|s| s.int_value())
            .unwrap_or(0);
        let unread_sms = unread_legacy.max(unread_dev + unread_sim).max(0) as usize;
        let is_smart_switch = wire.string("dual_sim_smart_switch") == "1"
            || wire.string("sim_smart_switch_enabled") == "1";

        // Battery false-0% guard
        let bat_exist = wire.string("battery_exist");
        let raw_charging = wire.string("battery_charging") == "1";
        let raw_bat_pct = wire
            .scalar("battery_vol_percent")
            .and_then(|s| s.int_value())
            .or_else(|| wire.scalar("battery_value").and_then(|s| s.int_value()));
        let is_battery_family = matches!(
            profile.family,
            ZteDeviceFamily::U30 | ZteDeviceFamily::U30Pro | ZteDeviceFamily::M3
        );
        let has_battery = bat_exist == "1"
            || raw_charging
            || (bat_exist != "0" && is_battery_family && raw_bat_pct.unwrap_or(0) > 0);
        let battery_percent = if has_battery {
            raw_bat_pct
                .filter(|&v| (0..=100).contains(&v))
                .map(|v| v as i32)
        } else {
            None
        };
        let is_battery_charging = if battery_percent.is_some() {
            raw_charging
        } else {
            false
        };

        // modem_main_state fallback
        let mc_state = wire.string("mc_modem_main_state");
        let legacy_state = wire.string("modem_main_state");
        let modem_main_state = if !mc_state.is_empty() {
            mc_state.to_string()
        } else if !legacy_state.is_empty() {
            legacy_state.to_string()
        } else if is_connected {
            "modem_init_complete".to_string()
        } else {
            String::new()
        };

        let slot_id_for_cell = if sim_slot_raw.is_empty() {
            active_sim.map(|s| s.raw_value()).unwrap_or("")
        } else {
            sim_slot_raw
        };
        let radio_cell_identity = radio
            .cell_identity
            .map(|cid| format!("{slot_id_for_cell}|{}|{cid}", radio.badge));

        let snapshot = OverviewSnapshot {
            device_title: "MiFiBar".to_string(),
            network_badge: radio.badge,
            primary_band: radio.primary_band,
            is_connected,
            ppp_status_text: ppp_text,
            carrier_name,
            active_sim,
            signal_bars_4,
            download_mbps: Some(dl_mbps),
            upload_mbps: Some(ul_mbps),
            qci_summary: radio.qci_summary,
            cpu_temp_c,
            thermal_level,
            band_summary: radio.band_summary,
            qci_label: radio.qci_label,
            compact_modulation_text: radio.compact_modulation_text,
            rsrp: radio.rsrp,
            rsrp_grade: radio.rsrp_grade,
            sinr: radio.sinr,
            sinr_grade: radio.sinr_grade,
            rsrq: radio.rsrq,
            rsrq_grade: radio.rsrq_grade,
            modulation_summary: radio.modulation_summary,
            pci_text: radio.pci_text,
            device_raw_used_bytes: raw_total_bytes,
            has_valid_device_raw_bytes: Some(has_valid_raw_bytes),
            unread_sms_count: unread_sms,
            firmware_version: wire.string("wa_inner_version").to_string(),
            cr_version: wire.string("cr_version").to_string(),
            hardware_version: {
                let hw = wire.string("hardware_version");
                if !hw.is_empty() {
                    hw.to_string()
                } else {
                    profile.cached_hardware_version.clone().unwrap_or_default()
                }
            },
            model_name: effective_model_name,
            is_dual_sim_smart_switch_on: is_smart_switch,
            supported_cards: cards,
            device_family: profile.family,
            device_display_name: profile.display_name,
            sim_slot_scheme: scheme,
            write_support_tier: profile.write_support_tier,
            requires_auth_for_read: profile.requires_auth_for_read,
            is_locked_awaiting_read_password: false,
            read_auth_error_message: None,
            battery_percent,
            is_battery_charging,
        };

        Ok(ParsedOverviewResult {
            snapshot,
            modem_main_state,
            sim_iccid: wire.string("sim_iccid").to_string(),
            rx_bytes: rx_monthly,
            tx_bytes: tx_monthly,
            monthly_time_seconds: monthly_time,
            user_ip_addr: wire.string("user_ip_addr").to_string(),
            raw_stations: wire.merged_stations(),
            radio_cell_identity,
            loginfo: wire.string("loginfo").to_string(),
        })
    }

    // MARK: - Radio & Signal Metrics

    fn parse_radio_metrics(wire: &OverviewWirePayload, is_mu3356_fast_path: bool) -> ParsedRadioMetrics {
        let raw_type = wire.string("network_type");
        let lower_type = raw_type.to_lowercase();
        let upper_type = raw_type.to_uppercase();

        let no_service_set = [
            "",
            "no_service",
            "no service",
            "limited_service",
            "limited service",
            "limited_service_sa",
            "noservice",
        ];
        if no_service_set.contains(&lower_type.as_str()) {
            return ParsedRadioMetrics {
                badge: "无服务".to_string(),
                is_no_service: true,
                primary_band: None,
                band_summary: "—".to_string(),
                qci_label: None,
                qci_summary: "—".to_string(),
                compact_modulation_text: None,
                modulation_summary: "调制 —".to_string(),
                pci_text: "PCI —".to_string(),
                rsrp: None,
                rsrp_grade: None,
                sinr: None,
                sinr_grade: None,
                rsrq: None,
                rsrq_grade: None,
                cell_identity: None,
            };
        }

        let dl_ambr_kbps = wire
            .scalar("dl_ambr")
            .and_then(|s| s.uint64_value())
            .or_else(|| {
                if is_mu3356_fast_path {
                    None
                } else {
                    wire.scalar("ppp_dl_ambr").and_then(|s| s.uint64_value())
                }
            });
        let ul_ambr_kbps = wire
            .scalar("ul_ambr")
            .and_then(|s| s.uint64_value())
            .or_else(|| {
                if is_mu3356_fast_path {
                    None
                } else {
                    wire.scalar("ppp_ul_ambr").and_then(|s| s.uint64_value())
                }
            });

        let sa_set = ["5G", "SA", "NR5G-SA", "5G-SA", "NR5G", "NR"];
        let nsa_set = ["ENDC", "NR5G-NSA", "5G-NSA", "NSA"];
        let lte_set = [
            "LTE", "LTE_CA", "LTE_A", "LTE-NSA", "EHRPD", "4G", "FDD-LTE", "TDD-LTE", "LTE+",
        ];

        let wan_band_raw = Self::clean_metric_token_str(wire.string("wan_active_band"));

        if sa_set.contains(&upper_type.as_str()) || nsa_set.contains(&upper_type.as_str()) {
            let lte_ca_raw = {
                let primary = wire.string("Lte_ca_status");
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    wire.string("wan_lte_ca")
                }
            };
            let is_nsa = if nsa_set.contains(&upper_type.as_str()) {
                true
            } else if is_mu3356_fast_path
                || matches!(upper_type.as_str(), "SA" | "NR5G-SA" | "5G-SA")
            {
                false
            } else {
                let lte_ca = Self::clean_metric_token_str(lte_ca_raw);
                let lte_ca_active = !lte_ca.is_empty()
                    && !lte_ca.eq_ignore_ascii_case("0")
                    && !lte_ca.eq_ignore_ascii_case("off")
                    && !lte_ca.eq_ignore_ascii_case("deactivated")
                    && !lte_ca.eq_ignore_ascii_case("ca_deactivated")
                    && !lte_ca.eq_ignore_ascii_case("false")
                    && !lte_ca.eq_ignore_ascii_case("inactive");
                let upper_wan = wan_band_raw.to_uppercase();
                lte_ca_active || upper_wan.contains("ENDC") || upper_wan.contains("NSA")
            };
            let badge = if is_nsa { "5G NSA" } else { "5G SA" }.to_string();

            let raw_nr_band = {
                let primary = Self::clean_metric_token_str(wire.string("Nr_bands"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    let cell_info_band =
                        Self::clean_metric_token_str(wire.string("network_Z5g_CELLINFO_band"));
                    if !cell_info_band.is_empty() {
                        cell_info_band
                    } else {
                        Self::clean_metric_token_str(wire.string("nr5g_action_band"))
                    }
                }
            };
            let nr_fcn = {
                let primary = Self::clean_arfcn_token(wire.string("Nr_fcn"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_arfcn_token(wire.string("network_Z5g_dlEarfcn"))
                }
            };
            let nr_cell_id = {
                let primary = Self::clean_cell_id_token(wire.string("Nr_cell_id"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_cell_id_token(wire.string("network_Z5g_CELL_ID"))
                }
            };
            let raw_lte_band = {
                let primary = Self::clean_metric_token_str(wire.string("Lte_bands"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_metric_token_str(wire.string("network_lte_ca_pcell_band"))
                }
            };
            let lte_fcn = Self::clean_arfcn_token(wire.string("Lte_fcn"));
            let lte_cell_id = Self::clean_cell_id_token(wire.string("Lte_cell_id"));

            let primary_nr_band = Self::normalize_band_token(raw_nr_band, "N")
                .or_else(|| {
                    if !is_mu3356_fast_path {
                        Self::extract_nr_band_from_wan_active_band(wan_band_raw)
                    } else {
                        None
                    }
                })
                .or_else(|| {
                    nr_fcn
                        .parse::<i32>()
                        .ok()
                        .and_then(Self::infer_nr_band_from_arfcn)
                        .map(str::to_string)
                })
                .unwrap_or_default();

            let primary_lte_band = Self::normalize_band_token(raw_lte_band, "B")
                .or_else(|| {
                    if !is_mu3356_fast_path && is_nsa {
                        Self::extract_lte_band_from_wan_active_band(wan_band_raw)
                    } else {
                        None
                    }
                })
                .or_else(|| {
                    if is_nsa {
                        lte_fcn
                            .parse::<i32>()
                            .ok()
                            .and_then(Self::infer_lte_band_from_earfcn)
                            .map(str::to_string)
                    } else {
                        None
                    }
                })
                .unwrap_or_default();

            let mut nr_scells = Self::parse_secondary_ca_bands(
                wire.string("Nr_s_cell_bands"),
                wire.string("Nr_ca_status"),
                "N",
            );
            if nr_scells.is_empty() && !is_mu3356_fast_path {
                nr_scells =
                    Self::parse_multi_ca_scell_info_bands(wire.string("nr_multi_ca_scell_info"), "N");
            }
            let lte_scells = if is_nsa {
                let direct = Self::parse_secondary_ca_bands(
                    wire.string("Lte_s_cell_bands"),
                    lte_ca_raw,
                    "B",
                );
                if !direct.is_empty() || is_mu3356_fast_path {
                    direct
                } else {
                    Self::parse_multi_ca_scell_info_bands(wire.string("lte_multi_ca_scell_info"), "B")
                }
            } else {
                Vec::new()
            };

            let nr_bw_khz = wire
                .scalar("Nr_band_widths")
                .and_then(|s| s.double_value())
                .filter(|v| v.is_finite() && *v > 0.0)
                .or_else(|| {
                    if is_mu3356_fast_path {
                        return None;
                    }
                    if is_nsa {
                        Self::parse_bandwidth_khz(wire.string("nr5g_nsa_bandwidth"))
                            .or_else(|| Self::parse_bandwidth_khz(wire.string("bandwidth")))
                    } else {
                        Self::parse_bandwidth_khz(wire.string("bandwidth"))
                            .or_else(|| Self::parse_bandwidth_khz(wire.string("nr5g_nsa_bandwidth")))
                    }
                });
            let lte_bw_khz = wire
                .scalar("Lte_bands_widths")
                .and_then(|s| s.double_value())
                .filter(|v| v.is_finite() && *v > 0.0)
                .or_else(|| {
                    wire.scalar("Lte_band_widths")
                        .and_then(|s| s.double_value())
                        .filter(|v| v.is_finite() && *v > 0.0)
                })
                .or_else(|| {
                    if is_mu3356_fast_path {
                        None
                    } else {
                        Self::parse_bandwidth_khz(wire.string("bandwidth"))
                    }
                });

            let band_summary = if is_nsa && !primary_lte_band.is_empty() && !primary_nr_band.is_empty()
            {
                let mut parts = vec![primary_lte_band.clone()];
                parts.extend(lte_scells);
                parts.push(primary_nr_band.clone());
                parts.extend(nr_scells);
                Self::format_band_and_bw(&parts.join("+"), nr_bw_khz)
            } else if !primary_nr_band.is_empty() {
                let mut parts = vec![primary_nr_band.clone()];
                parts.extend(nr_scells);
                Self::format_band_and_bw(&parts.join("+"), nr_bw_khz)
            } else if is_nsa && !primary_lte_band.is_empty() {
                let mut parts = vec![primary_lte_band.clone()];
                parts.extend(lte_scells);
                Self::format_band_and_bw(&parts.join("+"), lte_bw_khz)
            } else {
                "—".to_string()
            };

            let primary_band = if !primary_nr_band.is_empty() {
                Some(primary_nr_band.clone())
            } else if is_nsa && !primary_lte_band.is_empty() {
                Some(primary_lte_band.clone())
            } else {
                None
            };

            let has_valid_nr_cell = !primary_nr_band.is_empty() || !nr_cell_id.is_empty();
            let use_lte_anchor_fallback =
                is_nsa && !has_valid_nr_cell && !primary_lte_band.is_empty();

            let nr_rsrp = Self::parse_rsrp(wire.string("nr_rsrp"))
                .or_else(|| {
                    if !is_mu3356_fast_path {
                        Self::parse_rsrp(wire.string("Z5g_rsrp"))
                            .or_else(|| Self::parse_rsrp(wire.string("z5g_rsrp")))
                    } else {
                        None
                    }
                })
                .or_else(|| {
                    if has_valid_nr_cell {
                        Self::parse_rsrp(wire.string("Nr_signal_strength"))
                            .or_else(|| Self::parse_rsrp(wire.string("nr_signal_strength")))
                    } else {
                        None
                    }
                });
            let rsrp = nr_rsrp.or_else(|| {
                if use_lte_anchor_fallback {
                    Self::parse_rsrp(wire.string("lte_rsrp"))
                        .or_else(|| Self::parse_rsrp(wire.string("network_lte_rsrp")))
                } else {
                    None
                }
            });

            let direct_nr_rsrq = Self::parse_rsrq(wire.string("nr_rsrq")).or_else(|| {
                if !is_mu3356_fast_path {
                    Self::parse_rsrq(wire.string("Z5g_rsrq"))
                        .or_else(|| Self::parse_rsrq(wire.string("z5g_rsrq")))
                } else {
                    None
                }
            });
            let rsrq = direct_nr_rsrq.or_else(|| {
                if use_lte_anchor_fallback {
                    Self::parse_rsrq(wire.string("lte_rsrq"))
                } else {
                    None
                }
            });

            let raw_nr_snr = {
                let s1 = wire.string("Nr_snr");
                if !s1.is_empty() || is_mu3356_fast_path {
                    s1
                } else {
                    let s2 = wire.string("Z5g_SINR");
                    if !s2.is_empty() {
                        s2
                    } else {
                        let s3 = wire.string("Z5g_snr");
                        if !s3.is_empty() {
                            s3
                        } else {
                            let s4 = wire.string("Z5g_sinr");
                            if !s4.is_empty() {
                                s4
                            } else {
                                wire.string("z5g_sinr")
                            }
                        }
                    }
                }
            };
            let nr_sinr = Self::parse_sinr(raw_nr_snr, nr_rsrp.is_some() || has_valid_nr_cell);
            let sinr = nr_sinr.or_else(|| {
                if use_lte_anchor_fallback {
                    let lte_primary =
                        Self::first_non_empty(wire.string("Lte_snr"), wire.string("lte_snr"));
                    let lte_s = Self::first_non_empty(lte_primary, wire.string("network_sinr"));
                    Self::parse_sinr(lte_s, rsrp.is_some() || !primary_lte_band.is_empty())
                } else {
                    None
                }
            });

            let nr_pci_raw = {
                let p1 = Self::clean_metric_token(wire.string("Nr_pci"));
                if !p1.is_empty() || is_mu3356_fast_path {
                    p1
                } else {
                    let p2 = Self::clean_metric_token(wire.string("Z5g_pci"));
                    if !p2.is_empty() {
                        p2
                    } else {
                        let hex_pci = Self::clean_metric_token_str(wire.string("network_Z5g_PCI"));
                        if !hex_pci.is_empty() {
                            i64::from_str_radix(hex_pci, 16)
                                .ok()
                                .map(|v| v.to_string())
                                .unwrap_or_default()
                        } else {
                            String::new()
                        }
                    }
                }
            };
            let has_usable_nr_pci = !nr_pci_raw.is_empty()
                && nr_pci_raw != "0"
                && nr_pci_raw != "-1"
                && nr_pci_raw != "65535";
            let pci = if has_valid_nr_cell
                || (!use_lte_anchor_fallback && !nr_pci_raw.is_empty())
                || has_usable_nr_pci
            {
                nr_pci_raw
            } else if use_lte_anchor_fallback {
                Self::clean_metric_token(Self::first_non_empty(
                    wire.string("Lte_pci"),
                    wire.string("lte_pci"),
                ))
            } else {
                nr_pci_raw
            };
            let pci_text = if pci.is_empty() {
                "PCI —".to_string()
            } else {
                format!("PCI {pci}")
            };

            let nr_dl_qam = {
                let primary = Self::clean_qam_token(wire.string("dl_qam_5g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_5g_dl_qam"))
                }
            };
            let fallback_4g_dl_qam = {
                let primary = Self::clean_qam_token(wire.string("dl_qam_4g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_4g_dl_qam"))
                }
            };
            let dl_qam = if !nr_dl_qam.is_empty() || !use_lte_anchor_fallback {
                nr_dl_qam
            } else {
                fallback_4g_dl_qam
            };
            let nr_ul_qam = {
                let primary = Self::clean_qam_token(wire.string("ul_qam_5g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_5g_ul_qam"))
                }
            };
            let fallback_4g_ul_qam = {
                let primary = Self::clean_qam_token(wire.string("ul_qam_4g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_4g_ul_qam"))
                }
            };
            let ul_qam = if !nr_ul_qam.is_empty() || !use_lte_anchor_fallback {
                nr_ul_qam
            } else {
                fallback_4g_ul_qam
            };

            let nr_qci = {
                let primary = Self::clean_metric_token(wire.string("qci_5g"));
                if (!primary.is_empty() && primary != "0") || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_metric_token(wire.string("ppp_qci"))
                }
            };
            let qci = if (!nr_qci.is_empty() && nr_qci != "0") || !use_lte_anchor_fallback {
                nr_qci
            } else {
                Self::clean_metric_token(wire.string("qci_4g"))
            };

            let cell_identity = if is_nsa {
                if !nr_cell_id.is_empty()
                    || !nr_fcn.is_empty()
                    || !lte_cell_id.is_empty()
                    || !lte_fcn.is_empty()
                    || !primary_lte_band.is_empty()
                {
                    Some(format!(
                        "{primary_lte_band}|{lte_cell_id}|{lte_fcn}|{nr_cell_id}|{nr_fcn}"
                    ))
                } else {
                    None
                }
            } else if !nr_cell_id.is_empty() || !nr_fcn.is_empty() {
                Some(format!("{nr_cell_id}|{nr_fcn}"))
            } else {
                None
            };

            return ParsedRadioMetrics {
                badge,
                is_no_service: false,
                primary_band,
                band_summary,
                qci_label: Self::format_qci_label(&qci),
                qci_summary: Self::format_qci_and_ambr(&qci, dl_ambr_kbps, ul_ambr_kbps),
                compact_modulation_text: Self::format_compact_modulation(&dl_qam, &ul_qam),
                modulation_summary: Self::format_modulation(&dl_qam, &ul_qam),
                pci_text,
                rsrp,
                rsrp_grade: rsrp.map(Self::grade_rsrp),
                sinr,
                sinr_grade: sinr.map(Self::grade_sinr),
                rsrq,
                rsrq_grade: rsrq.map(Self::grade_rsrq),
                cell_identity,
            };
        }

        if lte_set.contains(&upper_type.as_str()) {
            let raw_lte_band = {
                let primary = Self::clean_metric_token_str(wire.string("Lte_bands"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    let pcell =
                        Self::clean_metric_token_str(wire.string("network_lte_ca_pcell_band"));
                    if !pcell.is_empty() {
                        pcell
                    } else {
                        Self::clean_metric_token_str(wire.string("lte_ca_pcell_band"))
                    }
                }
            };
            let lte_fcn = {
                let primary = Self::clean_arfcn_token(wire.string("Lte_fcn"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_arfcn_token(wire.string("network_Z_dl_earfcn"))
                }
            };
            let lte_cell_id = {
                let primary = Self::clean_cell_id_token(wire.string("Lte_cell_id"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_cell_id_token(wire.string("network_cell_id"))
                }
            };

            let primary_lte_band = Self::normalize_band_token(raw_lte_band, "B")
                .or_else(|| {
                    if !is_mu3356_fast_path {
                        Self::extract_lte_band_from_wan_active_band(wan_band_raw)
                    } else {
                        None
                    }
                })
                .or_else(|| {
                    lte_fcn
                        .parse::<i32>()
                        .ok()
                        .and_then(Self::infer_lte_band_from_earfcn)
                        .map(str::to_string)
                })
                .unwrap_or_default();

            let lte_ca_status =
                Self::first_non_empty(wire.string("Lte_ca_status"), wire.string("wan_lte_ca"));
            let mut lte_scells = Self::parse_secondary_ca_bands(
                wire.string("Lte_s_cell_bands"),
                lte_ca_status,
                "B",
            );
            if lte_scells.is_empty()
                && !is_mu3356_fast_path
                && lte_ca_status.eq_ignore_ascii_case("ca_activated")
            {
                lte_scells = Self::parse_multi_ca_scell_info_bands(
                    wire.string("lte_multi_ca_scell_info"),
                    "B",
                );
            }
            let lte_bw_khz = wire
                .scalar("Lte_bands_widths")
                .and_then(|s| s.double_value())
                .filter(|v| v.is_finite() && *v > 0.0)
                .or_else(|| {
                    wire.scalar("Lte_band_widths")
                        .and_then(|s| s.double_value())
                        .filter(|v| v.is_finite() && *v > 0.0)
                })
                .or_else(|| {
                    if is_mu3356_fast_path {
                        None
                    } else {
                        Self::parse_bandwidth_khz(wire.string("bandwidth"))
                    }
                });

            let band_summary = if !primary_lte_band.is_empty() {
                let mut parts = vec![primary_lte_band.clone()];
                parts.extend(lte_scells);
                Self::format_band_and_bw(&parts.join("+"), lte_bw_khz)
            } else {
                "—".to_string()
            };
            let primary_band = if primary_lte_band.is_empty() {
                None
            } else {
                Some(primary_lte_band.clone())
            };

            let rsrp = Self::parse_rsrp(wire.string("lte_rsrp")).or_else(|| {
                if is_mu3356_fast_path {
                    None
                } else {
                    Self::parse_rsrp(wire.string("network_lte_rsrp"))
                }
            });
            let rsrq = Self::parse_rsrq(wire.string("lte_rsrq"));
            let snr_primary = Self::first_non_empty(wire.string("Lte_snr"), wire.string("lte_snr"));
            let lte_snr_raw = if !snr_primary.is_empty() || is_mu3356_fast_path {
                snr_primary
            } else {
                wire.string("network_sinr")
            };
            let sinr = Self::parse_sinr(lte_snr_raw, rsrp.is_some() || !primary_lte_band.is_empty());

            let pci = {
                let direct = Self::clean_metric_token(Self::first_non_empty(
                    wire.string("Lte_pci"),
                    wire.string("lte_pci"),
                ));
                if !direct.is_empty() || is_mu3356_fast_path {
                    direct
                } else {
                    let hex_pci = Self::clean_metric_token_str(wire.string("network_Z_PCI"));
                    if !hex_pci.is_empty() {
                        i64::from_str_radix(hex_pci, 16)
                            .ok()
                            .map(|v| v.to_string())
                            .unwrap_or_default()
                    } else {
                        String::new()
                    }
                }
            };
            let pci_text = if pci.is_empty() {
                "PCI —".to_string()
            } else {
                format!("PCI {pci}")
            };

            let dl_qam = {
                let primary = Self::clean_qam_token(wire.string("dl_qam_4g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_4g_dl_qam"))
                }
            };
            let ul_qam = {
                let primary = Self::clean_qam_token(wire.string("ul_qam_4g"));
                if !primary.is_empty() || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_qam_token(wire.string("ppp_4g_ul_qam"))
                }
            };
            let qci = {
                let primary = Self::clean_metric_token(wire.string("qci_4g"));
                if (!primary.is_empty() && primary != "0") || is_mu3356_fast_path {
                    primary
                } else {
                    Self::clean_metric_token(wire.string("ppp_qci"))
                }
            };

            let cell_identity = if !lte_cell_id.is_empty() || !lte_fcn.is_empty() {
                Some(format!("{lte_cell_id}|{lte_fcn}"))
            } else {
                None
            };

            return ParsedRadioMetrics {
                badge: "4G LTE".to_string(),
                is_no_service: false,
                primary_band,
                band_summary,
                qci_label: Self::format_qci_label(&qci),
                qci_summary: Self::format_qci_and_ambr(&qci, dl_ambr_kbps, ul_ambr_kbps),
                compact_modulation_text: Self::format_compact_modulation(&dl_qam, &ul_qam),
                modulation_summary: Self::format_modulation(&dl_qam, &ul_qam),
                pci_text,
                rsrp,
                rsrp_grade: rsrp.map(Self::grade_rsrp),
                sinr,
                sinr_grade: sinr.map(Self::grade_sinr),
                rsrq,
                rsrq_grade: rsrq.map(Self::grade_rsrq),
                cell_identity,
            };
        }

        // 3G / 2G fallback
        ParsedRadioMetrics {
            badge: "3G".to_string(),
            is_no_service: false,
            primary_band: None,
            band_summary: "—".to_string(),
            qci_label: None,
            qci_summary: Self::format_qci_and_ambr("", dl_ambr_kbps, ul_ambr_kbps),
            compact_modulation_text: None,
            modulation_summary: "调制 —".to_string(),
            pci_text: "PCI —".to_string(),
            rsrp: None,
            rsrp_grade: None,
            sinr: None,
            sinr_grade: None,
            rsrq: None,
            rsrq_grade: None,
            cell_identity: None,
        }
    }

    fn first_non_empty<'a>(a: &'a str, b: &'a str) -> &'a str {
        if !a.is_empty() {
            a
        } else {
            b
        }
    }

    fn clean_metric_token_str(raw: &str) -> &str {
        let t = raw.trim();
        if t.is_empty()
            || matches!(t, "--" | "—" | "— —" | "- -")
            || t.eq_ignore_ascii_case("none")
            || t.eq_ignore_ascii_case("null")
        {
            ""
        } else {
            t
        }
    }

    pub fn clean_metric_token(raw: &str) -> String {
        Self::clean_metric_token_str(raw).to_string()
    }

    fn clean_arfcn_token(raw: &str) -> String {
        let c = Self::clean_metric_token_str(raw);
        if c.is_empty() || c == "0" || c == "-1" {
            String::new()
        } else {
            c.to_string()
        }
    }

    fn clean_cell_id_token(raw: &str) -> String {
        let c = Self::clean_metric_token_str(raw);
        if c.is_empty()
            || c == "0"
            || c == "-1"
            || c.eq_ignore_ascii_case("ffffffff")
            || c.eq_ignore_ascii_case("0xffffffff")
        {
            String::new()
        } else {
            c.to_string()
        }
    }

    pub fn normalize_band_token(raw: &str, prefix: &str) -> Option<String> {
        let first_seg = raw
            .split([',', ';', '+'])
            .map(str::trim)
            .find(|s| !s.is_empty())?;
        let cleaned = Self::clean_metric_token_str(first_seg);
        if cleaned.is_empty() {
            return None;
        }
        let upper = cleaned.to_uppercase();
        let upper_prefix = prefix.to_uppercase();
        const STRIP_LIST: [&str; 21] = [
            "FDD-LTE", "TDD-LTE", "FDD_LTE", "TDD_LTE", "NR5G-NSA", "NR5G-SA", "NR5G_NSA",
            "NR5G_SA", "NR5G", "LTE-NSA", "LTE_CA", "LTE_A", "LTE", "5G-NSA", "5G-SA", "5G_NSA",
            "5G_SA", "5G", "4G", "NR", "BAND",
        ];

        let mut s: &str = &upper;
        loop {
            s = s.trim_matches(|c: char| c.is_whitespace() || c == '_' || c == ':');
            let mut made_progress = false;
            for pfx in STRIP_LIST
                .iter()
                .copied()
                .chain(std::iter::once(upper_prefix.as_str()))
            {
                if !pfx.is_empty() {
                    if let Some(rest) = s.strip_prefix(pfx) {
                        s = rest;
                        made_progress = true;
                        break;
                    }
                }
            }
            if !made_progress {
                break;
            }
        }

        let clean = s.trim();
        if clean.is_empty() || clean.starts_with('-') {
            return None;
        }
        let token = clean
            .split(|c: char| c.is_whitespace() || c == '(' || c == '/')
            .next()
            .unwrap_or("");
        if token.is_empty() || !token.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let band_num = token.parse::<u32>().ok()?;
        if !(1..=299).contains(&band_num) || band_num == 255 {
            return None;
        }
        Some(format!("{upper_prefix}{band_num}"))
    }

    fn extract_nr_band_from_wan_active_band(raw: &str) -> Option<String> {
        let segs: Vec<&str> = raw
            .split([',', ';', '+'])
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        if segs.is_empty() {
            return None;
        }
        for seg in &segs {
            let upper = seg.to_uppercase();
            if upper.contains("NR") || upper.contains("5G") || upper.trim().starts_with('N') {
                if let Some(b) = Self::normalize_band_token(seg, "N") {
                    return Some(b);
                }
            }
        }
        // Reject pure LTE / 4G / B-band tokens before falling back to generic NR parsing.
        let upper_raw = raw.to_uppercase();
        let trimmed_raw = upper_raw.trim();
        if trimmed_raw.contains("LTE")
            || trimmed_raw.contains("4G")
            || trimmed_raw.contains("FDD")
            || trimmed_raw.contains("TDD")
            || (trimmed_raw.starts_with('B') && !trimmed_raw.starts_with("BAND"))
        {
            return None;
        }
        Self::normalize_band_token(raw, "N")
    }

    fn extract_lte_band_from_wan_active_band(raw: &str) -> Option<String> {
        for seg in raw
            .split([',', ';', '+'])
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            let upper = seg.to_uppercase();
            if upper.contains("NR") || upper.contains("5G") {
                continue;
            }
            let t = upper.trim();
            if t.starts_with('N') && !t.starts_with("NONE") {
                continue;
            }
            if let Some(b) = Self::normalize_band_token(seg, "B") {
                return Some(b);
            }
        }
        None
    }

    fn parse_secondary_ca_bands(raw_bands: &str, ca_status: &str, prefix: &str) -> Vec<String> {
        let status = Self::clean_metric_token_str(ca_status);
        if !(status.eq_ignore_ascii_case("on")
            || status == "1"
            || status.eq_ignore_ascii_case("ca_activated")
            || status.eq_ignore_ascii_case("activated"))
        {
            return Vec::new();
        }
        raw_bands
            .split([',', ';', '+'])
            .filter_map(|p| Self::normalize_band_token(p, prefix))
            .collect()
    }

    /// Parses ZTE `nr_multi_ca_scell_info` / `lte_multi_ca_scell_info` (`index,pci,state,band,dl_arfcn,dl_bw,...;`).
    fn parse_multi_ca_scell_info_bands(raw: &str, prefix: &str) -> Vec<String> {
        let cleaned = Self::clean_metric_token_str(raw);
        if cleaned.is_empty() {
            return Vec::new();
        }
        let mut out = Vec::new();
        for entry in cleaned.split(';') {
            if entry.is_empty() {
                continue;
            }
            let cols: Vec<&str> = entry.split(',').collect();
            if cols.len() < 4 {
                continue;
            }
            if cols[2].trim() == "0" {
                continue;
            }
            if let Some(norm) = Self::normalize_band_token(cols[3], prefix) {
                out.push(norm);
            }
        }
        out
    }

    pub fn infer_nr_band_from_arfcn(arfcn: i32) -> Option<&'static str> {
        if arfcn <= 0 {
            return None;
        }
        match arfcn {
            151_600..=160_600 => Some("N28"),
            173_800..=178_800 => Some("N5"),
            185_000..=192_000 => Some("N8"),
            361_000..=376_000 => Some("N3"),
            376_001..=384_000 => Some("N39"),
            402_000..=405_000 => Some("N34"),
            422_000..=434_000 => Some("N1"),
            460_000..=480_000 => Some("N40"),
            499_200..=538_000 => Some("N41"),
            620_000..=653_333 => Some("N78"),
            653_334..=680_000 => Some("N77"),
            693_334..=733_333 => Some("N79"),
            _ => None,
        }
    }

    pub fn infer_lte_band_from_earfcn(earfcn: i32) -> Option<&'static str> {
        if earfcn <= 0 {
            return None;
        }
        match earfcn {
            1..=599 => Some("B1"),
            1200..=1949 => Some("B3"),
            2400..=2649 => Some("B5"),
            2750..=3449 => Some("B7"),
            3450..=3799 => Some("B8"),
            9210..=9659 => Some("B28"),
            36200..=36349 => Some("B34"),
            37750..=38249 => Some("B38"),
            38250..=38649 => Some("B39"),
            38650..=39649 => Some("B40"),
            39650..=41589 => Some("B41"),
            _ => None,
        }
    }

    pub fn parse_rsrp(raw: &str) -> Option<f64> {
        let c = Self::clean_metric_token_str(raw);
        let v = c.parse::<f64>().ok()?;
        if v.is_finite() && (-150.0..0.0).contains(&v) {
            Some(v)
        } else {
            None
        }
    }

    pub fn parse_rsrq(raw: &str) -> Option<f64> {
        let c = Self::clean_metric_token_str(raw);
        let v = c.parse::<f64>().ok()?;
        if v.is_finite() && (-40.0..0.0).contains(&v) {
            Some(v)
        } else {
            None
        }
    }

    pub fn parse_sinr(raw: &str, has_valid_carrier: bool) -> Option<f64> {
        let c = Self::clean_metric_token_str(raw);
        let v = c.parse::<f64>().ok()?;
        if !v.is_finite() || !(-30.0..=60.0).contains(&v) {
            return None;
        }
        if v == 0.0 && !has_valid_carrier {
            return None;
        }
        Some(v)
    }

    pub fn grade_rsrp(v: f64) -> SignalGrade {
        if v >= -85.0 {
            SignalGrade::Excellent
        } else if v >= -95.0 {
            SignalGrade::Good
        } else if v >= -105.0 {
            SignalGrade::Fair
        } else {
            SignalGrade::Poor
        }
    }

    pub fn grade_rsrq(v: f64) -> SignalGrade {
        if v >= -10.0 {
            SignalGrade::Excellent
        } else if v >= -14.0 {
            SignalGrade::Good
        } else if v >= -18.0 {
            SignalGrade::Fair
        } else {
            SignalGrade::Poor
        }
    }

    pub fn grade_sinr(v: f64) -> SignalGrade {
        if v >= 20.0 {
            SignalGrade::Excellent
        } else if v >= 10.0 {
            SignalGrade::Good
        } else if v >= 0.0 {
            SignalGrade::Fair
        } else {
            SignalGrade::Poor
        }
    }

    fn format_ppp_status(ppp_lower: &str) -> (bool, String) {
        match ppp_lower {
            "ipv4_ipv6_connected" => (true, "IPv4 / IPv6 已连接".to_string()),
            "ppp_connected" | "ipv4_connected" => (true, "IPv4 已连接".to_string()),
            "ipv6_connected" => (true, "IPv6 已连接".to_string()),
            "ppp_connecting" => (false, "正在拨号…".to_string()),
            _ => (false, "未连接".to_string()),
        }
    }

    fn map_signal_bars_to_4(bars_0_to_5: i64) -> i32 {
        match bars_0_to_5 {
            ..=0 => 0,
            1 => 1,
            2 => 2,
            3 | 4 => 3,
            _ => 4,
        }
    }

    fn parse_valid_temperature(raw: &str) -> Option<i32> {
        let c = Self::clean_metric_token_str(raw);
        let t = c.parse::<i32>().ok()?;
        if t > -30 && t < 130 {
            Some(t)
        } else {
            None
        }
    }

    fn parse_multi_model_temperature(raw: &str) -> Option<i32> {
        let c = Self::clean_metric_token_str(raw);
        if c.is_empty() {
            return None;
        }
        if let Ok(t) = c.parse::<i32>() {
            if t > -30 && t < 130 {
                return Some(t);
            }
            if (1_000..130_000).contains(&t) {
                return Some(t / 1_000);
            }
            return None;
        }
        if let Ok(d) = c.parse::<f64>() {
            if !d.is_finite() {
                return None;
            }
            if d > -30.0 && d < 130.0 {
                return Some(d.round() as i32);
            }
            if (1_000.0..130_000.0).contains(&d) {
                return Some((d / 1_000.0) as i32);
            }
        }
        None
    }

    fn classify_thermal(temp_c: Option<i32>) -> ThermalLevel {
        match temp_c {
            None => ThermalLevel::Unknown,
            Some(t) if t < 60 => ThermalLevel::Normal,
            Some(t) if t < 75 => ThermalLevel::Warm,
            Some(_) => ThermalLevel::Hot,
        }
    }

    /// Parses cellular channel bandwidth strings such as `"40"`, `"40MHz"`, `"100 MHz"`, `"1.4MHz"`, or `"40000"` (kHz) into kHz.
    fn parse_bandwidth_khz(raw: &str) -> Option<f64> {
        let cleaned = Self::clean_metric_token_str(raw);
        if cleaned.is_empty() {
            return None;
        }
        let lower: String = cleaned
            .chars()
            .filter(|c| !c.is_ascii_whitespace())
            .map(|c| c.to_ascii_lowercase())
            .collect();
        if let Some(num) = lower.strip_suffix("mhz") {
            let mhz = num.parse::<f64>().ok()?;
            if mhz.is_finite() && mhz > 0.0 && mhz <= 400.0 {
                return Some(mhz * 1_000.0);
            }
            return None;
        }
        if let Some(num) = lower.strip_suffix("khz") {
            let khz = num.parse::<f64>().ok()?;
            if khz.is_finite() && (1_000.0..=400_000.0).contains(&khz) {
                return Some(khz);
            }
            return None;
        }
        let val = lower.parse::<f64>().ok()?;
        if !val.is_finite() || val <= 0.0 {
            return None;
        }
        if val <= 400.0 {
            Some(val * 1_000.0)
        } else if (1_000.0..=400_000.0).contains(&val) {
            Some(val)
        } else {
            None
        }
    }

    fn format_band_and_bw(band: &str, bw_khz: Option<f64>) -> String {
        if let Some(khz) = bw_khz {
            if khz > 0.0 && khz.is_finite() {
                let mhz = khz / 1_000.0;
                if (mhz.round() - mhz).abs() < 1e-6 {
                    return format!("{band} · {}MHz", mhz.round() as i64);
                } else {
                    return format!("{band} · {mhz:.1}MHz");
                }
            }
        }
        band.to_string()
    }

    /// Resolves the carrier display name from `network_provider_fullname` and `Operator`.
    /// Maps known Chinese mainland carrier codes/names (including trailing radio-tech suffixes like `5G` / `4G LTE` / `5G-A`)
    /// to standard Chinese names, falling back to `Operator` (matching `MU3353` `/js/util.js`) while leaving other/overseas carriers untouched.
    fn resolve_carrier_name(provider: &str, operator_name: &str) -> String {
        let provider_clean = Self::clean_metric_token_str(provider);
        let operator_clean = Self::clean_metric_token_str(operator_name);
        if let Some(mapped) = Self::map_known_chinese_carrier(provider_clean) {
            return mapped.to_string();
        }
        if let Some(mapped) = Self::map_known_chinese_carrier(operator_clean) {
            return mapped.to_string();
        }
        if !provider_clean.is_empty() {
            return provider_clean.to_string();
        }
        if !operator_clean.is_empty() {
            return operator_clean.to_string();
        }
        "未注册运营商".to_string()
    }

    /// Maps ZTE firmware carrier codes/names (`CT` / `CTCC` / `TELECOM` / `CMCC` / `MOBILE` / `CUCC` / `UNICOM` / `CBN` / `BROADNET` / PLMNs)
    /// to standard Chinese carrier display names while leaving other carriers untouched.
    fn normalize_carrier_name(raw: &str) -> String {
        let cleaned = Self::clean_metric_token_str(raw);
        if cleaned.is_empty() {
            return "未注册运营商".to_string();
        }
        Self::map_known_chinese_carrier(cleaned)
            .unwrap_or(cleaned)
            .to_string()
    }

    fn map_known_chinese_carrier(raw: &str) -> Option<&'static str> {
        let cleaned = Self::clean_metric_token_str(raw);
        if cleaned.is_empty() {
            return None;
        }

        let upper = cleaned.to_ascii_uppercase();
        let mut tokens: Vec<&str> = upper
            .split(|c: char| c.is_whitespace() || matches!(c, '-' | '_' | '/' | '·'))
            .filter(|s| !s.is_empty())
            .collect();
        if tokens.is_empty() {
            return None;
        }

        while !tokens.is_empty() {
            if tokens.len() >= 2
                && tokens[tokens.len() - 1] == "A"
                && tokens[tokens.len() - 2].ends_with("5G")
            {
                if tokens[tokens.len() - 2] == "5G" {
                    tokens.truncate(tokens.len() - 2);
                } else {
                    tokens.pop();
                }
            } else if matches!(
                tokens.last().copied(),
                Some(
                    "5G" | "5G+"
                        | "5GA"
                        | "4G"
                        | "4G+"
                        | "3G"
                        | "2G"
                        | "LTE"
                        | "LTE+"
                        | "NR"
                        | "SA"
                        | "NSA"
                        | "GSM"
                        | "WCDMA"
                        | "CDMA"
                        | "VOLTE"
                )
            ) {
                tokens.pop();
            } else {
                break;
            }
        }
        if tokens.is_empty() {
            return None;
        }

        let mut compact = tokens.concat();
        const ATTACHED_RADIO_SUFFIXES: [&str; 7] = ["5GA", "5G+", "5G", "4G+", "4G", "3G", "2G"];
        loop {
            let mut stripped = false;
            for suffix in ATTACHED_RADIO_SUFFIXES {
                if compact.len() > suffix.len() && compact.ends_with(suffix) {
                    compact.truncate(compact.len() - suffix.len());
                    stripped = true;
                    break;
                }
            }
            if !stripped || compact.is_empty() {
                break;
            }
        }

        match compact.as_str() {
            "CT" | "CTCC" | "CHNCT" | "CHNCTCC" | "CHNTELECOM" | "CHINATELECOM" | "TELECOM"
            | "中国电信" | "中國電信" | "46003" | "46005" | "46011" | "46012" | "46059" => {
                Some("中国电信")
            }
            "CM" | "CMCC" | "CHNCM" | "CHNCMCC" | "CHNMOBILE" | "CHINAMOBILE" | "MOBILE"
            | "中国移动" | "中國移動" | "46000" | "46002" | "46004" | "46007" | "46008"
            | "46013" => Some("中国移动"),
            "CU" | "CUCC" | "CHNCU" | "CHNCUCC" | "CHNUNICOM" | "CHINAUNICOM" | "UNICOM"
            | "中国联通" | "中國聯通" | "46001" | "46006" | "46009" => Some("中国联通"),
            "CBN" | "CHNCBN" | "CHNBROADNET" | "CHINABROADNET" | "BROADNET" | "中国广电"
            | "中國廣電" | "46015" => Some("中国广电"),
            _ => None,
        }
    }

    fn clean_qam_token(raw: &str) -> String {
        let t = Self::clean_metric_token_str(raw);
        if t.is_empty()
            || t == "0"
            || t == "-1"
            || t == "255"
            || t.eq_ignore_ascii_case("0qam")
            || t.eq_ignore_ascii_case("qam0")
            || t.eq_ignore_ascii_case("invalid")
            || t.eq_ignore_ascii_case("unknown")
            || t.eq_ignore_ascii_case("n/a")
            || t.eq_ignore_ascii_case("na")
        {
            return String::new();
        }
        t.to_string()
    }

    fn normalize_qam_token(token: &str) -> String {
        let cleaned = Self::clean_qam_token(token);
        if cleaned.is_empty() {
            return String::new();
        }
        let upper = cleaned.to_uppercase();
        if let Ok(n) = upper.parse::<u32>() {
            if n > 0 {
                return format!("QAM{n}");
            }
        }
        if let Some(prefix) = upper.strip_suffix("QAM") {
            let p = prefix.trim();
            if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) {
                return format!("QAM{p}");
            }
        }
        upper
    }

    fn format_modulation(dl: &str, ul: &str) -> String {
        let dl_norm = Self::normalize_qam_token(dl);
        let ul_norm = Self::normalize_qam_token(ul);
        if dl_norm.is_empty() && ul_norm.is_empty() {
            return "调制 —".to_string();
        }
        let dl_part = if dl_norm.is_empty() { "—" } else { &dl_norm };
        let ul_part = if ul_norm.is_empty() { "—" } else { &ul_norm };
        format!("调制 DL {dl_part} · UL {ul_part}")
    }

    fn compact_modulation_order(token: &str) -> String {
        let cleaned = Self::clean_qam_token(token);
        if cleaned.is_empty() {
            return String::new();
        }
        let upper = cleaned.to_uppercase();
        if let Some(rest) = upper.strip_prefix("QAM") {
            let r = rest.trim();
            if !r.is_empty() && r.bytes().all(|b| b.is_ascii_digit()) {
                return r.to_string();
            }
        }
        if let Some(prefix) = upper.strip_suffix("QAM") {
            let p = prefix.trim();
            if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) {
                return p.to_string();
            }
        }
        if matches!(upper.as_str(), "64" | "16" | "256" | "1024") {
            return upper;
        }
        upper.replace(' ', "")
    }

    fn format_compact_modulation(dl: &str, ul: &str) -> Option<String> {
        let dl_short = Self::compact_modulation_order(dl);
        let ul_short = Self::compact_modulation_order(ul);
        if dl_short.is_empty() && ul_short.is_empty() {
            return None;
        }
        let dl_part = if dl_short.is_empty() { "—" } else { &dl_short };
        let ul_part = if ul_short.is_empty() { "—" } else { &ul_short };
        Some(format!("{dl_part} / {ul_part}"))
    }

    fn format_qci_label(qci: &str) -> Option<String> {
        if qci.is_empty() || qci == "0" {
            None
        } else {
            Some(format!("QCI {qci}"))
        }
    }

    fn format_ambr_kbps(kbps: u64) -> Option<String> {
        if kbps == 0 {
            return None;
        }
        if kbps >= 1_000_000 {
            let g = (kbps as f64) / 1_000_000.0;
            if (g.round() - g).abs() < 1e-6 {
                return Some(format!("{}G", g.round() as u64));
            }
            return Some(format!("{g:.1}G"));
        }
        if kbps >= 1_000 {
            let m = (kbps as f64) / 1_000.0;
            if (m.round() - m).abs() < 1e-6 {
                return Some(format!("{}M", m.round() as u64));
            }
            return Some(format!("{m:.1}M"));
        }
        Some(format!("{kbps}K"))
    }

    fn format_qci_and_ambr(qci: &str, dl_kbps: Option<u64>, ul_kbps: Option<u64>) -> String {
        let mut parts = Vec::new();
        if let Some(ql) = Self::format_qci_label(qci) {
            parts.push(ql);
        }
        let dl_str = dl_kbps.and_then(Self::format_ambr_kbps);
        let ul_str = ul_kbps.and_then(Self::format_ambr_kbps);
        if dl_str.is_some() || ul_str.is_some() {
            parts.push(format!(
                "↓{} ↑{}",
                dl_str.as_deref().unwrap_or("—"),
                ul_str.as_deref().unwrap_or("—")
            ));
        }
        if parts.is_empty() {
            "—".to_string()
        } else {
            parts.join(" · ")
        }
    }

    // MARK: - Devices & ACL Parsing

    pub fn parse_host_name_map(data: &[u8]) -> HashMap<String, String> {
        Self::parse_host_name_maps(data).1
    }

    /// Returns `(exact_case_map, lowercase_map)` from `hostNameList` so callers can prefer exact-case MAC matches
    /// (matching ZTE Web UI `e.mac == station.mac_addr`) before falling back to case-insensitive matching.
    pub fn parse_host_name_maps(data: &[u8]) -> (HashMap<String, String>, HashMap<String, String>) {
        #[derive(Deserialize)]
        struct HostItem {
            hostname: Option<FlexibleScalar>,
            mac: Option<FlexibleScalar>,
        }
        #[derive(Deserialize)]
        struct HostListWire {
            devices: Option<Vec<HostItem>>,
        }

        let Ok(wire) = serde_json::from_slice::<HostListWire>(data) else {
            return (HashMap::new(), HashMap::new());
        };
        let mut exact_map = HashMap::new();
        let mut lower_map = HashMap::new();
        for item in wire.devices.unwrap_or_default() {
            let raw_mac = item.mac.as_ref().map(|s| s.trimmed()).unwrap_or("");
            let name = item.hostname.as_ref().map(|s| s.trimmed()).unwrap_or("");
            if let Some(norm) = MacAddressHelper::normalize(raw_mac) {
                if !name.is_empty() {
                    let preserved = MacAddressHelper::normalize_preserving_case(raw_mac)
                        .unwrap_or_else(|| raw_mac.to_string());
                    exact_map.insert(preserved, name.to_string());
                    exact_map.insert(raw_mac.to_string(), name.to_string());
                    lower_map.insert(norm.wire_lower, name.to_string());
                }
            }
        }
        (exact_map, lower_map)
    }

    pub fn parse_blacklist_entries(
        acl: &AclWireResponse,
        host_name_overrides: &HashMap<String, String>,
    ) -> Vec<BlockedDevice> {
        if acl.black_mac_list.trim().is_empty() {
            return Vec::new();
        }
        let mut mac_parts: Vec<&str> = acl.black_mac_list.split(';').collect();
        if mac_parts.last() == Some(&"") {
            mac_parts.pop();
        }
        let name_parts: Vec<&str> = acl.black_name_list.split(';').collect();

        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for (idx, raw_mac) in mac_parts.into_iter().enumerate() {
            let Some(norm) = MacAddressHelper::normalize(raw_mac.trim()) else {
                continue;
            };
            if !seen.insert(norm.wire_lower.clone()) {
                continue;
            }
            let name = host_name_overrides
                .get(&norm.wire_lower)
                .filter(|s| !s.trim().is_empty())
                .cloned()
                .or_else(|| {
                    name_parts
                        .get(idx)
                        .map(|s| s.trim())
                        .filter(|s| !s.is_empty())
                        .map(str::to_string)
                })
                .unwrap_or_else(|| norm.display_upper.clone());
            out.push(BlockedDevice::new(
                norm.wire_lower.clone(),
                norm.display_upper,
                norm.wire_lower,
                name,
            ));
        }
        out
    }

    pub fn parse_connected_devices(
        stations: &[RawStationEntry],
        host_name_overrides: &HashMap<String, String>,
        user_ip_addr: &str,
        local_ipv4s: &HashSet<String>,
        local_macs_lower: &HashSet<String>,
    ) -> Vec<ConnectedDevice> {
        Self::parse_connected_devices_with_exact_overrides(
            stations,
            host_name_overrides,
            &HashMap::new(),
            user_ip_addr,
            local_ipv4s,
            local_macs_lower,
        )
    }

    pub fn parse_connected_devices_with_exact_overrides(
        stations: &[RawStationEntry],
        host_name_overrides: &HashMap<String, String>,
        exact_host_name_overrides: &HashMap<String, String>,
        user_ip_addr: &str,
        local_ipv4s: &HashSet<String>,
        local_macs_lower: &HashSet<String>,
    ) -> Vec<ConnectedDevice> {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for st in stations {
            let raw_mac = st.mac_addr.as_ref().map(|s| s.trimmed()).unwrap_or("");
            let Some(norm) = MacAddressHelper::normalize(raw_mac) else {
                continue;
            };
            if !seen.insert(norm.wire_lower.clone()) {
                continue;
            }
            let raw_wire_mac = MacAddressHelper::normalize_preserving_case(raw_mac)
                .unwrap_or_else(|| norm.wire_lower.clone());
            let ip = st.ip_addr.as_ref().map(|s| s.trimmed()).unwrap_or("");
            let name = exact_host_name_overrides
                .get(raw_mac)
                .or_else(|| exact_host_name_overrides.get(&raw_wire_mac))
                .filter(|s| !s.trim().is_empty())
                .or_else(|| {
                    host_name_overrides
                        .get(&norm.wire_lower)
                        .filter(|s| !s.trim().is_empty())
                })
                .cloned()
                .or_else(|| {
                    st.hostname
                        .as_ref()
                        .map(|s| s.trimmed())
                        .filter(|s| !s.is_empty())
                        .map(str::to_string)
                })
                .unwrap_or_else(|| norm.display_upper.clone());
            let is_self = local_macs_lower.contains(&norm.wire_lower)
                || (!ip.is_empty() && local_ipv4s.contains(ip))
                || (!user_ip_addr.is_empty() && ip == user_ip_addr);
            let display_ip = if ip.is_empty() { "—" } else { ip };
            out.push(
                ConnectedDevice::new(
                    norm.wire_lower.clone(),
                    norm.display_upper,
                    norm.wire_lower,
                    name,
                    display_ip,
                    is_self,
                )
                .with_raw_wire_mac(raw_wire_mac),
            );
        }

        out.sort_by(|a, b| match (a.is_self, b.is_self) {
            (true, false) => Ordering::Less,
            (false, true) => Ordering::Greater,
            _ => natural_case_insensitive_cmp(&a.name, &b.name),
        });
        out
    }

    pub fn parse_raw_stations(data: &[u8]) -> Vec<RawStationEntry> {
        OverviewWirePayload::from_slice(data)
            .map(|w| w.merged_stations())
            .unwrap_or_default()
    }

    // MARK: - SMS Parsing

    pub fn parse_sms_capacity_details(data: &[u8]) -> Option<(usize, usize, usize, usize)> {
        #[derive(Deserialize)]
        struct CapWire {
            sms_nv_total: Option<FlexibleScalar>,
            sms_nv_rev_total: Option<FlexibleScalar>,
            sms_nv_send_total: Option<FlexibleScalar>,
            sms_nv_draftbox_total: Option<FlexibleScalar>,
            sms_sim_total: Option<FlexibleScalar>,
            sms_sim_rev_total: Option<FlexibleScalar>,
            sms_sim_send_total: Option<FlexibleScalar>,
            sms_sim_draftbox_total: Option<FlexibleScalar>,
        }

        let w: CapWire = serde_json::from_slice(data).ok()?;
        let raw_total = w.sms_nv_total.and_then(|s| s.int_value());
        let raw_rev = w.sms_nv_rev_total.and_then(|s| s.int_value());
        let raw_sent = w.sms_nv_send_total.and_then(|s| s.int_value());
        let raw_draft = w.sms_nv_draftbox_total.and_then(|s| s.int_value());

        if raw_total.is_none() && raw_rev.is_none() && raw_sent.is_none() {
            return None;
        }
        let nv_total = match raw_total {
            Some(t) if t > 0 => t as usize,
            _ => 150,
        };
        let nv_used =
            (raw_rev.unwrap_or(0) + raw_sent.unwrap_or(0) + raw_draft.unwrap_or(0)).max(0) as usize;
        let sim_total = w
            .sms_sim_total
            .and_then(|s| s.int_value())
            .unwrap_or(0)
            .max(0) as usize;
        let sim_used = (w.sms_sim_rev_total.and_then(|s| s.int_value()).unwrap_or(0)
            + w.sms_sim_send_total.and_then(|s| s.int_value()).unwrap_or(0)
            + w.sms_sim_draftbox_total
                .and_then(|s| s.int_value())
                .unwrap_or(0))
        .max(0) as usize;
        Some((nv_used, nv_total, sim_used, sim_total))
    }

    pub fn parse_sms_capacity(data: &[u8]) -> Option<(usize, usize)> {
        let (nv_used, nv_total, _, _) = Self::parse_sms_capacity_details(data)?;
        Some((nv_used, nv_total))
    }

    pub fn parse_sms_list(data: &[u8], now: SystemTime, tz: CivilTimeZone) -> Vec<SmsItem> {
        Self::parse_sms_list_with_key(data, now, tz, None)
    }

    pub fn parse_sms_list_with_key(
        data: &[u8],
        now: SystemTime,
        tz: CivilTimeZone,
        red_encrypt_key: Option<&[u8]>,
    ) -> Vec<SmsItem> {
        Self::parse_sms_list_with_status(data, now, tz, red_encrypt_key).0
    }

    fn decode_hex_ascii_phone_if_applicable(raw: &str) -> String {
        let trimmed = raw.trim();
        if trimmed.len() < 4
            || !trimmed.len().is_multiple_of(4)
            || !trimmed.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return trimmed.to_string();
        }
        let mut units = Vec::with_capacity(trimmed.len() / 4);
        let mut has_digit = false;
        let mut idx = 0usize;
        while idx < trimmed.len() {
            let Ok(u) = u16::from_str_radix(&trimmed[idx..idx + 4], 16) else {
                return trimmed.to_string();
            };
            if !(0x0020..=0x007E).contains(&u) {
                return trimmed.to_string();
            }
            if (0x0030..=0x0039).contains(&u) {
                has_digit = true;
            }
            units.push(u);
            idx += 4;
        }
        if !has_digit {
            return trimmed.to_string();
        }
        String::from_utf16_lossy(&units).trim().to_string()
    }

    pub fn parse_sms_list_with_status(
        data: &[u8],
        now: SystemTime,
        tz: CivilTimeZone,
        red_encrypt_key: Option<&[u8]>,
    ) -> (Vec<SmsItem>, bool) {
        #[derive(Deserialize)]
        struct RawMsg {
            id: Option<FlexibleScalar>,
            number: Option<FlexibleScalar>,
            content: Option<FlexibleScalar>,
            date: Option<FlexibleScalar>,
            tag: Option<FlexibleScalar>,
            received_all_concat_sms: Option<FlexibleScalar>,
        }
        #[derive(Deserialize)]
        struct ListWire {
            messages: Option<Vec<RawMsg>>,
        }

        let Ok(wire) = serde_json::from_slice::<ListWire>(data) else {
            return (Vec::new(), false);
        };

        let mut seen_ids = HashSet::new();
        let mut items = Vec::new();
        let mut had_decrypt_fail = false;
        for m in wire.messages.unwrap_or_default() {
            if m.received_all_concat_sms
                .as_ref()
                .map(|s| s.trimmed())
                == Some("0")
            {
                continue;
            }
            let id = m.id.as_ref().map(|s| s.trimmed()).unwrap_or("");
            if id.is_empty() || seen_ids.contains(id) {
                continue;
            }
            let tag = match m.tag.as_ref().and_then(|s| s.int_value()) {
                Some(4) => continue, // Draft skipped before seen_ids
                Some(code) => SmsTag::from_code(code),
                None => SmsTag::Unknown,
            };
            seen_ids.insert(id.to_string());

            let raw_content = m
                .content
                .as_ref()
                .map(|s| s.string_value.as_str())
                .unwrap_or("");
            let cleaned_content = raw_content.trim();
            let is_plain_utf16_hex = cleaned_content.len() >= 4
                && cleaned_content.len().is_multiple_of(4)
                && cleaned_content.bytes().all(|b| b.is_ascii_hexdigit());

            let body = if is_plain_utf16_hex {
                Self::decode_red_decrypted_sms_content(cleaned_content)
            } else if let Some(key) = red_encrypt_key.filter(|_| !cleaned_content.is_empty()) {
                if let Some(decrypted_hex) = ZteCrypto::aes256_gcm_red_decrypt(cleaned_content, key) {
                    Self::decode_red_decrypted_sms_content(&decrypted_hex)
                } else {
                    had_decrypt_fail = true;
                    Self::decode_sms_content(raw_content)
                }
            } else {
                Self::decode_sms_content(raw_content)
            };

            let raw_date = m
                .date
                .as_ref()
                .map(|s| s.trimmed().to_string())
                .unwrap_or_default();
            let display_time = ZteDateFormatter::format_display_time(&raw_date, now, tz);

            let raw_number = m.number.as_ref().map(|s| s.trimmed()).unwrap_or("");
            let number = if raw_number.is_empty() {
                "未知号码".to_string()
            } else if let Some(key) = red_encrypt_key {
                if let Some(decrypted_num) = ZteCrypto::aes256_gcm_red_decrypt(raw_number, key) {
                    let decoded = Self::decode_hex_ascii_phone_if_applicable(&decrypted_num);
                    if decoded.is_empty() {
                        "未知号码".to_string()
                    } else {
                        decoded
                    }
                } else {
                    // 28-byte AES-256-GCM envelope (`12B IV + 16B tag`) encodes to >= 38 Base64 chars (unpadded) / >= 40 (padded);
                    // shorter alphanumeric sender IDs like `"CMCC"` / `"Apple"` are plaintext, not failed ciphertexts.
                    let is_likely_encrypted_b64 = raw_number.len() >= 38
                        && !raw_number
                            .bytes()
                            .all(|b| b.is_ascii_digit() || matches!(b, b'+' | b'*' | b'#' | b'-' | b' '));
                    if is_likely_encrypted_b64 {
                        had_decrypt_fail = true;
                        "未知号码".to_string()
                    } else {
                        Self::decode_hex_ascii_phone_if_applicable(raw_number)
                    }
                }
            } else {
                Self::decode_hex_ascii_phone_if_applicable(raw_number)
            };

            let otp_code = OtpExtractor::extract_code(&body, tag);

            items.push(SmsItem {
                id: id.to_string(),
                number,
                body,
                display_time,
                raw_date,
                tag,
                otp_code,
            });
        }

        items.sort_by(|a, b| {
            if let (Ok(ia), Ok(ib)) = (a.id.parse::<i64>(), b.id.parse::<i64>()) {
                if ia != ib {
                    return ib.cmp(&ia);
                }
            }
            b.id.cmp(&a.id)
        });
        (items, had_decrypt_fail)
    }

    /// Decodes `MU3353` `RED_ENCRYPT` AES-256-GCM decrypted SMS payload (`service.js` `Ie(d(content))` -> `util.js` `decodeMessage`).
    /// Must decode 4-digit UTF-16 hex code units FIRST because hex strings like `"0041"` ("A") are also valid Base64 of UTF-8 bytes!
    pub fn decode_red_decrypted_sms_content(decrypted: &str) -> String {
        let cleaned = decrypted.trim();
        if cleaned.is_empty() {
            return String::new();
        }
        if cleaned.len() >= 4
            && cleaned.len().is_multiple_of(4)
            && cleaned.bytes().all(|b| b.is_ascii_hexdigit())
        {
            let mut units = Vec::with_capacity(cleaned.len() / 4);
            let mut idx = 0usize;
            let mut all_ok = true;
            while idx < cleaned.len() {
                if let Ok(unit) = u16::from_str_radix(&cleaned[idx..idx + 4], 16) {
                    units.push(unit);
                    idx += 4;
                } else {
                    all_ok = false;
                    break;
                }
            }
            if all_ok {
                return String::from_utf16_lossy(&units);
            }
        }
        Self::decode_sms_content(cleaned)
    }

    pub fn decode_sms_content(raw_base64: &str) -> String {
        let cleaned = raw_base64.trim();
        if cleaned.is_empty() {
            return String::new();
        }

        let b64_compact: String = cleaned
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '/' | '='))
            .collect();
        if !b64_compact.is_empty() {
            if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(&b64_compact) {
                if let Ok(s) = String::from_utf8(bytes) {
                    return s;
                }
            }
            let rem = b64_compact.len() % 4;
            if rem != 0 {
                let mut padded = b64_compact;
                for _ in 0..(4 - rem) {
                    padded.push('=');
                }
                if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(&padded) {
                    if let Ok(s) = String::from_utf8(bytes) {
                        return s;
                    }
                }
            }
        }

        if cleaned.len() >= 4
            && cleaned.len().is_multiple_of(4)
            && cleaned.bytes().all(|b| b.is_ascii_hexdigit())
        {
            let mut units = Vec::with_capacity(cleaned.len() / 4);
            let mut idx = 0usize;
            while idx < cleaned.len() {
                let Ok(unit) = u16::from_str_radix(&cleaned[idx..idx + 4], 16) else {
                    return raw_base64.to_string();
                };
                units.push(unit);
                idx += 4;
            }
            return String::from_utf16_lossy(&units);
        }

        raw_base64.to_string()
    }

    // MARK: - Recursive Case-Insensitive Diagnostic Redaction (§3.10)

    const REDACTED_SUBSTRINGS: [&'static str; 20] = [
        "iccid",
        "imei",
        "imsi",
        "msisdn",
        "wan_ip",
        "ipaddr",
        "ip_addr",
        "ipv6",
        "user_ip",
        "mac",
        "station_list",
        "lan_station_list",
        "ssid",
        "psk",
        "passphrase",
        "password",
        "passwd",
        "zsidn",
        "web_crt_get",
        "web_enstr",
    ];

    const REDACTED_EXACT_TOKENS: [&'static str; 3] = ["ld", "rd", "ad"];

    fn should_redact_diagnostic_key(key: &str) -> bool {
        let lower = key.to_lowercase();
        if Self::REDACTED_SUBSTRINGS
            .iter()
            .any(|sub| lower.contains(sub))
        {
            return true;
        }
        if Self::REDACTED_EXACT_TOKENS.contains(&lower.as_str()) {
            return true;
        }
        lower
            .split(|c: char| !c.is_alphanumeric())
            .any(|tok| Self::REDACTED_EXACT_TOKENS.contains(&tok))
    }

    fn empty_placeholder_if_redacted_value_empty(value: &Value) -> Option<Value> {
        match value {
            Value::Null => Some(Value::Null),
            Value::String(s) if s.trim().is_empty() => Some(Value::String(String::new())),
            Value::Array(arr) if arr.is_empty() => Some(Value::Array(Vec::new())),
            Value::Object(map) if map.is_empty() => Some(Value::Object(serde_json::Map::new())),
            _ => None,
        }
    }

    fn redact_json_node(node: Value) -> Value {
        match node {
            Value::Object(map) => {
                let mut sorted: BTreeMap<String, Value> = BTreeMap::new();
                for (k, v) in map {
                    if Self::should_redact_diagnostic_key(&k) {
                        let redacted = Self::empty_placeholder_if_redacted_value_empty(&v)
                            .unwrap_or_else(|| Value::String("<redacted>".to_string()));
                        sorted.insert(k, redacted);
                    } else {
                        sorted.insert(k, Self::redact_json_node(v));
                    }
                }
                let mut out = serde_json::Map::with_capacity(sorted.len());
                for (k, v) in sorted {
                    out.insert(k, v);
                }
                Value::Object(out)
            }
            Value::Array(arr) => Value::Array(arr.into_iter().map(Self::redact_json_node).collect()),
            other => other,
        }
    }

    /// Recursively traverses the entire JSON tree (including `network_information` and nested arrays/objects)
    /// and case-insensitively replaces sensitive identifiers, IPs, MACs, Wi-Fi secrets, and auth nonces with `"<redacted>"`.
    pub fn redact_diagnostic_payload(data: &[u8]) -> Option<String> {
        let root: Value = serde_json::from_slice(data).ok()?;
        if !root.is_object() && !root.is_array() {
            return None;
        }
        let sanitized = Self::redact_json_node(root);
        serde_json::to_string_pretty(&sanitized).ok()
    }
}

fn natural_case_insensitive_cmp(a: &str, b: &str) -> Ordering {
    let mut ca = a.char_indices().peekable();
    let mut cb = b.char_indices().peekable();

    while let (Some(&(ia, xa)), Some(&(ib, xb))) = (ca.peek(), cb.peek()) {
        if xa.is_ascii_digit() && xb.is_ascii_digit() {
            let start_a = ia;
            let mut end_a = ia + xa.len_utf8();
            ca.next();
            while let Some(&(idx, d)) = ca.peek() {
                if d.is_ascii_digit() {
                    end_a = idx + d.len_utf8();
                    ca.next();
                } else {
                    break;
                }
            }

            let start_b = ib;
            let mut end_b = ib + xb.len_utf8();
            cb.next();
            while let Some(&(idx, d)) = cb.peek() {
                if d.is_ascii_digit() {
                    end_b = idx + d.len_utf8();
                    cb.next();
                } else {
                    break;
                }
            }

            let ta = a[start_a..end_a].trim_start_matches('0');
            let tb = b[start_b..end_b].trim_start_matches('0');
            match ta.len().cmp(&tb.len()).then_with(|| ta.cmp(tb)) {
                Ordering::Equal => continue,
                non_eq => return non_eq,
            }
        } else {
            ca.next();
            cb.next();
            match xa.to_lowercase().cmp(xb.to_lowercase()) {
                Ordering::Equal => continue,
                non_eq => return non_eq,
            }
        }
    }

    match (ca.peek().is_some(), cb.peek().is_some()) {
        (false, true) => Ordering::Less,
        (true, false) => Ordering::Greater,
        _ => a.cmp(b),
    }
}
