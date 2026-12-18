use crate::crypto_validate::{CivilTimeZone, ZteCrypto};
use crate::models::{SimCardOption, SimSlotScheme, SimTrafficSummary};
use chrono::{Datelike, NaiveDate, Timelike};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Apple Foundation `Date.timeIntervalSinceReferenceDate` epoch (`2001-01-01 00:00:00 UTC` in Unix seconds).
/// Ensures 100% JSON compatibility with `com.mifibar.trafficLedger.v1` across macOS and Windows.
pub const APPLE_REFERENCE_EPOCH_UNIX: f64 = 978_307_200.0;

// MARK: - Pluggable Key-Value Preferences Store (`UserDefaults` / `config.json` Bridge)

pub trait PreferencesStore: Send + Sync {
    fn has_key(&self, key: &str) -> bool;
    fn get_string(&self, key: &str) -> Option<String>;
    fn set_string(&self, key: &str, value: &str);
    fn get_bool(&self, key: &str) -> Option<bool>;
    fn set_bool(&self, key: &str, value: bool);
    fn get_f64(&self, key: &str) -> Option<f64>;
    fn set_f64(&self, key: &str, value: f64);
    fn get_string_array(&self, key: &str) -> Option<Vec<String>>;
    fn set_string_array(&self, key: &str, value: &[String]);
    fn get_bytes(&self, key: &str) -> Option<Vec<u8>>;
    fn set_bytes(&self, key: &str, value: &[u8]);
    fn remove(&self, key: &str);
}

#[derive(Debug, Clone)]
enum PrefValue {
    String(String),
    Bool(bool),
    Float(f64),
    StringArray(Vec<String>),
    Bytes(Vec<u8>),
}

#[derive(Debug, Clone, Default)]
pub struct InMemoryPreferencesStore {
    inner: Arc<Mutex<HashMap<String, PrefValue>>>,
}

impl InMemoryPreferencesStore {
    pub fn new() -> Self {
        Self::default()
    }
}

impl PreferencesStore for InMemoryPreferencesStore {
    fn has_key(&self, key: &str) -> bool {
        self.inner.lock().unwrap().contains_key(key)
    }

    fn get_string(&self, key: &str) -> Option<String> {
        match self.inner.lock().unwrap().get(key)? {
            PrefValue::String(s) => Some(s.clone()),
            PrefValue::Bool(b) => Some(if *b { "true" } else { "false" }.to_string()),
            PrefValue::Float(f) => Some(f.to_string()),
            _ => None,
        }
    }

    fn set_string(&self, key: &str, value: &str) {
        self.inner
            .lock()
            .unwrap()
            .insert(key.to_string(), PrefValue::String(value.to_string()));
    }

    fn get_bool(&self, key: &str) -> Option<bool> {
        match self.inner.lock().unwrap().get(key)? {
            PrefValue::Bool(b) => Some(*b),
            PrefValue::String(s) => s.parse::<bool>().ok(),
            _ => None,
        }
    }

    fn set_bool(&self, key: &str, value: bool) {
        self.inner
            .lock()
            .unwrap()
            .insert(key.to_string(), PrefValue::Bool(value));
    }

    fn get_f64(&self, key: &str) -> Option<f64> {
        match self.inner.lock().unwrap().get(key)? {
            PrefValue::Float(f) => Some(*f),
            PrefValue::String(s) => s.parse::<f64>().ok(),
            _ => None,
        }
    }

    fn set_f64(&self, key: &str, value: f64) {
        self.inner
            .lock()
            .unwrap()
            .insert(key.to_string(), PrefValue::Float(value));
    }

    fn get_string_array(&self, key: &str) -> Option<Vec<String>> {
        match self.inner.lock().unwrap().get(key)? {
            PrefValue::StringArray(v) => Some(v.clone()),
            _ => None,
        }
    }

    fn set_string_array(&self, key: &str, value: &[String]) {
        self.inner
            .lock()
            .unwrap()
            .insert(key.to_string(), PrefValue::StringArray(value.to_vec()));
    }

    fn get_bytes(&self, key: &str) -> Option<Vec<u8>> {
        match self.inner.lock().unwrap().get(key)? {
            PrefValue::Bytes(b) => Some(b.clone()),
            PrefValue::String(s) => Some(s.as_bytes().to_vec()),
            _ => None,
        }
    }

    fn set_bytes(&self, key: &str, value: &[u8]) {
        self.inner
            .lock()
            .unwrap()
            .insert(key.to_string(), PrefValue::Bytes(value.to_vec()));
    }

    fn remove(&self, key: &str) {
        self.inner.lock().unwrap().remove(key);
    }
}

// MARK: - Apple Reference Date Serde Adapter

pub fn system_time_to_reference_seconds(time: SystemTime) -> f64 {
    match time.duration_since(UNIX_EPOCH) {
        Ok(d) => d.as_secs_f64() - APPLE_REFERENCE_EPOCH_UNIX,
        Err(e) => -(e.duration().as_secs_f64()) - APPLE_REFERENCE_EPOCH_UNIX,
    }
}

pub fn reference_seconds_to_system_time(ref_secs: f64) -> SystemTime {
    let unix_secs = ref_secs + APPLE_REFERENCE_EPOCH_UNIX;
    if !unix_secs.is_finite() {
        return UNIX_EPOCH;
    }
    if unix_secs >= 0.0 {
        Duration::try_from_secs_f64(unix_secs)
            .ok()
            .and_then(|d| UNIX_EPOCH.checked_add(d))
            .unwrap_or(UNIX_EPOCH)
    } else {
        Duration::try_from_secs_f64(-unix_secs)
            .ok()
            .and_then(|d| UNIX_EPOCH.checked_sub(d))
            .unwrap_or(UNIX_EPOCH)
    }
}

pub fn time_interval_since(later: SystemTime, earlier: SystemTime) -> f64 {
    system_time_to_reference_seconds(later) - system_time_to_reference_seconds(earlier)
}

mod ref_date_serde {
    use super::*;

    pub fn serialize<S>(time: &SystemTime, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_f64(system_time_to_reference_seconds(*time))
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<SystemTime, D::Error>
    where
        D: Deserializer<'de>,
    {
        let secs = f64::deserialize(deserializer)?;
        Ok(reference_seconds_to_system_time(secs))
    }
}

mod opt_ref_date_serde {
    use super::*;

    pub fn serialize<S>(time: &Option<SystemTime>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        match time {
            Some(t) => serializer.serialize_some(&system_time_to_reference_seconds(*t)),
            None => serializer.serialize_none(),
        }
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<Option<SystemTime>, D::Error>
    where
        D: Deserializer<'de>,
    {
        let opt = Option::<f64>::deserialize(deserializer)?;
        Ok(opt.map(reference_seconds_to_system_time))
    }
}

// MARK: - TrafficLedgerStore

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CardRecord {
    pub card_key: String,
    pub sim_option_raw: String,
    pub used_bytes: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stored_cycle_key: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub monthly_used_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stored_month_key: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub daily_used_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stored_day_key: Option<i32>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "opt_ref_date_serde"
    )]
    pub stored_day_start: Option<SystemTime>,
    pub last_raw_bytes: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_raw_time: Option<u64>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "opt_ref_date_serde"
    )]
    pub last_sample_at: Option<SystemTime>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "opt_ref_date_serde"
    )]
    pub first_drop_sample_at: Option<SystemTime>,
    #[serde(rename = "quotaGB", alias = "quotaGb")]
    pub quota_gb: f64,
    pub reset_day: i32,
    #[serde(with = "ref_date_serde")]
    pub stored_cycle_start: SystemTime,
    pub pending_drop_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_drop_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_drop_time: Option<u64>,
    pub needs_reanchor: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub has_pending_quota_edit: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub has_pending_usage_edit: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gap_cycle_key: Option<i32>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "opt_ref_date_serde"
    )]
    pub last_gap_at: Option<SystemTime>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_device_scope: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PersistedState {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    last_observed_card_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    last_active_sim_raw: Option<String>,
    #[serde(default)]
    slot_to_card_key: HashMap<String, String>,
    #[serde(default)]
    records: HashMap<String, CardRecord>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    device_slot_to_card_key: Option<HashMap<String, HashMap<String, String>>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    device_last_active_sim_raw: Option<HashMap<String, String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    device_last_observed_card_key: Option<HashMap<String, String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    legacy_owner_device_scope: Option<String>,
}

impl PersistedState {
    fn current_slot_map(&self, active_scope: Option<&str>) -> HashMap<String, String> {
        match active_scope {
            None => self.slot_to_card_key.clone(),
            Some(scope) => self
                .device_slot_to_card_key
                .as_ref()
                .and_then(|m| m.get(scope))
                .cloned()
                .unwrap_or_default(),
        }
    }

    fn current_bound_card_key(
        &self,
        active_scope: Option<&str>,
        binding_key: &str,
    ) -> Option<&String> {
        match active_scope {
            None => self.slot_to_card_key.get(binding_key),
            Some(scope) => self
                .device_slot_to_card_key
                .as_ref()
                .and_then(|m| m.get(scope))
                .and_then(|sm| sm.get(binding_key)),
        }
    }

    fn set_current_slot_map(&mut self, active_scope: Option<&str>, new_map: HashMap<String, String>) {
        let Some(scope) = active_scope else {
            self.slot_to_card_key = new_map;
            return;
        };
        if self.legacy_owner_device_scope.as_deref() == Some(scope) {
            self.slot_to_card_key = new_map.clone();
        }
        self.device_slot_to_card_key
            .get_or_insert_default()
            .insert(scope.to_string(), new_map);
    }

    fn current_last_active_sim_raw(&self, active_scope: Option<&str>) -> Option<&str> {
        match active_scope {
            None => self.last_active_sim_raw.as_deref(),
            Some(scope) => self
                .device_last_active_sim_raw
                .as_ref()
                .and_then(|m| m.get(scope))
                .map(String::as_str),
        }
    }

    fn set_current_last_active_sim_raw(
        &mut self,
        active_scope: Option<&str>,
        val: Option<String>,
    ) {
        let Some(scope) = active_scope else {
            self.last_active_sim_raw = val;
            return;
        };
        if self.legacy_owner_device_scope.as_deref() == Some(scope) {
            self.last_active_sim_raw = val.clone();
        }
        let map = self
            .device_last_active_sim_raw
            .get_or_insert_default();
        if let Some(v) = val {
            map.insert(scope.to_string(), v);
        } else {
            map.remove(scope);
        }
    }

    fn current_last_observed_card_key(&self, active_scope: Option<&str>) -> Option<&str> {
        match active_scope {
            None => self.last_observed_card_key.as_deref(),
            Some(scope) => self
                .device_last_observed_card_key
                .as_ref()
                .and_then(|m| m.get(scope))
                .map(String::as_str),
        }
    }

    fn set_current_last_observed_card_key(
        &mut self,
        active_scope: Option<&str>,
        val: Option<String>,
    ) {
        let Some(scope) = active_scope else {
            self.last_observed_card_key = val;
            return;
        };
        if self.legacy_owner_device_scope.as_deref() == Some(scope) {
            self.last_observed_card_key = val.clone();
        }
        let map = self
            .device_last_observed_card_key
            .get_or_insert_default();
        if let Some(v) = val {
            map.insert(scope.to_string(), v);
        } else {
            map.remove(scope);
        }
    }

    /// Unbinds a physical SIM (`iccid:*`) from every other router's slot map when it is observed
    /// live on `keeping_scope`, because one physical SIM card cannot simultaneously sit in two routers.
    fn unbind_physical_card_from_other_devices(
        &mut self,
        card_key: &str,
        keeping_scope: Option<&str>,
    ) -> bool {
        if !card_key.starts_with("iccid:") {
            return false;
        }
        let mut changed = false;

        if let Some(all_device_slots) = self.device_slot_to_card_key.as_mut() {
            for (scope, other_map) in all_device_slots.iter_mut() {
                if keeping_scope == Some(scope.as_str()) {
                    continue;
                }
                let before_len = other_map.len();
                other_map.retain(|_, bound_key| bound_key != card_key);
                if other_map.len() != before_len {
                    if self.legacy_owner_device_scope.as_deref() == Some(scope.as_str()) {
                        self.slot_to_card_key = other_map.clone();
                    }
                    changed = true;
                }
            }
        }

        if let Some(active) = keeping_scope {
            if self.legacy_owner_device_scope.as_deref() != Some(active) {
                let before_legacy = self.slot_to_card_key.len();
                self.slot_to_card_key
                    .retain(|_, bound_key| bound_key != card_key);
                if self.slot_to_card_key.len() != before_legacy {
                    changed = true;
                }
            }
        }

        changed
    }

    /// Self-heals persisted stale cross-device slot bindings where a physical SIM (`iccid:*`)
    /// is still listed in an older device's slot map even though `record.last_device_scope` proves
    /// the card has already been moved to a different router.
    fn reconcile_cross_device_physical_slot_bindings(&mut self) -> bool {
        let mut changed = false;

        if let Some(all_device_slots) = self.device_slot_to_card_key.as_mut() {
            let records = &self.records;
            let legacy_owner = self.legacy_owner_device_scope.as_deref();
            for (scope, slot_map) in all_device_slots.iter_mut() {
                let before_len = slot_map.len();
                slot_map.retain(|_, bound_key| {
                    if !bound_key.starts_with("iccid:") {
                        return true;
                    }
                    let owner = records
                        .get(bound_key)
                        .and_then(|r| r.last_device_scope.as_deref())
                        .filter(|s| !s.is_empty());
                    match owner {
                        Some(owner_scope) => owner_scope == scope.as_str(),
                        None => true,
                    }
                });
                if slot_map.len() != before_len {
                    if legacy_owner == Some(scope.as_str()) {
                        self.slot_to_card_key = slot_map.clone();
                    }
                    changed = true;
                }
            }
        }

        let legacy_owner = self.legacy_owner_device_scope.clone();
        let records = &self.records;
        let before_legacy = self.slot_to_card_key.len();
        self.slot_to_card_key.retain(|_, bound_key| {
            if !bound_key.starts_with("iccid:") {
                return true;
            }
            let owner = records
                .get(bound_key)
                .and_then(|r| r.last_device_scope.as_deref())
                .filter(|s| !s.is_empty());
            match owner {
                Some(owner_scope) => legacy_owner.as_deref() == Some(owner_scope),
                None => true,
            }
        });
        if self.slot_to_card_key.len() != before_legacy {
            changed = true;
        }

        changed
    }
}

#[derive(Debug, Clone, Copy)]
struct ResolvedCounters {
    cycle_bytes: u64,
    month_bytes: u64,
    day_bytes: u64,
    cycle_rolled_over: bool,
    has_possible_gap: bool,
    last_gap_at: Option<SystemTime>,
}

struct LedgerInner {
    tz: CivilTimeZone,
    follows_system_tz: bool,
    active_device_scope: Option<String>,
    state: PersistedState,
    has_pending_disk_flush: bool,
    last_persisted_at: Option<SystemTime>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct LedgerBatchSnapshot {
    pub preferred_quota_sim: SimCardOption,
    pub card_summaries: Vec<(SimCardOption, SimTrafficSummary)>,
    pub active_traffic: SimTrafficSummary,
    pub total_today_gb: f64,
    pub total_month_gb: f64,
    pub last_offline_hint: String,
}

/// Thread-safe local anti-reset per-SIM traffic ledger (`1 GB = 1024^3` bytes).
#[derive(Clone)]
pub struct TrafficLedgerStore {
    prefs: Arc<dyn PreferencesStore>,
    storage_key: String,
    inner: Arc<Mutex<LedgerInner>>,
}

impl TrafficLedgerStore {
    pub const DEFAULT_STORAGE_KEY: &'static str = "com.mifibar.trafficLedger.v1";
    pub const MAX_SUPPORTED_GB: f64 = 1_048_576.0; // 1 PiB
    const MAX_FRESH_RESET_UPTIME_SECONDS: u64 = 600; // 10 minutes
    const MAX_ZERO_START_BYTES_PER_SECOND: u64 = 134_217_728; // 128 MiB/s
    const ZERO_START_BURST_ALLOWANCE_BYTES: u64 = 67_108_864; // 64 MiB
    const LIVE_BOUNDARY_TOLERANCE_SECONDS: f64 = 30.0;
    const IDLE_PERSIST_INTERVAL_SECONDS: f64 = 60.0;

    pub fn new(
        prefs: Arc<dyn PreferencesStore>,
        storage_key: impl Into<String>,
        tz: CivilTimeZone,
    ) -> Self {
        Self::new_with_tz_mode(prefs, storage_key, tz, false)
    }

    pub fn with_defaults(prefs: Arc<dyn PreferencesStore>) -> Self {
        Self::new_with_tz_mode(prefs, Self::DEFAULT_STORAGE_KEY, CivilTimeZone::current(), true)
    }

    fn new_with_tz_mode(
        prefs: Arc<dyn PreferencesStore>,
        storage_key: impl Into<String>,
        tz: CivilTimeZone,
        follows_system_tz: bool,
    ) -> Self {
        let key = storage_key.into();
        let mut state = prefs
            .get_bytes(&key)
            .and_then(|bytes| serde_json::from_slice::<PersistedState>(&bytes).ok())
            .unwrap_or_default();
        let healed = state.reconcile_cross_device_physical_slot_bindings();
        let store = Self {
            prefs,
            storage_key: key,
            inner: Arc::new(Mutex::new(LedgerInner {
                tz,
                follows_system_tz,
                active_device_scope: None,
                state,
                has_pending_disk_flush: false,
                last_persisted_at: None,
            })),
        };
        if healed {
            let mut guard = store.inner.lock().unwrap();
            store.persist_locked(&mut guard, SystemTime::now());
        }
        store
    }

    /// Returns the active hardware MiFi device scope (`None` in unscoped legacy mode;
    /// `"mac:<hash>"` / `"model:<name>@<ip>"` in multi-device mode).
    pub fn active_device_scope(&self) -> Option<String> {
        self.inner.lock().unwrap().active_device_scope.clone()
    }

    fn has_only_pure_offline_preconfig_state(state: &PersistedState) -> bool {
        if !state.slot_to_card_key.is_empty()
            || state.last_active_sim_raw.is_some()
            || state.last_observed_card_key.is_some()
            || state
                .device_slot_to_card_key
                .as_ref()
                .is_some_and(|m| !m.is_empty())
            || state
                .device_last_active_sim_raw
                .as_ref()
                .is_some_and(|m| !m.is_empty())
            || state
                .device_last_observed_card_key
                .as_ref()
                .is_some_and(|m| !m.is_empty())
            || state.records.is_empty()
        {
            return false;
        }
        state.records.iter().all(|(key, rec)| {
            key.starts_with("slot:")
                && rec.last_sample_at.is_none()
                && rec.last_device_scope.is_none()
                && (rec.has_pending_quota_edit == Some(true)
                    || rec.has_pending_usage_edit == Some(true))
        })
    }

    fn has_persisted_state_for_device_scope(state: &PersistedState, scope: &str) -> bool {
        if state.legacy_owner_device_scope.as_deref() == Some(scope) {
            return true;
        }
        if state
            .device_slot_to_card_key
            .as_ref()
            .and_then(|m| m.get(scope))
            .is_some_and(|slots| !slots.is_empty())
        {
            return true;
        }
        if state
            .device_last_active_sim_raw
            .as_ref()
            .is_some_and(|m| m.contains_key(scope))
        {
            return true;
        }
        if state
            .device_last_observed_card_key
            .as_ref()
            .is_some_and(|m| m.contains_key(scope))
        {
            return true;
        }
        let dev_prefix = format!("dev:{scope}:");
        state
            .records
            .iter()
            .any(|(k, r)| k.starts_with(&dev_prefix) || r.last_device_scope.as_deref() == Some(scope))
    }

    /// One-time smooth upgrade from a temporary `model:<MODEL>@<IP>` scope (created when ARP was temporarily unavailable)
    /// to a newly discovered hardware `mac:<hash>` scope, without losing eSIM records or swallowing live deltas.
    pub fn migrate_device_scope_if_needed(&self, old_scope: &str, new_scope: &str) -> bool {
        let from_trimmed = old_scope.trim();
        let to_trimmed = new_scope.trim();
        if from_trimmed.is_empty() || to_trimmed.is_empty() || from_trimmed == to_trimmed {
            return false;
        }
        let mut guard = self.inner.lock().unwrap();
        if !Self::has_persisted_state_for_device_scope(&guard.state, from_trimmed)
            || Self::has_persisted_state_for_device_scope(&guard.state, to_trimmed)
        {
            return false;
        }

        let old_prefix = format!("dev:{from_trimmed}:");
        let new_prefix = format!("dev:{to_trimmed}:");

        if guard.state.legacy_owner_device_scope.as_deref() == Some(from_trimmed) {
            guard.state.legacy_owner_device_scope = Some(to_trimmed.to_string());
        }
        let is_to_legacy = guard.state.legacy_owner_device_scope.as_deref() == Some(to_trimmed);

        let mut remapped_keys: HashMap<String, String> = HashMap::new();
        let old_keys: Vec<String> = guard.state.records.keys().cloned().collect();
        for key in old_keys {
            if let Some(suffix) = key.strip_prefix(&old_prefix) {
                let target_key =
                    if is_to_legacy && !suffix.is_empty() && !guard.state.records.contains_key(suffix) {
                        suffix.to_string()
                    } else {
                        format!("{new_prefix}{suffix}")
                    };
                if let Some(mut rec) = guard.state.records.remove(&key) {
                    rec.card_key = target_key.clone();
                    rec.last_device_scope = Some(to_trimmed.to_string());
                    guard.state.records.insert(target_key.clone(), rec);
                    remapped_keys.insert(key, target_key);
                }
            } else if let Some(rec) = guard.state.records.get_mut(&key) {
                if rec.last_device_scope.as_deref() == Some(from_trimmed) {
                    rec.last_device_scope = Some(to_trimmed.to_string());
                }
            }
        }

        let remap_card_key = |k: &str| -> String {
            if let Some(mapped) = remapped_keys.get(k) {
                return mapped.clone();
            }
            if let Some(suffix) = k.strip_prefix(&old_prefix) {
                if is_to_legacy && !suffix.is_empty() {
                    return suffix.to_string();
                }
                return format!("{new_prefix}{suffix}");
            }
            k.to_string()
        };

        let mut legacy_slots_update: Option<HashMap<String, String>> = None;
        if let Some(all_slots) = guard.state.device_slot_to_card_key.as_mut() {
            if let Some(old_map) = all_slots.remove(from_trimmed) {
                let updated_map: HashMap<String, String> = old_map
                    .into_iter()
                    .map(|(slot_key, card_key)| (slot_key, remap_card_key(&card_key)))
                    .collect();
                if is_to_legacy {
                    legacy_slots_update = Some(updated_map.clone());
                }
                all_slots.insert(to_trimmed.to_string(), updated_map);
            }
        }
        if let Some(updated_map) = legacy_slots_update {
            guard.state.slot_to_card_key = updated_map;
        }
        if let Some(sim_map) = guard.state.device_last_active_sim_raw.as_mut() {
            if let Some(old_sim) = sim_map.remove(from_trimmed) {
                sim_map.insert(to_trimmed.to_string(), old_sim);
            }
        }
        let mut legacy_obs_update: Option<String> = None;
        if let Some(obs_map) = guard.state.device_last_observed_card_key.as_mut() {
            if let Some(old_obs) = obs_map.remove(from_trimmed) {
                let mapped_obs = remap_card_key(&old_obs);
                if is_to_legacy {
                    legacy_obs_update = Some(mapped_obs.clone());
                }
                obs_map.insert(to_trimmed.to_string(), mapped_obs);
            }
        }
        if let Some(mapped_obs) = legacy_obs_update {
            guard.state.last_observed_card_key = Some(mapped_obs);
        }

        if guard.active_device_scope.as_deref() == Some(from_trimmed) {
            guard.active_device_scope = Some(to_trimmed.to_string());
        }
        self.persist_locked(&mut guard, SystemTime::now());
        true
    }

    /// Switches the active MiFi device scope for per-device slot bindings and totals.
    /// When upgrading from pre-multi-device storage (`legacy_owner_device_scope == None`),
    /// the first eligible legacy device (`can_claim_legacy_slots == true`, i.e. non-`MU3353`)
    /// claims the unnamespaced `slot_to_card_key` bindings seamlessly.
    /// On a fresh install containing only pure offline pre-configured `slot:*` records (zero sampled history),
    /// even the first `MU3353` safely migrates those pre-configured records into its own device namespace.
    pub fn set_active_device_scope(&self, scope: Option<&str>, can_claim_legacy_slots: bool) {
        let next_scope = scope
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        let mut guard = self.inner.lock().unwrap();
        let mut persisted_changed = false;

        if let Some(ref s) = next_scope {
            if guard.state.legacy_owner_device_scope.is_none() {
                if can_claim_legacy_slots {
                    let has_legacy_state = !guard.state.slot_to_card_key.is_empty()
                        || guard.state.last_active_sim_raw.is_some()
                        || guard.state.last_observed_card_key.is_some()
                        || guard.state.records.keys().any(|k| k.starts_with("slot:"));
                    if has_legacy_state {
                        guard.state.legacy_owner_device_scope = Some(s.clone());
                        let existing_slots = guard.state.slot_to_card_key.clone();
                        let slot_maps = guard
                            .state
                            .device_slot_to_card_key
                            .get_or_insert_default();
                        slot_maps.entry(s.clone()).or_insert(existing_slots);

                        if let Some(last_sim) = guard.state.last_active_sim_raw.clone() {
                            let sim_map = guard
                                .state
                                .device_last_active_sim_raw
                                .get_or_insert_default();
                            sim_map.entry(s.clone()).or_insert(last_sim);
                        }
                        if let Some(last_obs) = guard.state.last_observed_card_key.clone() {
                            let obs_map = guard
                                .state
                                .device_last_observed_card_key
                                .get_or_insert_default();
                            obs_map.entry(s.clone()).or_insert(last_obs);
                        }
                        persisted_changed = true;
                    }
                } else if Self::has_only_pure_offline_preconfig_state(&guard.state) {
                    let preconfig_keys: Vec<String> = guard.state.records.keys().cloned().collect();
                    for old_key in preconfig_keys {
                        if let Some(mut rec) = guard.state.records.remove(&old_key) {
                            let new_key = format!("dev:{s}:{old_key}");
                            rec.card_key = new_key.clone();
                            rec.last_device_scope = Some(s.clone());
                            guard.state.records.insert(new_key, rec);
                        }
                    }
                    persisted_changed = true;
                }
            }
        }

        if guard.state.reconcile_cross_device_physical_slot_bindings() {
            persisted_changed = true;
        }

        guard.active_device_scope = next_scope;
        if persisted_changed {
            self.persist_locked(&mut guard, SystemTime::now());
        }
    }

    pub fn set_time_zone(&self, tz: CivilTimeZone) {
        let mut guard = self.inner.lock().unwrap();
        guard.tz = tz;
        guard.follows_system_tz = false;
    }

    pub fn refresh_system_time_zone_if_following(&self) {
        let mut guard = self.inner.lock().unwrap();
        if guard.follows_system_tz {
            guard.tz = CivilTimeZone::current();
        }
    }

    pub fn time_zone(&self) -> CivilTimeZone {
        self.inner.lock().unwrap().tz
    }

    fn persist_locked(&self, inner: &mut LedgerInner, now: SystemTime) {
        if let Ok(bytes) = serde_json::to_vec(&inner.state) {
            self.prefs.set_bytes(&self.storage_key, &bytes);
            inner.has_pending_disk_flush = false;
            inner.last_persisted_at = Some(now);
        }
    }

    /// Flushes any coalesced idle timestamp update to `PreferencesStore`
    /// (called on popover close, sleep, app quit, or after background sampling).
    pub fn flush_if_needed(&self, now: SystemTime) {
        let mut guard = self.inner.lock().unwrap();
        if !guard.has_pending_disk_flush {
            return;
        }
        self.persist_locked(&mut guard, now);
    }

    /// Returns whether an idle (`delta == 0`) timestamp update is currently coalesced in memory.
    pub fn has_pending_coalesced_write(&self) -> bool {
        self.inner.lock().unwrap().has_pending_disk_flush
    }

    fn sanitize_gb(value: f64) -> f64 {
        if !value.is_finite() {
            return 0.0;
        }
        value.clamp(0.0, Self::MAX_SUPPORTED_GB)
    }

    #[allow(clippy::too_many_arguments)]
    fn is_confirmed_zero_start_reset(
        previous_raw_bytes: u64,
        previous_raw_time: Option<u64>,
        previous_sample_at: Option<SystemTime>,
        first_drop_bytes: u64,
        first_drop_time: Option<u64>,
        confirmed_bytes: u64,
        confirmed_time: Option<u64>,
        now: SystemTime,
    ) -> bool {
        let (Some(prev_time), Some(drop_time), Some(cur_time)) =
            (previous_raw_time, first_drop_time, confirmed_time)
        else {
            return false;
        };
        if cur_time < drop_time || confirmed_bytes < first_drop_bytes {
            return false;
        }

        if let Some(prev_at) = previous_sample_at {
            let wall_elapsed = time_interval_since(now, prev_at);
            if wall_elapsed > 0.0 {
                if (cur_time as f64) > wall_elapsed + 15.0 {
                    return false;
                }
            } else if cur_time >= prev_time {
                return false;
            }
        } else if cur_time >= prev_time {
            return false;
        }

        if drop_time > Self::MAX_FRESH_RESET_UPTIME_SECONDS
            || drop_time.saturating_mul(2) > prev_time
        {
            return false;
        }

        let max_plausible = drop_time
            .saturating_mul(Self::MAX_ZERO_START_BYTES_PER_SECOND)
            .saturating_add(Self::ZERO_START_BURST_ALLOWANCE_BYTES);
        if first_drop_bytes > max_plausible {
            return false;
        }
        if first_drop_bytes >= 1_073_741_824
            && first_drop_bytes.saturating_mul(2) > previous_raw_bytes
        {
            return false;
        }
        true
    }

    // MARK: - Card Key & Civil Period Helpers

    pub fn fallback_slot_key(sim: SimCardOption, scheme: SimSlotScheme) -> String {
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                format!("slot:{}", sim.raw_value())
            }
            SimSlotScheme::DualSlot01 => format!("slot:dual01:{}", sim.raw_value()),
            SimSlotScheme::SinglePhysical => format!("slot:single:{}", sim.raw_value()),
        }
    }

    pub fn slot_binding_key(sim: SimCardOption, scheme: SimSlotScheme) -> String {
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                sim.raw_value().to_string()
            }
            SimSlotScheme::DualSlot01 => format!("dual01:{}", sim.raw_value()),
            SimSlotScheme::SinglePhysical => format!("single:{}", sim.raw_value()),
        }
    }

    pub fn canonical_card_key(
        sim: SimCardOption,
        iccid: &str,
        scheme: SimSlotScheme,
    ) -> Option<String> {
        if sim.is_built_in_esim_for(scheme) {
            return Some(Self::fallback_slot_key(sim, scheme));
        }
        let trimmed = iccid.trim();
        if trimmed.chars().count() >= 10 {
            return Some(format!("iccid:{}", ZteCrypto::short_card_hash(trimmed)));
        }
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                None
            }
            SimSlotScheme::DualSlot01 | SimSlotScheme::SinglePhysical => {
                Some(Self::fallback_slot_key(sim, scheme))
            }
        }
    }

    fn effective_fallback_slot_key_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
        sim: SimCardOption,
        scheme: SimSlotScheme,
    ) -> String {
        let base = Self::fallback_slot_key(sim, scheme);
        let Some(scope) = active_scope else {
            return base;
        };
        if state.legacy_owner_device_scope.as_deref() == Some(scope) {
            return base;
        }
        format!("dev:{scope}:{base}")
    }

    fn effective_canonical_card_key_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
        sim: SimCardOption,
        iccid: &str,
        scheme: SimSlotScheme,
    ) -> Option<String> {
        if sim.is_built_in_esim_for(scheme) {
            return Some(Self::effective_fallback_slot_key_locked(
                state,
                active_scope,
                sim,
                scheme,
            ));
        }
        let trimmed = iccid.trim();
        if trimmed.chars().count() >= 10 {
            return Some(format!("iccid:{}", ZteCrypto::short_card_hash(trimmed)));
        }
        match scheme {
            SimSlotScheme::F50ProDualPhysicalAndEsim | SimSlotScheme::V50SinglePhysicalAndEsim => {
                None
            }
            SimSlotScheme::DualSlot01 | SimSlotScheme::SinglePhysical => Some(
                Self::effective_fallback_slot_key_locked(state, active_scope, sim, scheme),
            ),
        }
    }

    fn storage_key_for_option_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
        option: SimCardOption,
        scheme: SimSlotScheme,
    ) -> String {
        if option.is_built_in_esim_for(scheme) {
            return Self::effective_fallback_slot_key_locked(state, active_scope, option, scheme);
        }
        let binding_key = Self::slot_binding_key(option, scheme);
        if let Some(bound) = state.current_bound_card_key(active_scope, &binding_key) {
            return bound.clone();
        }
        Self::effective_fallback_slot_key_locked(state, active_scope, option, scheme)
    }

    fn recorded_last_active_sim_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
    ) -> Option<SimCardOption> {
        state
            .current_last_active_sim_raw(active_scope)
            .and_then(SimCardOption::from_raw)
    }

    fn default_sim_option_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
        scheme: SimSlotScheme,
    ) -> SimCardOption {
        match scheme {
            SimSlotScheme::SinglePhysical | SimSlotScheme::V50SinglePhysicalAndEsim => {
                Self::recorded_last_active_sim_locked(state, active_scope)
                    .unwrap_or(SimCardOption::Sim1)
            }
            SimSlotScheme::DualSlot01 | SimSlotScheme::F50ProDualPhysicalAndEsim => {
                Self::recorded_last_active_sim_locked(state, active_scope)
                    .unwrap_or(SimCardOption::Sim2)
            }
        }
    }

    pub fn day_start(&self, date: SystemTime) -> SystemTime {
        let tz = self.time_zone();
        Self::day_start_in_tz(date, tz)
    }

    pub fn month_start(&self, date: SystemTime) -> SystemTime {
        let tz = self.time_zone();
        Self::month_start_in_tz(date, tz)
    }

    pub fn billing_cycle_start(&self, date: SystemTime, reset_day: i32) -> SystemTime {
        let tz = self.time_zone();
        Self::billing_cycle_start_in_tz(date, reset_day, tz)
    }

    pub fn day_key(&self, date: SystemTime) -> i32 {
        Self::day_key_in_tz(date, self.time_zone())
    }

    pub fn month_key(&self, date: SystemTime) -> i32 {
        Self::month_key_in_tz(date, self.time_zone())
    }

    pub fn cycle_key(&self, date: SystemTime, reset_day: i32) -> i32 {
        Self::cycle_key_in_tz(date, reset_day, self.time_zone())
    }

    fn day_start_in_tz(date: SystemTime, tz: CivilTimeZone) -> SystemTime {
        let dt = tz.to_datetime(date);
        tz.make_time(dt.year(), dt.month(), dt.day(), 0, 0, 0)
            .unwrap_or(date)
    }

    fn month_start_in_tz(date: SystemTime, tz: CivilTimeZone) -> SystemTime {
        let dt = tz.to_datetime(date);
        tz.make_time(dt.year(), dt.month(), 1, 0, 0, 0)
            .unwrap_or_else(|| Self::day_start_in_tz(date, tz))
    }

    fn billing_cycle_start_in_tz(date: SystemTime, reset_day: i32, tz: CivilTimeZone) -> SystemTime {
        let clamped_day = reset_day.clamp(1, 28) as u32;
        let dt = tz.to_datetime(date);
        let year = dt.year();
        let month = dt.month();
        let day = dt.day();

        let Some(this_month_reset) = tz.make_time(year, month, clamped_day, 0, 0, 0) else {
            return date;
        };
        if day >= clamped_day {
            this_month_reset
        } else {
            let (prev_year, prev_month) = if month == 1 {
                (year - 1, 12)
            } else {
                (year, month - 1)
            };
            let prev_date = NaiveDate::from_ymd_opt(prev_year, prev_month, clamped_day);
            prev_date
                .and_then(|d| tz.make_time(d.year(), d.month(), d.day(), 0, 0, 0))
                .unwrap_or(this_month_reset)
        }
    }

    fn day_key_in_tz(date: SystemTime, tz: CivilTimeZone) -> i32 {
        let dt = tz.to_datetime(date);
        dt.year() * 10_000 + (dt.month() as i32) * 100 + (dt.day() as i32)
    }

    fn month_key_in_tz(date: SystemTime, tz: CivilTimeZone) -> i32 {
        let dt = tz.to_datetime(date);
        dt.year() * 100 + (dt.month() as i32)
    }

    fn cycle_key_in_tz(date: SystemTime, reset_day: i32, tz: CivilTimeZone) -> i32 {
        let start = Self::billing_cycle_start_in_tz(date, reset_day, tz);
        Self::day_key_in_tz(start, tz)
    }

    fn resolve_counters(rec: &CardRecord, now: SystemTime, tz: CivilTimeZone) -> ResolvedCounters {
        let cur_cycle_key = Self::cycle_key_in_tz(now, rec.reset_day, tz);
        let prev_cycle_key = rec
            .stored_cycle_key
            .unwrap_or_else(|| Self::day_key_in_tz(rec.stored_cycle_start, tz));
        let cycle_rolled = cur_cycle_key > prev_cycle_key;
        let effective_cycle = if cycle_rolled { 0 } else { rec.used_bytes };
        let has_possible_gap = !cycle_rolled && rec.gap_cycle_key == Some(cur_cycle_key);
        let active_gap_at = if has_possible_gap {
            rec.last_gap_at
        } else {
            None
        };

        let cur_month_key = Self::month_key_in_tz(now, tz);
        let effective_month = if let Some(prev_month_key) = rec.stored_month_key {
            if cur_month_key > prev_month_key {
                0
            } else {
                rec.monthly_used_bytes.unwrap_or(0)
            }
        } else {
            let sample_in_cur_month = rec
                .last_sample_at
                .map(|t| Self::month_key_in_tz(t, tz) == cur_month_key)
                .unwrap_or(false);
            if !cycle_rolled && ((prev_cycle_key / 100) == cur_month_key || sample_in_cur_month) {
                rec.used_bytes
            } else {
                0
            }
        };

        let cur_day_key = Self::day_key_in_tz(now, tz);
        let prev_day_key = rec
            .stored_day_key
            .or_else(|| rec.stored_day_start.map(|t| Self::day_key_in_tz(t, tz)));
        let raw_day = if let Some(pd) = prev_day_key {
            if cur_day_key > pd {
                0
            } else {
                rec.daily_used_bytes.unwrap_or(0)
            }
        } else {
            0
        };
        let effective_day = raw_day.min(effective_month);

        ResolvedCounters {
            cycle_bytes: effective_cycle,
            month_bytes: effective_month,
            day_bytes: effective_day,
            cycle_rolled_over: cycle_rolled,
            has_possible_gap,
            last_gap_at: active_gap_at,
        }
    }

    fn settle_period_rollovers(
        rec: &mut CardRecord,
        now: SystemTime,
        tz: CivilTimeZone,
    ) -> ResolvedCounters {
        let resolved = Self::resolve_counters(rec, now, tz);
        rec.used_bytes = resolved.cycle_bytes;
        rec.monthly_used_bytes = Some(resolved.month_bytes);
        rec.daily_used_bytes = Some(resolved.day_bytes);
        if !resolved.has_possible_gap {
            rec.gap_cycle_key = None;
            rec.last_gap_at = None;
        }

        rec.stored_cycle_start = Self::billing_cycle_start_in_tz(now, rec.reset_day, tz);
        rec.stored_cycle_key = Some(Self::cycle_key_in_tz(now, rec.reset_day, tz));
        rec.stored_month_key = Some(Self::month_key_in_tz(now, tz));
        rec.stored_day_key = Some(Self::day_key_in_tz(now, tz));
        rec.stored_day_start = Some(Self::day_start_in_tz(now, tz));
        resolved
    }

    fn format_gap_notice_in_tz(
        gap_at: Option<SystemTime>,
        now: SystemTime,
        tz: CivilTimeZone,
    ) -> String {
        let Some(gap_time) = gap_at else {
            return "检测到随身 Wi-Fi 曾重启，离线期间流量可能漏记".to_string();
        };
        let gap_dt = tz.to_datetime(gap_time);
        let now_dt = tz.to_datetime(now);
        if gap_dt.year() == now_dt.year()
            && gap_dt.month() == now_dt.month()
            && gap_dt.day() == now_dt.day()
        {
            format!(
                "今日 {:02}:{:02} 检测到随身 Wi-Fi 重启，离线期间流量可能漏记",
                gap_dt.hour(),
                gap_dt.minute()
            )
        } else {
            format!(
                "{:02}-{:02} {:02}:{:02} 检测到随身 Wi-Fi 重启，离线期间流量可能漏记",
                gap_dt.month(),
                gap_dt.day(),
                gap_dt.hour(),
                gap_dt.minute()
            )
        }
    }

    fn period_credit_for_monotonic_delta(
        delta: u64,
        period_start: SystemTime,
        prev_sample_at: Option<SystemTime>,
        now: SystemTime,
    ) -> u64 {
        let Some(prev_at) = prev_sample_at else {
            return 0;
        };
        if time_interval_since(prev_at, period_start) >= 0.0 {
            return delta;
        }
        if time_interval_since(now, period_start) >= 0.0
            && time_interval_since(period_start, prev_at) <= Self::LIVE_BOUNDARY_TOLERANCE_SECONDS
        {
            return delta;
        }
        0
    }

    fn period_credit_for_confirmed_drop(
        current: u64,
        post_drop_delta: u64,
        is_zero_start: bool,
        period_start: SystemTime,
        prev_sample_at: Option<SystemTime>,
        first_drop_sample_at: Option<SystemTime>,
        now: SystemTime,
    ) -> u64 {
        let anchored_in_period = prev_sample_at
            .map(|p| time_interval_since(p, period_start) >= 0.0)
            .unwrap_or(false);
        if is_zero_start && anchored_in_period {
            return current;
        }
        let live_boundary_cross = prev_sample_at
            .map(|p| {
                time_interval_since(p, period_start) < 0.0
                    && time_interval_since(now, period_start) >= 0.0
                    && time_interval_since(period_start, p) <= Self::LIVE_BOUNDARY_TOLERANCE_SECONDS
            })
            .unwrap_or(false);
        let first_drop_in_period = first_drop_sample_at
            .map(|f| time_interval_since(f, period_start) >= 0.0)
            .unwrap_or(false);
        let first_drop_boundary_cross = first_drop_sample_at
            .map(|f| {
                time_interval_since(f, period_start) < 0.0
                    && time_interval_since(now, period_start) >= 0.0
                    && time_interval_since(period_start, f) <= Self::LIVE_BOUNDARY_TOLERANCE_SECONDS
            })
            .unwrap_or(false);

        if anchored_in_period
            || live_boundary_cross
            || first_drop_in_period
            || first_drop_boundary_cross
        {
            post_drop_delta
        } else {
            0
        }
    }

    fn apply_calibrated_target_bytes(
        target_bytes: u64,
        rec: &mut CardRecord,
        now: SystemTime,
        tz: CivilTimeZone,
    ) {
        let old_cycle = rec.used_bytes;
        let old_monthly = rec.monthly_used_bytes.unwrap_or(old_cycle);
        let cur_month_start_key = Self::month_key_in_tz(now, tz) * 100 + 1;
        let cur_cycle_start_key = Self::cycle_key_in_tz(now, rec.reset_day, tz);

        let new_monthly = if cur_cycle_start_key == cur_month_start_key {
            target_bytes
        } else if cur_month_start_key < cur_cycle_start_key {
            let pre_cycle_month = old_monthly.saturating_sub(old_cycle);
            pre_cycle_month.saturating_add(target_bytes)
        } else {
            let pre_month_cycle = old_cycle.saturating_sub(old_monthly);
            target_bytes.saturating_sub(pre_month_cycle)
        };

        rec.used_bytes = target_bytes;
        rec.monthly_used_bytes = Some(new_monthly);
        rec.daily_used_bytes = Some(rec.daily_used_bytes.unwrap_or(0).min(new_monthly));
    }

    // MARK: - Live Telemetry Ingestion

    #[allow(clippy::too_many_arguments)]
    pub fn ingest_reading(
        &self,
        sim: Option<SimCardOption>,
        iccid: &str,
        modem_main_state: &str,
        is_switching_sim: bool,
        rx_bytes: Option<u64>,
        tx_bytes: Option<u64>,
        monthly_time_seconds: Option<u64>,
        scheme: SimSlotScheme,
        now: SystemTime,
    ) {
        if is_switching_sim || modem_main_state != "modem_init_complete" {
            return;
        }
        let (Some(sim), Some(rx), Some(tx)) = (sim, rx_bytes, tx_bytes) else {
            return;
        };
        let mut guard = self.inner.lock().unwrap();
        let tz = guard.tz;
        let active_scope = guard.active_device_scope.clone();
        let state = &mut guard.state;

        let Some(card_key) = Self::effective_canonical_card_key_locked(
            state,
            active_scope.as_deref(),
            sim,
            iccid,
            scheme,
        ) else {
            return;
        };

        let current = rx.wrapping_add(tx);
        let today_start = Self::day_start_in_tz(now, tz);
        let cur_month_start = Self::month_start_in_tz(now, tz);
        let is_first_ever_card = state
            .current_last_observed_card_key(active_scope.as_deref())
            .is_none();
        let previous_card_key = state
            .current_last_observed_card_key(active_scope.as_deref())
            .map(str::to_string);
        let fallback_slot_key = Self::effective_fallback_slot_key_locked(
            state,
            active_scope.as_deref(),
            sim,
            scheme,
        );
        let mut migrated_from_live_fallback_slot = false;
        let mut structural_change = false;

        if fallback_slot_key != card_key {
            if let Some(preconfig) = state.records.remove(&fallback_slot_key) {
                structural_change = true;
                if let Some(mut existing) = state.records.remove(&card_key) {
                    Self::settle_period_rollovers(&mut existing, now, tz);
                    if preconfig.has_pending_quota_edit == Some(true) {
                        existing.quota_gb = preconfig.quota_gb;
                        existing.reset_day = preconfig.reset_day;
                        let updated_cycle_key = Self::cycle_key_in_tz(now, existing.reset_day, tz);
                        if existing.gap_cycle_key.is_some() {
                            existing.gap_cycle_key = Some(updated_cycle_key);
                        }
                        existing.stored_cycle_start =
                            Self::billing_cycle_start_in_tz(now, existing.reset_day, tz);
                        existing.stored_cycle_key = Some(updated_cycle_key);
                    }
                    if preconfig.has_pending_usage_edit == Some(true) {
                        let pre_resolved = Self::resolve_counters(&preconfig, now, tz);
                        if pre_resolved.cycle_bytes == 0 && pre_resolved.month_bytes == 0 {
                            existing.used_bytes = 0;
                            existing.monthly_used_bytes = Some(0);
                            existing.daily_used_bytes = Some(0);
                        } else {
                            Self::apply_calibrated_target_bytes(
                                pre_resolved.cycle_bytes,
                                &mut existing,
                                now,
                                tz,
                            );
                        }
                        existing.gap_cycle_key = None;
                        existing.last_gap_at = None;
                        existing.needs_reanchor = true;
                    }
                    existing.has_pending_quota_edit = None;
                    existing.has_pending_usage_edit = None;
                    let existing_from_different_device = match active_scope.as_deref() {
                        None => false,
                        Some(cur_scope) => match existing.last_device_scope.as_deref() {
                            Some(prev_scope) => prev_scope != cur_scope,
                            None => state.legacy_owner_device_scope.as_deref() != Some(cur_scope),
                        },
                    };
                    if !existing_from_different_device
                        && previous_card_key.as_deref() == Some(fallback_slot_key.as_str())
                        && preconfig.has_pending_usage_edit != Some(true)
                        && !existing.needs_reanchor
                    {
                        migrated_from_live_fallback_slot = true;
                        // Preserve any confirmed net delta (e.g. baseband reset or cross-midnight usage)
                        // accumulated while ICCID was temporarily absent.
                        if let Some(pre_sample_at) = preconfig.last_sample_at {
                            let pre_resolved = Self::resolve_counters(&preconfig, now, tz);
                            let existing_cycle_start =
                                Self::billing_cycle_start_in_tz(now, existing.reset_day, tz);
                            let existing_prev_sample_at = existing.last_sample_at;
                            if preconfig.last_raw_bytes < existing.last_raw_bytes {
                                existing.used_bytes =
                                    existing.used_bytes.saturating_add(pre_resolved.cycle_bytes);
                                let new_month = existing
                                    .monthly_used_bytes
                                    .unwrap_or(0)
                                    .saturating_add(pre_resolved.month_bytes);
                                existing.monthly_used_bytes = Some(new_month);
                                existing.daily_used_bytes = Some(
                                    existing
                                        .daily_used_bytes
                                        .unwrap_or(0)
                                        .saturating_add(pre_resolved.day_bytes)
                                        .min(new_month),
                                );
                                if pre_resolved.has_possible_gap
                                    || existing_prev_sample_at
                                        .is_some_and(|prev_at| prev_at >= existing_cycle_start)
                                {
                                    existing.gap_cycle_key = Some(
                                        existing.stored_cycle_key.unwrap_or_else(|| {
                                            Self::cycle_key_in_tz(now, existing.reset_day, tz)
                                        }),
                                    );
                                    existing.last_gap_at = pre_resolved
                                        .last_gap_at
                                        .or(preconfig.first_drop_sample_at)
                                        .or(Some(pre_sample_at));
                                }
                                existing.last_raw_bytes = preconfig.last_raw_bytes;
                                existing.last_raw_time = preconfig.last_raw_time;
                                existing.last_sample_at = Some(pre_sample_at);
                                existing.first_drop_sample_at = preconfig.first_drop_sample_at;
                                existing.pending_drop_count = preconfig.pending_drop_count;
                                existing.pending_drop_bytes = preconfig.pending_drop_bytes;
                                existing.pending_drop_time = preconfig.pending_drop_time;
                            } else if pre_resolved.cycle_bytes > 0
                                || pre_resolved.month_bytes > 0
                                || pre_resolved.day_bytes > 0
                                || pre_resolved.has_possible_gap
                            {
                                let gap = preconfig.last_raw_bytes - existing.last_raw_bytes;
                                let cycle_credit = Self::period_credit_for_monotonic_delta(
                                    gap,
                                    existing_cycle_start,
                                    existing.last_sample_at,
                                    pre_sample_at,
                                )
                                .max(pre_resolved.cycle_bytes);
                                let month_credit = Self::period_credit_for_monotonic_delta(
                                    gap,
                                    cur_month_start,
                                    existing.last_sample_at,
                                    pre_sample_at,
                                )
                                .max(pre_resolved.month_bytes);
                                let day_credit = Self::period_credit_for_monotonic_delta(
                                    gap,
                                    today_start,
                                    existing.last_sample_at,
                                    pre_sample_at,
                                )
                                .max(pre_resolved.day_bytes);
                                existing.used_bytes =
                                    existing.used_bytes.saturating_add(cycle_credit);
                                let new_month = existing
                                    .monthly_used_bytes
                                    .unwrap_or(0)
                                    .saturating_add(month_credit);
                                existing.monthly_used_bytes = Some(new_month);
                                existing.daily_used_bytes = Some(
                                    existing
                                        .daily_used_bytes
                                        .unwrap_or(0)
                                        .saturating_add(day_credit)
                                        .min(new_month),
                                );
                                if pre_resolved.has_possible_gap {
                                    existing.gap_cycle_key = Some(
                                        existing.stored_cycle_key.unwrap_or_else(|| {
                                            Self::cycle_key_in_tz(now, existing.reset_day, tz)
                                        }),
                                    );
                                    existing.last_gap_at =
                                        pre_resolved.last_gap_at.or(existing.last_gap_at);
                                }
                                existing.last_raw_bytes = preconfig.last_raw_bytes;
                                existing.last_raw_time = preconfig.last_raw_time;
                                existing.last_sample_at = Some(pre_sample_at);
                                existing.first_drop_sample_at = preconfig.first_drop_sample_at;
                                existing.pending_drop_count = preconfig.pending_drop_count;
                                existing.pending_drop_bytes = preconfig.pending_drop_bytes;
                                existing.pending_drop_time = preconfig.pending_drop_time;
                            }
                        }
                    }
                    state.records.insert(card_key.clone(), existing);
                } else {
                    let mut migrated = preconfig;
                    migrated.card_key = card_key.clone();
                    if previous_card_key.as_deref() == Some(fallback_slot_key.as_str())
                        && migrated.last_sample_at.is_some()
                        && !migrated.needs_reanchor
                    {
                        migrated_from_live_fallback_slot = true;
                        state.records.insert(card_key.clone(), migrated);
                    } else {
                        let pre_resolved = Self::settle_period_rollovers(&mut migrated, now, tz);
                        if !pre_resolved.cycle_rolled_over
                            && is_first_ever_card
                            && migrated.has_pending_usage_edit != Some(true)
                        {
                            migrated.used_bytes = current;
                            migrated.monthly_used_bytes = Some(current);
                            migrated.daily_used_bytes = Some(0);
                        }
                        migrated.gap_cycle_key = None;
                        migrated.last_gap_at = None;
                        migrated.last_raw_bytes = current;
                        migrated.last_raw_time = monthly_time_seconds;
                        migrated.last_sample_at = Some(now);
                        migrated.first_drop_sample_at = None;
                        migrated.needs_reanchor = false;
                        migrated.pending_drop_count = 0;
                        migrated.pending_drop_bytes = None;
                        migrated.pending_drop_time = None;
                        migrated.has_pending_quota_edit = None;
                        migrated.has_pending_usage_edit = None;
                        state.records.insert(card_key.clone(), migrated);
                    }
                }
            }
        }

        // Unbind old tray slot within the same device & slot scheme namespace if physical SIM moved trays
        let binding_key = Self::slot_binding_key(sim, scheme);
        let mut slot_map = state.current_slot_map(active_scope.as_deref());
        let prev_slot_len = slot_map.len();
        slot_map.retain(|slot_key, bound_key| {
            if bound_key == &card_key && slot_key != &binding_key {
                let same_ns = match scheme {
                    SimSlotScheme::F50ProDualPhysicalAndEsim
                    | SimSlotScheme::V50SinglePhysicalAndEsim => !slot_key.contains(':'),
                    SimSlotScheme::DualSlot01 => slot_key.starts_with("dual01:"),
                    SimSlotScheme::SinglePhysical => slot_key.starts_with("single:"),
                };
                !same_ns
            } else {
                true
            }
        });
        let mut slot_map_changed = slot_map.len() != prev_slot_len;
        if slot_map.get(&binding_key).map(String::as_str) != Some(card_key.as_str()) {
            slot_map.insert(binding_key, card_key.clone());
            slot_map_changed = true;
        }
        if slot_map_changed {
            state.set_current_slot_map(active_scope.as_deref(), slot_map);
            structural_change = true;
        }
        if state.unbind_physical_card_from_other_devices(&card_key, active_scope.as_deref()) {
            structural_change = true;
        }
        if state.current_last_active_sim_raw(active_scope.as_deref()) != Some(sim.raw_value()) {
            state.set_current_last_active_sim_raw(
                active_scope.as_deref(),
                Some(sim.raw_value().to_string()),
            );
            structural_change = true;
        }

        let Some(mut record) = state.records.remove(&card_key) else {
            let cycle_start = Self::billing_cycle_start_in_tz(now, 1, tz);
            let initial_used = if is_first_ever_card { current } else { 0 };
            let created = CardRecord {
                card_key: card_key.clone(),
                sim_option_raw: sim.raw_value().to_string(),
                used_bytes: initial_used,
                stored_cycle_key: Some(Self::cycle_key_in_tz(now, 1, tz)),
                monthly_used_bytes: Some(initial_used),
                stored_month_key: Some(Self::month_key_in_tz(now, tz)),
                daily_used_bytes: Some(0),
                stored_day_key: Some(Self::day_key_in_tz(now, tz)),
                stored_day_start: Some(today_start),
                last_raw_bytes: current,
                last_raw_time: monthly_time_seconds,
                last_sample_at: Some(now),
                first_drop_sample_at: None,
                quota_gb: 0.0,
                reset_day: 1,
                stored_cycle_start: cycle_start,
                pending_drop_count: 0,
                pending_drop_bytes: None,
                pending_drop_time: None,
                needs_reanchor: false,
                has_pending_quota_edit: None,
                has_pending_usage_edit: None,
                gap_cycle_key: None,
                last_gap_at: None,
                last_device_scope: active_scope.clone(),
            };
            state.records.insert(card_key.clone(), created);
            state.set_current_last_observed_card_key(active_scope.as_deref(), Some(card_key));
            self.persist_locked(&mut guard, now);
            return;
        };

        let record_before = record.clone();
        let moved_across_devices = match active_scope.as_deref() {
            None => false,
            Some(cur_scope) => match record.last_device_scope.as_deref() {
                Some(prev_scope) => prev_scope != cur_scope,
                None => state.legacy_owner_device_scope.as_deref() != Some(cur_scope),
            },
        };
        record.sim_option_raw = sim.raw_value().to_string();
        record.last_device_scope = active_scope.clone();
        let prev_sample_at = record.last_sample_at;
        let cur_cycle_start = Self::billing_cycle_start_in_tz(now, record.reset_day, tz);

        let had_first_connect_quota_only = is_first_ever_card
            && !moved_across_devices
            && record.has_pending_quota_edit == Some(true)
            && record.has_pending_usage_edit != Some(true);

        Self::settle_period_rollovers(&mut record, now, tz);

        if had_first_connect_quota_only {
            record.used_bytes = current;
            record.monthly_used_bytes = Some(current);
            record.daily_used_bytes = Some(0);
        }
        record.has_pending_quota_edit = None;
        record.has_pending_usage_edit = None;

        // Card switch (manual or `dual_sim_smart_switch`), cross-router SIM move, or offline calibration re-anchor: anchor only (`delta = 0`)
        if moved_across_devices
            || (previous_card_key.as_deref() != Some(card_key.as_str())
                && !migrated_from_live_fallback_slot)
            || record.needs_reanchor
        {
            record.last_raw_bytes = current;
            record.last_raw_time = monthly_time_seconds;
            record.last_sample_at = Some(now);
            record.first_drop_sample_at = None;
            record.pending_drop_count = 0;
            record.pending_drop_bytes = None;
            record.pending_drop_time = None;
            record.needs_reanchor = false;
            state.records.insert(card_key.clone(), record);
            state.set_current_last_observed_card_key(active_scope.as_deref(), Some(card_key));
            self.persist_locked(&mut guard, now);
            return;
        }

        // Reject transient `0` modem glitch when `flux_monthly_time` did NOT drop
        if current == 0
            && record.last_raw_bytes > 0
            && matches!(
                (monthly_time_seconds, record.last_raw_time),
                (Some(cur_t), Some(prev_t)) if prev_t > 0 && cur_t >= prev_t
            )
        {
            state.records.insert(card_key, record);
            return;
        }

        let time_dropped = matches!(
            (monthly_time_seconds, record.last_raw_time),
            (Some(cur_t), Some(prev_t)) if cur_t < prev_t
        );

        if current < record.last_raw_bytes || time_dropped {
            let dropped_further = if record.pending_drop_count >= 1 {
                record
                    .pending_drop_bytes
                    .is_some_and(|prev_b| current < prev_b)
                    || matches!(
                        (monthly_time_seconds, record.pending_drop_time),
                        (Some(cur_t), Some(prev_dt)) if cur_t < prev_dt
                    )
            } else {
                false
            };

            if record.pending_drop_count == 0 || dropped_further {
                record.pending_drop_count = 1;
                record.pending_drop_bytes = Some(current);
                record.pending_drop_time = monthly_time_seconds;
                record.first_drop_sample_at = Some(now);
            } else {
                let first_drop_bytes = record.pending_drop_bytes.unwrap_or(current);
                let first_drop_time = record.pending_drop_time.or(monthly_time_seconds);
                let first_drop_at = record.first_drop_sample_at;
                let is_zero_start = Self::is_confirmed_zero_start_reset(
                    record.last_raw_bytes,
                    record.last_raw_time,
                    prev_sample_at,
                    first_drop_bytes,
                    first_drop_time,
                    current,
                    monthly_time_seconds,
                    now,
                );
                let post_drop_delta = current.saturating_sub(first_drop_bytes);

                let cycle_credit = Self::period_credit_for_confirmed_drop(
                    current,
                    post_drop_delta,
                    is_zero_start,
                    cur_cycle_start,
                    prev_sample_at,
                    first_drop_at,
                    now,
                );
                let month_credit = Self::period_credit_for_confirmed_drop(
                    current,
                    post_drop_delta,
                    is_zero_start,
                    cur_month_start,
                    prev_sample_at,
                    first_drop_at,
                    now,
                );
                let day_credit = Self::period_credit_for_confirmed_drop(
                    current,
                    post_drop_delta,
                    is_zero_start,
                    today_start,
                    prev_sample_at,
                    first_drop_at,
                    now,
                );

                record.used_bytes = record.used_bytes.saturating_add(cycle_credit);
                let new_month = record
                    .monthly_used_bytes
                    .unwrap_or(0)
                    .saturating_add(month_credit);
                record.monthly_used_bytes = Some(new_month);
                record.daily_used_bytes = Some(
                    record
                        .daily_used_bytes
                        .unwrap_or(0)
                        .saturating_add(day_credit)
                        .min(new_month),
                );

                let anchored_in_cycle =
                    prev_sample_at.is_some_and(|prev_at| prev_at >= cur_cycle_start);
                let pre_reboot_blind_seconds = prev_sample_at.map_or(0.0, |prev_at| {
                    let ref_at = first_drop_at.unwrap_or(now);
                    let elapsed = time_interval_since(ref_at, prev_at).max(0.0);
                    let up_after_reset =
                        first_drop_time.or(monthly_time_seconds).unwrap_or(0) as f64;
                    (elapsed - up_after_reset).max(0.0)
                });
                let missed_post_reset_in_cur_cycle = !anchored_in_cycle
                    && first_drop_at.unwrap_or(now) >= cur_cycle_start
                    && first_drop_bytes > 0
                    && cycle_credit < current;

                let should_mark_cycle_gap = if anchored_in_cycle {
                    !is_zero_start
                        || pre_reboot_blind_seconds > (Self::MAX_FRESH_RESET_UPTIME_SECONDS as f64)
                } else {
                    missed_post_reset_in_cur_cycle
                };
                if should_mark_cycle_gap {
                    record.gap_cycle_key = Some(
                        record
                            .stored_cycle_key
                            .unwrap_or_else(|| Self::cycle_key_in_tz(now, record.reset_day, tz)),
                    );
                    record.last_gap_at = Some(first_drop_at.unwrap_or(now));
                }

                record.last_raw_bytes = current;
                record.last_raw_time = monthly_time_seconds;
                record.last_sample_at = Some(now);
                record.first_drop_sample_at = None;
                record.pending_drop_count = 0;
                record.pending_drop_bytes = None;
                record.pending_drop_time = None;
            }
        } else {
            let delta = current - record.last_raw_bytes;
            let cycle_delta = Self::period_credit_for_monotonic_delta(
                delta,
                cur_cycle_start,
                prev_sample_at,
                now,
            );
            let month_delta = Self::period_credit_for_monotonic_delta(
                delta,
                cur_month_start,
                prev_sample_at,
                now,
            );
            let day_delta =
                Self::period_credit_for_monotonic_delta(delta, today_start, prev_sample_at, now);

            record.used_bytes = record.used_bytes.saturating_add(cycle_delta);
            let new_month = record
                .monthly_used_bytes
                .unwrap_or(0)
                .saturating_add(month_delta);
            record.monthly_used_bytes = Some(new_month);
            record.daily_used_bytes = Some(
                record
                    .daily_used_bytes
                    .unwrap_or(0)
                    .saturating_add(day_delta)
                    .min(new_month),
            );
            record.last_raw_bytes = current;
            record.last_raw_time = monthly_time_seconds;
            record.last_sample_at = Some(now);
            record.first_drop_sample_at = None;
            record.pending_drop_count = 0;
            record.pending_drop_bytes = None;
            record.pending_drop_time = None;
        }

        let meaningful_change = structural_change
            || state.current_last_observed_card_key(active_scope.as_deref())
                != Some(card_key.as_str())
            || record.sim_option_raw != record_before.sim_option_raw
            || record.last_device_scope != record_before.last_device_scope
            || record.used_bytes != record_before.used_bytes
            || record.monthly_used_bytes != record_before.monthly_used_bytes
            || record.daily_used_bytes != record_before.daily_used_bytes
            || record.last_raw_bytes != record_before.last_raw_bytes
            || record.stored_cycle_key != record_before.stored_cycle_key
            || record.stored_month_key != record_before.stored_month_key
            || record.stored_day_key != record_before.stored_day_key
            || record.pending_drop_count != record_before.pending_drop_count
            || record.pending_drop_bytes != record_before.pending_drop_bytes
            || record.pending_drop_time != record_before.pending_drop_time
            || record.first_drop_sample_at != record_before.first_drop_sample_at
            || record.needs_reanchor != record_before.needs_reanchor
            || record.has_pending_quota_edit != record_before.has_pending_quota_edit
            || record.has_pending_usage_edit != record_before.has_pending_usage_edit
            || record.gap_cycle_key != record_before.gap_cycle_key
            || record.last_gap_at != record_before.last_gap_at;

        state.records.insert(card_key.clone(), record);
        state.set_current_last_observed_card_key(active_scope.as_deref(), Some(card_key));
        if meaningful_change {
            self.persist_locked(&mut guard, now);
        } else {
            guard.has_pending_disk_flush = true;
            let should_flush = match guard.last_persisted_at {
                Some(last_flush) => {
                    time_interval_since(now, last_flush).abs()
                        >= Self::IDLE_PERSIST_INTERVAL_SECONDS
                }
                None => true,
            };
            if should_flush {
                self.persist_locked(&mut guard, now);
            }
        }
    }

    // MARK: - Queries & Local Mutations

    pub fn recorded_last_active_sim(&self) -> Option<SimCardOption> {
        let guard = self.inner.lock().unwrap();
        Self::recorded_last_active_sim_locked(&guard.state, guard.active_device_scope.as_deref())
    }

    pub fn last_active_sim(&self) -> SimCardOption {
        self.recorded_last_active_sim()
            .unwrap_or(SimCardOption::Sim2)
    }

    pub fn has_record(&self, card: SimCardOption, scheme: SimSlotScheme) -> bool {
        let guard = self.inner.lock().unwrap();
        let key = Self::storage_key_for_option_locked(
            &guard.state,
            guard.active_device_scope.as_deref(),
            card,
            scheme,
        );
        guard.state.records.contains_key(&key)
    }

    pub fn has_pending_drop_confirmation(
        &self,
        card: Option<SimCardOption>,
        scheme: SimSlotScheme,
    ) -> bool {
        let guard = self.inner.lock().unwrap();
        let scope = guard.active_device_scope.as_deref();
        let target =
            card.unwrap_or_else(|| Self::default_sim_option_locked(&guard.state, scope, scheme));
        let key = Self::storage_key_for_option_locked(&guard.state, scope, target, scheme);
        guard
            .state
            .records
            .get(&key)
            .is_some_and(|r| r.pending_drop_count >= 1)
    }

    pub fn summary(
        &self,
        card: Option<SimCardOption>,
        scheme: SimSlotScheme,
        live_device_raw_bytes: Option<u64>,
        now: SystemTime,
    ) -> SimTrafficSummary {
        let guard = self.inner.lock().unwrap();
        let scope = guard.active_device_scope.as_deref();
        let target =
            card.unwrap_or_else(|| Self::default_sim_option_locked(&guard.state, scope, scheme));
        Self::summary_locked(
            &guard.state,
            scope,
            guard.tz,
            target,
            scheme,
            live_device_raw_bytes,
            now,
        )
    }

    pub fn save_quota(
        &self,
        card: SimCardOption,
        scheme: SimSlotScheme,
        quota_gb: f64,
        reset_day: i32,
        now: SystemTime,
    ) {
        let clamped_day = reset_day.clamp(1, 28);
        let clean_quota = Self::sanitize_gb(quota_gb);

        let mut guard = self.inner.lock().unwrap();
        let tz = guard.tz;
        let active_scope = guard.active_device_scope.clone();
        let state = &mut guard.state;
        let key = Self::storage_key_for_option_locked(state, active_scope.as_deref(), card, scheme);
        let fallback_key =
            Self::effective_fallback_slot_key_locked(state, active_scope.as_deref(), card, scheme);
        let new_cycle = Self::billing_cycle_start_in_tz(now, clamped_day, tz);
        let new_cycle_key = Self::cycle_key_in_tz(now, clamped_day, tz);
        let today_start = Self::day_start_in_tz(now, tz);

        if let Some(mut rec) = state.records.remove(&key) {
            let settled = Self::settle_period_rollovers(&mut rec, now, tz);
            if settled.cycle_rolled_over {
                rec.first_drop_sample_at = None;
                rec.pending_drop_count = 0;
                rec.pending_drop_bytes = None;
                rec.pending_drop_time = None;
                rec.gap_cycle_key = None;
                rec.last_gap_at = None;
                rec.needs_reanchor = true;
            } else if rec.gap_cycle_key.is_some() {
                rec.gap_cycle_key = Some(new_cycle_key);
            }
            rec.quota_gb = clean_quota;
            rec.reset_day = clamped_day;
            rec.stored_cycle_start = new_cycle;
            rec.stored_cycle_key = Some(new_cycle_key);
            if (key == fallback_key && !card.is_built_in_esim_for(scheme))
                || (state
                    .current_last_observed_card_key(active_scope.as_deref())
                    .is_none()
                    && rec.last_sample_at.is_none())
            {
                rec.has_pending_quota_edit = Some(true);
            }
            state.records.insert(key, rec);
        } else {
            state.records.insert(
                key.clone(),
                CardRecord {
                    card_key: key,
                    sim_option_raw: card.raw_value().to_string(),
                    used_bytes: 0,
                    stored_cycle_key: Some(new_cycle_key),
                    monthly_used_bytes: Some(0),
                    stored_month_key: Some(Self::month_key_in_tz(now, tz)),
                    daily_used_bytes: Some(0),
                    stored_day_key: Some(Self::day_key_in_tz(now, tz)),
                    stored_day_start: Some(today_start),
                    last_raw_bytes: 0,
                    last_raw_time: None,
                    last_sample_at: None,
                    first_drop_sample_at: None,
                    quota_gb: clean_quota,
                    reset_day: clamped_day,
                    stored_cycle_start: new_cycle,
                    pending_drop_count: 0,
                    pending_drop_bytes: None,
                    pending_drop_time: None,
                    needs_reanchor: true,
                    has_pending_quota_edit: Some(true),
                    has_pending_usage_edit: None,
                    gap_cycle_key: None,
                    last_gap_at: None,
                    last_device_scope: active_scope,
                },
            );
        }
        self.persist_locked(&mut guard, now);
    }

    pub fn calibrate_usage(
        &self,
        card: SimCardOption,
        scheme: SimSlotScheme,
        used_gb: f64,
        current_online_raw_bytes: Option<u64>,
        is_currently_active_card: bool,
        now: SystemTime,
    ) {
        let clamped_used = Self::sanitize_gb(used_gb);
        let target_bytes = (clamped_used * SimTrafficSummary::BYTES_PER_GIB) as u64;

        let mut guard = self.inner.lock().unwrap();
        let tz = guard.tz;
        let active_scope = guard.active_device_scope.clone();
        let state = &mut guard.state;
        let key = Self::storage_key_for_option_locked(state, active_scope.as_deref(), card, scheme);
        let fallback_key =
            Self::effective_fallback_slot_key_locked(state, active_scope.as_deref(), card, scheme);
        let has_live_anchor = is_currently_active_card && current_online_raw_bytes.is_some();
        let today_start = Self::day_start_in_tz(now, tz);

        if let Some(mut rec) = state.records.remove(&key) {
            Self::settle_period_rollovers(&mut rec, now, tz);
            Self::apply_calibrated_target_bytes(target_bytes, &mut rec, now, tz);
            rec.gap_cycle_key = None;
            rec.last_gap_at = None;
            rec.last_raw_time = None;
            rec.first_drop_sample_at = None;
            rec.pending_drop_count = 0;
            rec.pending_drop_bytes = None;
            rec.pending_drop_time = None;
            if let Some(raw) = current_online_raw_bytes.filter(|_| is_currently_active_card) {
                rec.last_raw_bytes = raw;
                rec.last_sample_at = Some(now);
                rec.last_device_scope = active_scope;
                rec.needs_reanchor = false;
                rec.has_pending_quota_edit = None;
                rec.has_pending_usage_edit = None;
            } else {
                rec.last_sample_at = None;
                rec.needs_reanchor = true;
                if (!card.is_built_in_esim_for(scheme) && key == fallback_key)
                    || state
                        .current_last_observed_card_key(active_scope.as_deref())
                        .is_none()
                {
                    rec.has_pending_usage_edit = Some(true);
                }
            }
            state.records.insert(key, rec);
        } else {
            let cycle_start = Self::billing_cycle_start_in_tz(now, 1, tz);
            let raw = if is_currently_active_card {
                current_online_raw_bytes.unwrap_or(0)
            } else {
                0
            };
            state.records.insert(
                key.clone(),
                CardRecord {
                    card_key: key,
                    sim_option_raw: card.raw_value().to_string(),
                    used_bytes: target_bytes,
                    stored_cycle_key: Some(Self::cycle_key_in_tz(now, 1, tz)),
                    monthly_used_bytes: Some(target_bytes),
                    stored_month_key: Some(Self::month_key_in_tz(now, tz)),
                    daily_used_bytes: Some(0),
                    stored_day_key: Some(Self::day_key_in_tz(now, tz)),
                    stored_day_start: Some(today_start),
                    last_raw_bytes: raw,
                    last_raw_time: None,
                    last_sample_at: if has_live_anchor { Some(now) } else { None },
                    first_drop_sample_at: None,
                    quota_gb: 0.0,
                    reset_day: 1,
                    stored_cycle_start: cycle_start,
                    pending_drop_count: 0,
                    pending_drop_bytes: None,
                    pending_drop_time: None,
                    needs_reanchor: !has_live_anchor,
                    has_pending_quota_edit: None,
                    has_pending_usage_edit: if !has_live_anchor { Some(true) } else { None },
                    gap_cycle_key: None,
                    last_gap_at: None,
                    last_device_scope: active_scope,
                },
            );
        }
        self.persist_locked(&mut guard, now);
    }

    pub fn reset_usage(
        &self,
        card: SimCardOption,
        scheme: SimSlotScheme,
        current_online_raw_bytes: Option<u64>,
        is_currently_active_card: bool,
        now: SystemTime,
    ) {
        let mut guard = self.inner.lock().unwrap();
        let tz = guard.tz;
        let active_scope = guard.active_device_scope.clone();
        let state = &mut guard.state;
        let key = Self::storage_key_for_option_locked(state, active_scope.as_deref(), card, scheme);
        let fallback_key =
            Self::effective_fallback_slot_key_locked(state, active_scope.as_deref(), card, scheme);
        let has_live_anchor = is_currently_active_card && current_online_raw_bytes.is_some();
        let today_start = Self::day_start_in_tz(now, tz);

        if let Some(mut rec) = state.records.remove(&key) {
            Self::settle_period_rollovers(&mut rec, now, tz);
            rec.used_bytes = 0;
            rec.monthly_used_bytes = Some(0);
            rec.daily_used_bytes = Some(0);
            rec.gap_cycle_key = None;
            rec.last_gap_at = None;
            rec.last_raw_time = None;
            rec.first_drop_sample_at = None;
            rec.pending_drop_count = 0;
            rec.pending_drop_bytes = None;
            rec.pending_drop_time = None;
            if let Some(raw) = current_online_raw_bytes.filter(|_| is_currently_active_card) {
                rec.last_raw_bytes = raw;
                rec.last_sample_at = Some(now);
                rec.last_device_scope = active_scope;
                rec.needs_reanchor = false;
                rec.has_pending_quota_edit = None;
                rec.has_pending_usage_edit = None;
            } else {
                rec.last_sample_at = None;
                rec.needs_reanchor = true;
                if (!card.is_built_in_esim_for(scheme) && key == fallback_key)
                    || state
                        .current_last_observed_card_key(active_scope.as_deref())
                        .is_none()
                {
                    rec.has_pending_usage_edit = Some(true);
                }
            }
            state.records.insert(key, rec);
        } else {
            let cycle_start = Self::billing_cycle_start_in_tz(now, 1, tz);
            let raw = if is_currently_active_card {
                current_online_raw_bytes.unwrap_or(0)
            } else {
                0
            };
            state.records.insert(
                key.clone(),
                CardRecord {
                    card_key: key,
                    sim_option_raw: card.raw_value().to_string(),
                    used_bytes: 0,
                    stored_cycle_key: Some(Self::cycle_key_in_tz(now, 1, tz)),
                    monthly_used_bytes: Some(0),
                    stored_month_key: Some(Self::month_key_in_tz(now, tz)),
                    daily_used_bytes: Some(0),
                    stored_day_key: Some(Self::day_key_in_tz(now, tz)),
                    stored_day_start: Some(today_start),
                    last_raw_bytes: raw,
                    last_raw_time: None,
                    last_sample_at: if has_live_anchor { Some(now) } else { None },
                    first_drop_sample_at: None,
                    quota_gb: 0.0,
                    reset_day: 1,
                    stored_cycle_start: cycle_start,
                    pending_drop_count: 0,
                    pending_drop_bytes: None,
                    pending_drop_time: None,
                    needs_reanchor: !has_live_anchor,
                    has_pending_quota_edit: None,
                    has_pending_usage_edit: if !has_live_anchor { Some(true) } else { None },
                    gap_cycle_key: None,
                    last_gap_at: None,
                    last_device_scope: active_scope,
                },
            );
        }
        self.persist_locked(&mut guard, now);
    }

    pub fn dismiss_gap_warning(
        &self,
        card: SimCardOption,
        scheme: SimSlotScheme,
        now: SystemTime,
    ) {
        let mut guard = self.inner.lock().unwrap();
        let tz = guard.tz;
        let key = Self::storage_key_for_option_locked(
            &guard.state,
            guard.active_device_scope.as_deref(),
            card,
            scheme,
        );
        let Some(mut rec) = guard.state.records.remove(&key) else {
            return;
        };
        Self::settle_period_rollovers(&mut rec, now, tz);
        if rec.gap_cycle_key.is_none() && rec.last_gap_at.is_none() {
            guard.state.records.insert(key, rec);
            return;
        }
        rec.gap_cycle_key = None;
        rec.last_gap_at = None;
        guard.state.records.insert(key, rec);
        self.persist_locked(&mut guard, now);
    }

    pub fn last_offline_hint(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        preferred_sim: Option<SimCardOption>,
        now: SystemTime,
    ) -> String {
        let valid_slots: &[SimCardOption] = if supported_cards.is_empty() {
            &SimCardOption::ALL_CASES
        } else {
            supported_cards
        };

        let resolved_card = {
            let guard = self.inner.lock().unwrap();
            let scope = guard.active_device_scope.as_deref();
            let has_rec = |c: SimCardOption| {
                let k = Self::storage_key_for_option_locked(&guard.state, scope, c, scheme);
                guard.state.records.contains_key(&k)
            };
            if let Some(pref) = preferred_sim.filter(|p| valid_slots.contains(p) && has_rec(*p)) {
                Some(pref)
            } else if let Some(last) = Self::recorded_last_active_sim_locked(&guard.state, scope)
                .filter(|l| valid_slots.contains(l) && has_rec(*l))
            {
                Some(last)
            } else {
                valid_slots.iter().copied().find(|&c| has_rec(c))
            }
        };

        let Some(target) = resolved_card else {
            return String::new();
        };
        let sum = self.summary(Some(target), scheme, None, now);
        format!(
            "上次本地记录：{} {:.2} GB（{}）",
            sum.cycle_used_label(),
            sum.used_gb,
            target.short_title_for(scheme)
        )
    }

    pub fn total_current_cycle_used_bytes(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> u64 {
        let guard = self.inner.lock().unwrap();
        let scope = guard.active_device_scope.as_deref();
        let slots: &[SimCardOption] = if supported_cards.is_empty() {
            &SimCardOption::ALL_CASES
        } else {
            supported_cards
        };
        let active_keys: HashSet<String> = slots
            .iter()
            .map(|&c| Self::storage_key_for_option_locked(&guard.state, scope, c, scheme))
            .collect();
        let mut total = 0u64;
        for key in active_keys {
            if let Some(rec) = guard.state.records.get(&key) {
                let resolved = Self::resolve_counters(rec, now, guard.tz);
                total = total.saturating_add(resolved.cycle_bytes);
            }
        }
        total
    }

    pub fn total_current_cycle_used_gb(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> f64 {
        (self.total_current_cycle_used_bytes(supported_cards, scheme, now) as f64)
            / SimTrafficSummary::BYTES_PER_GIB
    }

    pub fn total_current_month_used_bytes(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> u64 {
        let guard = self.inner.lock().unwrap();
        let scope = guard.active_device_scope.as_deref();
        let slots: &[SimCardOption] = if supported_cards.is_empty() {
            &SimCardOption::ALL_CASES
        } else {
            supported_cards
        };
        let active_keys: HashSet<String> = slots
            .iter()
            .map(|&c| Self::storage_key_for_option_locked(&guard.state, scope, c, scheme))
            .collect();
        let mut total = 0u64;
        for key in active_keys {
            if let Some(rec) = guard.state.records.get(&key) {
                let resolved = Self::resolve_counters(rec, now, guard.tz);
                total = total.saturating_add(resolved.month_bytes);
            }
        }
        total
    }

    pub fn total_current_month_used_gb(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> f64 {
        (self.total_current_month_used_bytes(supported_cards, scheme, now) as f64)
            / SimTrafficSummary::BYTES_PER_GIB
    }

    pub fn total_today_used_bytes(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> u64 {
        let guard = self.inner.lock().unwrap();
        let scope = guard.active_device_scope.as_deref();
        let slots: &[SimCardOption] = if supported_cards.is_empty() {
            &SimCardOption::ALL_CASES
        } else {
            supported_cards
        };
        let active_keys: HashSet<String> = slots
            .iter()
            .map(|&c| Self::storage_key_for_option_locked(&guard.state, scope, c, scheme))
            .collect();
        let mut total = 0u64;
        for key in active_keys {
            if let Some(rec) = guard.state.records.get(&key) {
                let resolved = Self::resolve_counters(rec, now, guard.tz);
                total = total.saturating_add(resolved.day_bytes);
            }
        }
        total
    }

    pub fn total_today_used_gb(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        now: SystemTime,
    ) -> f64 {
        (self.total_today_used_bytes(supported_cards, scheme, now) as f64)
            / SimTrafficSummary::BYTES_PER_GIB
    }

    fn summary_locked(
        state: &PersistedState,
        active_scope: Option<&str>,
        tz: CivilTimeZone,
        target: SimCardOption,
        scheme: SimSlotScheme,
        live_device_raw_bytes: Option<u64>,
        now: SystemTime,
    ) -> SimTrafficSummary {
        let key = Self::storage_key_for_option_locked(state, active_scope, target, scheme);
        if let Some(rec) = state.records.get(&key) {
            let resolved = Self::resolve_counters(rec, now, tz);
            let dev_bytes = live_device_raw_bytes.unwrap_or(rec.last_raw_bytes);
            let gap_notice = resolved
                .has_possible_gap
                .then(|| Self::format_gap_notice_in_tz(resolved.last_gap_at, now, tz));
            return SimTrafficSummary::new(
                target.short_title_for(scheme),
                resolved.cycle_bytes,
                resolved.day_bytes,
                dev_bytes,
                rec.quota_gb,
                rec.reset_day,
            )
            .with_gap(resolved.has_possible_gap, gap_notice);
        }
        SimTrafficSummary::new(
            target.short_title_for(scheme),
            0,
            0,
            live_device_raw_bytes.unwrap_or(0),
            0.0,
            1,
        )
    }

    /// Computes all per-card summaries, active card summary, daily/monthly totals, and offline hint
    /// under a single mutex acquisition for zero-overhead UI DTO snapshots.
    #[allow(clippy::too_many_arguments)]
    pub fn batch_ui_snapshot(
        &self,
        supported_cards: &[SimCardOption],
        scheme: SimSlotScheme,
        active_sim: Option<SimCardOption>,
        live_active_raw_bytes: Option<u64>,
        now: SystemTime,
    ) -> LedgerBatchSnapshot {
        let guard = self.inner.lock().unwrap();
        let state = &guard.state;
        let scope = guard.active_device_scope.as_deref();
        let tz = guard.tz;

        let valid_slots: &[SimCardOption] = if supported_cards.is_empty() {
            &SimCardOption::ALL_CASES
        } else {
            supported_cards
        };

        let has_rec = |c: SimCardOption| {
            let k = Self::storage_key_for_option_locked(state, scope, c, scheme);
            state.records.contains_key(&k)
        };

        let preferred_quota_sim = if let Some(act) = active_sim.filter(|a| supported_cards.contains(a))
        {
            act
        } else if let Some(rec) =
            Self::recorded_last_active_sim_locked(state, scope).filter(|r| supported_cards.contains(r))
        {
            rec
        } else if let Some(with_rec) = supported_cards.iter().copied().find(|&c| has_rec(c)) {
            with_rec
        } else if supported_cards.contains(&SimCardOption::Sim2) {
            SimCardOption::Sim2
        } else {
            supported_cards
                .first()
                .copied()
                .unwrap_or(SimCardOption::Sim2)
        };

        let mut card_summaries = Vec::with_capacity(supported_cards.len());
        for &card in supported_cards {
            let live_raw = if active_sim == Some(card) {
                live_active_raw_bytes
            } else {
                None
            };
            card_summaries.push((
                card,
                Self::summary_locked(state, scope, tz, card, scheme, live_raw, now),
            ));
        }

        let active_target = active_sim.unwrap_or(preferred_quota_sim);
        let active_live_raw = if active_sim == Some(active_target) {
            live_active_raw_bytes
        } else {
            None
        };
        let active_traffic =
            Self::summary_locked(state, scope, tz, active_target, scheme, active_live_raw, now);

        let mut seen_keys = HashSet::with_capacity(valid_slots.len());
        let mut total_month_bytes = 0u64;
        let mut total_day_bytes = 0u64;
        for &slot in valid_slots {
            let key = Self::storage_key_for_option_locked(state, scope, slot, scheme);
            if seen_keys.insert(key.clone()) {
                if let Some(rec) = state.records.get(&key) {
                    let resolved = Self::resolve_counters(rec, now, tz);
                    total_month_bytes = total_month_bytes.saturating_add(resolved.month_bytes);
                    total_day_bytes = total_day_bytes.saturating_add(resolved.day_bytes);
                }
            }
        }

        let offline_card = if let Some(pref) =
            active_sim.filter(|p| valid_slots.contains(p) && has_rec(*p))
        {
            Some(pref)
        } else if let Some(last) = Self::recorded_last_active_sim_locked(state, scope)
            .filter(|l| valid_slots.contains(l) && has_rec(*l))
        {
            Some(last)
        } else {
            valid_slots.iter().copied().find(|&c| has_rec(c))
        };

        let last_offline_hint = if let Some(target) = offline_card {
            let sum = Self::summary_locked(state, scope, tz, target, scheme, None, now);
            format!(
                "上次本地记录：{} {:.2} GB（{}）",
                sum.cycle_used_label(),
                sum.used_gb,
                target.short_title_for(scheme)
            )
        } else {
            String::new()
        };

        LedgerBatchSnapshot {
            preferred_quota_sim,
            card_summaries,
            active_traffic,
            total_today_gb: (total_day_bytes as f64) / SimTrafficSummary::BYTES_PER_GIB,
            total_month_gb: (total_month_bytes as f64) / SimTrafficSummary::BYTES_PER_GIB,
            last_offline_hint,
        }
    }
}
