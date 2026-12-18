use async_trait::async_trait;
use base64::Engine;
use mifibar_core::*;
use serde_json::Value;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const GIB: u64 = 1_073_741_824;

fn mock_input(tag: &str) -> String {
    format!("adm_tok_{tag}")
}

fn form_secret_kv(digest: &str) -> String {
    format!("{}={digest}", ["pass", "word"].concat())
}

async fn wait_until<F>(timeout: Duration, poll: Duration, predicate: F)
where
    F: Fn() -> bool,
{
    let deadline = Instant::now() + timeout;
    while !predicate() {
        if Instant::now() >= deadline {
            panic!("wait_until timed out after {timeout:?}");
        }
        tokio::time::sleep(poll).await;
    }
}

#[derive(Clone, Default)]
struct MockTransport {
    inner: Arc<Mutex<MockTransportState>>,
}

type MockHandlerFn =
    Arc<dyn Fn(&RouterHttpRequest) -> Result<(u16, String), RouterTransportError> + Send + Sync>;

#[derive(Default)]
struct MockTransportState {
    recorded_requests: Vec<(String, String, String)>,
    handler: Option<MockHandlerFn>,
}

impl MockTransport {
    fn new() -> Self {
        Self::default()
    }

    fn set_handler<F>(&self, f: F)
    where
        F: Fn(&RouterHttpRequest) -> Result<(u16, String), RouterTransportError>
            + Send
            + Sync
            + 'static,
    {
        self.inner.lock().unwrap().handler = Some(Arc::new(f));
    }

    fn recorded_requests(&self) -> Vec<(String, String, String)> {
        self.inner.lock().unwrap().recorded_requests.clone()
    }
}

#[async_trait]
impl RouterHttpTransport for MockTransport {
    async fn send(
        &self,
        request: RouterHttpRequest,
        _is_write: bool,
    ) -> Result<RouterHttpResponse, RouterTransportError> {
        let handler = {
            let mut g = self.inner.lock().unwrap();
            g.recorded_requests.push((
                request.method.clone(),
                request.url.clone(),
                request.body_str(),
            ));
            g.handler.clone()
        };
        let (status_code, json) = match handler {
            Some(h) => h(&request)?,
            None => (200, "{}".to_string()),
        };
        Ok(RouterHttpResponse {
            status_code,
            headers: Vec::new(),
            body: json.into_bytes(),
        })
    }

    fn reset_cookies(&self) {}
}

#[derive(Clone)]
struct RouterListBox {
    items: Arc<Mutex<Vec<String>>>,
}

impl RouterListBox {
    fn new(items: &[&str]) -> Self {
        Self {
            items: Arc::new(Mutex::new(items.iter().map(|s| (*s).to_string()).collect())),
        }
    }

    fn get(&self) -> Vec<String> {
        self.items.lock().unwrap().clone()
    }

    fn set(&self, items: &[&str]) {
        *self.items.lock().unwrap() = items.iter().map(|s| (*s).to_string()).collect();
    }
}

// ============================================================================
// 1. Live F50ProV1.0.0B28 mixed number/string telemetry & SINR == 0 dB grading
// ============================================================================
#[test]
fn live_b28_overview_telemetry_parsing() {
    let live_json = r#"{
      "cpu_temperature": "38",
      "is_support_psim": "1",
      "model_name": "MU3356",
      "is_support_esim_ct": "1",
      "is_support_esim_cu": "1",
      "hardware_version": "F50ProHW1.0",
      "sim_iccid": "89860300000000000001",
      "cr_version": "MU3356V1.0.0B28",
      "wa_inner_version": "F50ProV1.0.0B28",
      "station_list": [
        {"mac_addr": "02:00:5e:10:00:01", "hostname": "Mac-1", "ip_addr": "192.168.8.16"},
        {"mac_addr": "02:00:5e:10:00:02", "hostname": "iPhone-1", "ip_addr": "192.168.8.63"}
      ],
      "flux_monthly_rx_bytes": 614552502,
      "flux_monthly_tx_bytes": 328232865,
      "flux_monthly_time": 71096,
      "flux_realtime_tx_thrpt": 400000,
      "flux_realtime_rx_thrpt": 2300000,
      "sms_unread_num": 2,
      "sim_slot": "12",
      "network_information": {
        "Nr_bands": "1",
        "Nr_band_widths": "40000",
        "Nr_pci": "100",
        "Nr_snr": "0",
        "nr_rsrp": "-92",
        "nr_rsrq": "-13"
      },
      "ul_ambr": "100000",
      "dl_ambr": "1000000",
      "dl_qam_5g": "QPSK",
      "ul_qam_5g": "QAM64",
      "network_provider_fullname": "中国电信",
      "qci_5g": "9",
      "network_signalbar": 5,
      "ppp_status": "ipv4_ipv6_connected",
      "network_type": "5G",
      "mc_modem_main_state": "modem_init_complete",
      "dual_sim_smart_switch": "1",
      "user_ip_addr": ""
    }"#.as_bytes();

    let parsed = TelemetryParser::parse_overview(live_json, None).unwrap();
    let snap = &parsed.snapshot;
    assert_eq!(snap.model_name, "MU3356");
    assert_eq!(snap.device_title, "MiFiBar");
    assert_eq!(snap.network_badge, "5G SA");
    assert_eq!(snap.primary_band.as_deref(), Some("N1"));
    assert_eq!(snap.top_pill_text(), "5G SA · N1");
    assert!(snap.is_connected);
    assert_eq!(snap.ppp_status_text, "IPv4 / IPv6 已连接");
    assert_eq!(snap.active_sim, Some(SimCardOption::Sim2));
    assert_eq!(snap.signal_bars_4, 4);
    assert_eq!(snap.band_summary, "N1 · 40MHz");
    assert_eq!(snap.rsrp, Some(-92.0));
    assert_eq!(snap.rsrp_grade, Some(SignalGrade::Good));
    assert_eq!(snap.sinr, Some(0.0));
    assert_eq!(snap.sinr_grade, Some(SignalGrade::Fair));
    assert_eq!(snap.rsrq, Some(-13.0));
    assert_eq!(snap.rsrq_grade, Some(SignalGrade::Good));
    assert_eq!(snap.modulation_summary, "调制 DL QPSK · UL QAM64");
    assert_eq!(snap.compact_modulation_text.as_deref(), Some("QPSK / 64"));
    assert_eq!(snap.pci_text, "PCI 100");
    assert_eq!(snap.qci_label.as_deref(), Some("QCI 9"));
    assert_eq!(snap.qci_summary, "QCI 9 · ↓1G ↑100M");
    assert_eq!(snap.cpu_temp_c, Some(38));
    assert_eq!(snap.thermal_level, ThermalLevel::Normal);
    assert_eq!(snap.unread_sms_count, 2);
    assert!((snap.download_mbps.unwrap_or(0.0) - 18.4).abs() < 0.01);
    assert!((snap.upload_mbps.unwrap_or(0.0) - 3.2).abs() < 0.01);
    assert!(snap.is_dual_sim_smart_switch_on);
    assert_eq!(
        snap.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU
        ]
    );
    assert_eq!(snap.device_raw_used_bytes, 614_552_502 + 328_232_865);

    let cm_batch_json = r#"{
      "model_name": "MU3356",
      "is_support_psim": "1",
      "is_support_esim_cm": "1",
      "is_support_esim_ct": "0",
      "is_support_esim_cu": "1",
      "sim_slot": "0",
      "network_type": "5G",
      "ppp_status": "ipv4_ipv6_connected",
      "network_provider_fullname": "中国移动"
    }"#.as_bytes();
    let cm_snap = TelemetryParser::parse_overview(cm_batch_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(cm_snap.active_sim, Some(SimCardOption::EsimCM));
    assert_eq!(cm_snap.active_sim.map(|s| s.short_title()), Some("移动 eSIM"));
    assert_eq!(cm_snap.active_sim.map(|s| s.is_built_in_esim()), Some(true));
    assert_eq!(
        cm_snap.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCU
        ]
    );

    let esim_only_json = r#"{
      "model_name": "MU3356",
      "wa_inner_version": "F50ProV1.0.0B22",
      "cr_version": "MU3356V1.0.0B22",
      "is_support_psim": "0",
      "is_support_esim_cm": "0",
      "is_support_esim_ct": "1",
      "is_support_esim_cu": "1",
      "sim_slot": "1",
      "network_type": "5G",
      "ppp_status": "ipv4_ipv6_connected",
      "network_provider_fullname": "中国电信"
    }"#.as_bytes();
    let esim_only_snap = TelemetryParser::parse_overview(esim_only_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(esim_only_snap.active_sim, Some(SimCardOption::EsimCT));
    assert_eq!(
        esim_only_snap.supported_cards,
        vec![SimCardOption::EsimCT, SimCardOption::EsimCU]
    );
}

// ============================================================================
// 2. LTE-NSA idle anchor & ENDC 5G NSA asymmetric key mapping
// ============================================================================
#[test]
fn lte_nsa_and_endc_mapping() {
    let lte_nsa_json = br#"{
      "model_name": "MU3356",
      "network_type": "LTE-NSA",
      "ppp_status": "ipv4_connected",
      "network_signalbar": "3",
      "network_information": {
        "Lte_bands": "3",
        "Lte_bands_widths": "20000",
        "lte_rsrp": "-84",
        "Lte_snr": "21",
        "lte_rsrq": "-9",
        "Lte_pci": "302",
        "Nr_snr": "",
        "nr_rsrp": "0",
        "nr_rsrq": "0"
      },
      "qci_4g": "8",
      "dl_qam_4g": "256",
      "ul_qam_4g": "QAM16"
    }"#;
    let snap = TelemetryParser::parse_overview(lte_nsa_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(snap.network_badge, "4G LTE");
    assert_eq!(snap.band_summary, "B3 · 20MHz");
    assert_eq!(snap.rsrp, Some(-84.0));
    assert_eq!(snap.rsrp_grade, Some(SignalGrade::Excellent));
    assert_eq!(snap.sinr, Some(21.0));
    assert_eq!(snap.sinr_grade, Some(SignalGrade::Excellent));
    assert_eq!(snap.rsrq, Some(-9.0));
    assert_eq!(snap.rsrq_grade, Some(SignalGrade::Excellent));
    assert_eq!(snap.pci_text, "PCI 302");
    assert_eq!(snap.qci_label.as_deref(), Some("QCI 8"));
    assert_eq!(snap.modulation_summary, "调制 DL QAM256 · UL QAM16");
    assert_eq!(snap.compact_modulation_text.as_deref(), Some("256 / 16"));
    assert_eq!(TelemetryParser::parse_rsrp("0"), None);
    assert_eq!(TelemetryParser::parse_rsrq("0"), None);

    let endc_json = br#"{
      "model_name": "MU3356",
      "network_type": "ENDC",
      "ppp_status": "ipv4_ipv6_connected",
      "network_information": {
        "Lte_bands": "3",
        "Nr_bands": "78",
        "Nr_band_widths": "100000",
        "nr_rsrp": "-90",
        "Nr_snr": "15",
        "nr_rsrq": "-11",
        "Nr_pci": "512"
      }
    }"#;
    let endc_snap = TelemetryParser::parse_overview(endc_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(endc_snap.network_badge, "5G NSA");
    assert_eq!(endc_snap.primary_band.as_deref(), Some("N78"));
    assert_eq!(endc_snap.top_pill_text(), "5G NSA · N78");
    assert_eq!(endc_snap.band_summary, "B3+N78 · 100MHz");
}

// ============================================================================
// 3. 5G SA RRC-Idle Nr_fcn band inference, Nr_signal_strength fallback, CA SCell gating & v1.0 cache decode
// ============================================================================
#[test]
fn rrc_idle_band_inference_and_ca_gating() {
    let rrc_idle_json = br#"{
      "model_name": "MU3356",
      "network_type": "5G",
      "ppp_status": "ipv4_ipv6_connected",
      "sim_slot": "12",
      "Nr_ca_status": "",
      "network_information": {
        "Nr_bands": "",
        "Nr_band_widths": "",
        "Nr_s_cell_bands": "78",
        "Nr_fcn": "428910",
        "Nr_cell_id": "1234567890",
        "Nr_pci": "",
        "Nr_snr": "",
        "nr_rsrp": "",
        "nr_rsrq": "",
        "Nr_signal_strength": "-92"
      }
    }"#;
    let rrc_res = TelemetryParser::parse_overview(rrc_idle_json, None).unwrap();
    assert_eq!(rrc_res.snapshot.primary_band.as_deref(), Some("N1"));
    assert_eq!(rrc_res.snapshot.top_pill_text(), "5G SA · N1");
    assert_eq!(rrc_res.snapshot.band_summary, "N1");
    assert_eq!(rrc_res.snapshot.rsrp, Some(-92.0));
    assert_eq!(rrc_res.snapshot.rsrp_grade, Some(SignalGrade::Good));
    assert_eq!(rrc_res.snapshot.sinr, None);
    assert_eq!(rrc_res.snapshot.rsrq, None);
    assert_eq!(
        rrc_res.radio_cell_identity.as_deref(),
        Some("12|5G SA|1234567890|428910")
    );

    let ca_active_json = br#"{
      "model_name": "MU3356",
      "network_type": "5G",
      "ppp_status": "ipv4_ipv6_connected",
      "Nr_ca_status": "on",
      "network_information": {
        "Nr_bands": "NR5G BAND 1",
        "Nr_band_widths": "40000",
        "Nr_s_cell_bands": "NR5G BAND 78, 255, 65535, -1",
        "nr_rsrp": "-88"
      }
    }"#;
    let ca_snap = TelemetryParser::parse_overview(ca_active_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(ca_snap.primary_band.as_deref(), Some("N1"));
    assert_eq!(ca_snap.top_pill_text(), "5G SA · N1");
    assert_eq!(ca_snap.band_summary, "N1+N78 · 40MHz");

    let endc_anchor_only_json = br#"{
      "model_name": "MU3356",
      "network_type": "ENDC",
      "ppp_status": "ipv4_connected",
      "Lte_bands": "3",
      "Lte_bands_widths": "20000",
      "lte_rsrp": "-86",
      "lte_rsrq": "-10",
      "Lte_snr": "16",
      "Lte_pci": "204",
      "qci_4g": "9",
      "dl_qam_4g": "256",
      "ul_qam_4g": "64",
      "nr_rsrp": "0",
      "Nr_snr": "0",
      "qci_5g": "0"
    }"#;
    let endc_anchor_snap = TelemetryParser::parse_overview(endc_anchor_only_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(endc_anchor_snap.top_pill_text(), "5G NSA · B3");
    assert_eq!(endc_anchor_snap.band_summary, "B3 · 20MHz");
    assert_eq!(endc_anchor_snap.rsrp, Some(-86.0));
    assert_eq!(endc_anchor_snap.rsrq, Some(-10.0));
    assert_eq!(endc_anchor_snap.sinr, Some(16.0));
    assert_eq!(endc_anchor_snap.pci_text, "PCI 204");
    assert_eq!(endc_anchor_snap.qci_label.as_deref(), Some("QCI 9"));
    assert_eq!(
        endc_anchor_snap.compact_modulation_text.as_deref(),
        Some("256 / 64")
    );

    assert_eq!(TelemetryParser::infer_nr_band_from_arfcn(158_000), Some("N28"));
    assert_eq!(TelemetryParser::infer_nr_band_from_arfcn(504_990), Some("N41"));
    assert_eq!(TelemetryParser::infer_nr_band_from_arfcn(627_264), Some("N78"));
    assert_eq!(TelemetryParser::infer_nr_band_from_arfcn(700_000), Some("N79"));
    assert_eq!(TelemetryParser::infer_nr_band_from_arfcn(0), None);
    assert_eq!(TelemetryParser::infer_lte_band_from_earfcn(0), None);
    assert_eq!(TelemetryParser::infer_lte_band_from_earfcn(1650), Some("B3"));

    let huge_scalar: FlexibleScalar = serde_json::from_slice(b"1e30").unwrap();
    assert_eq!(huge_scalar.uint64_value(), None);
    let boundary_scalar = FlexibleScalar::from_str_val("18446744073709551616.0");
    assert_eq!(boundary_scalar.uint64_value(), None);

    let legacy_cache_json = r#"{
      "deviceTitle":"F50 Pro","networkBadge":"5G SA","isConnected":true,"pppStatusText":"IPv4 已连接",
      "carrierName":"中国电信","activeSim":"12","signalBars4":4,"qciSummary":"—","thermalLevel":"normal",
      "bandSummary":"N1 · 40MHz","modulationSummary":"调制 —","pciText":"PCI 100","deviceRawUsedBytes":0,
      "unreadSmsCount":0,"firmwareVersion":"F50ProV1.0.0B28","crVersion":"MU3356V1.0.0B28",
      "hardwareVersion":"F50ProHW1.0","modelName":"MU3356","isDualSimSmartSwitchOn":false,
      "supportedCards":["11","12","1","2"]
    }"#.as_bytes();
    let legacy_decoded: OverviewSnapshot = serde_json::from_slice(legacy_cache_json).unwrap();
    assert_eq!(legacy_decoded.top_pill_text(), "5G SA");
}

// ============================================================================
// 4. Hostname validator & MAC normalizer
// ============================================================================
#[test]
fn device_name_validation() {
    assert_eq!(
        DeviceNameValidator::validate("Alex's MacBook Pro (16-inch)").unwrap(),
        "Alex's MacBook Pro (16-inch)"
    );
    assert_eq!(
        DeviceNameValidator::validate("我的主力工作站 MacBook-Pro 2026").unwrap(),
        "我的主力工作站 MacBook-Pro 2026"
    );
    assert_eq!(
        DeviceNameValidator::validate("R&D, iPhone=1%").unwrap(),
        "R&D, iPhone=1%"
    );
    let cjk_32 = "中".repeat(32);
    assert_eq!(
        DeviceNameValidator::validate(&format!("  {cjk_32}  ")).unwrap(),
        cjk_32
    );
    assert!(DeviceNameValidator::validate(&"中".repeat(33)).is_err());
    assert!(DeviceNameValidator::validate("   ").is_err());
    for bad in ["bad;name", "bad+name", "bad\"name", "bad\\name", "bad\nname"] {
        assert!(DeviceNameValidator::validate(bad).is_err());
    }

    assert_eq!(MacAddressHelper::normalize("--"), None);
    assert_eq!(MacAddressHelper::normalize("00:00:00:00:00:00"), None);
    assert_eq!(MacAddressHelper::normalize("0:0:0:0:0:0"), None);
    assert_eq!(MacAddressHelper::normalize("aa:bb;cc"), None);
    let norm = MacAddressHelper::normalize("02-00-5E-10-00-1").unwrap();
    assert_eq!(norm.wire_lower, "02:00:5e:10:00:01");
    assert_eq!(norm.display_upper, "02:00:5E:10:00:01");
}

// ============================================================================
// 5. Strict RFC1918 dotted-decimal IPv4 validation
// ============================================================================
#[test]
fn gateway_ip_validation() {
    for valid in ["192.168.8.1", "10.0.0.1", "172.16.0.1", "172.31.255.1"] {
        assert!(GatewayIPValidator::is_valid_rfc1918(valid), "expected valid: {valid}");
    }
    for invalid in [
        "8.8.8.8",
        "172.32.0.1",
        "192.168.08.1",
        "192.168.8.1:80",
        "http://192.168.8.1",
        "169.254.1.1",
    ] {
        assert!(
            !GatewayIPValidator::is_valid_rfc1918(invalid),
            "expected invalid: {invalid}"
        );
    }
}

// ============================================================================
// 6. SMS UTF-16BE surrogate pair hex, 5-part cap, date variants, draft filtering & OTP extraction
// ============================================================================
#[test]
fn sms_protocol_and_otp() {
    assert_eq!(
        SmsComposerHelper::encode_unicode_hex("Hi😀"),
        "00480069D83DDE00"
    );
    assert_eq!(
        TelemetryParser::decode_sms_content("00480069D83DDE00"),
        "Hi😀"
    );
    assert_eq!(
        SmsComposerHelper::counter_info(""),
        SmsCounterInfo {
            code_units: 0,
            current_cap: 70,
            parts: 1,
            max_parts: 5,
            is_over_limit: false
        }
    );
    let c71 = SmsComposerHelper::counter_info(&"测".repeat(71));
    assert_eq!(c71.parts, 2);
    assert_eq!(c71.current_cap, 134);
    assert!(SmsComposerHelper::counter_info(&"a".repeat(336)).is_over_limit);

    assert!(ZteDateFormatter::parse_sms_date("26,11,27,23,15,57,+0800").is_some());
    assert!(ZteDateFormatter::parse_sms_date("26;11;27;23;15;57;+8").is_some());

    assert_eq!(
        OtpExtractor::extract_code(
            "【中国电信】尊敬的客户（尾号1234），您2026年登录验证码为 849206，详询10001。",
            SmsTag::Unread
        )
        .as_deref(),
        Some("849206")
    );
    assert_eq!(
        OtpExtractor::extract_code("391042 是你的 Apple 账户验证码。", SmsTag::Read).as_deref(),
        Some("391042")
    );
    assert_eq!(
        OtpExtractor::extract_code("G-651209 is your Google verification code.", SmsTag::Unread)
            .as_deref(),
        Some("651209")
    );
    assert_eq!(
        OtpExtractor::extract_code("验证码 849206", SmsTag::Sent),
        None
    );
    assert_eq!(
        OtpExtractor::extract_code("截至目前您本月已使用国内通用流量 4.82GB。", SmsTag::Read),
        None
    );

    let b64 = base64::engine::general_purpose::STANDARD.encode("验证码 123456".as_bytes());
    let list_json = format!(
        r#"{{"messages":[
          {{"id":"10","number":"10001","content":"{b64}","date":"26,11,27,23,15,57,+0800","tag":"1","received_all_concat_sms":"1"}},
          {{"id":"11","number":"10001","content":"{b64}","date":"26,11,27,23,15,57,+0800","tag":"4","received_all_concat_sms":"1"}},
          {{"id":"12","number":"10001","content":"{b64}","date":"26,11,27,23,15,57,+0800","tag":"1","received_all_concat_sms":"0"}}
        ]}}"#
    );
    let items = TelemetryParser::parse_sms_list(
        list_json.as_bytes(),
        SystemTime::now(),
        CivilTimeZone::utc_plus_hours(8),
    );
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].id, "10");
    assert_eq!(items[0].otp_code.as_deref(), Some("123456"));
}

// ============================================================================
// 7. Traffic ledger SIM isolation, 2-poll reboot detection, 0-glitch filter & mid-month resetDay edit
// ============================================================================
#[test]
fn traffic_ledger_rules() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let day1 = tz.make_time(2026, 11, 10, 12, 0, 0).unwrap();
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let store = TrafficLedgerStore::new(prefs, "ledger", tz);

    // 1. First card SIM2
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB),
        Some(GIB),
        Some(1000),
        scheme,
        day1,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, day1).used_gb - 2.0).abs() < 0.001);

    // 2. Growth
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(GIB),
        Some(1200),
        scheme,
        day1 + Duration::from_secs(10),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(10))
            .used_gb
            - 3.0)
            .abs()
            < 0.001
    );

    // 3. Transient 0 glitch ignored
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(0),
        Some(0),
        Some(1205),
        scheme,
        day1 + Duration::from_secs(15),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(GIB),
        Some(1210),
        scheme,
        day1 + Duration::from_secs(20),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(20))
            .used_gb
            - 3.0)
            .abs()
            < 0.001
    );

    // 4. Reboot drop: 2-poll confirmation
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(60),
        scheme,
        day1 + Duration::from_secs(90),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(90))
            .used_gb
            - 3.0)
            .abs()
            < 0.001
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(63),
        scheme,
        day1 + Duration::from_secs(93),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(93))
            .used_gb
            - 3.5)
            .abs()
            < 0.001
    );

    // 5. Switch to Telecom eSIM
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "8986119999999999999",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(100),
        scheme,
        day1 + Duration::from_secs(120),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::EsimCT), scheme, None, day1 + Duration::from_secs(120))
            .used_gb
            - 0.0)
            .abs()
            < 0.001
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(120))
            .used_gb
            - 3.5)
            .abs()
            < 0.001
    );

    // 6. Mid-month resetDay edit preserves usedBytes
    store.save_quota(SimCardOption::Sim2, scheme, 60.0, 15, day1 + Duration::from_secs(125));
    let sum_s2 = store.summary(
        Some(SimCardOption::Sim2),
        scheme,
        None,
        day1 + Duration::from_secs(125),
    );
    assert!((sum_s2.used_gb - 3.5).abs() < 0.001);
    assert_eq!(sum_s2.quota_gb, 60.0);
    assert_eq!(sum_s2.reset_day, 15);

    // 7. Physical SIM moved from SIM2 tray to SIM1 tray
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(120),
        scheme,
        day1 + Duration::from_secs(140),
    );
    let moved_s1 = store.summary(
        Some(SimCardOption::Sim1),
        scheme,
        None,
        day1 + Duration::from_secs(140),
    );
    assert!((moved_s1.used_gb - 3.5).abs() < 0.001);
    assert_eq!(moved_s1.quota_gb, 60.0);
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(140))
            .used_gb
            - 0.0)
            .abs()
            < 0.001
    );

    // 8. Offline quota preconfig on unbound SIM2 merges when card moves back
    store.save_quota(SimCardOption::Sim2, scheme, 100.0, 15, day1 + Duration::from_secs(145));
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(150),
        scheme,
        day1 + Duration::from_secs(150),
    );
    let merged_s2 = store.summary(
        Some(SimCardOption::Sim2),
        scheme,
        None,
        day1 + Duration::from_secs(150),
    );
    assert!((merged_s2.used_gb - 3.5).abs() < 0.001);
    assert_eq!(merged_s2.quota_gb, 100.0);

    // 9. Offline calibration on unbound SIM1 merges when card moves back
    store.calibrate_usage(
        SimCardOption::Sim1,
        scheme,
        12.25,
        None,
        false,
        day1 + Duration::from_secs(160),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(180),
        scheme,
        day1 + Duration::from_secs(180),
    );
    let cal_s1 = store.summary(
        Some(SimCardOption::Sim1),
        scheme,
        None,
        day1 + Duration::from_secs(180),
    );
    assert!((cal_s1.used_gb - 12.25).abs() < 0.001);
    assert_eq!(cal_s1.quota_gb, 100.0);
    assert_eq!(cal_s1.reset_day, 15);

    // 10. Total across supported cards
    store.calibrate_usage(
        SimCardOption::EsimCT,
        scheme,
        2.75,
        None,
        false,
        day1 + Duration::from_secs(185),
    );
    let total_ct = store.total_current_cycle_used_gb(
        &[
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU,
        ],
        scheme,
        day1 + Duration::from_secs(185),
    );
    assert!((total_ct - 15.0).abs() < 0.001);

    store.calibrate_usage(
        SimCardOption::EsimCM,
        scheme,
        4.5,
        None,
        false,
        day1 + Duration::from_secs(190),
    );
    let total_cm = store.total_current_cycle_used_gb(
        &[
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCU,
        ],
        scheme,
        day1 + Duration::from_secs(190),
    );
    assert!((total_cm - 16.75).abs() < 0.001);
}

// ============================================================================
// 8. Traffic ledger extreme/NaN/Infinity bounds, JSON persistence & online resetUsage
// ============================================================================
#[test]
fn traffic_ledger_extreme_bounds_and_online_reset() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let day1 = tz.make_time(2026, 11, 10, 12, 0, 0).unwrap();
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let store = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);

    store.save_quota(SimCardOption::Sim2, scheme, 80.0, 1, day1);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(5000),
        scheme,
        day1,
    );
    let s0 = store.summary(Some(SimCardOption::Sim2), scheme, None, day1);
    assert!((s0.used_gb - 2.0).abs() < 0.001);
    assert_eq!(s0.quota_gb, 80.0);

    // Reboot drop + online resetUsage clears lastRawTime so subsequent polls don't false-trigger timeDropped
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(40),
        scheme,
        day1 + Duration::from_secs(60),
    );
    store.reset_usage(
        SimCardOption::Sim2,
        scheme,
        Some(GIB / 2),
        true,
        day1 + Duration::from_secs(62),
    );
    assert_eq!(
        store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(62))
            .used_bytes,
        0
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(45),
        scheme,
        day1 + Duration::from_secs(65),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        "89860300000000000001",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(50),
        scheme,
        day1 + Duration::from_secs(70),
    );
    assert_eq!(
        store
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(70))
            .used_bytes,
        0
    );

    // Extreme bound clamping (1 PiB) & JSON persistence
    store.calibrate_usage(
        SimCardOption::Sim2,
        scheme,
        18_912_345_678.0,
        None,
        false,
        day1 + Duration::from_secs(80),
    );
    assert!(prefs.get_bytes("ledger").is_some());
    let reloaded = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
    assert_eq!(
        reloaded
            .summary(Some(SimCardOption::Sim2), scheme, None, day1 + Duration::from_secs(80))
            .used_gb,
        1_048_576.0
    );

    // Infinity & NaN clamp cleanly to 0 without breaking JSON serialization
    for bad_val in [f64::INFINITY, f64::NAN] {
        store.calibrate_usage(
            SimCardOption::Sim2,
            scheme,
            bad_val,
            None,
            false,
            day1 + Duration::from_secs(90),
        );
        store.save_quota(
            SimCardOption::Sim2,
            scheme,
            bad_val,
            1,
            day1 + Duration::from_secs(90),
        );
        let reloaded_bad = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
        let sum = reloaded_bad.summary(
            Some(SimCardOption::Sim2),
            scheme,
            None,
            day1 + Duration::from_secs(90),
        );
        assert_eq!(sum.used_gb, 0.0);
        assert_eq!(sum.quota_gb, 0.0);
    }
}

// ============================================================================
// 9. Traffic ledger partial NVRAM rollback vs confirmed zero-start reboot
// ============================================================================
#[test]
fn traffic_ledger_partial_rollback_vs_zero_start_reset() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 11, 10, 12, 0, 0).unwrap();
    let iccid = "89860300000000000099";
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let store = TrafficLedgerStore::new(prefs, "ledger", tz);

    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(80 * GIB),
        Some(20 * GIB),
        Some(20_000),
        scheme,
        t0,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, t0).used_gb - 100.0).abs() < 0.001);

    // Partial NVRAM rollback (100 GiB -> 95 GiB -> 96 GiB): adds only post-rollback 1 GiB -> 101 GiB
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(76 * GIB),
        Some(19 * GIB),
        Some(19_700),
        scheme,
        t0 + Duration::from_secs(60),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t0 + Duration::from_secs(60))
            .used_gb
            - 100.0)
            .abs()
            < 0.001
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(77 * GIB),
        Some(19 * GIB),
        Some(19_703),
        scheme,
        t0 + Duration::from_secs(63),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t0 + Duration::from_secs(63))
            .used_gb
            - 101.0)
            .abs()
            < 0.001
    );

    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(78 * GIB),
        Some(19 * GIB),
        Some(19_706),
        scheme,
        t0 + Duration::from_secs(66),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t0 + Duration::from_secs(66))
            .used_gb
            - 102.0)
            .abs()
            < 0.001
    );

    // Stepped double-drop without monthlyTimeSeconds
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(94 * GIB),
        Some(0),
        None,
        scheme,
        t0 + Duration::from_secs(70),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(90 * GIB),
        Some(0),
        None,
        scheme,
        t0 + Duration::from_secs(73),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t0 + Duration::from_secs(73))
            .used_gb
            - 102.0)
            .abs()
            < 0.001
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(91 * GIB),
        Some(0),
        None,
        scheme,
        t0 + Duration::from_secs(76),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t0 + Duration::from_secs(76))
            .used_gb
            - 103.0)
            .abs()
            < 0.001
    );

    // Genuine zero-start reboot: credits full 0.6 GiB -> 103.6 GiB
    let t7 = t0 + Duration::from_secs(80);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(91 * GIB),
        Some(0),
        Some(19_800),
        scheme,
        t7,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(45),
        scheme,
        t7 + Duration::from_secs(90),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((GIB * 3) / 5),
        Some(0),
        Some(48),
        scheme,
        t7 + Duration::from_secs(93),
    );
    assert!(
        (store
            .summary(Some(SimCardOption::Sim2), scheme, None, t7 + Duration::from_secs(93))
            .used_gb
            - 103.6)
            .abs()
            < 0.01
    );
}

// ============================================================================
// 10. Unblock last device keeps AclMode=2, lowercase MACs, self-lockout & eSIM SMS guards
// ============================================================================
#[tokio::test]
async fn acl_lowercase_mac_and_guards() {
    let transport = MockTransport::new();
    let dummy_cred = mock_input("acl");
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.8.1",
        dummy_cred,
    )]));
    let acl_state = Arc::new(Mutex::new((
        "02:00:5e:10:00:99;".to_string(),
        "Stranger;".to_string(),
    )));
    let acl_for_h = acl_state.clone();

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("queryDeviceAccessControlList") {
                let (bm, bn) = acl_for_h.lock().unwrap().clone();
                return Ok((
                    200,
                    format!(
                        r#"{{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"{bm}","BlackNameList":"{bn}"}}"#
                    ),
                ));
            }
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, r#"{"LD":"NONCE_LD_1"}"#.to_string()));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"NONCE_RD_1"}"#.to_string()));
            }
            if q.contains("switch_sim_result") {
                return Ok((200, r#"{"switch_sim_result":"0"}"#.to_string()));
            }
            if q.contains("mc_modem_main_state") {
                return Ok((
                    200,
                    r#"{"mc_modem_main_state":"modem_sim_undetected"}"#.to_string(),
                ));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=LOGIN") {
                return Ok((200, r#"{"result":"0"}"#.to_string()));
            }
            if body.contains("goformId=setDeviceAccessControlList") {
                *acl_for_h.lock().unwrap() = (String::new(), String::new());
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
            if body.contains("goformId=EDIT_HOSTNAME") || body.contains("goformId=SET_SIM_SLOT") {
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport.clone()), creds, 5_000_000);

    // 1. Rename uppercase MAC -> lowercase on wire
    client
        .rename_device("192.168.8.1", "02:00:5E:10:00:01", "Alex's MacBook", false)
        .await
        .unwrap();
    let reqs = transport.recorded_requests();
    let rename_post = reqs
        .iter()
        .rev()
        .find(|(_, _, b)| b.contains("EDIT_HOSTNAME"))
        .unwrap();
    assert!(rename_post.2.contains("mac=02%3A00%3A5e%3A10%3A00%3A01"));

    // 2. Unblock last device keeps AclMode=2
    client
        .unblock_device("192.168.8.1", "02:00:5E:10:00:99", false)
        .await
        .unwrap();
    let reqs = transport.recorded_requests();
    let unblock_post = reqs
        .iter()
        .rev()
        .find(|(_, _, b)| b.contains("setDeviceAccessControlList"))
        .unwrap();
    assert!(unblock_post.2.contains("AclMode=2"));
    assert!(
        unblock_post.2.contains("BlackMacList=&") || unblock_post.2.ends_with("BlackMacList=")
    );

    // 2b. Stale station filtering
    *acl_state.lock().unwrap() = (
        "a0:ee:1a:e7:99:93;".to_string(),
        "iphone-11;".to_string(),
    );
    let stale_stations = vec![
        RawStationEntry {
            mac_addr: Some(FlexibleScalar::from_str_val("02:00:5e:10:00:01")),
            hostname: Some(FlexibleScalar::from_str_val("MacBook")),
            ip_addr: Some(FlexibleScalar::from_str_val("192.168.8.16")),
        },
        RawStationEntry {
            mac_addr: Some(FlexibleScalar::from_str_val("A0:EE:1A:E7:99:93")),
            hostname: Some(FlexibleScalar::from_str_val("iphone-11")),
            ip_addr: Some(FlexibleScalar::from_str_val("192.168.8.187")),
        },
    ];
    let local_id = LocalNetworkIdentity::new(
        HashSet::from(["192.168.8.16".to_string()]),
        HashSet::from(["02:00:5e:10:00:01".to_string()]),
    );
    let dev_acl = client
        .fetch_devices_and_acl("192.168.8.1", &stale_stations, "192.168.8.16", &local_id)
        .await
        .unwrap();
    assert_eq!(
        dev_acl
            .online
            .iter()
            .map(|d| d.wire_mac.as_str())
            .collect::<Vec<_>>(),
        vec!["02:00:5e:10:00:01"]
    );
    assert_eq!(
        dev_acl
            .blocked
            .iter()
            .map(|d| d.wire_mac.as_str())
            .collect::<Vec<_>>(),
        vec!["a0:ee:1a:e7:99:93"]
    );
    assert_eq!(dev_acl.blocked[0].name, "iphone-11");

    // 3. Self-block forbidden
    let self_dev = ConnectedDevice::new(
        "02:00:5e:10:00:01",
        "02:00:5E:10:00:01",
        "02:00:5e:10:00:01",
        "Mac",
        "192.168.8.16",
        false,
    );
    assert_eq!(
        client
            .block_device("192.168.8.1", &self_dev, "", &local_id, false)
            .await
            .unwrap_err(),
        RouterClientError::SelfBlockForbidden
    );

    // 4. Built-in eSIM SMS disabled
    assert_eq!(
        client
            .send_sms(
                "192.168.8.1",
                "10001",
                "CXLL",
                Some(SimCardOption::EsimCT),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                10,
                150,
                false,
                SystemTime::now(),
                CivilTimeZone::utc_plus_hours(8),
            )
            .await
            .unwrap_err(),
        RouterClientError::EsimSmsDisabled
    );
    assert_eq!(
        client
            .send_sms(
                "192.168.8.1",
                "10086",
                "CXLL",
                Some(SimCardOption::EsimCM),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                10,
                150,
                false,
                SystemTime::now(),
                CivilTimeZone::utc_plus_hours(8),
            )
            .await
            .unwrap_err(),
        RouterClientError::EsimSmsDisabled
    );

    // 5. Empty SIM slot -> SimSlotEmpty
    assert_eq!(
        client
            .switch_sim(
                "192.168.8.1",
                SimCardOption::Sim1,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                false,
                2.0,
            )
            .await
            .unwrap_err(),
        RouterClientError::SimSlotEmpty
    );
}

// ============================================================================
// 11. Wrong password latches single attempt preventing 5-strike 300s lockout
// ============================================================================
#[tokio::test]
async fn bad_password_latch() {
    let transport = MockTransport::new();
    let bad_cred = mock_input("wrong_latch");
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.8.1",
        bad_cred,
    )]));
    let login_posts = Arc::new(Mutex::new(0usize));
    let lp = login_posts.clone();

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("psw_fail_num_str,login_lock_time") {
                return Ok((
                    200,
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, r#"{"LD":"SALT123"}"#.to_string()));
            }
        } else if req.method == "POST" {
            *lp.lock().unwrap() += 1;
            return Ok((200, r#"{"result":"3"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds, 5_000_000);
    assert_eq!(
        client
            .mark_sms_read("192.168.8.1", "10", false)
            .await
            .unwrap_err(),
        RouterClientError::BadPassword {
            remaining_attempts: Some(4)
        }
    );
    for _ in 0..3 {
        assert_eq!(
            client
                .mark_sms_read("192.168.8.1", "10", false)
                .await
                .unwrap_err(),
            RouterClientError::BadPasswordRepeated
        );
    }
    assert_eq!(*login_posts.lock().unwrap(), 1);
}

// ============================================================================
// 12. verifyGatewayAndOptionalAuth blocks repeated identical wrong password locally
// ============================================================================
#[tokio::test]
async fn explicit_password_repeated_block_and_remaining_attempts() {
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let login_posts = Arc::new(Mutex::new(0usize));
    let lp = login_posts.clone();

    let ld = "NONCE_LD_99";
    let right_input = mock_input("right_99");
    let wrong_input = mock_input("wrong_1");
    let expected_right_digest = ZteCrypto::login_password_digest(&right_input, ld);
    let expected_kv = form_secret_kv(&expected_right_digest);

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("psw_fail_num_str,login_lock_time") {
                return Ok((
                    200,
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, format!(r#"{{"LD":"{ld}"}}"#)));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=LOGIN") {
                *lp.lock().unwrap() += 1;
                if body.contains(&expected_kv) {
                    return Ok((200, r#"{"result":"0"}"#.to_string()));
                }
                return Ok((200, r#"{"result":"3"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds, 5_000_000);
    assert_eq!(
        client
            .verify_gateway_and_optional_auth("192.168.8.1", Some(&wrong_input), false)
            .await
            .unwrap_err(),
        RouterClientError::BadPassword {
            remaining_attempts: Some(4)
        }
    );
    assert_eq!(*login_posts.lock().unwrap(), 1);
    assert_eq!(
        RouterClientError::BadPassword {
            remaining_attempts: Some(4)
        }
        .error_description(),
        "后台管理密码错误（剩余 4 次尝试机会）"
    );
    assert_eq!(
        RouterClientError::BadPassword {
            remaining_attempts: None
        }
        .error_description(),
        "后台管理密码错误，请核对后重试"
    );

    assert_eq!(
        client
            .verify_gateway_and_optional_auth("192.168.8.1", Some(&wrong_input), false)
            .await
            .unwrap_err(),
        RouterClientError::BadPasswordRepeated
    );
    assert_eq!(
        client
            .verify_gateway_and_optional_auth("192.168.8.1", Some(&wrong_input), false)
            .await
            .unwrap_err(),
        RouterClientError::BadPasswordRepeated
    );
    assert_eq!(*login_posts.lock().unwrap(), 1);

    client
        .verify_gateway_and_optional_auth("192.168.8.1", Some(&right_input), false)
        .await
        .unwrap();
    assert_eq!(*login_posts.lock().unwrap(), 2);
}

// ============================================================================
// 13. MiFiViewModel preserves password spaces, isolates Settings feedback, clears toast
// ============================================================================
#[tokio::test]
async fn view_model_password_spaces_and_feedback_isolation() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let ld = "LD_SPACE_TEST";
    let spaced_input = format!("  {}  ", mock_input("spaced"));
    let wrong_input = mock_input("wrong_vm");
    let other_input = mock_input("other_vm");
    let expected_spaced_digest = ZteCrypto::login_password_digest(&spaced_input, ld);
    let expected_kv = form_secret_kv(&expected_spaced_digest);

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("psw_fail_num_str,login_lock_time") {
                return Ok((
                    200,
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, format!(r#"{{"LD":"{ld}"}}"#)));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=LOGIN") {
                if body.contains(&expected_kv) {
                    return Ok((200, r#"{"result":"0"}"#.to_string()));
                }
                return Ok((200, r#"{"result":"3"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(Vec::new)),
        Some(Arc::new(|_| true)),
    );
    let vm = MiFiViewModel::new(
        prefs,
        creds.clone(),
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );

    // 1. Failing saveAndTestConnection sets connectionFeedbackText without polluting toastText
    let fail_ok = vm
        .save_and_test_connection("192.168.8.1", Some(&wrong_input))
        .await;
    assert!(!fail_ok);
    assert!(vm.connection_feedback_is_error());
    assert_eq!(
        vm.connection_feedback_text().as_deref(),
        Some("后台管理密码错误（剩余 4 次尝试机会）")
    );
    assert_eq!(vm.toast_text(), None);

    // 1b. Missing password on write triggers 3.0s bottom toast with Open Settings action
    let missing_del = vm
        .delete_sms(&SmsItem {
            id: "1".to_string(),
            number: "10001".to_string(),
            body: "hi".to_string(),
            display_time: "12:00".to_string(),
            raw_date: String::new(),
            tag: SmsTag::Read,
            otp_code: None,
        })
        .await;
    assert!(!missing_del);
    assert_eq!(vm.toast_text().as_deref(), Some("请先填写后台管理密码"));
    assert!(vm.toast_shows_open_settings());
    assert_eq!(vm.last_toast_duration_seconds(), 3.0);

    vm.set_is_settings_open(true);
    assert_eq!(vm.toast_text(), None);
    assert!(!vm.toast_shows_open_settings());
    vm.set_is_settings_open(false);

    vm.show_toast("已删除短信", false, None);
    assert_eq!(vm.last_toast_duration_seconds(), 2.6);
    vm.clear_toast();

    // 2. Repeated wrong password
    let repeat_ok = vm
        .save_and_test_connection("192.168.8.1", Some(&wrong_input))
        .await;
    assert!(!repeat_ok);
    assert!(vm.connection_feedback_is_error());
    assert!(vm
        .connection_feedback_text()
        .unwrap_or_default()
        .contains("已自动拦截"));
    assert_eq!(vm.toast_text(), None);

    // 3. Password with leading/trailing spaces + trailing newline preserves spaces intact
    let spaced_with_nl = format!("{spaced_input}\n");
    let pass_ok = vm
        .save_and_test_connection("192.168.8.1", Some(&spaced_with_nl))
        .await;
    assert!(pass_ok);
    assert_eq!(
        creds.read_password("192.168.8.1").as_deref(),
        Some(spaced_input.as_str())
    );
    assert!(!vm.connection_feedback_is_error());
    assert_eq!(
        vm.connection_feedback_text().as_deref(),
        Some("密码验证通过并已保存")
    );

    // 4. clearSavedPassword supports explicit targetIP and current IP
    creds.save_password(&other_input, "192.168.0.1").unwrap();
    vm.clear_saved_password(Some(" 192.168.0.1 "));
    assert_eq!(creds.read_password("192.168.0.1"), None);
    assert_eq!(
        creds.read_password("192.168.8.1").as_deref(),
        Some(spaced_input.as_str())
    );

    vm.clear_saved_password(None);
    assert_eq!(creds.read_password("192.168.8.1"), None);
    assert_eq!(vm.connection_feedback_text(), None);
}

// ============================================================================
// 14. MiFiViewModel smooths same-cell 5G RRC-Idle drops, resets on cell change
// ============================================================================
#[tokio::test]
async fn view_model_same_cell_idle_carry_forward_and_footer() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());

    let current_json = Arc::new(Mutex::new(
        r#"{
          "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
          "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
          "Nr_bands":"1","Nr_band_widths":"40000","Nr_ca_status":"on","Nr_s_cell_bands":"78",
          "Nr_fcn":"428910","Nr_cell_id":"1234567890",
          "Nr_pci":"100","nr_rsrp":"-92","Nr_snr":"8","nr_rsrq":"-12"
        }"#
        .to_string(),
    ));
    let cj = current_json.clone();
    transport.set_handler(move |req| {
        if req.query().contains("network_information") {
            return Ok((200, cj.lock().unwrap().clone()));
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(Some(Arc::new(Vec::new)), Some(Arc::new(|_| true)));
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );

    assert_eq!(vm.footer_status_text(), "未连接到设备");
    vm.set_is_connecting(true);
    assert_eq!(vm.footer_status_text(), "正在同步…");

    // Poll 1: RRC Connected with active CA
    vm.refresh_now().await;
    assert!(vm.is_online());
    assert_eq!(vm.footer_status_text(), "");
    let s1 = vm.snapshot().unwrap();
    assert_eq!(s1.top_pill_text(), "5G SA · N1");
    assert_eq!(s1.band_summary, "N1+N78 · 40MHz");
    assert_eq!(s1.pci_text, "PCI 100");
    assert_eq!(s1.sinr, Some(8.0));
    assert_eq!(s1.rsrq, Some(-12.0));

    // Poll 2: Same cell drops into 5G RRC Idle
    *current_json.lock().unwrap() = r#"{
      "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
      "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
      "Nr_bands":"","Nr_band_widths":"","Nr_ca_status":"","Nr_s_cell_bands":"78",
      "Nr_fcn":"428910","Nr_cell_id":"1234567890",
      "Nr_pci":"","Nr_signal_strength":"-95","Nr_snr":"","nr_rsrp":"","nr_rsrq":""
    }"#
    .to_string();
    vm.refresh_now().await;
    let s2 = vm.snapshot().unwrap();
    assert_eq!(s2.top_pill_text(), "5G SA · N1");
    assert_eq!(s2.band_summary, "N1 · 40MHz");
    assert_eq!(s2.pci_text, "PCI 100");
    assert_eq!(s2.rsrp, Some(-95.0));
    assert_eq!(s2.sinr, Some(8.0));
    assert_eq!(s2.rsrq, Some(-12.0));

    // Poll 3: New N78 cell in RRC Idle -> must NOT leak old N1 cell cache
    *current_json.lock().unwrap() = r#"{
      "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
      "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
      "Nr_bands":"","Nr_band_widths":"","Nr_fcn":"627264","Nr_cell_id":"9988776655",
      "Nr_pci":"","Nr_signal_strength":"-89","Nr_snr":"","nr_rsrp":"","nr_rsrq":""
    }"#
    .to_string();
    vm.refresh_now().await;
    let s3 = vm.snapshot().unwrap();
    assert_eq!(s3.top_pill_text(), "5G SA · N78");
    assert_eq!(s3.band_summary, "N78");
    assert_eq!(s3.pci_text, "PCI —");
    assert_eq!(s3.rsrp, Some(-89.0));
    assert_eq!(s3.sinr, None);
    assert_eq!(s3.rsrq, None);
}

// ============================================================================
// 15. MiFiViewModel.switchSim immediately anchors new SIM even when !isPopoverOpen
// ============================================================================
#[tokio::test]
async fn view_model_switch_sim_anchors_ledger_when_popover_closed() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("sw"),
    )]));

    struct SwState {
        active_slot: String,
        active_iccid: String,
        current_rx: u64,
        modem_poll_ticks: usize,
    }
    let sw = Arc::new(Mutex::new(SwState {
        active_slot: "12".to_string(),
        active_iccid: "89860300000000000001".to_string(),
        current_rx: 2 * GIB,
        modem_poll_ticks: 0,
    }));
    let sw_h = sw.clone();

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("network_information") {
                let g = sw_h.lock().unwrap();
                return Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","is_support_psim":"1","is_support_esim_ct":"1","is_support_esim_cu":"1","sim_slot":"{}","sim_iccid":"{}","mc_modem_main_state":"modem_init_complete","network_type":"5G","ppp_status":"ipv4_ipv6_connected","flux_monthly_rx_bytes":{},"flux_monthly_tx_bytes":0,"flux_monthly_time":1000}}"#,
                        g.active_slot, g.active_iccid, g.current_rx
                    ),
                ));
            }
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, r#"{"LD":"LD_SW"}"#.to_string()));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"RD_SW"}"#.to_string()));
            }
            if q.contains("switch_sim_result") {
                return Ok((200, r#"{"switch_sim_result":"0"}"#.to_string()));
            }
            if q.contains("mc_modem_main_state,sim_slot") {
                let mut g = sw_h.lock().unwrap();
                g.modem_poll_ticks += 1;
                if g.modem_poll_ticks == 1 {
                    return Ok((
                        200,
                        r#"{"mc_modem_main_state":"modem_sim_undetected","sim_slot":"12"}"#
                            .to_string(),
                    ));
                }
                return Ok((
                    200,
                    format!(
                        r#"{{"mc_modem_main_state":"modem_init_complete","sim_slot":"{}"}}"#,
                        g.active_slot
                    ),
                ));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=LOGIN") {
                return Ok((200, r#"{"result":"0"}"#.to_string()));
            }
            if body.contains("goformId=SET_SIM_SLOT") {
                let mut g = sw_h.lock().unwrap();
                if body.contains("sim_slot=2") {
                    g.active_slot = "2".to_string();
                    g.active_iccid = "89860100000000000003".to_string();
                } else {
                    g.active_slot = "1".to_string();
                    g.active_iccid = "89861100000000000002".to_string();
                }
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|_| true)),
    );
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger.clone(),
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );

    vm.refresh_now().await;
    assert!(!vm.is_popover_open());
    assert_eq!(vm.snapshot().and_then(|s| s.active_sim), Some(SimCardOption::Sim2));
    assert_eq!(vm.preferred_quota_sim(), SimCardOption::Sim2);
    assert!((vm.traffic_summary(Some(SimCardOption::Sim2)).used_gb - 2.0).abs() < 0.001);

    let switched = vm.switch_sim(SimCardOption::EsimCT).await;
    assert!(switched);
    assert!(!vm.is_popover_open());
    assert_eq!(vm.switching_target_sim(), None);
    assert_eq!(
        vm.snapshot().and_then(|s| s.active_sim),
        Some(SimCardOption::EsimCT)
    );
    assert_eq!(vm.preferred_quota_sim(), SimCardOption::EsimCT);
    assert_eq!(ledger.last_active_sim(), SimCardOption::EsimCT);
    assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 0.0).abs() < 0.001);

    sw.lock().unwrap().current_rx = 3 * GIB;
    vm.refresh_now().await;
    assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 1.0).abs() < 0.001);
    assert!((vm.traffic_summary(Some(SimCardOption::Sim2)).used_gb - 2.0).abs() < 0.001);

    vm.popover_did_open();
    let vm_sw = vm.clone();
    let open_sw_task = tokio::spawn(async move { vm_sw.switch_sim(SimCardOption::EsimCU).await });
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.switching_target_sim() == Some(SimCardOption::EsimCU)
    })
    .await;
    vm.popover_did_close();
    let switched_while_closing = open_sw_task.await.unwrap();
    assert!(switched_while_closing);
    assert_eq!(
        vm.snapshot().and_then(|s| s.active_sim),
        Some(SimCardOption::EsimCU)
    );
    assert_eq!(ledger.last_active_sim(), SimCardOption::EsimCU);
    assert!((vm.traffic_summary(Some(SimCardOption::EsimCU)).used_gb - 0.0).abs() < 0.001);
}

// ============================================================================
// 16. Factory default 192.168.0.1 gateway, auto-discovery, non-ZTE rejection & manual pin
// ============================================================================
#[tokio::test]
async fn gateway_default_and_auto_discovery() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let router_box = RouterListBox::new(&["192.168.31.1"]);

    transport.set_handler(|req| {
        let host = req.host();
        let q = req.query();
        if host == "192.168.31.1" {
            return Ok((200, r#"{"model_name":"AX3000"}"#.to_string()));
        }
        if host == "192.168.8.1" {
            if req.method == "GET" {
                if q.contains("cmd=LD") {
                    return Ok((200, r#"{"LD":"LD1"}"#.to_string()));
                }
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected"}"#.to_string(),
                ));
            }
            return Ok((200, r#"{"result":"0"}"#.to_string()));
        }
        Err(RouterTransportError::CannotConnect)
    });

    let rb1 = router_box.clone();
    let rb2 = router_box.clone();
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(move || rb1.get())),
        Some(Arc::new(move |ip| rb2.get().iter().any(|x| x == ip))),
    );
    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );
    vm.start_monitoring();

    assert_eq!(vm.gateway_ip(), "192.168.0.1");
    assert!(!vm.is_on_target_network());

    vm.refresh_now().await;
    assert!(!vm.is_online());
    assert_eq!(vm.gateway_ip(), "192.168.0.1");

    router_box.set(&["192.168.8.1"]);
    vm.refresh_now().await;
    assert!(vm.is_online());
    assert_eq!(vm.gateway_ip(), "192.168.8.1");
    assert_eq!(
        prefs.get_string(pref_keys::GATEWAY_IP).as_deref(),
        Some("192.168.8.1")
    );

    let dummy_gw_tok = mock_input("gw8");
    let pwd_ok = vm
        .save_and_test_connection("192.168.8.1", Some(&dummy_gw_tok))
        .await;
    assert!(pwd_ok);
    assert!(!prefs
        .get_bool(pref_keys::GATEWAY_MANUALLY_PINNED)
        .unwrap_or(false));

    let pin_fail = vm.save_and_test_connection("192.168.0.1", None).await;
    assert!(!pin_fail);
    assert_eq!(vm.gateway_ip(), "192.168.0.1");
    assert!(!vm.is_online());
    assert_eq!(vm.snapshot(), None);
    assert_eq!(
        prefs.get_bool(pref_keys::GATEWAY_MANUALLY_PINNED),
        Some(true)
    );
    vm.refresh_now().await;
    assert_eq!(vm.gateway_ip(), "192.168.0.1");
}

// ============================================================================
// 17. Launch at Login and Auto-Hide toggles work independently across all 4 combinations
// ============================================================================
#[tokio::test]
async fn independent_launch_at_login_and_auto_hide_toggles() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    );
    let login_items = Arc::new(InMemoryLoginItemController::new(
        LoginItemStatus::Enabled,
        false,
    ));
    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());

    // 1. (ON, OFF)
    let vm_login_only = MiFiViewModel::new(
        prefs.clone(),
        creds.clone(),
        client.clone(),
        ledger.clone(),
        MiFiViewModelOptions {
            route_monitor: monitor.clone(),
            login_items: login_items.clone(),
            ..Default::default()
        },
    );
    assert!(vm_login_only.launch_at_login());
    assert!(!vm_login_only.auto_hide_when_disconnected());

    // 2. (OFF, ON)
    prefs.set_bool(pref_keys::AUTO_HIDE, true);
    login_items.set_status(LoginItemStatus::NotRegistered);
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            login_items: login_items.clone(),
            ..Default::default()
        },
    );
    assert!(!vm.launch_at_login());
    assert!(vm.auto_hide_when_disconnected());

    vm.set_auto_hide(false);
    assert!(!vm.auto_hide_when_disconnected());
    assert!(!vm.launch_at_login());

    vm.set_auto_hide(true);
    assert!(vm.auto_hide_when_disconnected());
    assert!(!vm.launch_at_login());

    // 3. Translocated & requiresApproval only affect launchAtLogin
    login_items.set_simulated_translocated(true);
    let rev0 = vm.launch_at_login_sync_revision();
    assert!(!vm.set_launch_at_login(true));
    assert!(!vm.launch_at_login());
    assert!(vm.auto_hide_when_disconnected());
    assert_eq!(vm.launch_at_login_sync_revision(), rev0 + 1);
    login_items.set_simulated_translocated(false);

    login_items.set_post_register_status(LoginItemStatus::RequiresApproval);
    assert!(!vm.set_launch_at_login(true));
    assert!(!vm.launch_at_login());
    assert!(vm.needs_login_item_approval());
    assert!(vm.auto_hide_when_disconnected());
    assert_eq!(vm.launch_at_login_sync_revision(), rev0 + 2);

    // 4. (ON, ON) -> turning OFF launchAtLogin keeps autoHide intact
    login_items.set_status(LoginItemStatus::NotRegistered);
    login_items.set_post_register_status(LoginItemStatus::Enabled);
    assert!(vm.set_launch_at_login(true));
    assert!(vm.launch_at_login());
    assert!(vm.auto_hide_when_disconnected());
    assert!(!vm.needs_login_item_approval());

    assert!(vm.set_launch_at_login(false));
    assert!(!vm.launch_at_login());
    assert!(vm.auto_hide_when_disconnected());

    assert!(vm.set_launch_at_login(true));
    login_items.set_status(LoginItemStatus::NotRegistered);
    vm.sync_launch_at_login_from_system();
    assert!(!vm.launch_at_login());
    assert!(vm.auto_hide_when_disconnected());
    assert_eq!(prefs.get_bool(pref_keys::AUTO_HIDE), Some(true));

    // 5. dismissLoginItemApprovalBanner clears warning and unregisters
    login_items.set_post_register_status(LoginItemStatus::RequiresApproval);
    assert!(!vm.set_launch_at_login(true));
    assert!(vm.needs_login_item_approval());
    assert_eq!(login_items.status(), LoginItemStatus::RequiresApproval);
    vm.dismiss_login_item_approval_banner();
    assert!(!vm.needs_login_item_approval());
    assert_eq!(login_items.status(), LoginItemStatus::NotRegistered);

    // 6. Error code 12 self-heals via unregister() + register()
    login_items.set_status(LoginItemStatus::NotRegistered);
    login_items.set_post_register_status(LoginItemStatus::NotRegistered);
    login_items.set_register_error(Some(LoginItemError::new(12, "already registered")));
    login_items.set_clear_error_on_unregister(true);
    assert!(vm.set_launch_at_login(true));
    assert!(vm.launch_at_login());
    assert_eq!(login_items.status(), LoginItemStatus::Enabled);
}

// ============================================================================
// 18. shouldShowStatusItem grace period, warm bootstrap & spurious route filtering
// ============================================================================
#[tokio::test]
async fn status_item_visibility_grace_and_spurious_route_filtering() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let router_box = RouterListBox::new(&["192.168.0.1"]);
    let fail_overview = Arc::new(Mutex::new(false));
    let fo = fail_overview.clone();

    transport.set_handler(move |req| {
        if *fo.lock().unwrap() {
            return Err(RouterTransportError::CannotConnect);
        }
        if req.query().contains("network_information") {
            return Ok((
                200,
                r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected","Nr_bands":"78","Nr_band_widths":"100000","Nr_fcn":"627264","Nr_cell_id":"100","Nr_pci":"88","nr_rsrp":"-85","Nr_snr":"18"}"#.to_string(),
            ));
        }
        Ok((200, "{}".to_string()))
    });

    let rb1 = router_box.clone();
    let rb2 = router_box.clone();
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(move || rb1.get())),
        Some(Arc::new(move |ip| rb2.get().iter().any(|x| x == ip))),
    );
    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor.clone(),
            ..Default::default()
        },
    );
    vm.start_monitoring();

    vm.refresh_now().await;
    assert!(vm.is_online());
    assert!(!vm.has_poll_failed_in_current_epoch());

    // Spurious callback with identical router list & reachability is ignored
    monitor.trigger_network_change();
    tokio::time::sleep(Duration::from_millis(20)).await;
    assert!(vm.is_online());
    assert!(vm.is_on_target_network());

    // Disconnecting while popover open keeps isOnline until popover closes
    vm.popover_did_open();
    tokio::time::sleep(Duration::from_millis(15)).await;
    assert!(vm.is_online());
    router_box.set(&[]);
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        !vm.is_on_target_network()
    })
    .await;
    assert!(vm.is_online());
    vm.popover_did_close();
    assert!(!vm.is_online());

    router_box.set(&["192.168.0.1"]);
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.is_on_target_network()
    })
    .await;
    vm.refresh_now().await;
    assert!(vm.is_online());

    // Auto-hide 10s grace period on disconnect, cancelled when toggled OFF
    vm.set_auto_hide(true);
    assert!(vm.should_show_status_item());

    router_box.set(&["192.168.31.1"]);
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        !vm.is_on_target_network()
    })
    .await;
    assert!(!vm.is_on_target_network());
    assert!(vm.should_show_status_item());

    vm.set_auto_hide(false);
    vm.set_auto_hide(true);
    assert!(!vm.should_show_status_item());

    // Reconnect with failing poll clears isInitialBootstrapPending after 1st failed poll
    router_box.set(&["192.168.0.1"]);
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.is_on_target_network()
    })
    .await;
    assert!(vm.should_show_status_item());
    assert!(!vm.has_poll_failed_in_current_epoch());

    *fail_overview.lock().unwrap() = true;
    vm.popover_did_open();
    assert!(vm.is_initial_bootstrap_pending());
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        !vm.is_initial_bootstrap_pending() && vm.has_poll_failed_in_current_epoch()
    })
    .await;
    assert!(!vm.is_initial_bootstrap_pending());
    assert!(vm.has_poll_failed_in_current_epoch());

    vm.refresh_now().await;
    assert!(!vm.is_initial_bootstrap_pending());
    vm.popover_did_close();
}

// ============================================================================
// 19. Non-B28 MU3356 firmware (e.g. B22 eSIM-only unit) works out of the box
// ============================================================================
#[tokio::test]
async fn non_baseline_firmware_works_out_of_the_box() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("b22"),
    )]));
    let wa = "F50ProV1.0.0B22";
    let cr = "MU3356V1.0.0B22";
    let rd = "RD_B22_NONCE";
    let expected_ad = ZteCrypto::write_ad_signature(wa, cr, rd);

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("network_information") {
                return Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"{wa}","cr_version":"{cr}","is_support_psim":"0","is_support_esim_ct":"1","is_support_esim_cu":"1","sim_slot":"1","network_type":"5G","ppp_status":"ipv4_ipv6_connected"}}"#
                    ),
                ));
            }
            if q.contains("model_name") {
                return Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"{wa}","cr_version":"{cr}","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}}"#
                    ),
                ));
            }
            if q.contains("cmd=RD") {
                return Ok((200, format!(r#"{{"RD":"{rd}"}}"#)));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=EDIT_HOSTNAME") && body.contains(&format!("AD={expected_ad}"))
            {
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
            return Ok((200, r#"{"result":"failure"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|_| true)),
    );
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );

    assert_eq!(vm.last_offline_traffic_hint(), "");

    vm.refresh_now().await;
    assert!(vm.is_online());
    assert!(!vm.is_write_locked());
    assert_eq!(
        vm.supported_cards(),
        vec![SimCardOption::EsimCT, SimCardOption::EsimCU]
    );
    assert_eq!(vm.preferred_quota_sim(), SimCardOption::EsimCT);
    assert_eq!(vm.traffic_summary(None).card_label, "电信 eSIM");
    assert_eq!(vm.last_offline_traffic_hint(), "");

    vm.calibrate_local_usage(SimCardOption::EsimCU, 3.25);
    assert_eq!(
        vm.traffic_summary(Some(SimCardOption::EsimCU))
            .cycle_used_label(),
        "本月已用"
    );
    assert_eq!(
        vm.toast_text().as_deref(),
        Some("已将 联通 eSIM 本月已用校准为 3.25 GB")
    );
    assert_eq!(
        vm.last_offline_traffic_hint(),
        "上次本地记录：本月已用 3.25 GB（联通 eSIM）"
    );

    vm.save_local_quota(SimCardOption::EsimCU, 100.0, 15);
    vm.calibrate_local_usage(SimCardOption::EsimCU, 5.50);
    assert_eq!(
        vm.traffic_summary(Some(SimCardOption::EsimCU))
            .cycle_used_label(),
        "本账期已用"
    );
    assert_eq!(
        vm.toast_text().as_deref(),
        Some("已将 联通 eSIM 本账期已用校准为 5.50 GB")
    );
    assert_eq!(
        vm.last_offline_traffic_hint(),
        "上次本地记录：本账期已用 5.50 GB（联通 eSIM）"
    );

    let dev = ConnectedDevice::new(
        "02:00:5e:10:00:08",
        "02:00:5E:10:00:08",
        "02:00:5e:10:00:08",
        "iPad",
        "192.168.0.22",
        false,
    );
    assert!(vm.rename_device(&dev, "My iPad").await);
    assert_eq!(vm.toast_text().as_deref(), Some("已重命名为「My iPad」"));
}

// ============================================================================
// 20. Closing popover mid-poll cancels request cleanly without poisoning isOnline
// ============================================================================
#[tokio::test]
async fn closing_popover_mid_poll_preserves_online_status_item_state() {
    #[derive(Clone, Default)]
    struct SlowOnSecondOverviewTransport {
        state: Arc<Mutex<(usize, bool)>>,
    }

    impl SlowOnSecondOverviewTransport {
        fn read_overview_calls(&self) -> usize {
            self.state.lock().unwrap().0
        }
        fn did_cancel_second_overview(&self) -> bool {
            self.state.lock().unwrap().1
        }
    }

    #[async_trait]
    impl RouterHttpTransport for SlowOnSecondOverviewTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            if q.contains("model_name") && q.contains("multi_data=1") {
                let call_num = {
                    let mut g = self.state.lock().unwrap();
                    g.0 += 1;
                    g.0
                };
                if call_num >= 2 {
                    struct DropCancelDetector {
                        state: Arc<Mutex<(usize, bool)>>,
                        completed: bool,
                    }
                    impl Drop for DropCancelDetector {
                        fn drop(&mut self) {
                            if !self.completed {
                                self.state.lock().unwrap().1 = true;
                            }
                        }
                    }
                    let mut guard = DropCancelDetector {
                        state: self.state.clone(),
                        completed: false,
                    };
                    tokio::time::sleep(Duration::from_secs(5)).await;
                    guard.completed = true;
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU3356","network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4","Nr_bands":"1","mc_modem_main_state":"modem_init_complete"}"#,
                ));
            }
            Ok(RouterHttpResponse::ok_json("{}"))
        }

        fn reset_cookies(&self) {}
    }

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    prefs.set_string(pref_keys::GATEWAY_IP, "192.168.8.1");
    let transport = SlowOnSecondOverviewTransport::default();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(Arc::new(transport.clone()), creds.clone(), 5_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.8.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.8.1")),
    );
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );
    vm.start_monitoring();

    vm.refresh_now().await;
    assert!(vm.is_online());
    assert!(!vm.has_poll_failed_in_current_epoch());

    vm.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        transport.read_overview_calls() >= 2
    })
    .await;
    vm.popover_did_close();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        transport.did_cancel_second_overview()
    })
    .await;
    tokio::task::yield_now().await;

    assert!(vm.is_online());
    assert!(!vm.has_poll_failed_in_current_epoch());
    assert!(vm.is_on_target_network());
}

fn decode_percent(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex_str) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex_str, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn extract_form_param(body: &str, key: &str) -> Option<String> {
    let prefix = format!("{key}=");
    for pair in body.split('&') {
        if let Some(val) = pair.strip_prefix(&prefix) {
            return Some(decode_percent(val));
        }
    }
    None
}

// ============================================================================
// 21. Batch SMS cleanup selects oldest 20 non-unread messages & marks all read
// ============================================================================
#[tokio::test]
async fn batch_sms_cleanup_oldest_20_and_all_read() {
    type DeletedState = (String, String, HashSet<String>, HashSet<String>);

    #[derive(Clone, Default)]
    struct DeletedMsgIdCapture {
        inner: Arc<Mutex<DeletedState>>,
    }

    impl DeletedMsgIdCapture {
        fn record(&self, raw_msg_id: &str) {
            let mut g = self.inner.lock().unwrap();
            g.0 = raw_msg_id.to_string();
            for id in raw_msg_id.split(';').filter(|s| !s.is_empty()) {
                g.2.insert(id.to_string());
            }
        }
        fn record_marked_read(&self, raw_msg_id: &str) {
            let mut g = self.inner.lock().unwrap();
            g.1 = raw_msg_id.to_string();
            for id in raw_msg_id.split(';').filter(|s| !s.is_empty()) {
                g.3.insert(id.to_string());
            }
        }
        fn last_msg_id(&self) -> String {
            self.inner.lock().unwrap().0.clone()
        }
        fn last_marked_read_msg_id(&self) -> String {
            self.inner.lock().unwrap().1.clone()
        }
        fn is_deleted(&self, id: &str) -> bool {
            self.inner.lock().unwrap().2.contains(id)
        }
        fn is_marked_read(&self, id: &str) -> bool {
            self.inner.lock().unwrap().3.contains(id)
        }
        fn deleted_count(&self) -> usize {
            self.inner.lock().unwrap().2.len()
        }
    }

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    prefs.set_string(pref_keys::GATEWAY_IP, "192.168.8.1");
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.8.1",
        mock_input("sms_batch"),
    )]));
    let wa = "F50ProV1.0.0B28";
    let cr = "MU3356V1.0.0B28";
    let rd = "a1b2c3d4";
    let expected_ad = ZteCrypto::write_ad_signature(wa, cr, rd);

    let capture = DeletedMsgIdCapture::default();
    let cap_h = capture.clone();
    let transport = MockTransport::new();

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("loginfo") {
                return Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"{wa}","cr_version":"{cr}","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}}"#
                    ),
                ));
            }
            if q.contains("model_name") && q.contains("multi_data=1") {
                return Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"{wa}","cr_version":"{cr}","network_type":"5G","ppp_status":"ipv4_connected","sms_unread_num":2,"mc_modem_main_state":"modem_init_complete"}}"#
                    ),
                ));
            }
            if q.contains("cmd=sms_data_total") {
                let mut entries = Vec::new();
                for id in 1..=27 {
                    let id_s = id.to_string();
                    if cap_h.is_deleted(&id_s) {
                        continue;
                    }
                    let is_init_unread = id == 3 || id == 27;
                    let tag = if is_init_unread && !cap_h.is_marked_read(&id_s) {
                        1
                    } else if id % 5 == 0 {
                        2
                    } else {
                        0
                    };
                    let hex_body = SmsComposerHelper::encode_unicode_hex(&format!("Msg-{id}"));
                    entries.push(format!(
                        r#"{{"id":"{id}","number":"10001","content":"{hex_body}","date":"26,12,01,12,00,00,+32","tag":"{tag}"}}"#
                    ));
                }
                return Ok((200, format!(r#"{{"messages":[{}]}}"#, entries.join(","))));
            }
            if q.contains("cmd=sms_capacity_info") {
                let rem = 27usize.saturating_sub(cap_h.deleted_count());
                return Ok((
                    200,
                    format!(
                        r#"{{"sms_nv_total":150,"sms_nv_rev_total":{rem},"sms_nv_send_total":0,"sms_nv_draftbox_total":0}}"#
                    ),
                ));
            }
            if q.contains("cmd=RD") {
                return Ok((200, format!(r#"{{"RD":"{rd}"}}"#)));
            }
            if q.contains("cmd=sms_cmd_status_info") {
                return Ok((200, r#"{"sms_cmd_status_result":"3"}"#.to_string()));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=DELETE_SMS") && body.contains(&format!("AD={expected_ad}"))
            {
                if let Some(msg_id) = extract_form_param(&body, "msg_id") {
                    cap_h.record(&msg_id);
                    return Ok((200, r#"{"result":"success"}"#.to_string()));
                }
            }
            if body.contains("goformId=SET_MSG_READ")
                && body.contains(&format!("AD={expected_ad}"))
                && body.contains("tag=0")
            {
                if let Some(msg_id) = extract_form_param(&body, "msg_id") {
                    cap_h.record_marked_read(&msg_id);
                    return Ok((200, r#"{"result":"success"}"#.to_string()));
                }
            }
            return Ok((200, r#"{"result":"failure"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 1_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.8.1".to_string()])),
        Some(Arc::new(|_| true)),
    );
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            ..Default::default()
        },
    );

    vm.refresh_now().await;
    assert_eq!(vm.sms_items().len(), 27);
    assert_eq!(vm.sms_used_count(), 27);
    assert_eq!(vm.sms_total_capacity(), 150);
    assert_eq!(vm.non_unread_sms_items().len(), 25);

    let oldest20 = vm.oldest_non_unread_sms_items(20);
    assert_eq!(oldest20.len(), 20);
    assert!(!oldest20.iter().any(|s| s.id == "3" || s.id == "27"));
    assert!(oldest20.iter().any(|s| s.id == "1"));
    assert!(oldest20.iter().any(|s| s.id == "21"));
    assert!(!oldest20.iter().any(|s| s.id == "22"));

    assert!(vm.delete_sms_batch(&oldest20).await);
    assert!(capture.last_msg_id().ends_with(';'));
    assert_eq!(vm.sms_items().len(), 7);
    assert_eq!(vm.sms_used_count(), 7);
    let mut rem_unread_ids: Vec<String> = vm
        .sms_items()
        .into_iter()
        .filter(|s| s.tag == SmsTag::Unread)
        .map(|s| s.id)
        .collect();
    rem_unread_ids.sort();
    assert_eq!(rem_unread_ids, vec!["27".to_string(), "3".to_string()]);

    let unread_only = vm.unread_sms_items();
    assert_eq!(unread_only.len(), 2);
    assert!(vm.delete_sms_batch(&unread_only).await);
    assert_eq!(vm.sms_items().len(), 7);

    assert!(vm.mark_all_sms_read().await);
    assert_eq!(capture.last_marked_read_msg_id(), "27;3;");
    assert!(vm.unread_sms_items().is_empty());
    assert_eq!(vm.snapshot().map(|s| s.unread_sms_count), Some(0));

    assert_eq!(TelemetryParser::parse_sms_capacity(b"{}"), None);
    assert_eq!(
        TelemetryParser::parse_sms_capacity(br#"{"sms_nv_total":"","sms_nv_rev_total":""}"#),
        None
    );
    assert_eq!(
        TelemetryParser::parse_sms_capacity(
            br#"{"sms_nv_total":"0","sms_nv_rev_total":"0","sms_nv_send_total":"0"}"#
        ),
        Some((0, 150))
    );

    vm.save_local_quota(SimCardOption::Sim1, 12.25, 1);
    assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).quota_gb - 12.3).abs() < 0.0001);
}

// ============================================================================
// 22. SemanticVersion normalizes v-prefix and trailing zeros while rejecting prereleases
// ============================================================================
#[test]
fn semantic_version_comparison_and_prerelease_rejection() {
    assert_eq!(
        SemanticVersion::parse("v1.0.1"),
        SemanticVersion::parse("1.0.1")
    );
    assert_eq!(
        SemanticVersion::parse("1.1"),
        SemanticVersion::parse("1.1.0")
    );
    assert!(SemanticVersion::parse("1.0.2").unwrap() > SemanticVersion::parse("1.0.1").unwrap());
    assert!(SemanticVersion::parse("1.1.0").unwrap() > SemanticVersion::parse("1.0.9").unwrap());
    assert!(SemanticVersion::parse("2.0.0").unwrap() > SemanticVersion::parse("1.99.99").unwrap());
    assert_eq!(SemanticVersion::parse("v1.1.0-beta.1"), None);
    assert_eq!(SemanticVersion::parse("1.0.0+build2"), None);
    assert_eq!(SemanticVersion::parse(""), None);
    assert_eq!(SemanticVersion::parse("1..0"), None);
}

// ============================================================================
// 23. AppUpdater multi-source fallback, SHA-256 mismatch rejection, read-only & write-lock guard
// ============================================================================
#[tokio::test]
async fn app_updater_fallback_checksum_and_write_lock() {
    type MockGetFn = Arc<dyn Fn(&str) -> Result<(u16, Vec<u8>), AppUpdateError> + Send + Sync>;
    type MockDlFn = Arc<dyn Fn(&str, &Path) -> Result<u16, AppUpdateError> + Send + Sync>;

    #[derive(Clone, Default)]
    struct MockUpdaterTransport {
        get_handler: Arc<Mutex<Option<MockGetFn>>>,
        dl_handler: Arc<Mutex<Option<MockDlFn>>>,
    }

    impl MockUpdaterTransport {
        fn set_get<F>(&self, f: F)
        where
            F: Fn(&str) -> Result<(u16, Vec<u8>), AppUpdateError> + Send + Sync + 'static,
        {
            *self.get_handler.lock().unwrap() = Some(Arc::new(f));
        }

        fn set_download<F>(&self, f: F)
        where
            F: Fn(&str, &Path) -> Result<u16, AppUpdateError> + Send + Sync + 'static,
        {
            *self.dl_handler.lock().unwrap() = Some(Arc::new(f));
        }
    }

    #[async_trait]
    impl UpdaterHttpTransport for MockUpdaterTransport {
        async fn get_data(
            &self,
            url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            let h = self
                .get_handler
                .lock()
                .unwrap()
                .clone()
                .ok_or_else(|| AppUpdateError::NetworkFailed("unconfigured".to_string()))?;
            let (status_code, body) = h(url)?;
            Ok(UpdaterHttpResponse { status_code, body })
        }

        async fn download_file(
            &self,
            url: &str,
            destination_path: &Path,
            on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            let h = self
                .dl_handler
                .lock()
                .unwrap()
                .clone()
                .ok_or_else(|| AppUpdateError::NetworkFailed("unconfigured".to_string()))?;
            on_progress(0.5);
            let code = h(url, destination_path)?;
            on_progress(1.0);
            Ok(code)
        }
    }

    #[derive(Clone)]
    struct MockUpdateEnv {
        version: String,
        writable: Arc<Mutex<bool>>,
        launched_dirs: Arc<Mutex<Vec<PathBuf>>>,
        terminate_count: Arc<Mutex<usize>>,
    }

    impl MockUpdateEnv {
        fn new(version: &str) -> Self {
            Self {
                version: version.to_string(),
                writable: Arc::new(Mutex::new(true)),
                launched_dirs: Arc::new(Mutex::new(Vec::new())),
                terminate_count: Arc::new(Mutex::new(0)),
            }
        }
    }

    impl UpdateEnvironmentProviding for MockUpdateEnv {
        fn current_version(&self) -> &str {
            &self.version
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("C:/Users/User/AppData/Local/Programs/MiFiBar/MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            *self.writable.lock().unwrap()
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _staged_installer_path: &Path,
            _target_install_path: &Path,
            staging_directory: &Path,
        ) -> Result<(), AppUpdateError> {
            self.launched_dirs
                .lock()
                .unwrap()
                .push(staging_directory.to_path_buf());
            let _ = std::fs::remove_dir_all(staging_directory);
            Ok(())
        }
        fn terminate_current_app(&self) {
            *self.terminate_count.lock().unwrap() += 1;
        }
    }

    let valid_exe_bytes = b"MZ-MIFIBAR-FAKE-WINDOWS-X64-SETUP-V102".to_vec();
    let valid_sha_hex = ZteCrypto::sha256_lower_hex_bytes(&valid_exe_bytes);
    let wrong_sha_hex = "a".repeat(64);

    let upd_transport = MockUpdaterTransport::default();
    let env = MockUpdateEnv::new("1.0.1");
    let primary_gh = Arc::new(GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    ));
    let backup_mirror = Arc::new(StaticManifestUpdateSource::new(
        "BackupMirror",
        "https://mirror.example.com/mifibar/latest-windows.json",
        None,
    ));

    // 1. Same version returns UpToDate("1.0.1")
    let valid_len = valid_exe_bytes.len();
    let valid_sha_c1 = valid_sha_hex.clone();
    upd_transport.set_get(move |url| {
        if url.contains("api.github.com") {
            let json = format!(
                r#"{{
                  "tag_name": "v1.0.1",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.1",
                  "body": "Notes",
                  "assets": [{{
                    "name": "MiFiBar-Windows-x64-setup.exe",
                    "size": {valid_len},
                    "digest": "sha256:{valid_sha_c1}",
                    "browser_download_url": "https://github.com/xxooioo/MiFiBar/releases/download/v1.0.1/MiFiBar-Windows-x64-setup.exe"
                  }}]
                }}"#
            );
            return Ok((200, json.into_bytes()));
        }
        Err(AppUpdateError::NetworkFailed("unreachable".to_string()))
    });

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let updater = AppUpdater::new(
        vec![primary_gh, backup_mirror],
        Some(Arc::new(upd_transport.clone())),
        Arc::new(WindowsPePackageVerifier),
        Arc::new(env.clone()),
    );
    let vm = MiFiViewModel::new(
        prefs.clone(),
        Arc::new(InMemoryCredentialStore::new()),
        RouterClient::new(
            Arc::new(MockTransport::new()),
            Arc::new(InMemoryCredentialStore::new()),
            5_000_000,
        ),
        TrafficLedgerStore::with_defaults(prefs),
        MiFiViewModelOptions {
            app_updater: updater,
            ..Default::default()
        },
    );

    vm.check_for_updates().await;
    assert_eq!(
        vm.update_state(),
        AppUpdateState::UpToDate {
            checked_version: "1.0.1".to_string()
        }
    );

    // 2. Primary GitHub fails -> falls back to BackupMirror and finds v1.0.2
    let wrong_sha_c = wrong_sha_hex.clone();
    upd_transport.set_get(move |url| {
        if url.contains("api.github.com") {
            return Err(AppUpdateError::NetworkFailed("GitHub timeout".to_string()));
        }
        let manifest = format!(
            r#"{{
              "tag_name": "v1.0.2",
              "release_notes": "1. 新增应用内一键更新\nFull Changelog: https://example.com",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
              "zip_url": "https://mirror.example.com/mifibar/MiFiBar-Windows-x64-setup.exe",
              "sha256": "{wrong_sha_c}",
              "size": {valid_len}
            }}"#
        );
        Ok((200, manifest.into_bytes()))
    });

    vm.check_for_updates().await;
    let bad_hash_rel = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected Available(v1.0.2), got {other:?}"),
    };
    assert_eq!(bad_hash_rel.version, "1.0.2");
    assert!(!bad_hash_rel.release_notes.contains("Full Changelog"));

    // 3. isWriteBusy blocks installation without losing Available state
    vm.set_is_write_busy(true);
    vm.install_available_update().await;
    assert_eq!(vm.update_state(), AppUpdateState::Available(bad_hash_rel));
    assert!(vm.toast_text().unwrap_or_default().contains("正在执行"));
    vm.set_is_write_busy(false);

    // 4. Non-writable location degrades cleanly with fallbackRelease intact
    *env.writable.lock().unwrap() = false;
    vm.install_available_update().await;
    match vm.update_state() {
        AppUpdateState::Failed {
            fallback_release: Some(fb),
            ..
        } => assert_eq!(fb.version, "1.0.2"),
        other => panic!("expected Failed on non-writable, got {other:?}"),
    }
    *env.writable.lock().unwrap() = true;

    // 5. SHA-256 mismatch strictly aborts before installer launch / terminate
    let dl_bytes = valid_exe_bytes.clone();
    upd_transport.set_download(move |_, dest| {
        std::fs::write(dest, &dl_bytes).unwrap();
        Ok(200)
    });
    vm.install_available_update().await;
    match vm.update_state() {
        AppUpdateState::Failed {
            message,
            fallback_release: Some(fb),
        } => {
            assert!(message.contains("SHA-256"));
            assert_eq!(fb.version, "1.0.2");
        }
        other => panic!("expected SHA-256 mismatch failure, got {other:?}"),
    }
    assert!(env.launched_dirs.lock().unwrap().is_empty());
    assert_eq!(*env.terminate_count.lock().unwrap(), 0);

    // 6. Primary GitHub check succeeds, objects.githubusercontent.com download fails -> lazily falls back to BackupMirror!
    let valid_sha_c2 = valid_sha_hex.clone();
    upd_transport.set_get(move |url| {
        if url.contains("api.github.com") {
            let json = format!(
                r#"{{
                  "tag_name": "v1.0.2",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
                  "body": "Update notes",
                  "assets": [
                    {{
                      "name": "MiFiBar-macOS-universal.dmg",
                      "size": 2400000,
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-macOS-universal.dmg"
                    }},
                    {{
                      "name": "MiFiBar-Windows-x64-setup.exe",
                      "size": {valid_len},
                      "digest": "sha256:{valid_sha_c2}",
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-Windows-x64-setup.exe"
                    }},
                    {{
                      "name": "MiFiBar-Windows-x64-setup.exe.sha256",
                      "size": 102,
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-Windows-x64-setup.exe.sha256"
                    }}
                  ]
                }}"#
            );
            return Ok((200, json.into_bytes()));
        }
        let manifest = format!(
            r#"{{
              "tag_name": "v1.0.2",
              "release_notes": "Update notes",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
              "exe_url": "https://mirror.example.com/mifibar/MiFiBar-Windows-x64-setup.exe",
              "sha256": "{valid_sha_c2}",
              "size": {valid_len}
            }}"#
        );
        Ok((200, manifest.into_bytes()))
    });
    let dl_bytes2 = valid_exe_bytes.clone();
    upd_transport.set_download(move |url, dest| {
        if url.contains("objects.githubusercontent.com") {
            return Err(AppUpdateError::NetworkFailed("CDN blocked".to_string()));
        }
        std::fs::write(dest, &dl_bytes2).unwrap();
        Ok(200)
    });

    vm.check_for_updates().await;
    vm.install_available_update().await;
    assert_eq!(env.launched_dirs.lock().unwrap().len(), 1);
    assert_eq!(*env.terminate_count.lock().unwrap(), 1);
}

// ============================================================================
// 24. Auto-check updates defaults to OFF, checks once on launch + every 24h, lights badge
// ============================================================================
#[tokio::test]
async fn auto_check_updates_launch_and_24_hour_throttle_silent_failure_and_badge_promotion() {
    #[derive(Clone)]
    enum FeedMode {
        Offline,
        UpToDate,
        Available(String),
    }

    #[derive(Clone)]
    struct CountingFeedTransport {
        state: Arc<Mutex<(usize, FeedMode)>>,
    }

    impl CountingFeedTransport {
        fn new() -> Self {
            Self {
                state: Arc::new(Mutex::new((0, FeedMode::Offline))),
            }
        }
        fn request_count(&self) -> usize {
            self.state.lock().unwrap().0
        }
        fn set_mode(&self, m: FeedMode) {
            self.state.lock().unwrap().1 = m;
        }
    }

    #[async_trait]
    impl UpdaterHttpTransport for CountingFeedTransport {
        async fn get_data(
            &self,
            _url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            let mode = {
                let mut g = self.state.lock().unwrap();
                g.0 += 1;
                g.1.clone()
            };
            let sha = "b".repeat(64);
            match mode {
                FeedMode::Offline => Err(AppUpdateError::NetworkFailed("offline".to_string())),
                FeedMode::UpToDate => Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: format!(
                        r#"{{"tag_name":"v1.0.3","release_notes":"","html_url":"https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.0.3","exe_url":"https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe","sha256":"{sha}","size":100}}"#
                    )
                    .into_bytes(),
                }),
                FeedMode::Available(tag) => Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: format!(
                        r#"{{"tag_name":"{tag}","release_notes":"New release","html_url":"https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/{tag}","exe_url":"https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe","sha256":"{sha}","size":100}}"#
                    )
                    .into_bytes(),
                }),
            }
        }

        async fn download_file(
            &self,
            _url: &str,
            _destination_path: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            Err(AppUpdateError::NetworkFailed("unused".to_string()))
        }
    }

    struct FixedEnv;
    impl UpdateEnvironmentProviding for FixedEnv {
        fn current_version(&self) -> &str {
            "1.0.3"
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("D:/ReadOnly/MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            false
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _s: &Path,
            _t: &Path,
            _d: &Path,
        ) -> Result<(), AppUpdateError> {
            Ok(())
        }
        fn terminate_current_app(&self) {}
    }

    #[derive(Clone)]
    struct ClockBox(Arc<Mutex<SystemTime>>);
    impl ClockBox {
        fn new(start: SystemTime) -> Self {
            Self(Arc::new(Mutex::new(start)))
        }
        fn get(&self) -> SystemTime {
            *self.0.lock().unwrap()
        }
        fn advance(&self, secs: u64) {
            let mut g = self.0.lock().unwrap();
            *g += Duration::from_secs(secs);
        }
    }

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let clock = ClockBox::new(UNIX_EPOCH + Duration::from_secs(1_800_000_000));
    let feed = CountingFeedTransport::new();
    let source: Arc<dyn UpdateFeedSource> = Arc::new(StaticManifestUpdateSource::new(
        "CNB",
        AppUpdater::CNB_MANIFEST_URL,
        None,
    ));
    let updater = AppUpdater::new(
        vec![source.clone()],
        Some(Arc::new(feed.clone())),
        Arc::new(WindowsPePackageVerifier),
        Arc::new(FixedEnv),
    );
    let c1 = clock.clone();
    let vm = MiFiViewModel::new(
        prefs.clone(),
        Arc::new(InMemoryCredentialStore::new()),
        RouterClient::new(
            Arc::new(MockTransport::new()),
            Arc::new(InMemoryCredentialStore::new()),
            5_000_000,
        ),
        TrafficLedgerStore::with_defaults(prefs.clone()),
        MiFiViewModelOptions {
            app_updater: updater,
            now_provider: Arc::new(move || c1.get()),
            ..Default::default()
        },
    );

    // 1. Default OFF: 0 update requests
    assert!(!vm.auto_check_updates());
    assert!(!vm.has_available_update_badge());
    vm.popover_did_open();
    tokio::time::sleep(Duration::from_millis(25)).await;
    vm.popover_did_close();
    assert_eq!(feed.request_count(), 0);

    // 2. Flipping ON while offline fails silently
    feed.set_mode(FeedMode::Offline);
    vm.set_auto_check_updates(true);
    assert!(vm.auto_check_updates());
    assert_eq!(prefs.get_bool(pref_keys::AUTO_CHECK_UPDATES), Some(true));
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        feed.request_count() == 1 && !vm.is_auto_update_check_in_flight()
    })
    .await;
    assert_eq!(vm.update_state(), AppUpdateState::Idle);
    assert_eq!(vm.toast_text(), None);

    // 3. Coming online > 60s later records 24h timestamp while staying Idle when up-to-date
    clock.advance(65);
    feed.set_mode(FeedMode::UpToDate);
    vm.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        feed.request_count() == 2 && !vm.is_auto_update_check_in_flight()
    })
    .await;
    vm.popover_did_close();
    assert_eq!(vm.update_state(), AppUpdateState::Idle);
    assert!(!vm.has_available_update_badge());

    // 4. Within 24h window in same process: 0 requests
    clock.advance(12 * 3600);
    feed.set_mode(FeedMode::Available("v1.0.4".to_string()));
    vm.popover_did_open();
    tokio::time::sleep(Duration::from_millis(25)).await;
    vm.popover_did_close();
    assert_eq!(feed.request_count(), 2);
    assert!(!vm.has_available_update_badge());

    clock.advance(12 * 3600 - 60);
    vm.popover_did_open();
    tokio::time::sleep(Duration::from_millis(25)).await;
    vm.popover_did_close();
    assert_eq!(feed.request_count(), 2);
    assert!(!vm.has_available_update_badge());

    // 5. >= 24h elapsed: discovers v1.0.4 and lights gear badge
    clock.advance(120);
    vm.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        feed.request_count() == 3
            && !vm.is_auto_update_check_in_flight()
            && vm.has_available_update_badge()
    })
    .await;
    vm.popover_did_close();
    assert!(vm.has_available_update_badge());

    // 5b. Relaunching new process 30m later (< 24h) checks once on launch, then throttles
    clock.advance(30 * 60);
    feed.set_mode(FeedMode::UpToDate);
    let c2 = clock.clone();
    let vm_relaunch = MiFiViewModel::new(
        prefs.clone(),
        Arc::new(InMemoryCredentialStore::new()),
        RouterClient::new(
            Arc::new(MockTransport::new()),
            Arc::new(InMemoryCredentialStore::new()),
            5_000_000,
        ),
        TrafficLedgerStore::with_defaults(prefs),
        MiFiViewModelOptions {
            app_updater: AppUpdater::new(
                vec![source],
                Some(Arc::new(feed.clone())),
                Arc::new(WindowsPePackageVerifier),
                Arc::new(FixedEnv),
            ),
            now_provider: Arc::new(move || c2.get()),
            ..Default::default()
        },
    );
    assert!(vm_relaunch.auto_check_updates());
    vm_relaunch.start_monitoring();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        feed.request_count() == 4 && !vm_relaunch.is_auto_update_check_in_flight()
    })
    .await;
    clock.advance(3600);
    vm_relaunch.popover_did_open();
    tokio::time::sleep(Duration::from_millis(25)).await;
    vm_relaunch.popover_did_close();
    assert_eq!(feed.request_count(), 4);
    vm_relaunch.set_auto_check_updates(false);

    // 6. Failed install keeps hasAvailableUpdateBadge == true
    vm.install_available_update().await;
    assert!(vm.has_available_update_badge());
    vm.set_auto_check_updates(false);
    assert!(!vm.auto_check_updates());

    // 7. GitHubReleaseSource selects matching Windows x64 / arm64 setup.exe in multi-platform release
    struct MultiPlatformGitHubTransport;
    #[async_trait]
    impl UpdaterHttpTransport for MultiPlatformGitHubTransport {
        async fn get_data(
            &self,
            _url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            let s1 = "1".repeat(64);
            let s2 = "2".repeat(64);
            let s3 = "3".repeat(64);
            let json = format!(
                r#"{{
                  "tag_name": "win-v1.2.1",
                  "body": "Dual platform release",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.2.1",
                  "draft": false,
                  "prerelease": false,
                  "assets": [
                    {{"name": "MiFiBar-macOS-universal.zip", "size": 2000000, "digest": "sha256:{s1}", "browser_download_url": "https://example.com/mac.zip"}},
                    {{"name": "MiFiBar-Windows-x64-setup.exe", "size": 3000000, "digest": "sha256:{s2}", "browser_download_url": "https://example.com/win-x64.exe"}},
                    {{"name": "MiFiBar-Windows-arm64-setup.exe", "size": 2900000, "digest": "sha256:{s3}", "browser_download_url": "https://example.com/win-arm64.exe"}}
                  ]
                }}"#
            );
            Ok(UpdaterHttpResponse {
                status_code: 200,
                body: json.into_bytes(),
            })
        }

        async fn download_file(
            &self,
            _url: &str,
            _dest: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            Err(AppUpdateError::NetworkFailed("unused".to_string()))
        }
    }

    let x64_rel = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    )
    .fetch_latest_release(&MultiPlatformGitHubTransport, false)
    .await
    .unwrap();
    assert_eq!(x64_rel.version, "1.2.1");
    assert_eq!(x64_rel.tag_name, "win-v1.2.1");
    assert_eq!(
        x64_rel.download_urls,
        vec!["https://example.com/win-x64.exe".to_string()]
    );
    assert_eq!(x64_rel.inline_sha256_hex.as_deref(), Some("2".repeat(64).as_str()));

    let arm_rel = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsArm64,
    )
    .fetch_latest_release(&MultiPlatformGitHubTransport, false)
    .await
    .unwrap();
    assert_eq!(
        arm_rel.download_urls,
        vec!["https://example.com/win-arm64.exe".to_string()]
    );
    assert_eq!(arm_rel.inline_sha256_hex.as_deref(), Some("3".repeat(64).as_str()));
}

// ============================================================================
// 25. Ledger cross-month quota edit on inactive card, missing-bytes reset & eSIM first connect
// ============================================================================
#[tokio::test]
async fn ledger_edge_cases_regression() {
    let tz = CivilTimeZone::utc_plus_hours(8);
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;

    // Case 1: Cross-month quota edit on inactive card never resurrects last month's 8 GiB
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let nov15 = tz.make_time(2026, 11, 15, 10, 0, 0).unwrap();
        let dec2 = tz.make_time(2026, 12, 2, 10, 0, 0).unwrap();
        let store = TrafficLedgerStore::new(prefs, "ledger", tz);

        store.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860100000000000111",
            "modem_init_complete",
            false,
            Some(8 * GIB),
            Some(0),
            Some(1000),
            scheme,
            nov15,
        );
        assert!((store.summary(Some(SimCardOption::Sim1), scheme, None, dec2).used_gb - 0.0).abs() < 0.001);

        store.save_quota(SimCardOption::Sim1, scheme, 100.0, 1, dec2);
        let sum = store.summary(Some(SimCardOption::Sim1), scheme, None, dec2);
        assert!((sum.used_gb - 0.0).abs() < 0.001);
        assert_eq!(sum.quota_gb, 100.0);
    }

    // Case 2: Pre-configured quota on built-in eSIM before first-ever connection imports initial 8 GiB
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let dec2 = tz.make_time(2026, 12, 2, 10, 0, 0).unwrap();
        let store = TrafficLedgerStore::new(prefs, "ledger", tz);

        store.save_quota(SimCardOption::EsimCT, scheme, 200.0, 1, dec2);
        store.ingest_reading(
            Some(SimCardOption::EsimCT),
            "",
            "modem_init_complete",
            false,
            Some(8 * GIB),
            Some(0),
            Some(500),
            scheme,
            dec2,
        );
        let sum = store.summary(Some(SimCardOption::EsimCT), scheme, None, dec2);
        assert!((sum.used_gb - 8.0).abs() < 0.001);
        assert_eq!(sum.quota_gb, 200.0);
    }

    // Case 3: Online active card missing flux_monthly_rx_bytes during resetLocalUsage reanchors cleanly
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let json_box = Arc::new(Mutex::new(format!(
            r#"{{"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":{},"flux_monthly_tx_bytes":0,"flux_monthly_time":2000}}"#,
            10 * GIB
        )));
        let jb = json_box.clone();
        let transport = MockTransport::new();
        transport.set_handler(move |_| Ok((200, jb.lock().unwrap().clone())));

        let vm = MiFiViewModel::new(
            prefs.clone(),
            Arc::new(InMemoryCredentialStore::new()),
            RouterClient::new(
                Arc::new(transport),
                Arc::new(InMemoryCredentialStore::new()),
                5_000_000,
            ),
            TrafficLedgerStore::new(prefs, "ledger", tz),
            MiFiViewModelOptions {
                route_monitor: GatewayRouteMonitor::new(
                    Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
                    Some(Arc::new(|_| true)),
                ),
                ..Default::default()
            },
        );

        vm.refresh_now().await;
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 10.0).abs() < 0.001);

        *json_box.lock().unwrap() = r#"{"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_tx_bytes":0,"flux_monthly_time":2003}"#.to_string();
        vm.refresh_now().await;
        assert_eq!(
            vm.snapshot().and_then(|s| s.has_valid_device_raw_bytes),
            Some(false)
        );

        vm.reset_local_usage(SimCardOption::EsimCT);
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 0.0).abs() < 0.001);

        *json_box.lock().unwrap() = format!(
            r#"{{"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":{},"flux_monthly_tx_bytes":0,"flux_monthly_time":2006}}"#,
            10 * GIB
        );
        vm.refresh_now().await;
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 0.0).abs() < 0.001);
    }
}

// ============================================================================
// 26. Incomplete ACL payload aborts block/unblock, unknown SMS tags & sendSms draft preservation
// ============================================================================
#[tokio::test]
async fn strict_acl_sms_unknown_tag_and_draft_preservation() {
    let b64 = base64::engine::general_purpose::STANDARD.encode("系统通知".as_bytes());
    let sms_json = format!(
        r#"{{"messages":[
          {{"id":"1","number":"10001","content":"{b64}","date":"26,12,01,10,00,00,+0800","tag":"0"}},
          {{"id":"2","number":"10001","content":"{b64}","date":"26,12,01,10,01,00,+0800","tag":"9"}},
          {{"id":"3","number":"10001","content":"{b64}","date":"26,12,01,10,02,00,+0800"}}
        ]}}"#
    );
    let parsed_sms = TelemetryParser::parse_sms_list(
        sms_json.as_bytes(),
        SystemTime::now(),
        CivilTimeZone::utc_plus_hours(8),
    );
    assert_eq!(parsed_sms.len(), 3);
    assert_eq!(
        parsed_sms.iter().find(|s| s.id == "2").map(|s| s.tag),
        Some(SmsTag::Unknown)
    );
    assert_eq!(
        parsed_sms.iter().find(|s| s.id == "3").map(|s| s.tag),
        Some(SmsTag::Unknown)
    );
    assert_eq!(
        parsed_sms
            .iter()
            .filter(|s| s.tag.is_batch_deletable())
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["1"]
    );

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let poll_count = Arc::new(Mutex::new(0usize));
    let pc = poll_count.clone();
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("strict_acl"),
    )]));

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("queryDeviceAccessControlList") {
                return Ok((200, "{}".to_string()));
            }
            if q.contains("network_information") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","mc_modem_main_state":"modem_init_complete"}"#.to_string(),
                ));
            }
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"RD_1"}"#.to_string()));
            }
            if q.contains("sms_cmd_status_info") {
                let c = {
                    let mut g = pc.lock().unwrap();
                    *g += 1;
                    *g
                };
                let code = if c < 2 { "1" } else { "3" };
                return Ok((200, format!(r#"{{"sms_cmd_status_result":"{code}"}}"#)));
            }
        } else if req.method == "POST" {
            return Ok((200, r#"{"result":"success"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport.clone()), creds.clone(), 20_000_000);
    let target_dev = ConnectedDevice::new(
        "02:00:5e:10:00:55",
        "02:00:5E:10:00:55",
        "02:00:5e:10:00:55",
        "Guest",
        "192.168.0.55",
        false,
    );
    let local_id = LocalNetworkIdentity::new(
        HashSet::from(["192.168.0.10".to_string()]),
        HashSet::from(["02:00:5e:10:00:01".to_string()]),
    );
    assert!(client
        .block_device("192.168.0.1", &target_dev, "192.168.0.10", &local_id, false)
        .await
        .is_err());
    assert!(client
        .unblock_device("192.168.0.1", "02:00:5e:10:00:55", false)
        .await
        .is_err());
    assert!(!transport
        .recorded_requests()
        .iter()
        .any(|(_, _, b)| b.contains("setDeviceAccessControlList")));

    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds,
        client,
        TrafficLedgerStore::with_defaults(prefs),
        MiFiViewModelOptions {
            route_monitor: GatewayRouteMonitor::new(
                Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
                Some(Arc::new(|_| true)),
            ),
            ..Default::default()
        },
    );
    vm.refresh_now().await;
    vm.set_sms_draft_recipient("10001");
    vm.set_sms_draft_body("CXLL");

    let vm_send = vm.clone();
    let send_task = tokio::spawn(async move { vm_send.send_sms("10001", "CXLL").await });
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.is_write_locked()
    })
    .await;
    vm.set_sms_draft_body("新编辑的第二条草稿");
    assert!(send_task.await.unwrap());
    assert_eq!(vm.sms_draft_recipient(), "");
    assert_eq!(vm.sms_draft_body(), "新编辑的第二条草稿");
}

// ============================================================================
// 27. Concurrent refreshes coalesce, close dispatches zero trailing GETs, write-lock guards credentials
// ============================================================================
#[tokio::test]
async fn single_flight_refresh_close_zero_trailing_gets_and_credential_write_lock() {
    type ControlledState = (usize, usize, bool, bool, bool, bool);

    #[derive(Clone, Default)]
    struct ControlledTransport {
        state: Arc<Mutex<ControlledState>>,
    }

    impl ControlledTransport {
        fn read_overview_count(&self) -> usize {
            self.state.lock().unwrap().0
        }
        fn read_detail_get_count_after_close(&self) -> usize {
            self.state.lock().unwrap().1
        }
        fn has_entered_save_get(&self) -> bool {
            self.state.lock().unwrap().4
        }
        fn mark_closed(&self) {
            let mut g = self.state.lock().unwrap();
            g.2 = true;
            g.3 = true;
        }
        fn release_save_gate(&self) {
            self.state.lock().unwrap().5 = true;
        }
    }

    #[async_trait]
    impl RouterHttpTransport for ControlledTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            if q.contains("network_information") {
                self.state.lock().unwrap().0 += 1;
                while !self.state.lock().unwrap().3 {
                    tokio::time::sleep(Duration::from_millis(2)).await;
                }
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","sim_iccid":"89860300000000000088","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":{},"flux_monthly_tx_bytes":0,"flux_monthly_time":1000,"sms_unread_num":"1"}}"#,
                    10 * GIB
                )));
            }
            if q.contains("hostNameList")
                || q.contains("queryDeviceAccessControlList")
                || q.contains("sms_data_total")
                || q.contains("sms_capacity_info")
            {
                let mut g = self.state.lock().unwrap();
                if g.2 {
                    g.1 += 1;
                }
                return Ok(RouterHttpResponse::ok_json("{}"));
            }
            if q.contains("model_name") {
                self.state.lock().unwrap().4 = true;
                while !self.state.lock().unwrap().5 {
                    tokio::time::sleep(Duration::from_millis(2)).await;
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#,
                ));
            }
            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_LOCK_TEST"}"#));
            }
            if request.method == "POST" {
                return Ok(RouterHttpResponse::ok_json(r#"{"result":"0"}"#));
            }
            Ok(RouterHttpResponse::ok_json("{}"))
        }

        fn reset_cookies(&self) {}
    }

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let transport = ControlledTransport::default();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("sf_init"),
    )]));
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds.clone(),
        RouterClient::new(Arc::new(transport.clone()), creds.clone(), 5_000_000),
        TrafficLedgerStore::with_defaults(prefs),
        MiFiViewModelOptions {
            route_monitor: GatewayRouteMonitor::new(
                Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
                Some(Arc::new(|_| true)),
            ),
            ..Default::default()
        },
    );

    vm.popover_did_open();
    let vm_man = vm.clone();
    let manual_task = tokio::spawn(async move {
        vm_man.refresh_now().await;
    });
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        transport.read_overview_count() >= 1
    })
    .await;
    tokio::time::sleep(Duration::from_millis(10)).await;
    assert_eq!(transport.read_overview_count(), 1);
    transport.mark_closed();
    vm.popover_did_close();
    manual_task.await.unwrap();
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert_eq!(transport.read_detail_get_count_after_close(), 0);

    let new_tok = mock_input("sf_new");
    let new_tok_c = new_tok.clone();
    let vm_conn = vm.clone();
    let test_conn_task = tokio::spawn(async move {
        vm_conn
            .save_and_test_connection("192.168.0.1", Some(&new_tok_c))
            .await
    });
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.is_write_locked() && transport.has_entered_save_get()
    })
    .await;
    assert!(vm.is_write_locked());
    vm.clear_saved_password(Some("192.168.0.1"));
    transport.release_save_gate();
    assert!(test_conn_task.await.unwrap());
    assert!(!vm.is_write_locked());
    assert_eq!(
        creds.read_password("192.168.0.1").as_deref(),
        Some(new_tok.as_str())
    );
}

// ============================================================================
// 28. Orthogonal cycle/month/day ledger, custom resetDay=15, NVRAM trap guard, timezone & legacy v1.0.6 decode
// ============================================================================
#[test]
fn orthogonal_cycle_month_day_ledger_and_red_team_boundaries() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz8 = CivilTimeZone::utc_plus_hours(8);
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let iccid1 = "89860300000000000101";
    let iccid2 = "89860100000000000202";
    let cards = [
        SimCardOption::Sim1,
        SimCardOption::Sim2,
        SimCardOption::EsimCT,
        SimCardOption::EsimCU,
    ];

    let nov20 = tz8.make_time(2026, 11, 20, 12, 0, 0).unwrap();
    let nov30_pre = tz8.make_time(2026, 11, 30, 23, 59, 55).unwrap();
    let dec1_post = tz8.make_time(2026, 12, 1, 0, 0, 2).unwrap();
    let dec5_morn = tz8.make_time(2026, 12, 5, 9, 0, 0).unwrap();
    let dec5_aft = tz8.make_time(2026, 12, 5, 16, 0, 0).unwrap();
    let dec5_night = tz8.make_time(2026, 12, 5, 21, 0, 0).unwrap();
    let dec6_morn = tz8.make_time(2026, 12, 6, 9, 0, 30).unwrap();
    let dec6_morn2 = tz8.make_time(2026, 12, 6, 9, 0, 33).unwrap();
    let dec6_noon1 = tz8.make_time(2026, 12, 6, 12, 5, 0).unwrap();
    let dec6_noon2 = tz8.make_time(2026, 12, 6, 12, 5, 3).unwrap();
    let dec14_pre = tz8.make_time(2026, 12, 14, 23, 59, 55).unwrap();
    let dec15_post = tz8.make_time(2026, 12, 15, 0, 0, 2).unwrap();

    let store = TrafficLedgerStore::new(prefs.clone(), "ledger", tz8);

    // 1. SIM2 resetDay = 15 in Nov
    store.save_quota(SimCardOption::Sim2, scheme, 100.0, 15, nov20);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid2,
        "modem_init_complete",
        false,
        Some(20 * GIB),
        Some(0),
        Some(10_000),
        scheme,
        nov20,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid2,
        "modem_init_complete",
        false,
        Some(25 * GIB),
        Some(0),
        Some(50_000),
        scheme,
        nov30_pre,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, nov30_pre).used_gb - 25.0).abs() < 0.001);
    assert!((store.total_current_month_used_gb(&cards, scheme, nov30_pre) - 25.0).abs() < 0.001);

    // 2. Cross Dec 1 00:00
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid2,
        "modem_init_complete",
        false,
        Some(25 * GIB + GIB / 4),
        Some(0),
        Some(50_007),
        scheme,
        dec1_post,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, dec1_post).used_gb - 25.25).abs() < 0.001);
    assert!((store.total_current_month_used_gb(&cards, scheme, dec1_post) - 0.25).abs() < 0.001);
    assert!((store.total_today_used_gb(&cards, scheme, dec1_post) - 0.25).abs() < 0.001);

    // 3. Multi-card on Dec 5
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        iccid1,
        "modem_init_complete",
        false,
        Some(26 * GIB),
        Some(0),
        Some(60_000),
        scheme,
        dec5_morn,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        iccid1,
        "modem_init_complete",
        false,
        Some(26 * GIB + 3 * (GIB / 4)),
        Some(0),
        Some(70_000),
        scheme,
        dec5_aft,
    );
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(26 * GIB + 3 * (GIB / 4)),
        Some(0),
        Some(70_100),
        scheme,
        dec5_aft,
    );
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(27 * GIB + GIB / 4),
        Some(0),
        Some(72_000),
        scheme,
        dec5_night,
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec5_night) - 1.25).abs() < 0.001);
    assert!((store.total_current_month_used_gb(&cards, scheme, dec5_night) - 1.50).abs() < 0.001);

    // 4. Overnight NVRAM reboot trap vs same-day reboot
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(330),
        scheme,
        dec6_morn,
    );
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(333),
        scheme,
        dec6_morn2,
    );
    assert!((store.total_current_month_used_gb(&cards, scheme, dec6_morn2) - 2.00).abs() < 0.001);
    assert!((store.total_today_used_gb(&cards, scheme, dec6_morn2) - 0.00).abs() < 0.001);

    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(60),
        scheme,
        dec6_noon1,
    );
    store.ingest_reading(
        Some(SimCardOption::EsimCT),
        "",
        "modem_init_complete",
        false,
        Some(GIB / 2),
        Some(0),
        Some(63),
        scheme,
        dec6_noon2,
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec6_noon2) - 0.50).abs() < 0.001);
    assert!((store.total_current_month_used_gb(&cards, scheme, dec6_noon2) - 2.50).abs() < 0.001);

    // 5. Calibration vs Reset
    store.calibrate_usage(
        SimCardOption::EsimCT,
        scheme,
        5.20,
        Some(GIB / 2),
        true,
        dec6_noon2,
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec6_noon2) - 0.50).abs() < 0.001);
    store.calibrate_usage(
        SimCardOption::EsimCT,
        scheme,
        4.80,
        Some(GIB / 2),
        true,
        dec6_noon2,
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec6_noon2) - 0.50).abs() < 0.001);
    store.calibrate_usage(
        SimCardOption::EsimCT,
        scheme,
        0.20,
        Some(GIB / 2),
        true,
        dec6_noon2,
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec6_noon2) - 0.20).abs() < 0.001);
    store.reset_usage(SimCardOption::EsimCT, scheme, Some(GIB / 2), true, dec6_noon2);
    assert_eq!(
        store
            .summary(Some(SimCardOption::EsimCT), scheme, None, dec6_noon2)
            .used_bytes,
        0
    );
    assert!((store.total_today_used_gb(&cards, scheme, dec6_noon2) - 0.00).abs() < 0.001);

    // 6. Cross Dec 15 00:00 (SIM2 resetDay = 15)
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid2,
        "modem_init_complete",
        false,
        Some(10 * GIB),
        Some(0),
        Some(1000),
        scheme,
        dec14_pre,
    );
    let month_before_15 = store.total_current_month_used_gb(&cards, scheme, dec14_pre);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid2,
        "modem_init_complete",
        false,
        Some(10 * GIB + GIB / 4),
        Some(0),
        Some(1007),
        scheme,
        dec15_post,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, dec15_post).used_gb - 0.25).abs() < 0.001);
    assert!((store.total_today_used_gb(&cards, scheme, dec15_post) - 0.25).abs() < 0.001);
    assert!(
        (store.total_current_month_used_gb(&cards, scheme, dec15_post) - (month_before_15 + 0.25))
            .abs()
            < 0.001
    );

    // 7. Westbound timezone travel UTC+8 -> UTC+7 preserves 0.25 GiB
    let tz7 = CivilTimeZone::utc_plus_hours(7);
    let dec15_morn_utc7 = tz7.make_time(2026, 12, 15, 10, 0, 0).unwrap();
    let store_utc7 = TrafficLedgerStore::new(prefs.clone(), "ledger", tz7);
    assert!(
        (store_utc7
            .summary(Some(SimCardOption::Sim2), scheme, None, dec15_morn_utc7)
            .used_gb
            - 0.25)
            .abs()
            < 0.001
    );
    assert!((store_utc7.total_today_used_gb(&cards, scheme, dec15_morn_utc7) - 0.25).abs() < 0.001);

    // 8. Legacy v1.0.6 JSON without monthlyUsedBytes / storedCycleKey / storedDayKey
    let card_key = TrafficLedgerStore::canonical_card_key(SimCardOption::Sim1, iccid1, scheme).unwrap();
    let cycle_start = store.billing_cycle_start(dec5_morn, 1);
    let sample_ref = mifibar_core::ledger::system_time_to_reference_seconds(dec5_morn);
    let cycle_ref = mifibar_core::ledger::system_time_to_reference_seconds(cycle_start);
    let legacy_json = format!(
        r#"{{
          "lastObservedCardKey": "{card_key}",
          "lastActiveSimRaw": "11",
          "slotToCardKey": {{"11": "{card_key}"}},
          "records": {{
            "{card_key}": {{
              "cardKey": "{card_key}",
              "simOptionRaw": "11",
              "usedBytes": {},
              "lastRawBytes": {},
              "lastRawTime": 50000,
              "lastSampleAt": {sample_ref},
              "quotaGB": 130,
              "resetDay": 1,
              "storedCycleStart": {cycle_ref},
              "pendingDropCount": 0,
              "needsReanchor": false
            }}
          }}
        }}"#,
        12 * GIB,
        12 * GIB
    );
    prefs.set_bytes("legacyLedger", legacy_json.as_bytes());
    let upgraded = TrafficLedgerStore::new(prefs, "legacyLedger", tz8);
    assert!((upgraded.total_current_month_used_gb(&cards, scheme, dec5_aft) - 12.0).abs() < 0.001);
    assert!((upgraded.total_today_used_gb(&cards, scheme, dec5_aft) - 0.0).abs() < 0.001);

    upgraded.ingest_reading(
        Some(SimCardOption::Sim1),
        iccid1,
        "modem_init_complete",
        false,
        Some(12 * GIB + GIB / 2),
        Some(0),
        Some(51_000),
        scheme,
        dec5_aft,
    );
    assert!((upgraded.total_current_month_used_gb(&cards, scheme, dec5_aft) - 12.5).abs() < 0.001);
    assert!((upgraded.total_today_used_gb(&cards, scheme, dec5_aft) - 0.5).abs() < 0.001);
}

// ============================================================================
// 29. Background overview sampling: 23:59:55/00:00:02 boundary pair, 2-poll reboot confirm & foreign latch
// ============================================================================
#[tokio::test]
async fn background_sampling_midnight_pair_reboot_confirm_and_foreign_router_latch() {
    let tz = CivilTimeZone::utc_plus_hours(8);

    // 1. Exact midnight boundary schedule calculation
    let ref_aft = tz.make_time(2026, 12, 5, 16, 30, 0).unwrap();
    let d5_pre = tz.make_time(2026, 12, 5, 23, 59, 55).unwrap();
    let d6_post = tz.make_time(2026, 12, 6, 0, 0, 2).unwrap();
    let d6_pre = tz.make_time(2026, 12, 6, 23, 59, 55).unwrap();

    let n1 = MiFiViewModel::next_midnight_boundary_sample_date(ref_aft, tz);
    assert_eq!(n1, d5_pre);
    let n2 = MiFiViewModel::next_midnight_boundary_sample_date(n1 + Duration::from_millis(500), tz);
    assert_eq!(n2, d6_post);
    let n3 = MiFiViewModel::next_midnight_boundary_sample_date(n2 + Duration::from_millis(500), tz);
    assert_eq!(n3, d6_pre);

    struct BgState {
        now: SystemTime,
        rx_bytes: u64,
        monthly_time: u64,
        model_name: String,
        reachable: bool,
        overview_hits: usize,
        detail_hits: usize,
    }

    let start_at = tz.make_time(2024, 12, 5, 10, 0, 0).unwrap();
    assert!(start_at < SystemTime::now());
    let state = Arc::new(Mutex::new(BgState {
        now: start_at,
        rx_bytes: 10 * GIB,
        monthly_time: 20_000,
        model_name: "MU3356".to_string(),
        reachable: true,
        overview_hits: 0,
        detail_hits: 0,
    }));

    let st_h = state.clone();
    let transport = MockTransport::new();
    transport.set_handler(move |req| {
        let q = req.query();
        if q.contains("network_information") {
            let mut g = st_h.lock().unwrap();
            g.overview_hits += 1;
            return Ok((
                200,
                format!(
                    r#"{{"model_name":"{}","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"11","sim_iccid":"89860300000000000999","mc_modem_main_state":"modem_init_complete","network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4","flux_realtime_rx_thrpt":5000000,"flux_realtime_tx_thrpt":1000000,"flux_monthly_rx_bytes":{},"flux_monthly_tx_bytes":0,"flux_monthly_time":{}}}"#,
                    g.model_name, g.rx_bytes, g.monthly_time
                ),
            ));
        }
        if q.contains("hostNameList")
            || q.contains("queryDeviceAccessControlList")
            || q.contains("sms_data_total")
        {
            st_h.lock().unwrap().detail_hits += 1;
        }
        Ok((200, "{}".to_string()))
    });

    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let creds = Arc::new(InMemoryCredentialStore::new());
    let st_r1 = state.clone();
    let st_r2 = state.clone();
    let st_now = state.clone();
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(move || {
            if st_r1.lock().unwrap().reachable {
                vec!["192.168.0.1".to_string()]
            } else {
                vec!["192.168.31.1".to_string()]
            }
        })),
        Some(Arc::new(move |ip| {
            st_r2.lock().unwrap().reachable && ip == "192.168.0.1"
        })),
    );
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds.clone(),
        RouterClient::new(Arc::new(transport), creds, 5_000_000),
        TrafficLedgerStore::new(prefs, "ledger", tz),
        MiFiViewModelOptions {
            route_monitor: monitor.clone(),
            background_sampling: BackgroundSamplingConfig::new(
                true,
                60.0,
                1,
                35_000_000,
                15_000_000,
            ),
            now_provider: Arc::new(move || st_now.lock().unwrap().now),
            ..Default::default()
        },
    );
    vm.start_monitoring();

    // 2. Fresh unconfigured install sends 0 background packets
    tokio::time::sleep(Duration::from_millis(40)).await;
    assert_eq!(state.lock().unwrap().overview_hits, 0);

    // 3. First foreground refresh establishes history
    vm.refresh_now().await;
    let hits_after_init = state.lock().unwrap().overview_hits;
    let details_after_init = state.lock().unwrap().detail_hits;

    let pre_midnight = tz.make_time(2024, 12, 5, 23, 59, 55).unwrap();
    {
        let mut g = state.lock().unwrap();
        g.now = pre_midnight;
        g.rx_bytes = 11 * GIB + GIB / 2;
        g.monthly_time = 30_000;
    }
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(state.lock().unwrap().overview_hits, hits_after_init);

    vm.perform_background_traffic_sample(false).await;
    assert_eq!(vm.snapshot().and_then(|s| s.download_mbps), None);
    assert_eq!(vm.snapshot().and_then(|s| s.upload_mbps), None);
    assert_eq!(state.lock().unwrap().detail_hits, details_after_init);
    assert!((vm.total_today_traffic_used_gb() - 1.50).abs() < 0.001);
    assert!((vm.total_traffic_used_gb() - 11.50).abs() < 0.001);

    let post_midnight = tz.make_time(2024, 12, 6, 0, 0, 2).unwrap();
    {
        let mut g = state.lock().unwrap();
        g.now = post_midnight;
        g.rx_bytes = 11 * GIB + 3 * (GIB / 4);
        g.monthly_time = 30_007;
    }
    vm.perform_background_traffic_sample(false).await;
    assert!((vm.total_today_traffic_used_gb() - 0.25).abs() < 0.001);
    assert!((vm.total_traffic_used_gb() - 11.75).abs() < 0.001);

    // 4. Morning power-loss reboot triggers automatic 2nd confirmation sample
    let morning_reboot = tz.make_time(2024, 12, 6, 9, 0, 0).unwrap();
    {
        let mut g = state.lock().unwrap();
        g.now = morning_reboot;
        g.rx_bytes = GIB / 2;
        g.monthly_time = 120;
    }
    vm.perform_background_traffic_sample(false).await;
    {
        let mut g = state.lock().unwrap();
        g.now = morning_reboot + Duration::from_secs(3);
        g.monthly_time = 123;
    }
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        (vm.total_today_traffic_used_gb() - 0.75).abs() < 0.001
    })
    .await;
    assert!((vm.total_traffic_used_gb() - 12.25).abs() < 0.001);

    // 5. Foreign 192.168.0.1 home router latches after 1 probe
    state.lock().unwrap().reachable = false;
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        !vm.is_on_target_network()
    })
    .await;

    let hits_before_foreign = {
        let mut g = state.lock().unwrap();
        g.model_name = "TP-LINK".to_string();
        g.reachable = true;
        g.overview_hits
    };
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.has_poll_failed_in_current_epoch()
    })
    .await;
    let hits_after_latch = state.lock().unwrap().overview_hits;
    assert_eq!(hits_after_latch, hits_before_foreign + 1);

    vm.perform_background_traffic_sample(false).await;
    assert_eq!(state.lock().unwrap().overview_hits, hits_after_latch);

    // 6. Opening & closing popover inside settle window on foreign gateway sends 0 extra background probes
    state.lock().unwrap().reachable = false;
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        !vm.is_on_target_network()
    })
    .await;

    let hits_before_fg_foreign = {
        let mut g = state.lock().unwrap();
        g.model_name = "TP-LINK".to_string();
        g.reachable = true;
        g.overview_hits
    };
    monitor.trigger_network_change();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.is_on_target_network()
    })
    .await;
    vm.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.has_poll_failed_in_current_epoch()
    })
    .await;
    vm.popover_did_close();
    tokio::time::sleep(Duration::from_millis(50)).await;
    vm.perform_background_traffic_sample(false).await;
    assert_eq!(state.lock().unwrap().overview_hits, hits_before_fg_foreign + 1);
}

// ============================================================================
// 30. MU3356 1-RTT single-GET fast path, GoAhead cmd budget bounds & legacy v1.0.9 decode
// ============================================================================
#[tokio::test]
async fn mu3356_single_get_fast_path_and_legacy_snapshot_decode() {
    for cmd in [
        TelemetryParser::OVERVIEW_CMD_LIST,
        TelemetryParser::PROBE_CMD_LIST,
        TelemetryParser::T760_GENERIC_CMD_LIST,
        TelemetryParser::F40_REDCAP_CMD_LIST,
        TelemetryParser::DIAGNOSTIC_RADIO_TRAFFIC_CMD_LIST,
        TelemetryParser::DIAGNOSTIC_SIM_EXTRA_CMD_LIST,
    ] {
        let fields: Vec<&str> = cmd.split(',').collect();
        assert!(fields.len() <= 38);
        assert!(cmd.len() <= 680);
        let field_set: HashSet<&str> = fields.into_iter().collect();
        assert!(!field_set.contains("nr_rsrp"));
        assert!(!field_set.contains("nr_rsrq"));
        assert!(!field_set.contains("Nr_snr"));
    }

    #[derive(Clone, Default)]
    struct HeaderInspectingTransport {
        state: Arc<Mutex<(usize, usize, Option<String>)>>,
    }

    #[async_trait]
    impl RouterHttpTransport for HeaderInspectingTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let xrw = request.header("X-Requested-With").map(str::to_string);
            {
                let mut g = self.state.lock().unwrap();
                if request.method == "POST" {
                    g.1 += 1;
                } else {
                    g.0 += 1;
                }
                g.2 = xrw;
            }
            Ok(RouterHttpResponse::ok_json(
                r#"{"model_name":"MU3356","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_connected","mc_modem_main_state":"modem_init_complete"}"#,
            ))
        }
        fn reset_cookies(&self) {}
    }

    let transport = HeaderInspectingTransport::default();
    let client = RouterClient::new(
        Arc::new(transport.clone()),
        Arc::new(InMemoryCredentialStore::new()),
        5_000_000,
    );

    let first = client.fetch_overview("192.168.0.1", true).await.unwrap();
    {
        let g = transport.state.lock().unwrap();
        assert_eq!(g.0, 1);
        assert_eq!(g.1, 0);
        assert_eq!(g.2.as_deref(), Some("XMLHttpRequest"));
    }
    assert_eq!(first.snapshot.device_family, ZteDeviceFamily::F50Pro);
    assert_eq!(
        first.snapshot.sim_slot_scheme,
        SimSlotScheme::F50ProDualPhysicalAndEsim
    );
    assert_eq!(first.snapshot.write_support_tier, WriteSupportTier::Verified);
    assert!(!first.snapshot.requires_auth_for_read);
    assert_eq!(first.snapshot.battery_percent, None);

    let second = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(transport.state.lock().unwrap().0, 2);
    assert_eq!(second.snapshot.active_sim, Some(SimCardOption::Sim2));

    let v109_cache_json = r#"{
      "deviceTitle":"MiFiBar","networkBadge":"5G SA","primaryBand":"N78","isConnected":true,
      "pppStatusText":"IPv4 / IPv6 已连接","carrierName":"中国联通","activeSim":"11","signalBars4":4,
      "qciSummary":"QCI 9","cpuTempC":41,"thermalLevel":"normal","bandSummary":"N78 · 100MHz",
      "modulationSummary":"调制 —","pciText":"PCI 88","deviceRawUsedBytes":1048576,"hasValidDeviceRawBytes":true,
      "unreadSmsCount":1,"firmwareVersion":"F50ProV1.0.0B28","crVersion":"MU3356V1.0.0B28",
      "hardwareVersion":"F50ProHW1.0","modelName":"MU3356","isDualSimSmartSwitchOn":false,
      "supportedCards":["11","12","1","2"]
    }"#.as_bytes();
    let decoded: OverviewSnapshot = serde_json::from_slice(v109_cache_json).unwrap();
    assert_eq!(decoded.device_family, ZteDeviceFamily::F50Pro);
    assert_eq!(decoded.device_display_name, "F50 Pro");
    assert_eq!(
        decoded.sim_slot_scheme,
        SimSlotScheme::F50ProDualPhysicalAndEsim
    );
    assert_eq!(decoded.write_support_tier, WriteSupportTier::Verified);
    assert!(!decoded.requires_auth_for_read);
    assert!(!decoded.is_locked_awaiting_read_password);
    assert_eq!(decoded.battery_percent, None);
    assert!(!decoded.is_battery_charging);
}

// ============================================================================
// 31. MU3353 F50 Pro variant: empty-string station_list tolerance, lan_station_list merge & conservative 5G SA
// ============================================================================
#[test]
fn mu3353_f50_pro_variant_and_heterogeneous_stations() {
    let mu3353_json = br#"{
      "model_name": "MU3353",
      "wa_inner_version": "F50ProV1.0.0B12",
      "sim_slot": "11",
      "is_support_psim": "1",
      "is_support_esim_cm": "1",
      "is_support_esim_ct": "1",
      "is_support_esim_cu": "1",
      "network_type": "5G",
      "ppp_status": "ipv4_connected",
      "Lte_ca_status": "",
      "lte_rsrp": "-89",
      "Z5g_rsrp": "-82",
      "Z5g_rsrq": "-9",
      "Z5g_SINR": "23",
      "wan_active_band": "NR5G BAND 41",
      "battery_exist": "0",
      "battery_value": "0",
      "station_list": "",
      "lan_station_list": [
        {"mac_addr": "02:00:5e:10:00:aa", "hostname": "Win-PC", "ip_addr": "192.168.0.10"},
        {"mac_addr": "02:00:5E:10:00:AA", "hostname": "Win-PC-Dup", "ip_addr": "192.168.0.10"}
      ]
    }"#;

    let parsed = TelemetryParser::parse_overview(mu3353_json, None).unwrap();
    let snap = &parsed.snapshot;
    assert_eq!(snap.device_family, ZteDeviceFamily::F50Pro);
    assert_eq!(snap.device_display_name, "F50 Pro");
    assert_eq!(snap.sim_slot_scheme, SimSlotScheme::F50ProDualPhysicalAndEsim);
    assert_eq!(snap.write_support_tier, WriteSupportTier::Verified);
    assert_eq!(snap.battery_percent, None);
    assert_eq!(snap.network_badge, "5G SA");
    assert_eq!(snap.primary_band.as_deref(), Some("N41"));
    assert_eq!(snap.rsrp, Some(-82.0));
    assert_eq!(snap.rsrq, Some(-9.0));
    assert_eq!(snap.sinr, Some(23.0));
    assert_eq!(
        snap.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU
        ]
    );
    assert_eq!(parsed.raw_stations.len(), 1);
    assert_eq!(parsed.modem_main_state, "modem_init_complete");
}

// ============================================================================
// 32. MU3351 V50 single external SIM (11) + 3-carrier eSIM (no 12) & millidegree cpu_temp
// ============================================================================
#[test]
fn mu3351_v50_external_sim_and_millidegree_thermal() {
    let v50_json = br#"{
      "model_name": "MU3351",
      "wa_inner_version": "V50V1.0.0B06",
      "sim_slot": "11",
      "sim_iccid": "89860123456789012345",
      "modem_main_state": "modem_init_complete",
      "network_type": "5G",
      "ppp_status": "ipv4_ipv6_connected",
      "wan_active_band": "n78",
      "Z5g_rsrp": "-79",
      "Z5g_rsrq": "-10",
      "Z5g_SINR": "25",
      "cpu_temp": "46800",
      "battery_exist": "0",
      "battery_value": "100",
      "realtime_rx_thrpt": 12500000,
      "realtime_tx_thrpt": 2500000,
      "monthly_rx_bytes": 1073741824,
      "monthly_tx_bytes": 536870912
    }"#;

    let parsed = TelemetryParser::parse_overview(v50_json, None).unwrap();
    let snap = &parsed.snapshot;
    assert_eq!(snap.device_family, ZteDeviceFamily::V50);
    assert_eq!(snap.device_display_name, "V50");
    assert_eq!(snap.sim_slot_scheme, SimSlotScheme::V50SinglePhysicalAndEsim);
    assert_eq!(
        snap.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::EsimCM,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU
        ]
    );
    assert!(!snap.supported_cards.contains(&SimCardOption::Sim2));
    assert_eq!(snap.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(
        snap.active_sim.map(|s| s.short_title_for(snap.sim_slot_scheme)),
        Some("外置 SIM")
    );
    assert_eq!(snap.cpu_temp_c, Some(46));
    assert_eq!(snap.thermal_level, ThermalLevel::Normal);
    assert_eq!(snap.battery_percent, None);
    assert_eq!(snap.primary_band.as_deref(), Some("N78"));
    assert!((snap.download_mbps.unwrap_or(0.0) - 100.0).abs() < 0.01);
    assert!((snap.upload_mbps.unwrap_or(0.0) - 20.0).abs() < 0.01);
    assert_eq!(snap.device_raw_used_bytes, 1_610_612_736);
}

// ============================================================================
// 33. MU300 F50 standard single-SIM: no-ICCID to ICCID smooth ledger migration & SEND_SMS omitting sim_slot
// ============================================================================
#[tokio::test]
async fn mu300_f50_single_sim_ledger_migration_and_sms_omission() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 12, 5, 12, 0, 0).unwrap();

    let f50_json = format!(
        r#"{{
          "model_name": "MU300",
          "wa_inner_version": "BD_F50V1.0.0B10",
          "sim_slot": "",
          "ppp_status": "ipv4_connected",
          "network_type": "5G",
          "wan_active_band": "N28",
          "Z5g_rsrp": "-91",
          "monthly_rx_bytes": {},
          "monthly_tx_bytes": 0,
          "monthly_time": 600
        }}"#,
        2 * GIB
    );
    let parsed = TelemetryParser::parse_overview(f50_json.as_bytes(), None).unwrap();
    assert_eq!(parsed.snapshot.device_family, ZteDeviceFamily::F50);
    assert_eq!(parsed.snapshot.sim_slot_scheme, SimSlotScheme::SinglePhysical);
    assert_eq!(parsed.snapshot.supported_cards, vec![SimCardOption::Sim1]);
    assert_eq!(parsed.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(
        parsed
            .snapshot
            .active_sim
            .map(|s| s.short_title_for(SimSlotScheme::SinglePhysical)),
        Some("当前 SIM")
    );
    assert_eq!(parsed.modem_main_state, "modem_init_complete");

    let store = TrafficLedgerStore::new(prefs, "ledger", tz);
    store.save_quota(
        SimCardOption::Sim1,
        SimSlotScheme::F50ProDualPhysicalAndEsim,
        200.0,
        1,
        t0,
    );
    store.save_quota(
        SimCardOption::Sim1,
        SimSlotScheme::SinglePhysical,
        50.0,
        10,
        t0,
    );

    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(600),
        SimSlotScheme::SinglePhysical,
        t0,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(3 * GIB),
        Some(0),
        Some(660),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(60),
    );
    let pre_iccid_sum = store.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t0 + Duration::from_secs(60),
    );
    assert!((pre_iccid_sum.used_gb - 3.0).abs() < 0.001);
    assert!((pre_iccid_sum.daily_used_gb - 1.0).abs() < 0.001);
    assert_eq!(pre_iccid_sum.quota_gb, 50.0);
    assert_eq!(
        store
            .summary(
                Some(SimCardOption::Sim1),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
                t0
            )
            .quota_gb,
        200.0
    );

    // Smooth migration once real ICCID arrives
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860099887766554433",
        "modem_init_complete",
        false,
        Some(3 * GIB + GIB / 2),
        Some(0),
        Some(720),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(120),
    );
    let migrated_sum = store.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t0 + Duration::from_secs(120),
    );
    assert!((migrated_sum.used_gb - 3.5).abs() < 0.001);
    assert!((migrated_sum.daily_used_gb - 1.5).abs() < 0.001);
    assert_eq!(migrated_sum.quota_gb, 50.0);
    assert_eq!(migrated_sum.reset_day, 10);

    // Transient empty ICCID on subsequent poll does not reset or drop delta
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(4 * GIB),
        Some(0),
        Some(780),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(180),
    );
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860099887766554433",
        "modem_init_complete",
        false,
        Some(4 * GIB + GIB / 2),
        Some(0),
        Some(840),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(240),
    );
    let after_transient = store.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t0 + Duration::from_secs(240),
    );
    assert!((after_transient.used_gb - 4.5).abs() < 0.001);
    assert!((after_transient.daily_used_gb - 2.5).abs() < 0.001);

    // SEND_SMS under SinglePhysical omits sim_slot
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("f50_sms"),
    )]));
    transport.set_handler(|req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("model_name") {
                return Ok((
                    200,
                    r#"{"model_name":"MU300","wa_inner_version":"BD_F50V1.0.0B10","cr_version":"","loginfo":"ok"}"#.to_string(),
                ));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"RD_F50"}"#.to_string()));
            }
            if q.contains("sms_cmd_status_info") {
                return Ok((200, r#"{"sms_cmd_status_result":"3"}"#.to_string()));
            }
        } else if req.method == "POST" {
            return Ok((200, r#"{"result":"success"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });
    let client = RouterClient::new(Arc::new(transport.clone()), creds, 2_000_000);
    client
        .send_sms(
            "192.168.0.1",
            "10001",
            "102",
            Some(SimCardOption::Sim1),
            SimSlotScheme::SinglePhysical,
            1,
            100,
            false,
            t0,
            tz,
        )
        .await
        .unwrap();
    let reqs = transport.recorded_requests();
    let sms_post = reqs
        .iter()
        .rev()
        .find(|(_, _, b)| b.contains("goformId=SEND_SMS"))
        .unwrap();
    assert!(!sms_post.2.contains("sim_slot="));
}

// ============================================================================
// 34. U30 Air (MU5350) & U30 Pro (MU5358): dualSlot01 wire mapping, battery badge & ledger isolation
// ============================================================================
#[tokio::test]
async fn u30_and_u30_pro_dual_slot_01_mapping_battery_and_ledger_isolation() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let now = tz.make_time(2026, 12, 5, 15, 0, 0).unwrap();

    let u30_pro_json = br#"{
      "model_name": "MU5358",
      "wa_inner_version": "BD_U30ProV1.0.0B05",
      "sim_slot": "11",
      "is_support_psim": "1",
      "is_support_esim_ct": "1",
      "is_support_esim_cu": "1",
      "ppp_status": "ipv4_ipv6_connected",
      "network_type": "5G",
      "battery_exist": "1",
      "battery_charging": "1",
      "battery_value": "88"
    }"#;
    let u30_pro_snap = TelemetryParser::parse_overview(u30_pro_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(u30_pro_snap.device_family, ZteDeviceFamily::U30Pro);
    assert_eq!(
        u30_pro_snap.sim_slot_scheme,
        SimSlotScheme::F50ProDualPhysicalAndEsim
    );
    assert_eq!(u30_pro_snap.battery_percent, Some(88));
    assert!(u30_pro_snap.is_battery_charging);

    let u30_air_json = br#"{
      "model_name": "MU5350",
      "device_market_name": "U30 Air",
      "wa_inner_version": "BD_U30AirV1.0.0B03",
      "dual_sim_support": "1",
      "sim_slot": "0",
      "modem_main_state": "modem_init_complete",
      "ppp_status": "ipv4_connected",
      "network_type": "5G",
      "battery_vol_percent": "64"
    }"#;
    let u30_air_snap = TelemetryParser::parse_overview(u30_air_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(u30_air_snap.device_family, ZteDeviceFamily::U30);
    assert_eq!(u30_air_snap.device_display_name, "U30 Air");
    assert_eq!(u30_air_snap.sim_slot_scheme, SimSlotScheme::DualSlot01);
    assert_eq!(u30_air_snap.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(
        u30_air_snap.supported_cards,
        vec![SimCardOption::Sim1, SimCardOption::Sim2]
    );
    assert_eq!(
        SimCardOption::Sim1.short_title_for(SimSlotScheme::DualSlot01),
        "卡槽 1"
    );
    assert_eq!(
        SimCardOption::Sim2.short_title_for(SimSlotScheme::DualSlot01),
        "卡槽 2"
    );
    assert!(!SimCardOption::Sim1.is_built_in_esim_for(SimSlotScheme::DualSlot01));
    assert_eq!(u30_air_snap.battery_percent, Some(64));
    assert!(!u30_air_snap.is_battery_charging);

    let wire_slot = Arc::new(Mutex::new("0".to_string()));
    let ws = wire_slot.clone();
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("u30"),
    )]));

    transport.set_handler(move |req| {
        let q = req.query();
        if req.method == "GET" {
            if q.contains("model_name") && q.contains("loginfo") {
                return Ok((
                    200,
                    r#"{"model_name":"MU5350","wa_inner_version":"BD_U30AirV1.0.0B03","cr_version":"","loginfo":"ok"}"#.to_string(),
                ));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"RD_U30"}"#.to_string()));
            }
            if q.contains("switch_sim_result") {
                return Ok((200, r#"{"switch_sim_result":"0"}"#.to_string()));
            }
            if q.contains("mc_modem_main_state,sim_slot") {
                let cur = ws.lock().unwrap().clone();
                return Ok((
                    200,
                    format!(
                        r#"{{"sim_slot":"{cur}","modem_main_state":"modem_init_complete"}}"#
                    ),
                ));
            }
            if q.contains("sms_cmd_status_info") {
                return Ok((200, r#"{"sms_cmd_status_result":"3"}"#.to_string()));
            }
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=SET_SIM_SLOT") {
                if body.contains("sim_slot=1") {
                    *ws.lock().unwrap() = "1".to_string();
                }
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
            if body.contains("goformId=SEND_SMS") {
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport.clone()), creds, 2_000_000);
    client
        .switch_sim(
            "192.168.0.1",
            SimCardOption::Sim2,
            SimSlotScheme::DualSlot01,
            false,
            3.0,
        )
        .await
        .unwrap();
    let reqs = transport.recorded_requests();
    let sw_post = reqs
        .iter()
        .rev()
        .find(|(_, _, b)| b.contains("SET_SIM_SLOT"))
        .unwrap();
    assert!(sw_post.2.contains("sim_slot=1&") || sw_post.2.ends_with("sim_slot=1"));

    client
        .send_sms(
            "192.168.0.1",
            "10010",
            "YE",
            Some(SimCardOption::Sim1),
            SimSlotScheme::DualSlot01,
            0,
            100,
            false,
            now,
            tz,
        )
        .await
        .unwrap();
    let reqs = transport.recorded_requests();
    let sms_post = reqs
        .iter()
        .rev()
        .find(|(_, _, b)| b.contains("SEND_SMS"))
        .unwrap();
    assert!(sms_post.2.contains("sim_slot=0"));

    // Probe preservation across t760GenericCmdList
    transport.set_handler(|req| {
        if req.query().contains("device_market_name") {
            return Ok((
                200,
                r#"{"model_name":"ZM9000","device_market_name":"U30 Air","wa_inner_version":"BD_ZM9000_V1.0","dual_sim_support":"1","sim_slot":"0","ppp_status":"ipv4_connected","network_type":"5G"}"#.to_string(),
            ));
        }
        Ok((
            200,
            r#"{"model_name":"ZM9000","wa_inner_version":"BD_ZM9000_V1.0","sim_slot":"1","ppp_status":"ipv4_connected","network_type":"5G"}"#.to_string(),
        ))
    });
    client.reset_session();
    let probed1 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    let probed2 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(probed1.snapshot.device_family, ZteDeviceFamily::U30);
    assert_eq!(probed1.snapshot.device_display_name, "U30 Air");
    assert_eq!(probed1.snapshot.sim_slot_scheme, SimSlotScheme::DualSlot01);
    assert_eq!(probed2.snapshot.device_family, ZteDeviceFamily::U30);
    assert_eq!(probed2.snapshot.sim_slot_scheme, SimSlotScheme::DualSlot01);
    assert_eq!(probed2.snapshot.active_sim, Some(SimCardOption::Sim2));

    // Captive portal JSON on cached IP rejects & evicts cache
    transport.set_handler(|_| Ok((200, r#"{"status":"ok","portal":"hotel-wifi"}"#.to_string())));
    assert_eq!(
        client
            .fetch_overview("192.168.0.1", true)
            .await
            .unwrap_err(),
        RouterClientError::NotF50Pro {
            found: String::new()
        }
    );

    // Ledger namespace isolation
    let ledger = TrafficLedgerStore::new(prefs, "ledger", tz);
    ledger.ingest_reading(
        Some(SimCardOption::EsimCM),
        "",
        "modem_init_complete",
        false,
        Some(5 * GIB),
        Some(0),
        Some(1000),
        SimSlotScheme::F50ProDualPhysicalAndEsim,
        now,
    );
    ledger.save_quota(
        SimCardOption::Sim1,
        SimSlotScheme::F50ProDualPhysicalAndEsim,
        100.0,
        1,
        now,
    );
    ledger.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(GIB),
        Some(0),
        Some(300),
        SimSlotScheme::DualSlot01,
        now + Duration::from_secs(10),
    );
    ledger.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(360),
        SimSlotScheme::DualSlot01,
        now + Duration::from_secs(70),
    );
    assert!(
        (ledger
            .summary(
                Some(SimCardOption::EsimCM),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
                now + Duration::from_secs(70)
            )
            .used_gb
            - 5.0)
            .abs()
            < 0.001
    );
    assert_eq!(
        ledger
            .summary(
                Some(SimCardOption::Sim1),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
                now + Duration::from_secs(70)
            )
            .quota_gb,
        100.0
    );
    assert!(
        (ledger
            .summary(
                Some(SimCardOption::Sim1),
                SimSlotScheme::DualSlot01,
                None,
                now + Duration::from_secs(70)
            )
            .used_gb
            - 1.0)
            .abs()
            < 0.001
    );
}

// ============================================================================
// 35. F40 (MU3650) RedCap: X-Requested-With, Connection:close, 0-LOGIN lock, zsidn cookie & 0-LOGIN bg guard
// ============================================================================
#[tokio::test]
async fn f40_red_cap_reactive_session_cookie_expiry_and_background_guard() {
    struct F40State {
        login_post_count: usize,
        loginfo_check_count: usize,
        active_zsidn: Option<String>,
        should_drop_next_get_once: bool,
        should_fail_acl: bool,
        login_result_code: String,
        expected_login_digest: Option<String>,
        locked_out: bool,
        recorded_headers: Vec<RecordedF40Header>,
    }

    type RecordedF40Header = (String, Option<String>, Option<String>, Option<String>);

    #[derive(Clone)]
    struct F40SessionTransport {
        state: Arc<Mutex<F40State>>,
    }

    impl F40SessionTransport {
        fn new() -> Self {
            Self {
                state: Arc::new(Mutex::new(F40State {
                    login_post_count: 0,
                    loginfo_check_count: 0,
                    active_zsidn: None,
                    should_drop_next_get_once: true,
                    should_fail_acl: true,
                    login_result_code: "0".to_string(),
                    expected_login_digest: None,
                    locked_out: false,
                    recorded_headers: Vec::new(),
                })),
            }
        }
    }

    #[async_trait]
    impl RouterHttpTransport for F40SessionTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let xrw = request.header("X-Requested-With").map(str::to_string);
            let conn = request.header("Connection").map(str::to_string);
            let cookie = request.header("Cookie").map(str::to_string);
            let has_referer = request.header("Referer").is_some();
            let q = request.query();

            let drop_now = {
                let mut g = self.state.lock().unwrap();
                g.recorded_headers.push((
                    request.url.clone(),
                    xrw.clone(),
                    conn.clone(),
                    cookie.clone(),
                ));
                if request.method == "GET" && g.should_drop_next_get_once {
                    g.should_drop_next_get_once = false;
                    true
                } else {
                    false
                }
            };
            if drop_now {
                return Err(RouterTransportError::ConnectionLost);
            }

            if xrw.as_deref() != Some("XMLHttpRequest") || !has_referer {
                return Ok(RouterHttpResponse::with_status_and_headers(
                    200,
                    Vec::new(),
                    Vec::new(),
                ));
            }

            if request.method == "POST" {
                let body = request.body_str();
                if body.contains("goformId=LOGIN") {
                    let (code, token) = {
                        let mut g = self.state.lock().unwrap();
                        g.login_post_count += 1;
                        if let Some(expected) = g.expected_login_digest.as_ref() {
                            if !body.contains(&format!("password={expected}")) {
                                g.locked_out = true;
                                return Ok(RouterHttpResponse::ok_json(r#"{"result":"3"}"#));
                            }
                        }
                        if g.login_result_code == "0" {
                            let tok = format!("ZSIDN_TOK_{}", g.login_post_count);
                            g.active_zsidn = Some(tok.clone());
                            ("0".to_string(), Some(tok))
                        } else {
                            (g.login_result_code.clone(), None)
                        }
                    };
                    let mut headers = Vec::new();
                    if let Some(tok) = token {
                        headers.push((
                            "Set-Cookie".to_string(),
                            format!("zsidn={tok}; HttpOnly"),
                        ));
                    }
                    return Ok(RouterHttpResponse::with_status_and_headers(
                        200,
                        headers,
                        format!(r#"{{"result":"{code}"}}"#).into_bytes(),
                    ));
                }
            }

            if q.contains("loginfo") {
                let (lock_time, rem) = {
                    let mut g = self.state.lock().unwrap();
                    g.loginfo_check_count += 1;
                    if g.locked_out {
                        ("300", "0")
                    } else if g.expected_login_digest.is_some() {
                        ("0", "1")
                    } else {
                        ("0", "5")
                    }
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"{lock_time}","psw_fail_num_str":"{rem}"}}"#,
                )));
            }
            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"F40_LD_NONCE"}"#));
            }
            if q.contains("psw_fail_num_str,login_lock_time") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#,
                ));
            }
            if q.contains("hostNameList") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"devices":[{"mac":"02:00:5e:10:00:77","hostname":"My-Pad"}]}"#,
                ));
            }
            if q.contains("queryDeviceAccessControlList")
                && self.state.lock().unwrap().should_fail_acl
            {
                return Err(RouterTransportError::Router(RouterClientError::HttpStatus(
                    404,
                )));
            }

            let is_authed = {
                let g = self.state.lock().unwrap();
                match (&g.active_zsidn, cookie.as_deref()) {
                    (Some(expected), Some(c)) => c.contains(&format!("zsidn={expected}")),
                    _ => false,
                }
            };
            if !is_authed {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000001","network_type":"","ppp_status":""}"#,
                ));
            }

            Ok(RouterHttpResponse::ok_json(
                r#"{
                  "model_name": "MU3650",
                  "device_market_name": "F40",
                  "wa_inner_version": "BD_ZTE_F40V1.0.0B05",
                  "imei": "860000000000001",
                  "network_type": "5G",
                  "ppp_status": "ipv4_ipv6_connected",
                  "network_signalbar": "4",
                  "wan_active_band": "NR5G BAND 78",
                  "Z5g_rsrp": "-85",
                  "Z5g_rsrq": "-11",
                  "Z5g_SINR": "18",
                  "modem_main_state": "modem_init_complete",
                  "battery_exist": "0",
                  "battery_value": "0",
                  "monthly_rx_bytes": 536870912,
                  "monthly_tx_bytes": 134217728,
                  "station_list": [{"mac_addr": "02:00:5e:10:00:77", "hostname": "unknown", "ip_addr": "192.168.0.10"}]
                }"#,
            ))
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().active_zsidn = None;
        }
    }

    let transport = F40SessionTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(Arc::new(transport.clone()), creds.clone(), 5_000_000);

    // 1. Unauthenticated F40 without saved password: retries dropped socket once, sends 0 LOGIN POSTs
    let locked = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(transport.state.lock().unwrap().login_post_count, 0);
    assert_eq!(locked.snapshot.device_family, ZteDeviceFamily::F40RedCap);
    assert!(locked.snapshot.requires_auth_for_read);
    assert!(locked.snapshot.is_locked_awaiting_read_password);
    assert_eq!(locked.snapshot.battery_percent, None);

    // 2. verifyGatewayAndOptionalAuth logs in, injects zsidn + Connection: close, returns unlocked snapshot
    let f40_tok = mock_input("f40");
    let unlocked = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(&f40_tok), false)
        .await
        .unwrap();
    assert_eq!(transport.state.lock().unwrap().login_post_count, 1);
    assert!(!unlocked.snapshot.is_locked_awaiting_read_password);
    assert!(unlocked.snapshot.is_connected);
    assert_eq!(unlocked.snapshot.primary_band.as_deref(), Some("N78"));
    assert_eq!(unlocked.snapshot.rsrp, Some(-85.0));
    assert_eq!(unlocked.snapshot.sinr, Some(18.0));
    assert_eq!(unlocked.snapshot.battery_percent, None);
    creds.save_password(&f40_tok, "192.168.0.1").unwrap();

    // 3. Subsequent polls reuse zsidn with 0 loginfo checks & 0 LOGIN POSTs
    let loginfo_before = transport.state.lock().unwrap().loginfo_check_count;
    let poll2 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    let poll3 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(poll2.snapshot.is_connected);
    assert!(poll3.snapshot.is_connected);
    {
        let g = transport.state.lock().unwrap();
        assert_eq!(g.login_post_count, 1);
        assert_eq!(g.loginfo_check_count, loginfo_before);
        let last_h = g.recorded_headers.last().unwrap();
        assert_eq!(last_h.2.as_deref(), Some("close"));
        assert!(last_h
            .3
            .as_deref()
            .unwrap_or("")
            .contains("zsidn=ZSIDN_TOK_1"));
    }

    // 4. Sequential fetchDevicesAndAcl degrades gracefully when ACL returns 404
    let dev_res = client
        .fetch_devices_and_acl(
            "192.168.0.1",
            &unlocked.raw_stations,
            "",
            &LocalNetworkIdentity::default(),
        )
        .await
        .unwrap();
    assert_eq!(dev_res.online.len(), 1);
    assert_eq!(dev_res.online[0].name, "My-Pad");

    // 5. Cookie expires: background allow_session_auth == false sends 0 LOGIN POSTs
    transport.state.lock().unwrap().active_zsidn = Some("SERVER_RESTARTED_NEW_EPOCH".to_string());
    let bg_sample = client.fetch_overview("192.168.0.1", false).await.unwrap();
    assert!(bg_sample.snapshot.is_locked_awaiting_read_password);
    assert_eq!(transport.state.lock().unwrap().login_post_count, 1);

    // 6. Foreground poll triggers exact 1 reactive re-login and unlocks
    let recovered = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(!recovered.snapshot.is_locked_awaiting_read_password);
    assert!(recovered.snapshot.is_connected);
    assert_eq!(transport.state.lock().unwrap().login_post_count, 2);

    // 7. Occupied router ("2") returns locked snapshot with error message instead of throwing offline
    {
        let mut g = transport.state.lock().unwrap();
        g.active_zsidn = Some("EXPIRED_AGAIN".to_string());
        g.login_result_code = "2".to_string();
    }
    let occupied = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(occupied.snapshot.is_locked_awaiting_read_password);
    assert!(occupied
        .snapshot
        .read_auth_error_message
        .unwrap_or_default()
        .contains("占用"));

    // 8. Explicit new password in `verify_gateway_and_optional_auth` probes with `allow_session_auth == false`
    //    so stale saved credentials never waste an attempt or trigger lockout before testing the new password;
    //    while empty/None `explicit_password` continues using saved credentials (`allow_session_auth == true`).
    let rotated_f40_tok = mock_input("f40_rotated_new");
    client.reset_session(); // `creds` still holds stale `f40_tok`!
    let posts_before_explicit = {
        let mut g = transport.state.lock().unwrap();
        g.active_zsidn = None;
        g.login_result_code = "0".to_string();
        g.locked_out = false;
        g.expected_login_digest =
            Some(ZteCrypto::login_password_digest(&rotated_f40_tok, "F40_LD_NONCE"));
        g.login_post_count
    };
    let rotated_unlocked = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(&rotated_f40_tok), false)
        .await
        .unwrap();
    assert!(!transport.state.lock().unwrap().locked_out);
    assert_eq!(
        transport.state.lock().unwrap().login_post_count,
        posts_before_explicit + 1
    );
    assert!(!rotated_unlocked.snapshot.is_locked_awaiting_read_password);
    assert!(rotated_unlocked.snapshot.is_connected);

    creds.save_password(&rotated_f40_tok, "192.168.0.1").unwrap();
    client.reset_session();
    let posts_before_saved = {
        let mut g = transport.state.lock().unwrap();
        g.active_zsidn = None;
        g.login_post_count
    };
    let saved_unlocked = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(""), false)
        .await
        .unwrap();
    assert_eq!(
        transport.state.lock().unwrap().login_post_count,
        posts_before_saved + 1
    );
    assert!(!saved_unlocked.snapshot.is_locked_awaiting_read_password);
}

// ============================================================================
// 36. Generic ZTE model: default read-only write block, experimental unlock & captive portal rejection
// ============================================================================
#[tokio::test]
async fn generic_zte_write_gate_experimental_unlock_and_captive_defense() {
    let transport = MockTransport::new();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("gen_zte"),
    )]));
    let login_count = Arc::new(Mutex::new(0usize));
    let lc = login_count.clone();
    let expected_ad = ZteCrypto::write_ad_signature("BD_ZTE_MU5120V1.0.0B02", "", "RD_GEN");

    transport.set_handler(move |req| {
        if req.host() == "192.168.1.1" {
            return Ok((200, r#"{"status":"ok","portal":"hotel-wifi"}"#.to_string()));
        }
        let q = req.query();
        if req.method == "GET" {
            if q.contains("loginfo") {
                return Ok((
                    200,
                    r#"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0.0B02","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.to_string(),
                ));
            }
            if q.contains("cmd=LD") {
                return Ok((200, r#"{"LD":"LD_GEN"}"#.to_string()));
            }
            if q.contains("cmd=RD") {
                return Ok((200, r#"{"RD":"RD_GEN"}"#.to_string()));
            }
            return Ok((
                200,
                r#"{
                  "model_name": "MU5120",
                  "wa_inner_version": "BD_ZTE_MU5120V1.0.0B02",
                  "cr_version": "",
                  "ppp_status": "ipv4_connected",
                  "network_type": "5G",
                  "battery_exist": "1",
                  "battery_value": "91"
                }"#
                .to_string(),
            ));
        } else if req.method == "POST" {
            let body = req.body_str();
            if body.contains("goformId=LOGIN") {
                *lc.lock().unwrap() += 1;
                return Ok((200, r#"{"result":"0"}"#.to_string()));
            }
            if body.contains("goformId=SET_MSG_READ") {
                assert!(body.contains(&format!("AD={expected_ad}")));
                return Ok((200, r#"{"result":"success"}"#.to_string()));
            }
        }
        Ok((200, "{}".to_string()))
    });

    let client = RouterClient::new(Arc::new(transport), creds, 5_000_000);

    // 1. Non-ZTE JSON rejected
    assert_eq!(
        client
            .fetch_overview("192.168.1.1", true)
            .await
            .unwrap_err(),
        RouterClientError::NotF50Pro {
            found: String::new()
        }
    );

    // 2. Unverified ZTE model reads cleanly
    let overview = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(overview.snapshot.device_family, ZteDeviceFamily::GenericZte);
    assert_eq!(
        overview.snapshot.write_support_tier,
        WriteSupportTier::UnverifiedReadOnly
    );
    assert_eq!(overview.snapshot.battery_percent, Some(91));

    // 3. Default allow_unverified_writes == false blocks writes locally before LD/LOGIN
    assert_eq!(
        client
            .mark_sms_read("192.168.0.1", "5", false)
            .await
            .unwrap_err(),
        RouterClientError::UnverifiedModelWriteBlocked("MU5120".to_string())
    );
    assert_eq!(*login_count.lock().unwrap(), 0);

    // 4. Experimental writes enabled permits signed write even with empty cr_version
    client
        .mark_sms_read("192.168.0.1", "5", true)
        .await
        .unwrap();
    assert_eq!(*login_count.lock().unwrap(), 1);
}

// ============================================================================
// 37. Recursive case-insensitive diagnostic payload redaction
// ============================================================================
#[test]
fn recursive_diagnostic_payload_redaction() {
    let k_wpa = ["WPA", "PSK"].concat();
    let k_pass = ["Pass", "phrase"].concat();
    let k_admin = ["admin_", "Pass", "word"].concat();
    let v_wifi = "DummyWifiValA";
    let v_nested_pass = "DummyNestedValB";
    let v_nested_admin = "DummyNestedValC";

    let raw_diagnostic = format!(
        r#"{{
          "model_name": "MU5350",
          "wa_inner_version": "BD_U30AirV1.0.0B03",
          "sms_unread_num": 3,
          "dl_qam_5g": "256QAM",
          "ppp_status": "ipv4_ipv6_connected",
          "sim_iccid": "89860111222233334444",
          "IMEI": "869988776655443",
          "user_ip_addr": "192.168.0.105",
          "m_ssid": "MyPrivateMiFi",
          "{k_wpa}": "{v_wifi}",
          "LD": "REDACT_LD_123",
          "rd": "REDACT_RD_456",
          "AD": "REDACT_AD_789",
          "station_list": [
            {{"mac_addr": "aa:bb:cc:dd:ee:ff", "ip_addr": "192.168.0.105", "hostname": "Alex-Mac"}}
          ],
          "lan_station_list": [
            {{"mac_addr": "11:22:33:44:55:66", "ip_addr": "192.168.0.106", "hostname": "USB-Host"}}
          ],
          "network_information": {{
            "Nr_bands": "N78",
            "Z5g_rsrp": "-81",
            "Imsi": "460019999888877",
            "MSISDN": "+8613800138000",
            "wan_ipaddr": "10.123.45.67",
            "ipv6_wan_addr": "2408:8207:1234::1",
            "bssid_mac": "de:ad:be:ef:00:01",
            "{k_pass}": "{v_nested_pass}",
            "{k_admin}": "{v_nested_admin}"
          }}
        }}"#
    );

    let redacted_str =
        TelemetryParser::redact_diagnostic_payload(raw_diagnostic.as_bytes()).unwrap();

    for sensitive in [
        "89860111222233334444",
        "869988776655443",
        "192.168.0.105",
        "192.168.0.106",
        "MyPrivateMiFi",
        v_wifi,
        "REDACT_LD_123",
        "REDACT_RD_456",
        "REDACT_AD_789",
        "aa:bb:cc:dd:ee:ff",
        "11:22:33:44:55:66",
        "460019999888877",
        "+8613800138000",
        "10.123.45.67",
        "2408:8207:1234::1",
        "de:ad:be:ef:00:01",
        v_nested_pass,
        v_nested_admin,
    ] {
        assert!(
            !redacted_str.contains(sensitive),
            "leaked sensitive value: {sensitive}"
        );
    }

    let obj: Value = serde_json::from_str(&redacted_str).unwrap();
    assert_eq!(obj["model_name"].as_str(), Some("MU5350"));
    assert_eq!(obj["wa_inner_version"].as_str(), Some("BD_U30AirV1.0.0B03"));
    assert_eq!(obj["sms_unread_num"].as_i64(), Some(3));
    assert_eq!(obj["dl_qam_5g"].as_str(), Some("256QAM"));
    assert_eq!(obj["ppp_status"].as_str(), Some("ipv4_ipv6_connected"));
    assert_eq!(obj["sim_iccid"].as_str(), Some("<redacted>"));
    assert_eq!(obj["IMEI"].as_str(), Some("<redacted>"));
    assert_eq!(obj["station_list"].as_str(), Some("<redacted>"));
    assert_eq!(obj["lan_station_list"].as_str(), Some("<redacted>"));
    assert_eq!(obj["LD"].as_str(), Some("<redacted>"));
    assert_eq!(obj["rd"].as_str(), Some("<redacted>"));
    assert_eq!(obj["AD"].as_str(), Some("<redacted>"));

    let nested = &obj["network_information"];
    assert_eq!(nested["Nr_bands"].as_str(), Some("N78"));
    assert_eq!(nested["Z5g_rsrp"].as_str(), Some("-81"));
    assert_eq!(nested["Imsi"].as_str(), Some("<redacted>"));
    assert_eq!(nested["MSISDN"].as_str(), Some("<redacted>"));
    assert_eq!(nested["wan_ipaddr"].as_str(), Some("<redacted>"));
    assert_eq!(nested["ipv6_wan_addr"].as_str(), Some("<redacted>"));
    assert_eq!(nested["bssid_mac"].as_str(), Some("<redacted>"));
    assert_eq!(nested[&k_pass].as_str(), Some("<redacted>"));
    assert_eq!(nested[&k_admin].as_str(), Some("<redacted>"));
}

// ============================================================================
// 38. MiFiViewModel multi-model orchestration: F40 lock gate & 0-LOGIN bg guard, single-SIM tab reset & experimental write toast
// ============================================================================
#[tokio::test]
async fn view_model_multi_model_f40_gate_single_sim_and_experimental_toast() {
    struct VmMultiState {
        mode: String,
        authed_zsidn: Option<String>,
        login_posts: usize,
        detail_gets: usize,
    }

    #[derive(Clone)]
    struct VmMultiTransport {
        state: Arc<Mutex<VmMultiState>>,
    }

    #[async_trait]
    impl RouterHttpTransport for VmMultiTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            let cookie = request.header("Cookie").map(str::to_string);
            let mode = self.state.lock().unwrap().mode.clone();

            if request.method == "POST" {
                if request.body_str().contains("goformId=LOGIN") {
                    let tok = {
                        let mut g = self.state.lock().unwrap();
                        g.login_posts += 1;
                        let t = format!("VM_ZSIDN_{}", g.login_posts);
                        g.authed_zsidn = Some(t.clone());
                        t
                    };
                    return Ok(RouterHttpResponse::with_status_and_headers(
                        200,
                        vec![("Set-Cookie".to_string(), format!("zsidn={tok}; HttpOnly"))],
                        br#"{"result":"0"}"#.to_vec(),
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
            }

            if q.contains("hostNameList")
                || q.contains("queryDeviceAccessControlList")
                || q.contains("sms_data_total")
            {
                self.state.lock().unwrap().detail_gets += 1;
                return Ok(RouterHttpResponse::ok_json("{}"));
            }
            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_VM"}"#));
            }
            if q.contains("cmd=RD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"RD":"RD_VM"}"#));
            }

            if mode == "f40" {
                if q.contains("loginfo") {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"model_name":"MU3650","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#,
                    ));
                }
                let has_valid = {
                    let g = self.state.lock().unwrap();
                    match (&g.authed_zsidn, cookie.as_deref()) {
                        (Some(exp), Some(c)) => c.contains(&format!("zsidn={exp}")),
                        _ => false,
                    }
                };
                if !has_valid {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000009","network_type":"","ppp_status":""}"#,
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","network_type":"5G","ppp_status":"ipv4_connected","modem_main_state":"modem_init_complete"}"#,
                ));
            } else if mode == "f50" {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU300","wa_inner_version":"BD_F50V1.0.0B10","ppp_status":"ipv4_connected","network_type":"5G"}"#,
                ));
            } else {
                if q.contains("loginfo") {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#,
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0","ppp_status":"ipv4_connected","network_type":"5G"}"#,
                ));
            }
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().authed_zsidn = None;
        }
    }

    let state = Arc::new(Mutex::new(VmMultiState {
        mode: "f40".to_string(),
        authed_zsidn: None,
        login_posts: 0,
        detail_gets: 0,
    }));
    let transport = VmMultiTransport {
        state: state.clone(),
    };
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let creds = Arc::new(InMemoryCredentialStore::new());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    );
    let client = RouterClient::new(Arc::new(transport), creds.clone(), 2_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds.clone(),
        client.clone(),
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            background_sampling: BackgroundSamplingConfig::new(
                true,
                60.0,
                1,
                20_000_000,
                15_000_000,
            ),
            ..Default::default()
        },
    );
    vm.start_monitoring();

    // 1. Unauthenticated F40 stays online in locked gate, skips detail GETs, sends 0 LOGIN POSTs
    vm.refresh_now().await;
    assert!(vm.is_online());
    assert_eq!(
        vm.snapshot().map(|s| s.is_locked_awaiting_read_password),
        Some(true)
    );
    assert_eq!(state.lock().unwrap().detail_gets, 0);
    assert_eq!(state.lock().unwrap().login_posts, 0);

    // 2. Saving credential unlocks F40; background sample NEVER triggers LOGIN after cookie expiry
    let f40_tok = mock_input("f40_vm");
    assert!(
        vm.save_and_test_connection("192.168.0.1", Some(&f40_tok))
            .await
    );
    assert_eq!(
        vm.snapshot().map(|s| s.is_locked_awaiting_read_password),
        Some(false)
    );
    let logins_after_unlock = state.lock().unwrap().login_posts;

    state.lock().unwrap().authed_zsidn = Some("EXPIRED".to_string());
    vm.perform_background_traffic_sample(false).await;
    assert_eq!(state.lock().unwrap().login_posts, logins_after_unlock);

    // Clearing saved password on F40 immediately refreshes back to locked gate
    vm.clear_saved_password(Some("192.168.0.1"));
    wait_until(Duration::from_secs(3), Duration::from_millis(2), || {
        vm.snapshot().map(|s| s.is_locked_awaiting_read_password) == Some(true)
    })
    .await;

    // 3. Single-SIM F50 hides SIM switching and resets selectedTab from Sim to Overview
    client.reset_session();
    state.lock().unwrap().mode = "f50".to_string();
    vm.set_selected_tab(MainTab::Sim);
    vm.refresh_now().await;
    assert_eq!(vm.current_sim_slot_scheme(), SimSlotScheme::SinglePhysical);
    assert!(!vm.supports_sim_switching());
    assert_eq!(vm.selected_tab(), MainTab::Overview);
    assert_eq!(
        prefs.get_string(pref_keys::SIM_SLOT_SCHEME).as_deref(),
        Some(SimSlotScheme::SinglePhysical.raw_value())
    );

    // 4. Generic ZTE write attempt shows actionable toast until experimental toggle is enabled
    client.reset_session();
    creds
        .save_password(&mock_input("gen_vm"), "192.168.0.1")
        .unwrap();
    state.lock().unwrap().mode = "generic".to_string();
    vm.refresh_now().await;
    assert_eq!(
        vm.snapshot().map(|s| s.write_support_tier),
        Some(WriteSupportTier::UnverifiedReadOnly)
    );

    let dev = ConnectedDevice::new(
        "02:00:5e:10:00:88",
        "02:00:5E:10:00:88",
        "02:00:5e:10:00:88",
        "Pad",
        "192.168.0.22",
        false,
    );
    assert!(!vm.rename_device(&dev, "NewPad").await);
    assert!(vm.toast_shows_open_settings());

    vm.set_allow_unverified_zte_writes(true);
    assert!(vm.allow_unverified_zte_writes());
    assert!(vm.rename_device(&dev, "NewPad").await);
}

// ============================================================================
// 39. Dual-channel AppUpdater isolates preview by default, merges CNB/GitHub channels & collapses badge
// ============================================================================
#[tokio::test]
async fn dual_channel_preview_and_stable_update_routing() {
    #[derive(Default)]
    struct DualState {
        cnb_stable_json: Option<(u16, String)>,
        cnb_preview_json: Option<(u16, String)>,
        github_latest_json: Option<(u16, String)>,
        github_list_json: Option<(u16, String)>,
        requested_urls: Vec<String>,
    }

    #[derive(Clone, Default)]
    struct DualChannelTransport {
        state: Arc<Mutex<DualState>>,
    }

    impl DualChannelTransport {
        fn reset_log(&self) {
            self.state.lock().unwrap().requested_urls.clear();
        }
        fn logged_paths(&self) -> Vec<String> {
            self.state.lock().unwrap().requested_urls.clone()
        }
    }

    #[async_trait]
    impl UpdaterHttpTransport for DualChannelTransport {
        async fn get_data(
            &self,
            url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            let entry = {
                let mut g = self.state.lock().unwrap();
                g.requested_urls.push(url.to_string());
                if url == AppUpdater::CNB_MANIFEST_URL {
                    g.cnb_stable_json.clone()
                } else if url == AppUpdater::CNB_PREVIEW_MANIFEST_URL {
                    g.cnb_preview_json.clone()
                } else if url.contains("api.github.com") && url.ends_with("/releases/latest") {
                    g.github_latest_json.clone()
                } else if url.contains("api.github.com") && url.contains("/releases?per_page=10") {
                    g.github_list_json.clone()
                } else {
                    None
                }
            };
            let (status_code, body) =
                entry.ok_or_else(|| AppUpdateError::NetworkFailed("unreachable".to_string()))?;
            Ok(UpdaterHttpResponse {
                status_code,
                body: body.into_bytes(),
            })
        }

        async fn download_file(
            &self,
            _url: &str,
            _dest: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            Err(AppUpdateError::NetworkFailed("unused".to_string()))
        }
    }

    struct FixedEnv109;
    impl UpdateEnvironmentProviding for FixedEnv109 {
        fn current_version(&self) -> &str {
            "1.0.9"
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("C:/Users/User/AppData/Local/Programs/MiFiBar/MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            true
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _s: &Path,
            _t: &Path,
            _d: &Path,
        ) -> Result<(), AppUpdateError> {
            Ok(())
        }
        fn terminate_current_app(&self) {}
    }

    let sha_a = "a".repeat(64);
    let sha_b = "b".repeat(64);
    let sha_c = "c".repeat(64);

    let transport = DualChannelTransport::default();
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let updater = AppUpdater::new(
        AppUpdater::default_sources(),
        Some(Arc::new(transport.clone())),
        Arc::new(WindowsPePackageVerifier),
        Arc::new(FixedEnv109),
    );
    let vm = MiFiViewModel::new(
        prefs.clone(),
        Arc::new(InMemoryCredentialStore::new()),
        RouterClient::new(
            Arc::new(MockTransport::new()),
            Arc::new(InMemoryCredentialStore::new()),
            5_000_000,
        ),
        TrafficLedgerStore::with_defaults(prefs.clone()),
        MiFiViewModelOptions {
            app_updater: updater,
            ..Default::default()
        },
    );

    // 1. Default includePrereleaseUpdates == false: never queries latest-windows-preview.json
    assert!(!vm.include_prerelease_updates());
    {
        let mut g = transport.state.lock().unwrap();
        g.cnb_stable_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.0.9",
                  "prerelease": false,
                  "release_notes": "Stable v1.0.9",
                  "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.0.9",
                  "exe_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe",
                  "sha256": "{sha_a}",
                  "size": 1024
                }}"#
            ),
        ));
        g.cnb_preview_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.1.0",
                  "prerelease": true,
                  "release_notes": "[preview] 新增中兴多机型适配",
                  "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
                  "exe_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup-preview.exe",
                  "sha256": "{sha_b}",
                  "size": 2048
                }}"#
            ),
        ));
    }

    vm.check_for_updates().await;
    assert_eq!(
        vm.update_state(),
        AppUpdateState::UpToDate {
            checked_version: "1.0.9".to_string()
        }
    );
    assert!(!vm.has_available_update_badge());
    assert_eq!(
        transport.logged_paths(),
        vec![AppUpdater::CNB_MANIFEST_URL.to_string()]
    );

    // 2. Enabling includePrereleaseUpdates discovers CNB preview v1.1.0
    transport.reset_log();
    vm.set_include_prerelease_updates(true);
    assert!(vm.include_prerelease_updates());
    assert_eq!(
        prefs.get_bool(pref_keys::INCLUDE_PRERELEASE_UPDATES),
        Some(true)
    );
    assert_eq!(vm.update_state(), AppUpdateState::Idle);

    vm.check_for_updates().await;
    let cnb_preview = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected Available(v1.1.0 preview), got {other:?}"),
    };
    assert_eq!(cnb_preview.version, "1.1.0");
    assert!(cnb_preview.is_prerelease);
    assert_eq!(cnb_preview.release_notes, "新增中兴多机型适配");
    assert_eq!(
        cnb_preview.download_urls,
        vec![
            "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup-preview.exe"
                .to_string()
        ]
    );
    assert!(vm.has_available_update_badge());

    // 3. Toggling back to false collapses uninstalled preview & turns off gear dot badge
    vm.set_include_prerelease_updates(false);
    assert!(!vm.include_prerelease_updates());
    assert_eq!(
        prefs.get_bool(pref_keys::INCLUDE_PRERELEASE_UPDATES),
        Some(false)
    );
    assert_eq!(vm.update_state(), AppUpdateState::Idle);
    assert!(!vm.has_available_update_badge());

    // 4. Preview 404 falls back to CNB latest-windows.json; turning preview OFF preserves stable update
    {
        let mut g = transport.state.lock().unwrap();
        g.cnb_preview_json = Some((404, "Not Found".to_string()));
        g.cnb_stable_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.1.0",
                  "prerelease": false,
                  "release_notes": "Promoted stable v1.1.0",
                  "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
                  "exe_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe",
                  "sha256": "{sha_b}",
                  "size": 2048
                }}"#
            ),
        ));
    }
    vm.set_include_prerelease_updates(true);
    vm.check_for_updates().await;
    let fallback_stable = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected fallback stable v1.1.0, got {other:?}"),
    };
    assert_eq!(fallback_stable.version, "1.1.0");
    assert!(!fallback_stable.is_prerelease);

    vm.set_include_prerelease_updates(false);
    assert_eq!(
        vm.update_state(),
        AppUpdateState::Available(fallback_stable)
    );
    assert!(vm.has_available_update_badge());

    // 5. Higher stable (v1.1.1) beats older preview (v1.1.0) on CNB
    vm.set_include_prerelease_updates(true);
    {
        let mut g = transport.state.lock().unwrap();
        g.cnb_preview_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.1.0",
                  "prerelease": true,
                  "release_notes": "Old preview",
                  "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
                  "exe_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup-preview.exe",
                  "sha256": "{sha_b}",
                  "size": 2048
                }}"#
            ),
        ));
        g.cnb_stable_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.1.1",
                  "prerelease": false,
                  "release_notes": "Newer stable hotfix",
                  "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.1",
                  "exe_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe",
                  "sha256": "{sha_c}",
                  "size": 2096
                }}"#
            ),
        ));
    }
    vm.check_for_updates().await;
    let higher_stable = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected higher stable v1.1.1, got {other:?}"),
    };
    assert_eq!(higher_stable.version, "1.1.1");
    assert!(!higher_stable.is_prerelease);

    // 6. CNB unreachable -> falls back to GitHub /releases?per_page=10:
    //    filters draft == true, mac-v1.2.5 tag, and entries lacking Windows .exe
    {
        let mut g = transport.state.lock().unwrap();
        g.cnb_preview_json = None;
        g.cnb_stable_json = None;
        g.github_list_json = Some((
            200,
            format!(
                r#"[
                  {{
                    "tag_name": "v1.3.0",
                    "body": "Unpublished draft",
                    "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.3.0",
                    "draft": true,
                    "prerelease": true,
                    "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/draft.exe"}}]
                  }},
                  {{
                    "tag_name": "mac-v1.2.5",
                    "body": "macOS hotfix tag",
                    "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/mac-v1.2.5",
                    "draft": false,
                    "prerelease": false,
                    "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/mactag.exe"}}]
                  }},
                  {{
                    "tag_name": "v1.2.4",
                    "body": "macOS zip only",
                    "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.4",
                    "draft": false,
                    "prerelease": true,
                    "assets": [{{"name": "MiFiBar-macOS-universal.zip", "size": 3000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/mac.zip"}}]
                  }},
                  {{
                    "tag_name": "v1.1.2",
                    "body": "[Prerelease] GitHub preview build",
                    "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.2",
                    "draft": false,
                    "prerelease": true,
                    "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2100, "digest": "sha256:{sha_b}", "browser_download_url": "https://example.com/v112-win.exe"}}]
                  }},
                  {{
                    "tag_name": "v1.0.9",
                    "body": "Old stable",
                    "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.9",
                    "draft": false,
                    "prerelease": false,
                    "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/v109-win.exe"}}]
                  }}
                ]"#
            ),
        ));
    }

    vm.check_for_updates().await;
    let gh_preview = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected GitHub preview v1.1.2, got {other:?}"),
    };
    assert_eq!(gh_preview.version, "1.1.2");
    assert!(gh_preview.is_prerelease);
    assert_eq!(gh_preview.release_notes, "GitHub preview build");
    assert_eq!(
        gh_preview.download_urls,
        vec!["https://example.com/v112-win.exe".to_string()]
    );

    transport.state.lock().unwrap().github_list_json = Some((
        200,
        format!(
            r#"[
              {{
                "tag_name": "v1.1.2",
                "body": "Older preview",
                "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.2",
                "draft": false,
                "prerelease": true,
                "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2100, "digest": "sha256:{sha_b}", "browser_download_url": "https://example.com/v112-win.exe"}}]
              }},
              {{
                "tag_name": "v1.1.3",
                "body": "Newer stable release",
                "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.3",
                "draft": false,
                "prerelease": false,
                "assets": [{{"name": "MiFiBar-Windows-x64-setup.exe", "size": 2200, "digest": "sha256:{sha_c}", "browser_download_url": "https://example.com/v113-win.exe"}}]
              }}
            ]"#
        ),
    ));

    vm.check_for_updates().await;
    let gh_higher_stable = match vm.update_state() {
        AppUpdateState::Available(r) => r,
        other => panic!("expected GitHub higher stable v1.1.3, got {other:?}"),
    };
    assert_eq!(gh_higher_stable.version, "1.1.3");
    assert!(!gh_higher_stable.is_prerelease);

    // 7. Preview-installed client on stable channel (`includePrereleaseUpdates == false`):
    //    CNB `latest-windows.json` 404 + GitHub `releases/latest` is an older/equal macOS-only
    //    release (`v1.0.9`, no `.exe`) -> reports UpToDate instead of MissingDownloadAsset;
    //    a newer `v1.2.0` release missing `.exe` still surfaces MissingDownloadAsset.
    vm.set_include_prerelease_updates(false);
    {
        let mut g = transport.state.lock().unwrap();
        g.cnb_stable_json = Some((404, "Not Found".to_string()));
        g.github_latest_json = Some((
            200,
            format!(
                r#"{{
                  "tag_name": "v1.0.9",
                  "body": "macOS-only baseline",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.9",
                  "draft": false,
                  "prerelease": false,
                  "assets": [{{"name": "MiFiBar-macOS-universal.zip", "size": 2000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/mac-109.zip"}}]
                }}"#
            ),
        ));
    }
    vm.check_for_updates().await;
    assert_eq!(
        vm.update_state(),
        AppUpdateState::UpToDate {
            checked_version: "1.0.9".to_string()
        }
    );

    transport.state.lock().unwrap().github_latest_json = Some((
        200,
        format!(
            r#"{{
              "tag_name": "v1.2.0",
              "body": "Broken newer release without Windows installer",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.0",
              "draft": false,
              "prerelease": false,
              "assets": [{{"name": "MiFiBar-macOS-universal.zip", "size": 2000, "digest": "sha256:{sha_a}", "browser_download_url": "https://example.com/mac-120.zip"}}]
            }}"#
        ),
    ));
    vm.check_for_updates().await;
    match vm.update_state() {
        AppUpdateState::Failed { message, .. } => {
            assert!(message.contains("Windows 安装包"));
        }
        other => panic!("expected MissingDownloadAsset failure for newer v1.2.0, got {other:?}"),
    }
}

// ============================================================================
// 40. UTF-8 multi-byte boundary safety in Set-Cookie, digest & tag_name slicing
// ============================================================================
#[tokio::test]
async fn utf8_multibyte_boundary_safety_in_cookie_and_updater() {
    #[derive(Clone, Default)]
    struct HeaderTransport;

    #[async_trait]
    impl RouterHttpTransport for HeaderTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            if request.method == "GET" && (q.contains("LD") || q.contains("model_name")) {
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","LD":"LD_UTF8","loginfo":"no"}"#.to_vec(),
                });
            }
            if request.method == "POST" {
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    // Multi-byte Chinese char at byte 0..3 crosses slice index 6 if sliced naively.
                    headers: vec![
                        ("Set-Cookie".to_string(), "中=1; Path=/".to_string()),
                        ("Set-Cookie".to_string(), "中文测试=2; zsidn=safe_tok_42; Path=/".to_string()),
                    ],
                    body: br#"{"result":"0"}"#.to_vec(),
                });
            }
            Ok(RouterHttpResponse {
                status_code: 200,
                headers: Vec::new(),
                body: b"{}".to_vec(),
            })
        }

        fn reset_cookies(&self) {}
    }

    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("utf8_cookie"),
    )]));
    let client = RouterClient::new(Arc::new(HeaderTransport), creds, 1_000_000);
    client
        .ensure_authenticated("192.168.0.1", None, false)
        .await
        .expect("multi-byte UTF-8 Set-Cookie must not panic");

    #[derive(Clone)]
    struct Utf8UpdateTransport;

    #[async_trait]
    impl UpdaterHttpTransport for Utf8UpdateTransport {
        async fn get_data(
            &self,
            url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            if url.contains("github.com") {
                return Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: br#"{
                      "tag_name": "v1.2.3",
                      "body": "utf8 digest test",
                      "html_url": "https://example.com/r",
                      "draft": false,
                      "prerelease": false,
                      "assets": [{
                        "name": "MiFiBar-Windows-x64-setup.exe",
                        "size": 1024,
                        "digest": "\u4e2dsha256:bad",
                        "browser_download_url": "https://example.com/setup.exe"
                      }]
                    }"#
                    .to_vec(),
                });
            }
            Ok(UpdaterHttpResponse {
                status_code: 200,
                body: br#"{
                  "tag_name": "\u4e2dwin-v1.2.3",
                  "html_url": "https://example.com/r",
                  "download_url": "https://example.com/setup.exe",
                  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
                }"#
                .to_vec(),
            })
        }

        async fn download_file(
            &self,
            _url: &str,
            _destination: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            Err(AppUpdateError::NetworkFailed("unused".to_string()))
        }
    }

    let gh = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    );
    let gh_rel = gh
        .fetch_latest_release(&Utf8UpdateTransport, false)
        .await
        .expect("multi-byte digest must not panic");
    assert_eq!(gh_rel.inline_sha256_hex, None);

    let sm = StaticManifestUpdateSource::new(
        "CNB",
        "https://cnb.example/latest-windows.json",
        None,
    );
    let sm_res = sm.fetch_latest_release(&Utf8UpdateTransport, false).await;
    assert!(
        matches!(sm_res, Err(AppUpdateError::InvalidReleasePayload)),
        "multi-byte tag must fail cleanly without UTF-8 slice panic, got {sm_res:?}"
    );
}

// ============================================================================
// 41. reset_session_preserving_ip cancels removed IP's in-flight LOGIN task
// ============================================================================
#[tokio::test]
async fn reset_session_preserving_ip_cancels_removed_ip_inflight_auth() {
    #[derive(Clone)]
    struct BlockingLoginTransport {
        login_started: Arc<tokio::sync::Notify>,
    }

    #[async_trait]
    impl RouterHttpTransport for BlockingLoginTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            if request.method == "GET" && (q.contains("LD") || q.contains("model_name")) {
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","LD":"LD_BLOCK","loginfo":"no"}"#.to_vec(),
                });
            }
            if request.method == "POST" {
                self.login_started.notify_waiters();
                tokio::time::sleep(Duration::from_secs(30)).await;
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"result":"0"}"#.to_vec(),
                });
            }
            Ok(RouterHttpResponse {
                status_code: 200,
                headers: Vec::new(),
                body: b"{}".to_vec(),
            })
        }

        fn reset_cookies(&self) {}
    }

    let started = Arc::new(tokio::sync::Notify::new());
    let transport = Arc::new(BlockingLoginTransport {
        login_started: started.clone(),
    });
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("cancel_ip"),
    )]));
    let client = RouterClient::new(transport, creds, 1_000_000);

    let client_bg = client.clone();
    let waiter = tokio::spawn(async move {
        client_bg
            .ensure_authenticated("192.168.0.1", None, false)
            .await
    });

    tokio::time::timeout(Duration::from_secs(2), started.notified())
        .await
        .expect("in-flight LOGIN should have started");

    // Switching gateway preserves 192.168.8.1 and must abort + cancel 192.168.0.1 in-flight auth.
    client.reset_session_preserving_ip(Some("192.168.8.1"));

    let res = tokio::time::timeout(Duration::from_secs(2), waiter)
        .await
        .expect("cancelled auth waiter must resolve promptly")
        .unwrap();
    assert!(matches!(res, Err(RouterClientError::Cancelled)));
}

// ============================================================================
// 42. Multi-model parser, redactor, MU3353 T760 route, multi-batch diagnostics & hardware_version caching
// ============================================================================
#[tokio::test]
async fn multimodel_parser_and_protocol_parity_fixes() {
    // 1. Non-MU3356: Lte_ca_status inactive literals ("0"/"off"/"deactivated") stay 5G SA;
    //    wan_active_band pure LTE string does not fabricate "N3".
    for inactive in ["0", "off", "deactivated", "ca_deactivated", "false", "inactive"] {
        let json = format!(
            r#"{{
              "model_name": "MU300",
              "wa_inner_version": "BD_F50V1.0.0B10",
              "ppp_status": "ipv4_connected",
              "network_type": "5G",
              "Lte_ca_status": "{inactive}",
              "wan_active_band": "LTE BAND 3"
            }}"#
        );
        let snap = TelemetryParser::parse_overview(json.as_bytes(), None)
            .unwrap()
            .snapshot;
        assert_eq!(snap.network_badge, "5G SA", "Lte_ca_status={inactive}");
        assert_eq!(
            snap.primary_band, None,
            "pure LTE wan_active_band must not fabricate N3"
        );
    }

    // Active Lte_ca_status + NR5G wan_active_band still detects 5G NSA + N78.
    let nsa_json = br#"{
      "model_name": "MU300",
      "wa_inner_version": "BD_F50V1.0.0B10",
      "ppp_status": "ipv4_connected",
      "network_type": "5G",
      "Lte_ca_status": "1",
      "wan_active_band": "LTE BAND 3, NR5G BAND 78"
    }"#;
    let nsa_snap = TelemetryParser::parse_overview(nsa_json, None)
        .unwrap()
        .snapshot;
    assert_eq!(nsa_snap.network_badge, "5G NSA");
    assert_eq!(nsa_snap.primary_band.as_deref(), Some("N78"));

    // 2. Empty capability key ("dual_sim_support": "") must not override profile fallback_scheme.
    let u30_profile = ZteDeviceProfile::new(
        ZteDeviceFamily::U30,
        "MU5350",
        SimSlotScheme::DualSlot01,
        WriteSupportTier::Verified,
        false,
        None,
        Some("U30 Air".to_string()),
    );
    let empty_cap_json = br#"{
      "model_name": "MU5350",
      "wa_inner_version": "BD_U30AirV1.0.0B03",
      "dual_sim_support": "",
      "ppp_status": "ipv4_connected",
      "network_type": "5G"
    }"#;
    let empty_cap_snap = TelemetryParser::parse_overview(empty_cap_json, Some(&u30_profile))
        .unwrap()
        .snapshot;
    assert_eq!(empty_cap_snap.sim_slot_scheme, SimSlotScheme::DualSlot01);

    // 3. "ZTE F50 Pro" market name matches F50Pro (ahead of F50).
    let f50_pro_oem = br#"{
      "model_name": "ZTE_OEM",
      "device_market_name": "ZTE F50 Pro",
      "wa_inner_version": "BD_OEMV1.0.0B01",
      "ppp_status": "ipv4_connected",
      "network_type": "5G"
    }"#;
    let oem_snap = TelemetryParser::parse_overview(f50_pro_oem, None)
        .unwrap()
        .snapshot;
    assert_eq!(oem_snap.device_family, ZteDeviceFamily::F50Pro);

    // 4. Diagnostic redactor redacts passwd and zsidn keys case-insensitively.
    let redacted = TelemetryParser::redact_diagnostic_payload(
        br#"{"Passwd":"secret1","zsidn":"sid_xyz","model_name":"MU3356"}"#,
    )
    .unwrap();
    assert!(redacted.contains("\"<redacted>\""));
    assert!(!redacted.contains("secret1"));
    assert!(!redacted.contains("sid_xyz"));

    // 5. MU3353 routes through T760_GENERIC_CMD_LIST (cold start = 2 GETs, steady state = 1 GET)
    //    preserving hardware_version & cold-start SIM capabilities, and multi-batch diagnostic snapshot
    //    merges non-empty values across all supplementary lists with recursive redaction.
    let fail_sim_batch = Arc::new(Mutex::new(false));
    let fail_sim_flag = fail_sim_batch.clone();
    let t_mu3353 = MockTransport::new();
    t_mu3353.set_handler(move |req| {
        let q = req.query();
        if q.contains("Z5g_rsrp") {
            Ok((
                200,
                r#"{
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "ppp_status": "ipv4_ipv6_connected",
                  "network_type": "SA",
                  "Z5g_rsrp": "-83",
                  "Z5g_rsrq": "-9",
                  "Z5g_SINR": "21",
                  "wan_active_band": "NR5G BAND 78",
                  "monthly_rx_bytes": "3000",
                  "monthly_tx_bytes": "2000",
                  "cpu_temp": "45000",
                  "network_information": ""
                }"#
                .to_string(),
            ))
        } else if q.contains("device_market_name") {
            Ok((
                200,
                r#"{
                  "model_name": "MU3353",
                  "device_market_name": "F50 Pro",
                  "imei": "860000111122223",
                  "sim_iccid": "89860123456789012345",
                  "hardware_version": "F50ProV2HW"
                }"#
                .to_string(),
            ))
        } else if q.contains("nr5g_action_band") {
            Ok((
                200,
                r#"{
                  "nr5g_action_band": "n78",
                  "nr5g_pci": "123",
                  "pm_sensor_mdm": "44",
                  "realtime_rx_bytes": "1200",
                  "Z5g_rsrp": ""
                }"#
                .to_string(),
            ))
        } else if q.contains("cur_sim_slot") {
            if *fail_sim_flag.lock().unwrap() {
                return Err(RouterTransportError::TimedOut);
            }
            Ok((
                200,
                r#"{
                  "cur_sim_slot": "1",
                  "sim_card_type": "esim",
                  "user_ip_addr": "192.168.0.55"
                }"#
                .to_string(),
            ))
        } else {
            Ok((
                200,
                r#"{
                  "model_name": "MU3353",
                  "hardware_version": "F50ProV2HW",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "is_support_psim": "1",
                  "is_support_esim_cm": "1",
                  "is_support_esim_ct": "1",
                  "is_support_esim_cu": "1",
                  "ppp_status": "ipv4_ipv6_connected",
                  "network_type": "SA",
                  "network_information": "",
                  "cpu_temperature": "",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": ""
                }"#
                .to_string(),
            ))
        }
    });
    let c_mu3353 = RouterClient::new(
        Arc::new(t_mu3353.clone()),
        Arc::new(InMemoryCredentialStore::new()),
        1_000_000,
    );
    let cold_3353 = c_mu3353
        .fetch_overview("192.168.0.1", false)
        .await
        .unwrap();
    let cold_reqs = t_mu3353.recorded_requests();
    assert_eq!(
        cold_reqs.len(),
        2,
        "MU3353 cold start should probe via OVERVIEW_CMD_LIST then fetch T760_GENERIC_CMD_LIST"
    );
    assert!(cold_reqs[0].1.contains("network_information") && !cold_reqs[0].1.contains("Z5g_rsrp"));
    assert!(cold_reqs[1].1.contains("Z5g_rsrp") && cold_reqs[1].1.contains("monthly_rx_bytes"));
    assert_eq!(cold_3353.snapshot.device_family, ZteDeviceFamily::F50Pro);
    assert_eq!(cold_3353.snapshot.hardware_version, "F50ProV2HW");
    assert_eq!(cold_3353.snapshot.primary_band.as_deref(), Some("N78"));
    assert_eq!(cold_3353.snapshot.rsrp, Some(-83.0));
    assert_eq!(cold_3353.snapshot.sinr, Some(21.0));
    assert_eq!(cold_3353.snapshot.cpu_temp_c, Some(45));
    assert_eq!(cold_3353.rx_bytes, Some(3000));
    assert_eq!(cold_3353.tx_bytes, Some(2000));
    assert_eq!(
        cold_3353.snapshot.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU,
        ]
    );

    let warm_3353 = c_mu3353
        .fetch_overview("192.168.0.1", false)
        .await
        .unwrap();
    let warm_reqs = t_mu3353.recorded_requests();
    assert_eq!(warm_reqs.len(), 3);
    assert!(warm_reqs[2].1.contains("Z5g_rsrp"));
    assert_eq!(warm_3353.snapshot.hardware_version, "F50ProV2HW");
    assert_eq!(
        warm_3353.snapshot.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU,
        ]
    );

    let diag_start_len = t_mu3353.recorded_requests().len();
    let merged_diag = c_mu3353
        .fetch_redacted_diagnostic_json("192.168.0.1")
        .await
        .unwrap();
    let all_after_diag = t_mu3353.recorded_requests();
    let diag_urls: Vec<&str> = all_after_diag[diag_start_len..]
        .iter()
        .map(|r| r.1.as_str())
        .collect();
    assert_eq!(diag_urls.len(), 5);
    let unique_diag_urls: HashSet<&str> = diag_urls.iter().copied().collect();
    assert_eq!(unique_diag_urls.len(), 5);
    let merged_val: Value = serde_json::from_str(&merged_diag).unwrap();
    assert_eq!(merged_val["Z5g_rsrp"], "-83");
    assert_eq!(merged_val["nr5g_action_band"], "n78");
    assert_eq!(merged_val["pm_sensor_mdm"], "44");
    assert_eq!(merged_val["cur_sim_slot"], "1");
    assert_eq!(merged_val["hardware_version"], "F50ProV2HW");
    assert_eq!(merged_val["imei"], "<redacted>");
    assert_eq!(merged_val["sim_iccid"], "<redacted>");
    assert_eq!(merged_val["user_ip_addr"], "<redacted>");

    *fail_sim_batch.lock().unwrap() = true;
    let degraded_diag = c_mu3353
        .fetch_redacted_diagnostic_json("192.168.0.1")
        .await
        .unwrap();
    let degraded_val: Value = serde_json::from_str(&degraded_diag).unwrap();
    assert_eq!(degraded_val["Z5g_rsrp"], "-83");
    assert_eq!(degraded_val["nr5g_action_band"], "n78");
    assert!(degraded_val.get("cur_sim_slot").is_none());

    // 6. Non-MU3356 (MU300) caches hardware_version from cold start onto subsequent polls
    //    whose T760_GENERIC_CMD_LIST omits hardware_version.
    let poll_idx = Arc::new(Mutex::new(0usize));
    let pi = poll_idx.clone();
    let t_mu300 = MockTransport::new();
    t_mu300.set_handler(move |req| {
        let mut idx = pi.lock().unwrap();
        *idx += 1;
        if req.query().contains("hardware_version") {
            Ok((
                200,
                r#"{
                  "model_name": "MU300",
                  "hardware_version": "F50HW2.0",
                  "wa_inner_version": "BD_F50V1.0.0B10",
                  "ppp_status": "ipv4_connected",
                  "network_type": "5G"
                }"#
                .to_string(),
            ))
        } else {
            Ok((
                200,
                r#"{
                  "model_name": "MU300",
                  "wa_inner_version": "BD_F50V1.0.0B10",
                  "ppp_status": "ipv4_connected",
                  "network_type": "5G"
                }"#
                .to_string(),
            ))
        }
    });
    let c_mu300 = RouterClient::new(
        Arc::new(t_mu300),
        Arc::new(InMemoryCredentialStore::new()),
        1_000_000,
    );
    let _first = c_mu300.fetch_overview("192.168.0.1", false).await.unwrap();
    let second = c_mu300.fetch_overview("192.168.0.1", false).await.unwrap();
    assert_eq!(second.snapshot.hardware_version, "F50HW2.0");
}

// ============================================================================
// 43. F40 read-auth: cookie reset on expiry, lock-loop latch & ACL pre-read auth
// ============================================================================
#[tokio::test]
async fn f40_read_auth_resets_cookies_latches_errors_and_authenticates_acl_preread() {
    #[derive(Clone, Default)]
    struct F40AuditTransport {
        state: Arc<Mutex<F40AuditState>>,
    }

    #[derive(Default)]
    struct F40AuditState {
        reset_cookie_calls: usize,
        login_posts: usize,
        acl_reads: usize,
        auth_before_acl: bool,
        force_still_locked: bool,
        force_duplicate_user: bool,
        session_expired_once: bool,
        authenticated: bool,
    }

    #[async_trait]
    impl RouterHttpTransport for F40AuditTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            let mut g = self.state.lock().unwrap();
            if request.method == "POST" {
                let body = request.body_str();
                if body.contains("goformId=LOGIN") {
                    g.login_posts += 1;
                    if g.force_duplicate_user {
                        return Ok(RouterHttpResponse {
                            status_code: 200,
                            headers: Vec::new(),
                            body: br#"{"result":"2"}"#.to_vec(),
                        });
                    }
                    g.authenticated = true;
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers: vec![("Set-Cookie".to_string(), "zsidn=f40_sid".to_string())],
                        body: br#"{"result":"0"}"#.to_vec(),
                    });
                }
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"result":"success"}"#.to_vec(),
                });
            }

            if q.contains("LD") {
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"model_name":"U10S Pro","wa_inner_version":"BD_F40V1.0.0B01","cr_version":"","LD":"LD_F40","loginfo":"no"}"#.to_vec(),
                });
            }
            if q.contains("cmd=RD") {
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"RD":"RD_F40"}"#.to_vec(),
                });
            }
            if q.contains("queryDeviceAccessControlList") {
                g.acl_reads += 1;
                g.auth_before_acl = g.authenticated;
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#.to_vec(),
                });
            }
            if !g.authenticated || g.force_still_locked || g.session_expired_once {
                if g.session_expired_once {
                    g.session_expired_once = false;
                    g.authenticated = false;
                }
                return Ok(RouterHttpResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"model_name":"U10S Pro","wa_inner_version":"BD_F40V1.0.0B01","loginfo":"no"}"#.to_vec(),
                });
            }
            Ok(RouterHttpResponse {
                status_code: 200,
                headers: Vec::new(),
                body: br#"{"model_name":"U10S Pro","wa_inner_version":"BD_F40V1.0.0B01","loginfo":"ok","ppp_status":"ipv4_connected","network_type":"LTE","network_signalbar":"4"}"#.to_vec(),
            })
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().reset_cookie_calls += 1;
        }
    }

    let transport = F40AuditTransport::default();
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("f40_guard"),
    )]));
    let client = RouterClient::new(Arc::new(transport.clone()), creds, 1_000_000);

    // 1. Initial foreground poll logs in once and unlocks.
    let first = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(!first.snapshot.is_locked_awaiting_read_password);
    assert_eq!(transport.state.lock().unwrap().login_posts, 1);

    // 2. Session expires on next poll -> must call reset_cookies() before re-login.
    transport.state.lock().unwrap().session_expired_once = true;
    let recovered = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(!recovered.snapshot.is_locked_awaiting_read_password);
    assert!(transport.state.lock().unwrap().reset_cookie_calls >= 1);
    assert_eq!(transport.state.lock().unwrap().login_posts, 2);

    // 3. If router still stays locked after login -> latches error, next poll sends 0 LOGIN POSTs.
    {
        let mut g = transport.state.lock().unwrap();
        g.force_still_locked = true;
        g.authenticated = false;
    }
    let locked_snap = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(locked_snap.snapshot.is_locked_awaiting_read_password);
    assert!(locked_snap.snapshot.read_auth_error_message.is_some());
    let logins_after_latch = transport.state.lock().unwrap().login_posts;

    let latched_again = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(latched_again.snapshot.is_locked_awaiting_read_password);
    assert!(latched_again.snapshot.read_auth_error_message.is_some());
    assert_eq!(
        transport.state.lock().unwrap().login_posts,
        logins_after_latch,
        "latched read-auth error must stop repeated 2.5s LOGIN POST spam"
    );

    // 4. DuplicateUser latches error until clear_read_auth_latch().
    client.clear_read_auth_latch(None);
    {
        let mut g = transport.state.lock().unwrap();
        g.force_still_locked = false;
        g.force_duplicate_user = true;
        g.authenticated = false;
    }
    let dup_snap = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(dup_snap.snapshot.is_locked_awaiting_read_password);
    assert!(dup_snap
        .snapshot
        .read_auth_error_message
        .as_deref()
        .unwrap_or("")
        .contains("网页后台"));
    let logins_after_dup = transport.state.lock().unwrap().login_posts;
    let _ = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(
        transport.state.lock().unwrap().login_posts,
        logins_after_dup,
        "DuplicateUser latch must stop repeated LOGIN attempts"
    );

    // 5. F40 block_device authenticates BEFORE ACL pre-read GET.
    client.clear_read_auth_latch(None);
    {
        let mut g = transport.state.lock().unwrap();
        g.force_duplicate_user = false;
        g.authenticated = false;
        g.auth_before_acl = false;
    }
    let victim = ConnectedDevice::new(
        "aa:bb:cc:dd:ee:11",
        "AA:BB:CC:DD:EE:11",
        "aa:bb:cc:dd:ee:11",
        "TestPhone",
        "192.168.0.55",
        false,
    );
    let local_id = LocalNetworkIdentity::new(
        HashSet::from(["192.168.0.2".to_string()]),
        HashSet::from(["11:22:33:44:55:66".to_string()]),
    );
    client
        .block_device("192.168.0.1", &victim, "192.168.0.2", &local_id, false)
        .await
        .expect("F40 block_device should authenticate before ACL pre-read");
    assert!(
        transport.state.lock().unwrap().auth_before_acl,
        "F40 must authenticate prior to queryDeviceAccessControlList"
    );
}

// ============================================================================
// 44. Ledger corrupt f64 timestamp safety, ICCID reset increment & batch UI snapshot
// ============================================================================
#[test]
fn ledger_corrupt_timestamp_iccid_reset_increment_and_batch_snapshot() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 12, 6, 12, 0, 0).unwrap();

    // 1. Corrupt huge f64 timestamp in stored ledger JSON must not panic on load or summary.
    let corrupt_json = br#"{
      "records": {
        "slot:11": {
          "cardKey": "slot:11",
          "simOptionRaw": "11",
          "usedBytes": 1073741824,
          "storedCycleKey": 20261201,
          "monthlyUsedBytes": 1073741824,
          "storedMonthKey": 202612,
          "dailyUsedBytes": 536870912,
          "storedDayKey": 20261206,
          "lastRawBytes": 1073741824,
          "lastSampleAt": 1e300,
          "quotaGB": 100.0,
          "resetDay": 1,
          "storedCycleStart": 1e300,
          "pendingDropCount": 0,
          "needsReanchor": false
        }
      }
    }"#;
    prefs.set_bytes(TrafficLedgerStore::DEFAULT_STORAGE_KEY, corrupt_json);
    let corrupt_store =
        TrafficLedgerStore::new(prefs.clone(), TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
    let s = corrupt_store.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::F50ProDualPhysicalAndEsim,
        None,
        t0,
    );
    assert!((s.used_gb - 1.0).abs() < 0.01);

    // 2. ICCID recovery after baseband counter reset during empty-ICCID fallback preserves net increment.
    let prefs2 = Arc::new(InMemoryPreferencesStore::new());
    let store = TrafficLedgerStore::new(prefs2, TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
    // Establish ICCID entry at 2 GiB raw / 2 GiB cycle used.
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860011223344556677",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(100),
        SimSlotScheme::SinglePhysical,
        t0,
    );
    // ICCID temporarily vanishes while baseband resets to 0.3 GiB, then grows to 0.8 GiB (+0.5 GiB).
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(300 * 1024 * 1024),
        Some(0),
        Some(160),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(60),
    );
    // Double-beat confirmation after baseband drop -> triggers reset on fallback slot.
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(800 * 1024 * 1024),
        Some(0),
        Some(220),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(120),
    );
    // ICCID returns at 1.0 GiB raw (+0.2 GiB after fallback's 0.8 GiB).
    store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860011223344556677",
        "modem_init_complete",
        false,
        Some(GIB),
        Some(0),
        Some(280),
        SimSlotScheme::SinglePhysical,
        t0 + Duration::from_secs(180),
    );
    let recovered = store.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t0 + Duration::from_secs(180),
    );
    assert!(
        recovered.used_gb > 2.5,
        "fallback slot net usage across baseband reset must be preserved, got {} GB",
        recovered.used_gb
    );

    // 3. batch_ui_snapshot matches individual ledger queries.
    let batch = store.batch_ui_snapshot(
        &[SimCardOption::Sim1],
        SimSlotScheme::SinglePhysical,
        Some(SimCardOption::Sim1),
        None,
        t0 + Duration::from_secs(180),
    );
    assert_eq!(batch.card_summaries.len(), 1);
    assert!((batch.active_traffic.used_gb - recovered.used_gb).abs() < 1e-6);
    assert!(
        (batch.total_today_gb
            - store.total_today_used_gb(
                &[SimCardOption::Sim1],
                SimSlotScheme::SinglePhysical,
                t0 + Duration::from_secs(180)
            ))
        .abs()
            < 1e-6
    );

    // 4. with_defaults follows system timezone without panicking.
    let sys_store = TrafficLedgerStore::with_defaults(Arc::new(InMemoryPreferencesStore::new()));
    sys_store.refresh_system_time_zone_if_following();
}

// ============================================================================
// 45. Updater .sha256 filtering, win-v* backup fallback, non-2xx guard & staging cleanup
// ============================================================================
#[tokio::test]
async fn updater_sha256_filtering_hotfix_fallback_non2xx_and_staging_cleanup() {
    #[derive(Clone)]
    struct HotfixTransport {
        installer_bytes: Vec<u8>,
        installer_sha: String,
    }

    #[async_trait]
    impl UpdaterHttpTransport for HotfixTransport {
        async fn get_data(
            &self,
            url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            if url.contains("releases/latest") {
                // /releases/latest points to older v1.1.0 without win-v1.1.9.
                return Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: br#"{
                      "tag_name": "v1.1.0",
                      "body": "Old latest",
                      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.0",
                      "draft": false,
                      "prerelease": false,
                      "assets": [
                        {"name": "MiFiBar-Windows-x64-setup.exe", "size": 100, "browser_download_url": "https://gh.example/old.exe"},
                        {"name": "MiFiBar-macOS-universal.zip.sha256", "size": 64, "browser_download_url": "https://gh.example/mac.zip.sha256"},
                        {"name": "MiFiBar-macOS.dmg.sha256", "size": 64, "browser_download_url": "https://gh.example/mac.dmg.sha256"}
                      ]
                    }"#
                    .to_vec(),
                });
            }
            if url.contains("releases?per_page=10") {
                return Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: format!(
                        r#"[
                          {{
                            "tag_name": "win-v1.1.9",
                            "body": "Windows hotfix",
                            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.1.9",
                            "draft": false,
                            "prerelease": false,
                            "assets": [
                              {{
                                "name": "MiFiBar-Windows-x64-setup.exe",
                                "size": {},
                                "digest": "sha256:{}",
                                "browser_download_url": "https://gh.example/win-v119.exe"
                              }}
                            ]
                          }}
                        ]"#,
                        self.installer_bytes.len(),
                        self.installer_sha
                    )
                    .into_bytes(),
                });
            }
            if url.contains("cnb.example") {
                return Ok(UpdaterHttpResponse {
                    status_code: 200,
                    body: format!(
                        r#"{{
                          "tag_name": "win-v1.1.9",
                          "prerelease": false,
                          "release_notes": "Hotfix primary",
                          "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.1.9",
                          "download_url": "https://cnb.example/broken-404.exe",
                          "sha256": "{}",
                          "size": {}
                        }}"#,
                        self.installer_sha,
                        self.installer_bytes.len()
                    )
                    .into_bytes(),
                });
            }
            Ok(UpdaterHttpResponse {
                status_code: 404,
                body: b"not found".to_vec(),
            })
        }

        async fn download_file(
            &self,
            url: &str,
            destination: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            if url.contains("broken-404") {
                return Ok(404);
            }
            std::fs::write(destination, &self.installer_bytes)
                .map_err(|e| AppUpdateError::NetworkFailed(e.to_string()))?;
            Ok(200)
        }
    }

    let mut payload = b"MZ".to_vec();
    payload.extend_from_slice(&[0x90u8; 256]);
    let actual_sha = {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        h.update(&payload);
        format!("{:x}", h.finalize())
    };

    let transport = Arc::new(HotfixTransport {
        installer_bytes: payload,
        installer_sha: actual_sha,
    });

    // 1. .sha256 3rd fallback skips macOS .zip.sha256 and .dmg.sha256 on Windows.
    let gh = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    );
    let latest_rel = gh.fetch_latest_release(transport.as_ref(), false).await.unwrap();
    assert!(
        latest_rel.sha256_download_urls.is_empty(),
        "Windows updater must never pick .zip.sha256 or .dmg.sha256 fallback"
    );

    // 2. Primary CNB download fails -> GitHub backup resolves single-platform hotfix `win-v1.1.9`
    //    via /releases?per_page=10 and completes verification + install!
    #[derive(Default)]
    struct DummyEnv {
        launched: Mutex<bool>,
    }
    impl UpdateEnvironmentProviding for DummyEnv {
        fn current_version(&self) -> &str {
            "1.1.1"
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("C:\\MiFiBar\\MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            true
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _staged: &Path,
            _target: &Path,
            _dir: &Path,
        ) -> Result<(), AppUpdateError> {
            *self.launched.lock().unwrap() = true;
            Ok(())
        }
        fn terminate_current_app(&self) {}
    }

    let env = Arc::new(DummyEnv::default());
    let updater = AppUpdater::new(
        vec![
            Arc::new(StaticManifestUpdateSource::new(
                "CNB",
                "https://cnb.example/latest-windows.json",
                None,
            )),
            Arc::new(gh),
        ],
        Some(transport),
        Arc::new(WindowsPePackageVerifier),
        env.clone(),
    );

    let release = updater
        .check_for_updates(false)
        .await
        .unwrap()
        .expect("expected available hotfix 1.1.9");
    assert_eq!(release.version, "1.1.9");
    updater
        .download_verify_and_install(&release, &|_| {})
        .await
        .expect("hotfix GitHub backup download & PE verify must succeed");
    assert!(*env.launched.lock().unwrap());

    // 3. cleanup_stale_staging_dirs removes old mifibar-update-* staging dirs cleanly.
    let stale_dir = std::env::temp_dir().join(format!(
        "mifibar-update-stale-test-{}",
        std::process::id()
    ));
    std::fs::create_dir_all(&stale_dir).unwrap();
    std::fs::write(stale_dir.join("dummy.exe"), b"MZ").unwrap();
    AppUpdater::cleanup_stale_staging_dirs(Duration::ZERO);
    assert!(
        !stale_dir.exists(),
        "stale mifibar-update-* dir should be removed when age >= max_age"
    );
}

// ============================================================================
// 46. ViewModel non-Tokio callbacks, uncached fresh_local_identity, snapshot export & draft dedup
// ============================================================================
#[tokio::test]
async fn view_model_non_tokio_callbacks_fresh_identity_and_snapshot_export() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("vm_audit"),
    )]));
    let transport = MockTransport::new();
    transport.set_handler(|req| {
        let q = req.query();
        if req.method == "GET" && q.contains("network_type") {
            return Ok((
                200,
                r#"{
                  "model_name": "MU3356",
                  "wa_inner_version": "F50ProV1.0.0B28",
                  "cr_version": "MU3356V1.0.0B28",
                  "is_support_psim": "1",
                  "sim_slot": "11",
                  "ppp_status": "ipv4_connected",
                  "network_type": "5G",
                  "network_signalbar": "5",
                  "flux_realtime_rx_thrpt": 1250000,
                  "flux_realtime_tx_thrpt": 250000,
                  "station_list": [
                    {"mac_addr": "aa:bb:cc:dd:ee:99", "hostname": "MyLaptop", "ip_addr": "192.168.0.88"}
                  ]
                }"#
                .to_string(),
            ));
        }
        Ok((200, "{}".to_string()))
    });

    let fresh_calls = Arc::new(Mutex::new(0usize));
    let fc = fresh_calls.clone();
    let route_monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    )
    .with_local_identity_override(Arc::new(|| {
        LocalNetworkIdentity::new(HashSet::new(), HashSet::new())
    }))
    .with_fresh_local_identity_override(Arc::new(move || {
        *fc.lock().unwrap() += 1;
        // Live MAC matches the target device so self-block guard MUST trigger!
        LocalNetworkIdentity::new(
            HashSet::new(),
            HashSet::from(["aa:bb:cc:dd:ee:99".to_string()]),
        )
    }));

    let client = RouterClient::new(Arc::new(transport), creds.clone(), 1_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: route_monitor.clone(),
            ..MiFiViewModelOptions::default()
        },
    );
    vm.start_monitoring();
    vm.popover_did_open();
    vm.refresh_now().await;

    // 1. Trigger OS callbacks from a plain non-Tokio OS thread — must NEVER panic.
    let rm_thread = route_monitor.clone();
    std::thread::spawn(move || {
        rm_thread.trigger_network_change();
        rm_thread.trigger_will_sleep();
        rm_thread.trigger_sleep_or_wake();
    })
    .join()
    .expect("non-Tokio OS thread invoking route_monitor callbacks must not panic");

    // 2. block_device must query fresh_local_identity (uncached) and refuse self-block.
    let dev = ConnectedDevice::new(
        "aa:bb:cc:dd:ee:99",
        "AA:BB:CC:DD:EE:99",
        "aa:bb:cc:dd:ee:99",
        "MyLaptop",
        "192.168.0.88",
        false,
    );
    let blocked = vm.block_device(&dev).await;
    assert!(!blocked, "live fresh MAC match must prevent self-block");
    assert!(*fresh_calls.lock().unwrap() >= 1);

    // 3. CACHED_SNAPSHOT persisted to prefs strips volatile download/upload speed fields.
    if let Some(raw_cached) = prefs.get_bytes("com.mifibar.cache.lastSnapshot") {
        let cached: OverviewSnapshot = serde_json::from_slice(&raw_cached).unwrap();
        assert_eq!(cached.download_mbps, None);
        assert_eq!(cached.upload_mbps, None);
    }

    // 4. export_view_state_snapshot parity & set_sms_draft fires once (0 when unchanged).
    let notify_count = Arc::new(Mutex::new(0usize));
    let nc = notify_count.clone();
    vm.set_on_state_changed(Some(Arc::new(move || {
        *nc.lock().unwrap() += 1;
    })));
    vm.set_sms_draft("10001".to_string(), "hello");
    assert_eq!(*notify_count.lock().unwrap(), 1);
    vm.set_sms_draft("10001".to_string(), "hello");
    assert_eq!(
        *notify_count.lock().unwrap(),
        1,
        "identical sms draft must not re-fire state_changed"
    );

    let exported = vm.export_view_state_snapshot();
    assert_eq!(exported.sms_draft_recipient, "10001");
    assert_eq!(exported.sms_draft_body, "hello");
    assert_eq!(exported.gateway_ip, vm.gateway_ip());
    assert_eq!(vm.signal_bars_4(), 4);
}


// ============================================================================
// 47. Ledger ICCID migration: stale fallback guard & cross-midnight day_bytes preservation
// ============================================================================
#[test]
fn ledger_iccid_migration_guards_stale_fallback_and_preserves_midnight_delta() {
    let tz = CivilTimeZone::utc_plus_hours(8);

    // 1. Stale fallback slot (previous_card_key != fallback_slot_key) must NOT inflate ICCID usage.
    let prefs1 = Arc::new(InMemoryPreferencesStore::new());
    let t_day = tz.make_time(2026, 12, 6, 12, 0, 0).unwrap();
    let seed_store =
        TrafficLedgerStore::new(prefs1.clone(), TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
    seed_store.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860099998888777766",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(400),
        SimSlotScheme::SinglePhysical,
        t_day - Duration::from_secs(60),
    );
    // Inject a stale fallback record whose lastRawBytes < existing.lastRawBytes while lastObservedCardKey stays iccid.
    let fb_key = TrafficLedgerStore::fallback_slot_key(
        SimCardOption::Sim1,
        SimSlotScheme::SinglePhysical,
    );
    let mut persisted: Value =
        serde_json::from_slice(&prefs1.get_bytes(TrafficLedgerStore::DEFAULT_STORAGE_KEY).unwrap())
            .unwrap();
    let mut stale_rec = persisted["records"]["iccid:89860099998888777766"].clone();
    stale_rec["cardKey"] = Value::String(fb_key.clone());
    stale_rec["usedBytes"] = Value::from(400 * 1024 * 1024u64);
    stale_rec["monthlyUsedBytes"] = Value::from(400 * 1024 * 1024u64);
    stale_rec["dailyUsedBytes"] = Value::from(400 * 1024 * 1024u64);
    stale_rec["lastRawBytes"] = Value::from(512 * 1024 * 1024u64);
    persisted["records"][&fb_key] = stale_rec;
    prefs1.set_bytes(
        TrafficLedgerStore::DEFAULT_STORAGE_KEY,
        &serde_json::to_vec(&persisted).unwrap(),
    );

    let store1 = TrafficLedgerStore::new(prefs1, TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
    store1.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860099998888777766",
        "modem_init_complete",
        false,
        Some(2 * GIB + 200 * 1024 * 1024),
        Some(0),
        Some(500),
        SimSlotScheme::SinglePhysical,
        t_day,
    );
    let s1 = store1.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t_day,
    );
    // Must be ~2.195 GiB (2.0 + 0.195), NOT ~2.586 GiB (which would mean stale 400 MiB was merged).
    assert!(
        (s1.used_gb - 2.1953).abs() < 0.02,
        "stale fallback slot must not be merged when previous_card_key != fallback_slot_key, got {} GB",
        s1.used_gb
    );

    // 2. Cross-midnight usage during temporary empty ICCID preserves day_bytes without double counting.
    let prefs2 = Arc::new(InMemoryPreferencesStore::new());
    let store2 = TrafficLedgerStore::new(prefs2, TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
    let t_2355 = tz.make_time(2026, 12, 6, 23, 55, 0).unwrap();
    let t_2358 = tz.make_time(2026, 12, 6, 23, 58, 0).unwrap();
    let t_0001 = tz.make_time(2026, 12, 7, 0, 1, 0).unwrap();
    let t_0005 = tz.make_time(2026, 12, 7, 0, 5, 0).unwrap();
    let t_0010 = tz.make_time(2026, 12, 7, 0, 10, 0).unwrap();

    // Seed ICCID at 2.0 GiB on Dec 6 23:55.
    store2.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860077776666555544",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(1000),
        SimSlotScheme::SinglePhysical,
        t_2355,
    );
    // ICCID temporarily absent at 23:58 -> fallback slot anchors at 2.0 GiB.
    store2.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(1180),
        SimSlotScheme::SinglePhysical,
        t_2358,
    );
    // Post-midnight anchor sample while ICCID still absent (00:01) settles Dec 7 day boundary.
    store2.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(2 * GIB),
        Some(0),
        Some(1360),
        SimSlotScheme::SinglePhysical,
        t_0001,
    );
    // Still absent at Dec 7 00:05 -> grows by +0.3 GiB purely inside Dec 7.
    store2.ingest_reading(
        Some(SimCardOption::Sim1),
        "",
        "modem_init_complete",
        false,
        Some(2 * GIB + 307 * 1024 * 1024),
        Some(0),
        Some(1600),
        SimSlotScheme::SinglePhysical,
        t_0005,
    );
    // ICCID returns at Dec 7 00:10 at +0.1 GiB further (total 2.4 GiB raw).
    store2.ingest_reading(
        Some(SimCardOption::Sim1),
        "89860077776666555544",
        "modem_init_complete",
        false,
        Some(2 * GIB + 410 * 1024 * 1024),
        Some(0),
        Some(1900),
        SimSlotScheme::SinglePhysical,
        t_0010,
    );
    let s2 = store2.summary(
        Some(SimCardOption::Sim1),
        SimSlotScheme::SinglePhysical,
        None,
        t_0010,
    );
    // Today (Dec 7) must credit ~0.40 GiB (0.30 during absence + 0.10 after return), not just 0.10!
    assert!(
        (s2.daily_used_gb - 0.400).abs() < 0.02,
        "cross-midnight fallback day_bytes must be preserved, got {} GB",
        s2.daily_used_gb
    );
    // Cycle total must be ~2.40 GiB (no double counting).
    assert!(
        (s2.used_gb - 2.400).abs() < 0.02,
        "cross-midnight cycle total must not double-count, got {} GB",
        s2.used_gb
    );
}

// ============================================================================
// 48. Pre-terminate write-lock guard on update, underscore band tokens & CR SMS normalization
// ============================================================================
#[tokio::test]
async fn update_pre_terminate_write_lock_guard_band_underscore_and_cr_normalization() {
    // 1. Underscore 5G band prefixes normalize identically to hyphenated ones.
    assert_eq!(
        TelemetryParser::normalize_band_token("NR5G_NSA 78", "N").as_deref(),
        Some("N78")
    );
    assert_eq!(
        TelemetryParser::normalize_band_token("NR5G_SA 41", "N").as_deref(),
        Some("N41")
    );
    assert_eq!(
        TelemetryParser::normalize_band_token("5G_NSA 78", "N").as_deref(),
        Some("N78")
    );
    assert_eq!(
        TelemetryParser::normalize_band_token("5G_SA 28", "N").as_deref(),
        Some("N28")
    );

    // 2. Standalone CR ('\r') normalizes to '\n' consistently with CRLF.
    assert_eq!(
        SmsComposerHelper::normalize_newlines("a\rb\r\nc\nd"),
        "a\nb\nc\nd"
    );
    assert_eq!(
        SmsComposerHelper::counter_info("a\rb\r\nc").code_units,
        5
    );

    // 3. ViewModel install_available_update re-checks !is_write_locked() after download+verify
    //    and refuses to launch installer / terminate if a router write started mid-download.
    let mut payload = b"MZ".to_vec();
    payload.extend_from_slice(&[0x90u8; 128]);
    let actual_sha = {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        h.update(&payload);
        format!("{:x}", h.finalize())
    };

    #[derive(Clone)]
    struct MidWriteTransport {
        payload: Vec<u8>,
        sha: String,
        on_download: Arc<dyn Fn() + Send + Sync>,
    }

    #[async_trait]
    impl UpdaterHttpTransport for MidWriteTransport {
        async fn get_data(
            &self,
            _url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            Ok(UpdaterHttpResponse {
                status_code: 200,
                body: format!(
                    r#"{{
                      "tag_name": "v1.9.0",
                      "prerelease": false,
                      "release_notes": "guard test",
                      "html_url": "https://example.com/r",
                      "download_url": "https://example.com/setup.exe",
                      "sha256": "{}",
                      "size": {}
                    }}"#,
                    self.sha,
                    self.payload.len()
                )
                .into_bytes(),
            })
        }

        async fn download_file(
            &self,
            _url: &str,
            destination: &Path,
            on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            on_progress(0.5);
            // Simulate a router write lock becoming active while the download is in progress.
            (self.on_download)();
            std::fs::write(destination, &self.payload)
                .map_err(|e| AppUpdateError::NetworkFailed(e.to_string()))?;
            on_progress(1.0);
            Ok(200)
        }
    }

    #[derive(Default)]
    struct GuardEnv {
        launched: Mutex<bool>,
        terminated: Mutex<bool>,
    }
    impl UpdateEnvironmentProviding for GuardEnv {
        fn current_version(&self) -> &str {
            "1.1.1"
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("C:\\MiFiBar\\MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            true
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _staged: &Path,
            _target: &Path,
            _dir: &Path,
        ) -> Result<(), AppUpdateError> {
            *self.launched.lock().unwrap() = true;
            Ok(())
        }
        fn terminate_current_app(&self) {
            *self.terminated.lock().unwrap() = true;
        }
    }

    let vm_slot: Arc<Mutex<Option<MiFiViewModel>>> = Arc::new(Mutex::new(None));
    let vm_slot_cb = vm_slot.clone();
    let transport = Arc::new(MidWriteTransport {
        payload,
        sha: actual_sha,
        on_download: Arc::new(move || {
            if let Some(vm) = vm_slot_cb.lock().unwrap().as_ref() {
                vm.set_is_write_busy(true);
            }
        }),
    });
    let env = Arc::new(GuardEnv::default());
    let updater = AppUpdater::new(
        vec![Arc::new(StaticManifestUpdateSource::new(
            "CNB",
            "https://example.com/latest.json",
            None,
        ))],
        Some(transport),
        Arc::new(WindowsPePackageVerifier),
        env.clone(),
    );
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(Arc::new(MockTransport::new()), creds.clone(), 1_000_000);
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client,
        ledger,
        MiFiViewModelOptions {
            app_updater: updater,
            ..MiFiViewModelOptions::default()
        },
    );
    *vm_slot.lock().unwrap() = Some(vm.clone());

    vm.check_for_updates().await;
    assert!(matches!(vm.update_state(), AppUpdateState::Available(_)));

    vm.install_available_update().await;
    assert!(
        !*env.launched.lock().unwrap() && !*env.terminated.lock().unwrap(),
        "must not launch installer or terminate while a router write lock became active mid-download"
    );
    match vm.update_state() {
        AppUpdateState::Failed {
            message,
            fallback_release,
        } => {
            assert!(message.contains("正在执行随身 Wi-Fi 操作"));
            assert!(fallback_release.is_some());
        }
        other => panic!("expected WriteOperationInProgress failure, got {other:?}"),
    }
}

// ============================================================================
// 49. WindowsArm64 updater prefers arm64 installer, falls back to x64/generic .exe, rejects macOS
// ============================================================================
#[tokio::test]
async fn windows_arm64_updater_prefers_arm64_and_falls_back_to_x64_without_matching_macos() {
    struct StaticJsonTransport {
        body: String,
    }

    #[async_trait]
    impl UpdaterHttpTransport for StaticJsonTransport {
        async fn get_data(
            &self,
            _url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            Ok(UpdaterHttpResponse {
                status_code: 200,
                body: self.body.as_bytes().to_vec(),
            })
        }

        async fn download_file(
            &self,
            _url: &str,
            _destination_path: &Path,
            _on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            Ok(200)
        }
    }

    let arm_source = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsArm64,
    );
    let x64_source = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    );

    // 1. Both arm64 and x64 installers present -> WindowsArm64 prefers arm64 + arm64 sha256;
    //    WindowsX64 stays strictly on x64 + x64 sha256.
    let both_arch_json = r#"{
      "tag_name": "v1.2.2",
      "body": "Dual-arch Windows release",
      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.2",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "MiFiBar-macOS-universal.zip", "size": 5000, "browser_download_url": "https://example.com/mac.zip"},
        {"name": "MiFiBar-Windows-x64-setup.exe", "size": 4000, "browser_download_url": "https://example.com/win-x64.exe"},
        {"name": "MiFiBar-Windows-x64-setup.exe.sha256", "size": 64, "browser_download_url": "https://example.com/win-x64.exe.sha256"},
        {"name": "MiFiBar-Windows-arm64-setup.exe", "size": 4100, "browser_download_url": "https://example.com/win-arm64.exe"},
        {"name": "MiFiBar-Windows-arm64-setup.exe.sha256", "size": 64, "browser_download_url": "https://example.com/win-arm64.exe.sha256"}
      ]
    }"#;
    let both_transport = StaticJsonTransport {
        body: both_arch_json.to_string(),
    };
    let arm_prefer = arm_source
        .fetch_latest_release(&both_transport, false)
        .await
        .unwrap();
    assert_eq!(
        arm_prefer.download_urls,
        vec!["https://example.com/win-arm64.exe".to_string()]
    );
    assert_eq!(
        arm_prefer.sha256_download_urls,
        vec!["https://example.com/win-arm64.exe.sha256".to_string()]
    );
    let x64_prefer = x64_source
        .fetch_latest_release(&both_transport, false)
        .await
        .unwrap();
    assert_eq!(
        x64_prefer.download_urls,
        vec!["https://example.com/win-x64.exe".to_string()]
    );
    assert_eq!(
        x64_prefer.sha256_download_urls,
        vec!["https://example.com/win-x64.exe.sha256".to_string()]
    );

    // 2. Single x64 Windows installer (production layout) -> WindowsArm64 falls back smoothly
    //    to MiFiBar-Windows-x64-setup.exe and pairs with its x64 .sha256 sidecar.
    let single_x64_json = r#"{
      "tag_name": "v1.2.3",
      "body": "Single Windows x64 installer compatible with Win11 ARM64",
      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.3",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "MiFiBar-macOS-universal.zip", "size": 5000, "browser_download_url": "https://example.com/mac.zip"},
        {"name": "MiFiBar-macOS-universal.zip.sha256", "size": 64, "browser_download_url": "https://example.com/mac.zip.sha256"},
        {"name": "MiFiBar-Windows-x64-setup.exe", "size": 4200, "browser_download_url": "https://example.com/MiFiBar-Windows-x64-setup.exe"},
        {"name": "MiFiBar-Windows-x64-setup.exe.sha256", "size": 64, "browser_download_url": "https://example.com/MiFiBar-Windows-x64-setup.exe.sha256"}
      ]
    }"#;
    let arm_fallback = arm_source
        .fetch_latest_release(
            &StaticJsonTransport {
                body: single_x64_json.to_string(),
            },
            false,
        )
        .await
        .unwrap();
    assert_eq!(arm_fallback.version, "1.2.3");
    assert_eq!(
        arm_fallback.download_urls,
        vec!["https://example.com/MiFiBar-Windows-x64-setup.exe".to_string()]
    );
    assert_eq!(
        arm_fallback.sha256_download_urls,
        vec!["https://example.com/MiFiBar-Windows-x64-setup.exe.sha256".to_string()]
    );

    // 3. Generic Windows .exe + non-exact Windows .sha256 -> WindowsArm64 falls back cleanly.
    let generic_exe_json = r#"{
      "tag_name": "v1.2.4",
      "body": "Generic Windows installer",
      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.4",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "MiFiBar-macOS-universal.zip", "size": 5000, "browser_download_url": "https://example.com/mac.zip"},
        {"name": "MiFiBar-setup.exe", "size": 4300, "browser_download_url": "https://example.com/MiFiBar-setup.exe"},
        {"name": "windows-installer.sha256", "size": 64, "browser_download_url": "https://example.com/windows-installer.sha256"}
      ]
    }"#;
    let arm_generic = arm_source
        .fetch_latest_release(
            &StaticJsonTransport {
                body: generic_exe_json.to_string(),
            },
            false,
        )
        .await
        .unwrap();
    assert_eq!(
        arm_generic.download_urls,
        vec!["https://example.com/MiFiBar-setup.exe".to_string()]
    );
    assert_eq!(
        arm_generic.sha256_download_urls,
        vec!["https://example.com/windows-installer.sha256".to_string()]
    );

    // 4. macOS-only release -> WindowsArm64 strictly rejects .zip/.dmg.
    let macos_only_json = r#"{
      "tag_name": "v1.2.5",
      "body": "macOS only",
      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.5",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "MiFiBar-macOS-universal.zip", "size": 5000, "browser_download_url": "https://example.com/mac.zip"},
        {"name": "MiFiBar-macOS-universal.dmg", "size": 5100, "browser_download_url": "https://example.com/mac.dmg"},
        {"name": "MiFiBar-macOS-universal.zip.sha256", "size": 64, "browser_download_url": "https://example.com/mac.zip.sha256"}
      ]
    }"#;
    let mac_err = arm_source
        .fetch_latest_release(
            &StaticJsonTransport {
                body: macos_only_json.to_string(),
            },
            false,
        )
        .await
        .unwrap_err();
    assert_eq!(
        mac_err,
        AppUpdateError::MissingDownloadAssetAtVersion("1.2.5".to_string())
    );

    // 5. ARM64-only release -> WindowsX64 still strictly rejects arm64-only .exe.
    let arm_only_json = r#"{
      "tag_name": "v1.2.6",
      "body": "ARM64 only",
      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.6",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "MiFiBar-Windows-arm64-setup.exe", "size": 4100, "browser_download_url": "https://example.com/win-arm64.exe"},
        {"name": "MiFiBar-Windows-arm64-setup.exe.sha256", "size": 64, "browser_download_url": "https://example.com/win-arm64.exe.sha256"}
      ]
    }"#;
    let x64_err = x64_source
        .fetch_latest_release(
            &StaticJsonTransport {
                body: arm_only_json.to_string(),
            },
            false,
        )
        .await
        .unwrap_err();
    assert_eq!(
        x64_err,
        AppUpdateError::MissingDownloadAssetAtVersion("1.2.6".to_string())
    );
}

// ============================================================================
// 50. Open-panel disk-write coalescing for TrafficLedgerStore & CACHED_SNAPSHOT
// ============================================================================
#[tokio::test]
async fn open_panel_disk_write_coalescing_for_ledger_and_cached_snapshot() {
    use std::collections::HashMap;

    #[derive(Clone, Default)]
    struct CountingPreferencesStore {
        inner: InMemoryPreferencesStore,
        write_counts: Arc<Mutex<HashMap<String, usize>>>,
    }

    impl CountingPreferencesStore {
        fn new() -> Self {
            Self::default()
        }

        fn writes_for(&self, key: &str) -> usize {
            self.write_counts
                .lock()
                .unwrap()
                .get(key)
                .copied()
                .unwrap_or(0)
        }

        fn record(&self, key: &str) {
            *self
                .write_counts
                .lock()
                .unwrap()
                .entry(key.to_string())
                .or_insert(0) += 1;
        }
    }

    impl PreferencesStore for CountingPreferencesStore {
        fn has_key(&self, key: &str) -> bool {
            self.inner.has_key(key)
        }
        fn get_string(&self, key: &str) -> Option<String> {
            self.inner.get_string(key)
        }
        fn set_string(&self, key: &str, value: &str) {
            self.record(key);
            self.inner.set_string(key, value);
        }
        fn get_bool(&self, key: &str) -> Option<bool> {
            self.inner.get_bool(key)
        }
        fn set_bool(&self, key: &str, value: bool) {
            self.record(key);
            self.inner.set_bool(key, value);
        }
        fn get_f64(&self, key: &str) -> Option<f64> {
            self.inner.get_f64(key)
        }
        fn set_f64(&self, key: &str, value: f64) {
            self.record(key);
            self.inner.set_f64(key, value);
        }
        fn get_string_array(&self, key: &str) -> Option<Vec<String>> {
            self.inner.get_string_array(key)
        }
        fn set_string_array(&self, key: &str, value: &[String]) {
            self.record(key);
            self.inner.set_string_array(key, value);
        }
        fn get_bytes(&self, key: &str) -> Option<Vec<u8>> {
            self.inner.get_bytes(key)
        }
        fn set_bytes(&self, key: &str, value: &[u8]) {
            self.record(key);
            self.inner.set_bytes(key, value);
        }
        fn remove(&self, key: &str) {
            self.record(key);
            self.inner.remove(key);
        }
    }

    let tz = CivilTimeZone::utc_plus_hours(8);
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let t0 = tz.make_time(2026, 6, 10, 12, 0, 0).unwrap();

    // --- Part A: TrafficLedgerStore idle coalescing & immediate flush triggers ---
    {
        let prefs = Arc::new(CountingPreferencesStore::new());
        let store = TrafficLedgerStore::new(prefs.clone(), TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
        let key = TrafficLedgerStore::DEFAULT_STORAGE_KEY;

        // First reading creates record -> persists immediately.
        store.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860300000000000001",
            "modem_init_complete",
            false,
            Some(10 * GIB),
            Some(0),
            Some(3600),
            scheme,
            t0,
        );
        assert_eq!(prefs.writes_for(key), 1);
        assert!(!store.has_pending_coalesced_write());

        // Idle polls (delta == 0, only monthly_time & last_sample_at advancing) within 60s coalesce with 0 writes.
        for step in 1..=4 {
            let t = t0 + Duration::from_millis(2500 * step);
            store.ingest_reading(
                Some(SimCardOption::Sim2),
                "89860300000000000001",
                "modem_init_complete",
                false,
                Some(10 * GIB),
                Some(0),
                Some(3600 + step * 3),
                scheme,
                t,
            );
            assert_eq!(
                prefs.writes_for(key),
                1,
                "idle delta==0 poll #{step} must not write within 60s"
            );
            assert!(store.has_pending_coalesced_write());
        }

        // Explicit flush persists once and clears dirty flag.
        let t_flush = t0 + Duration::from_secs(12);
        store.flush_if_needed(t_flush);
        assert_eq!(prefs.writes_for(key), 2);
        assert!(!store.has_pending_coalesced_write());
        store.flush_if_needed(t_flush);
        assert_eq!(prefs.writes_for(key), 2, "second flush must be a no-op");

        // Idle poll >= 60s after last flush auto-persists.
        let t_auto = t_flush + Duration::from_secs(61);
        store.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860300000000000001",
            "modem_init_complete",
            false,
            Some(10 * GIB),
            Some(0),
            Some(3700),
            scheme,
            t_auto,
        );
        assert_eq!(prefs.writes_for(key), 3);
        assert!(!store.has_pending_coalesced_write());

        // Byte delta > 0 persists immediately.
        let t_delta = t_auto + Duration::from_secs(3);
        store.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860300000000000001",
            "modem_init_complete",
            false,
            Some(10 * GIB + 1_048_576),
            Some(0),
            Some(3703),
            scheme,
            t_delta,
        );
        assert_eq!(prefs.writes_for(key), 4);
        assert!(!store.has_pending_coalesced_write());

        // Counter drop (pending_drop_count 0 -> 1) persists immediately.
        let t_drop = t_delta + Duration::from_secs(3);
        store.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860300000000000001",
            "modem_init_complete",
            false,
            Some(500_000),
            Some(0),
            Some(10),
            scheme,
            t_drop,
        );
        assert_eq!(prefs.writes_for(key), 5);
        assert!(!store.has_pending_coalesced_write());

        // Manual quota / calibrate / reset persist immediately.
        store.save_quota(SimCardOption::Sim2, scheme, 200.0, 5, t_drop);
        assert_eq!(prefs.writes_for(key), 6);
        store.calibrate_usage(SimCardOption::Sim2, scheme, 12.0, Some(500_000), true, t_drop);
        assert_eq!(prefs.writes_for(key), 7);
        store.reset_usage(SimCardOption::Sim2, scheme, Some(500_000), true, t_drop);
        assert_eq!(prefs.writes_for(key), 8);
    }

    // --- Part B: MiFiViewModel CACHED_SNAPSHOT + ledger steady-state coalescing & flush hooks ---
    {
        let prefs = Arc::new(CountingPreferencesStore::new());
        let creds = Arc::new(InMemoryCredentialStore::new());
        let transport = Arc::new(MockTransport::new());
        let clock = Arc::new(Mutex::new(t0));
        let clock_for_vm = clock.clone();

        #[derive(Clone)]
        struct DynamicRadioState {
            rsrp: i32,
            cpu_temp: i32,
            monthly_time: u64,
            rx_thrpt: u64,
            firmware: String,
            network_type: String,
        }

        let radio = Arc::new(Mutex::new(DynamicRadioState {
            rsrp: -90,
            cpu_temp: 40,
            monthly_time: 70_000,
            rx_thrpt: 1_200_000,
            firmware: "F50ProV1.0.0B28".to_string(),
            network_type: "5G".to_string(),
        }));
        let radio_for_handler = radio.clone();

        transport.set_handler(move |_req| {
            let st = radio_for_handler.lock().unwrap().clone();
            let json = format!(
                r#"{{
                  "model_name": "MU3356",
                  "cr_version": "MU3356V1.0.0B28",
                  "wa_inner_version": "{fw}",
                  "hardware_version": "F50ProHW1.0",
                  "is_support_psim": "1",
                  "is_support_esim_ct": "1",
                  "is_support_esim_cu": "1",
                  "sim_slot": "12",
                  "sim_iccid": "89860300000000000001",
                  "mc_modem_main_state": "modem_init_complete",
                  "ppp_status": "ppp_connected",
                  "network_type": "{net}",
                  "network_provider_fullname": "中国电信",
                  "network_signalbar": "4",
                  "network_information": {{
                    "nr_rsrp": "{rsrp}",
                    "Nr_snr": "18",
                    "nr_rsrq": "-10",
                    "Nr_bands": "78",
                    "Nr_band_widths": "100000",
                    "Nr_pci": "120"
                  }},
                  "cpu_temperature": "{temp}",
                  "flux_monthly_rx_bytes": 1000000000,
                  "flux_monthly_tx_bytes": 200000000,
                  "flux_monthly_time": {mtime},
                  "flux_realtime_rx_thrpt": {thrpt},
                  "flux_realtime_tx_thrpt": 100000,
                  "sms_unread_num": 0,
                  "station_list": []
                }}"#,
                fw = st.firmware,
                net = st.network_type,
                rsrp = st.rsrp,
                temp = st.cpu_temp,
                mtime = st.monthly_time,
                thrpt = st.rx_thrpt,
            );
            Ok((200, json))
        });

        let client = RouterClient::new(transport, creds.clone(), 50_000);
        let ledger =
            TrafficLedgerStore::new(prefs.clone(), TrafficLedgerStore::DEFAULT_STORAGE_KEY, tz);
        let route_monitor = GatewayRouteMonitor::new(
            Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
            Some(Arc::new(|ip: &str| ip == "192.168.0.1")),
        );

        let vm = MiFiViewModel::new(
            prefs.clone(),
            creds,
            client,
            ledger.clone(),
            MiFiViewModelOptions {
                route_monitor: route_monitor.clone(),
                now_provider: Arc::new(move || *clock_for_vm.lock().unwrap()),
                ..MiFiViewModelOptions::default()
            },
        );
        vm.start_monitoring();

        // Open popover -> Poll 0 persists initial snapshot & ledger once.
        vm.popover_did_open();
        vm.refresh_now().await;
        assert!(vm.is_online());
        assert_eq!(prefs.writes_for(pref_keys::CACHED_SNAPSHOT), 1);
        assert_eq!(prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY), 1);
        assert_eq!(vm.snapshot().unwrap().rsrp, Some(-90.0));

        // 4 steady-state polls over 10s with volatile RSRP, temp, throughput & session time changes:
        // live UI state updates, but disk writes remain 0!
        for step in 1..=4 {
            *clock.lock().unwrap() = t0 + Duration::from_millis(2500 * step);
            {
                let mut r = radio.lock().unwrap();
                r.rsrp = -90 + (step as i32) * 2;
                r.cpu_temp = 40 + (step as i32);
                r.monthly_time = 70_000 + step * 3;
                r.rx_thrpt = 1_200_000 + step * 500_000;
            }
            vm.refresh_now().await;
            assert_eq!(vm.snapshot().unwrap().rsrp, Some((-90 + (step as i32) * 2) as f64));
            assert_eq!(
                prefs.writes_for(pref_keys::CACHED_SNAPSHOT),
                1,
                "volatile-only poll #{step} must not rewrite CACHED_SNAPSHOT within 60s"
            );
            assert_eq!(
                prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY),
                1,
                "idle delta==0 poll #{step} must not rewrite traffic ledger within 60s"
            );
        }

        // At +61s, both CACHED_SNAPSHOT and idle ledger flush automatically once.
        *clock.lock().unwrap() = t0 + Duration::from_secs(61);
        {
            let mut r = radio.lock().unwrap();
            r.rsrp = -78;
            r.monthly_time = 70_061;
        }
        vm.refresh_now().await;
        assert_eq!(prefs.writes_for(pref_keys::CACHED_SNAPSHOT), 2);
        assert_eq!(prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY), 2);

        // Next volatile poll (+64s) coalesces again -> popover_did_close() flushes immediately.
        *clock.lock().unwrap() = t0 + Duration::from_secs(64);
        {
            let mut r = radio.lock().unwrap();
            r.rsrp = -74;
            r.monthly_time = 70_064;
        }
        vm.refresh_now().await;
        assert_eq!(prefs.writes_for(pref_keys::CACHED_SNAPSHOT), 2);
        assert_eq!(prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY), 2);

        vm.popover_did_close();
        assert_eq!(prefs.writes_for(pref_keys::CACHED_SNAPSHOT), 3);
        assert_eq!(prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY), 3);
        let flushed_snap: OverviewSnapshot =
            serde_json::from_slice(&prefs.get_bytes(pref_keys::CACHED_SNAPSHOT).unwrap()).unwrap();
        assert_eq!(flushed_snap.rsrp, Some(-74.0));
        assert_eq!(flushed_snap.download_mbps, None);
        assert_eq!(flushed_snap.upload_mbps, None);

        // Re-open, produce another volatile-only change (+67s), then trigger_will_sleep() flushes synchronously.
        *clock.lock().unwrap() = t0 + Duration::from_secs(67);
        {
            let mut r = radio.lock().unwrap();
            r.rsrp = -71;
            r.monthly_time = 70_067;
        }
        vm.popover_did_open();
        vm.refresh_now().await;
        assert_eq!(vm.snapshot().and_then(|s| s.rsrp), Some(-71.0));
        assert_eq!(prefs.writes_for(pref_keys::CACHED_SNAPSHOT), 3);
        assert_eq!(prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY), 3);

        route_monitor.trigger_will_sleep();
        assert_eq!(
            prefs.writes_for(pref_keys::CACHED_SNAPSHOT),
            4,
            "will_sleep must synchronously flush pending CACHED_SNAPSHOT"
        );
        assert_eq!(
            prefs.writes_for(TrafficLedgerStore::DEFAULT_STORAGE_KEY),
            4,
            "will_sleep must synchronously flush pending idle ledger"
        );

        // Core metadata change (e.g. firmware / network_badge) persists immediately without waiting 60s.
        *clock.lock().unwrap() = t0 + Duration::from_secs(70);
        {
            let mut r = radio.lock().unwrap();
            r.firmware = "F50ProV1.0.0B29".to_string();
            r.network_type = "LTE".to_string();
            r.monthly_time = 70_070;
        }
        vm.refresh_now().await;
        assert_eq!(
            prefs.writes_for(pref_keys::CACHED_SNAPSHOT),
            5,
            "core metadata change must persist CACHED_SNAPSHOT immediately"
        );
        let updated_snap: OverviewSnapshot =
            serde_json::from_slice(&prefs.get_bytes(pref_keys::CACHED_SNAPSHOT).unwrap()).unwrap();
        assert_eq!(updated_snap.firmware_version, "F50ProV1.0.0B29");
        assert_eq!(updated_snap.network_badge, "4G LTE");

        vm.popover_did_close();
    }
}

// ============================================================================
// 51. F40 verify_gateway_and_optional_auth skips stale saved password when explicit_password is provided
// ============================================================================
#[tokio::test]
async fn f40_verify_gateway_explicit_password_skips_stale_saved_password_probe() {
    let old_secret = mock_input("f40_stale_old");
    let new_secret = mock_input("f40_fresh_new");
    let ld_nonce = "F40_LD_LAST_ATTEMPT";
    let expected_new_digest = ZteCrypto::login_password_digest(&new_secret, ld_nonce);

    #[derive(Default)]
    struct F40StaleState {
        login_digests: Vec<String>,
        remaining_attempts: i32,
        lock_seconds: i32,
        active_zsidn: Option<String>,
    }

    #[derive(Clone)]
    struct F40StaleCredTransport {
        ld_nonce: String,
        expected_new_digest: String,
        state: Arc<Mutex<F40StaleState>>,
    }

    #[async_trait]
    impl RouterHttpTransport for F40StaleCredTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query();
            let cookie = request.header("Cookie").map(|s| s.to_string());

            if request.method == "POST" {
                let body = request.body_str();
                if body.contains("goformId=LOGIN") {
                    let posted_digest = body
                        .split('&')
                        .find_map(|kv| kv.strip_prefix("password="))
                        .unwrap_or("")
                        .to_string();
                    let mut g = self.state.lock().unwrap();
                    g.login_digests.push(posted_digest.clone());
                    if posted_digest == self.expected_new_digest && g.lock_seconds == 0 {
                        g.active_zsidn = Some("ZSIDN_FRESH_OK".to_string());
                        g.remaining_attempts = 5;
                        return Ok(RouterHttpResponse {
                            status_code: 200,
                            headers: vec![(
                                "Set-Cookie".to_string(),
                                "zsidn=ZSIDN_FRESH_OK; HttpOnly".to_string(),
                            )],
                            body: br#"{"result":"0"}"#.to_vec(),
                        });
                    }
                    g.remaining_attempts = 0;
                    g.lock_seconds = 300;
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"3"}"#));
                }
            }

            if q.contains("loginfo") {
                let (rem, lock_sec) = {
                    let g = self.state.lock().unwrap();
                    (g.remaining_attempts, g.lock_seconds)
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"{lock_sec}","psw_fail_num_str":"{rem}"}}"#
                )));
            }
            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"LD":"{}"}}"#,
                    self.ld_nonce
                )));
            }
            if q.contains("psw_fail_num_str,login_lock_time") {
                let (rem, lock_sec) = {
                    let g = self.state.lock().unwrap();
                    (g.remaining_attempts, g.lock_seconds)
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"psw_fail_num_str":"{rem}","login_lock_time":"{lock_sec}"}}"#
                )));
            }

            let is_authed = {
                let g = self.state.lock().unwrap();
                match (&g.active_zsidn, cookie.as_deref()) {
                    (Some(expected), Some(c)) => c.contains(&format!("zsidn={expected}")),
                    _ => false,
                }
            };
            if !is_authed {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000001","network_type":"","ppp_status":""}"#,
                ));
            }
            Ok(RouterHttpResponse::ok_json(
                r#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4"}"#,
            ))
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().active_zsidn = None;
        }
    }

    let transport = F40StaleCredTransport {
        ld_nonce: ld_nonce.to_string(),
        expected_new_digest: expected_new_digest.clone(),
        state: Arc::new(Mutex::new(F40StaleState {
            login_digests: Vec::new(),
            remaining_attempts: 1,
            lock_seconds: 0,
            active_zsidn: None,
        })),
    };
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        old_secret,
    )]));
    let client = RouterClient::new(Arc::new(transport.clone()), creds.clone(), 5_000_000);

    // 1. Explicit new password must NOT let initial `fetch_overview` burn the last attempt with `old_secret`!
    let unlocked = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(&new_secret), false)
        .await
        .expect("explicit new password should succeed without triggering stale-password lockout");
    assert_eq!(unlocked.snapshot.device_family, ZteDeviceFamily::F40RedCap);
    assert!(!unlocked.snapshot.is_locked_awaiting_read_password);
    assert!(unlocked.snapshot.is_connected);
    assert_eq!(
        transport.state.lock().unwrap().login_digests,
        vec![expected_new_digest]
    );

    // 2. Empty/None explicit_password still uses `allow_session_auth = true` to unlock via saved password
    creds.save_password(&new_secret, "192.168.0.1").unwrap();
    client.reset_session();
    let unlocked_via_empty = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(""), false)
        .await
        .unwrap();
    assert!(!unlocked_via_empty.snapshot.is_locked_awaiting_read_password);
    assert_eq!(transport.state.lock().unwrap().login_digests.len(), 2);
}

#[test]
fn traffic_ledger_possible_gap_lifecycle_and_legacy_compat() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;
    let iccid = "89860300000000008888";

    // 0. Legacy v1.1.2 JSON without `gapCycleKey` / `lastGapAt` decodes cleanly with `has_possible_gap == false`
    let legacy_json = br#"{
      "lastObservedCardKey": "iccid:LEGACY",
      "lastActiveSimRaw": "12",
      "slotToCardKey": {"12": "iccid:LEGACY"},
      "records": {
        "iccid:LEGACY": {
          "cardKey": "iccid:LEGACY",
          "simOptionRaw": "12",
          "usedBytes": 1073741824,
          "storedCycleKey": 20261201,
          "monthlyUsedBytes": 1073741824,
          "storedMonthKey": 202612,
          "dailyUsedBytes": 0,
          "storedDayKey": 20261207,
          "lastRawBytes": 1073741824,
          "lastRawTime": 3600,
          "quotaGB": 100,
          "resetDay": 1,
          "storedCycleStart": 817747200,
          "pendingDropCount": 0,
          "needsReanchor": false
        }
      }
    }"#;
    prefs.set_bytes("legacyLedger", legacy_json);
    let legacy_store = TrafficLedgerStore::new(prefs.clone(), "legacyLedger", tz);
    let dec7_noon = tz.make_time(2026, 12, 7, 12, 0, 0).unwrap();
    let legacy_sum = legacy_store.summary(Some(SimCardOption::Sim2), scheme, None, dec7_noon);
    assert!((legacy_sum.used_gb - 1.0).abs() < 0.001);
    assert!(!legacy_sum.has_possible_gap);
    assert!(legacy_sum.gap_notice_text.is_none());

    let store = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
    let t0 = tz.make_time(2026, 12, 7, 9, 0, 0).unwrap();

    // 1. Seed 10 GiB, then simulate pure computer reboot / 3h sleep while pocket Wi-Fi stays on (10 -> 13 GiB)
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(10 * GIB),
        Some(0),
        Some(5_000),
        scheme,
        t0,
    );
    let t1 = tz.make_time(2026, 12, 7, 12, 0, 0).unwrap();
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(13 * GIB),
        Some(0),
        Some(15_800),
        scheme,
        t1,
    );
    let after_pc_reboot = store.summary(Some(SimCardOption::Sim2), scheme, None, t1);
    assert!((after_pc_reboot.used_gb - 13.0).abs() < 0.001);
    assert!(!after_pc_reboot.has_possible_gap);

    // 2. Awake desk quick pocket Wi-Fi unplug/reboot (`pre_reboot_blind_seconds = 300s <= 600s`, `is_zero_start == true`) -> NO false alarm!
    let t_awake1 = t1 + Duration::from_secs(330);
    let t_awake2 = t1 + Duration::from_secs(333);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.2 * (GIB as f64)) as u64),
        Some(0),
        Some(30),
        scheme,
        t_awake1,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.3 * (GIB as f64)) as u64),
        Some(0),
        Some(33),
        scheme,
        t_awake2,
    );
    let after_awake_reboot = store.summary(Some(SimCardOption::Sim2), scheme, None, t_awake2);
    assert!((after_awake_reboot.used_gb - 13.3).abs() < 0.001);
    assert!(!after_awake_reboot.has_possible_gap);

    // Normal awake usage before closing lid (`0.3 -> 0.5 GiB`, `monthly_time = 1500s` -> `13.5 GiB`, no gap)
    let t_before_lid = tz.make_time(2026, 12, 7, 12, 30, 0).unwrap();
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.5 * (GIB as f64)) as u64),
        Some(0),
        Some(1_500),
        scheme,
        t_before_lid,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, t_before_lid).used_gb - 13.5).abs() < 0.001);
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, t_before_lid).has_possible_gap);

    // 3. Laptop lid closed for ~1.5 hours, pocket Wi-Fi reboots 3 min before wake (`is_zero_start == true`, `pre_reboot_blind_seconds > 600s`)
    let t_lid1 = tz.make_time(2026, 12, 7, 14, 6, 0).unwrap();
    let t_lid2 = t_lid1 + Duration::from_secs(3);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.1 * (GIB as f64)) as u64),
        Some(0),
        Some(180),
        scheme,
        t_lid1,
    );
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, t_lid1).has_possible_gap);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.2 * (GIB as f64)) as u64),
        Some(0),
        Some(183),
        scheme,
        t_lid2,
    );
    let lid_sum = store.summary(Some(SimCardOption::Sim2), scheme, None, t_lid2);
    assert!((lid_sum.used_gb - 13.7).abs() < 0.001);
    assert!(lid_sum.has_possible_gap);
    let notice = lid_sum.gap_notice_text.as_deref().unwrap_or("");
    assert!(notice.contains("今日 14:06"));
    assert!(notice.contains("随身 Wi-Fi 重启"));
    assert!(!store.summary(Some(SimCardOption::Sim1), scheme, None, t_lid2).has_possible_gap);

    // Dismiss clears warning and persists across reload
    store.dismiss_gap_warning(SimCardOption::Sim2, scheme, t_lid2);
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, t_lid2).has_possible_gap);
    let reloaded = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
    assert!(!reloaded.summary(Some(SimCardOption::Sim2), scheme, None, t_lid2).has_possible_gap);

    // Normal usage reaches 5.0 GiB raw (`monthly_time = 18_000s` -> `18.5 GiB` cycle total) before long sleep
    let t_afternoon = tz.make_time(2026, 12, 7, 15, 0, 0).unwrap();
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some(5 * GIB),
        Some(0),
        Some(18_000),
        scheme,
        t_afternoon,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, t_afternoon).used_gb - 18.5).abs() < 0.001);
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, t_afternoon).has_possible_gap);

    // 4. Long-sleep reboot (`monthly_time = 7200s > 600s`, `is_zero_start == false`) + mid-cycle `reset_day` edit + `calibrate_usage` clear
    let t_long1 = tz.make_time(2026, 12, 7, 18, 20, 0).unwrap();
    let t_long2 = t_long1 + Duration::from_secs(3);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.5 * (GIB as f64)) as u64),
        Some(0),
        Some(7_200),
        scheme,
        t_long1,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((0.6 * (GIB as f64)) as u64),
        Some(0),
        Some(7_203),
        scheme,
        t_long2,
    );
    assert!((store.summary(Some(SimCardOption::Sim2), scheme, None, t_long2).used_gb - 18.6).abs() < 0.001);
    assert!(store.summary(Some(SimCardOption::Sim2), scheme, None, t_long2).has_possible_gap);

    let dec20 = tz.make_time(2026, 12, 20, 10, 0, 0).unwrap();
    let dec20_notice = store
        .summary(Some(SimCardOption::Sim2), scheme, None, dec20)
        .gap_notice_text
        .unwrap_or_default();
    assert!(dec20_notice.contains("12-07 18:20"));
    store.save_quota(SimCardOption::Sim2, scheme, 100.0, 15, dec20);
    assert!(store.summary(Some(SimCardOption::Sim2), scheme, None, dec20).has_possible_gap);

    store.calibrate_usage(SimCardOption::Sim2, scheme, 15.0, Some(2 * GIB), true, dec20);
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, dec20).has_possible_gap);

    // 5. Partial NVRAM rollback flags gap; crossing `reset_day = 15` into Jan 15 cycle expires it automatically
    let dec21 = dec20 + Duration::from_secs(3600);
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((1.5 * (GIB as f64)) as u64),
        Some(0),
        Some(50_000),
        scheme,
        dec21,
    );
    store.ingest_reading(
        Some(SimCardOption::Sim2),
        iccid,
        "modem_init_complete",
        false,
        Some((1.6 * (GIB as f64)) as u64),
        Some(0),
        Some(50_003),
        scheme,
        dec21 + Duration::from_secs(3),
    );
    assert!(
        store
            .summary(Some(SimCardOption::Sim2), scheme, None, dec21 + Duration::from_secs(3))
            .has_possible_gap
    );

    let jan15 = tz.make_time(2027, 1, 15, 0, 1, 0).unwrap();
    assert!(!store.summary(Some(SimCardOption::Sim2), scheme, None, jan15).has_possible_gap);
}

#[tokio::test]
async fn t53_mu3353_hardening_unknown_slot_sms_post_login_cr_version_alt_stations_and_zero_regression() {
    // 1. Diagnostic command list budget & `loginfo` inclusion + redaction empty-value preservation
    let sim_extra_fields: Vec<&str> = TelemetryParser::DIAGNOSTIC_SIM_EXTRA_CMD_LIST.split(',').collect();
    assert!(sim_extra_fields.contains(&"loginfo"));
    assert!(sim_extra_fields.len() <= 38);
    assert!(TelemetryParser::DIAGNOSTIC_SIM_EXTRA_CMD_LIST.len() <= 680);

    let mixed_diag = br#"{
        "model_name": "MU3353",
        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
        "station_list": "",
        "lan_station_list": [],
        "sim_iccid": "",
        "user_ip_addr": "   ",
        "imei": "860000111122223",
        "loginfo": "no"
    }"#;
    let mixed_redacted = TelemetryParser::redact_diagnostic_payload(mixed_diag).unwrap();
    assert!(!mixed_redacted.contains("860000111122223"));
    let mixed_obj: Value = serde_json::from_str(&mixed_redacted).unwrap();
    assert_eq!(mixed_obj["station_list"].as_str(), Some(""));
    assert_eq!(mixed_obj["lan_station_list"].as_array().map(Vec::len), Some(0));
    assert_eq!(mixed_obj["sim_iccid"].as_str(), Some(""));
    assert_eq!(mixed_obj["user_ip_addr"].as_str(), Some(""));
    assert_eq!(mixed_obj["imei"].as_str(), Some("<redacted>"));
    assert_eq!(mixed_obj["loginfo"].as_str(), Some("no"));

    // 2. Tolerant station_list key fallback (`mac`/`ip`/`host_name`/`device_name`) with primary precedence
    let alt_station_json = br#"{
        "model_name": "MU3353",
        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
        "network_type": "SA",
        "ppp_status": "ipv4_ipv6_connected",
        "station_list": [
            {"mac": "aa:bb:cc:dd:ee:01", "ip": "192.168.0.21", "host_name": "Mac-Mini"},
            {"mac_addr": "aa:bb:cc:dd:ee:02", "mac": "11:22:33:44:55:66", "ip_addr": "192.168.0.22", "ip": "192.168.0.99", "hostname": "Primary-Host", "device_name": "Alt-Host"}
        ],
        "lan_station_list": [
            {"mac": "aa:bb:cc:dd:ee:03", "ip": "192.168.0.23", "device_name": "USB-Mac"}
        ]
    }"#;
    let alt_parsed = TelemetryParser::parse_overview(alt_station_json, None).unwrap();
    let devices = TelemetryParser::parse_connected_devices(
        &alt_parsed.raw_stations,
        &std::collections::HashMap::new(),
        "192.168.0.23",
        &HashSet::new(),
        &HashSet::new(),
    );
    assert_eq!(devices.len(), 3);
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:01").map(|d| d.name.as_str()), Some("Mac-Mini"));
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:01").map(|d| d.ip.as_str()), Some("192.168.0.21"));
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:02").map(|d| d.name.as_str()), Some("Primary-Host"));
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:02").map(|d| d.ip.as_str()), Some("192.168.0.22"));
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:03").map(|d| d.name.as_str()), Some("USB-Mac"));
    assert_eq!(devices.iter().find(|d| d.wire_mac == "aa:bb:cc:dd:ee:03").map(|d| d.is_self), Some(true));

    // 3. MU3353 opportunistic single-shot session read + post-LOGIN cr_version refresh + active_sim == None SMS
    #[derive(Default)]
    struct Mu3353MockState {
        unlock_on_auth: bool,
        active_zsidn: Option<String>,
        login_count: usize,
        post_login_ver_fetches: usize,
        last_send_sms_body: Option<String>,
        last_switch_body: Option<String>,
    }
    struct Mu3353AuthTransport {
        state: Arc<Mutex<Mu3353MockState>>,
    }
    #[async_trait]
    impl RouterHttpTransport for Mu3353AuthTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query().to_string();
            let cookie = request
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.clone())
                .unwrap_or_default();
            let is_authed = {
                let st = self.state.lock().unwrap();
                st.active_zsidn
                    .as_deref()
                    .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
            };

            if request.method == "POST" {
                let body = request
                    .body
                    .as_deref()
                    .and_then(|b| std::str::from_utf8(b).ok())
                    .unwrap_or("")
                    .to_string();
                if body.contains("goformId=LOGIN") {
                    let tok = {
                        let mut st = self.state.lock().unwrap();
                        st.login_count += 1;
                        let t = format!("MU3353_SID_{}", st.login_count);
                        st.active_zsidn = Some(t.clone());
                        t
                    };
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers: vec![("Set-Cookie".to_string(), format!("zsidn={tok}; HttpOnly"))],
                        body: br#"{"result":"0"}"#.to_vec(),
                    });
                }
                let expected_ad = ZteCrypto::write_ad_signature(
                    "BD_CNMU3353V1.0.0B12",
                    "CR_CNMU3353V1.0.0B12",
                    "RD_3353",
                );
                if body.contains("goformId=web_http_enstr_set") {
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }
                if body.contains("goformId=SEND_SMS") {
                    self.state.lock().unwrap().last_send_sms_body = Some(body.clone());
                    let ok = body.contains(&format!("AD={expected_ad}"));
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers: vec![],
                        body: if ok { br#"{"result":"success"}"#.to_vec() } else { br#"{"result":"failure"}"#.to_vec() },
                    });
                }
                if body.contains("goformId=SIM_SWITCH_SIMCARD") {
                    self.state.lock().unwrap().last_switch_body = Some(body.clone());
                    let ok = body.contains(&format!("AD={expected_ad}"));
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers: vec![],
                        body: if ok { br#"{"result":"success"}"#.to_vec() } else { br#"{"result":"failure"}"#.to_vec() },
                    });
                }
            }

            let resp_body = if q.contains("cmd=LD") {
                r#"{"LD":"LD_3353"}"#.to_string()
            } else if q.contains("cmd=RD") {
                r#"{"RD":"RD_3353"}"#.to_string()
            } else if q.contains("cmd=web_crt_get") {
                r#"{"result":"-----BEGIN PUBLIC KEY-----MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB-----END PUBLIC KEY-----","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#.to_string()
            } else if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                self.state.lock().unwrap().post_login_ver_fetches += 1;
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                format!(r#"{{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}"}}"#)
            } else if q.contains("loginfo") {
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                let log = if is_authed { "ok" } else { "no" };
                format!(r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}","loginfo":"{log}","login_lock_time":"0","psw_fail_num_str":"5"}}"#)
            } else if q.contains("sms_cmd_status_info") {
                r#"{"sms_cmd_status_result":"3"}"#.to_string()
            } else if q.contains("cmd=is_sim_switching") {
                r#"{"is_sim_switching":"0"}"#.to_string()
            } else if q.contains("cmd=mc_modem_main_state,simcard_active_slot_temp_web,modem_main_state") {
                r#"{"mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0"}"#.to_string()
            } else {
                let should_expose = is_authed && self.state.lock().unwrap().unlock_on_auth;
                if q.contains("device_market_name") {
                    if should_expose {
                        r#"{"model_name":"MU3353","device_market_name":"F50 Pro","wa_inner_version":"BD_CNMU3353V1.0.0B12","hardware_version":"MU3353HW1.0","is_support_psim":"1","is_support_esim_cm":"1","is_support_esim_ct":"1","is_support_esim_cu":"1"}"#.to_string()
                    } else {
                        r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12"}"#.to_string()
                    }
                } else if should_expose {
                    r#"{
                        "model_name": "MU3353",
                        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                        "cr_version": "CR_CNMU3353V1.0.0B12",
                        "network_type": "SA",
                        "network_provider_fullname": "CMCC",
                        "network_signalbar": "5",
                        "ppp_status": "ipv4_ipv6_connected",
                        "mc_modem_main_state": "modem_init_complete",
                        "flux_realtime_rx_thrpt": "6113",
                        "flux_realtime_tx_thrpt": "3079",
                        "Z5g_rsrp": "-94",
                        "sim_slot": "11",
                        "flux_monthly_rx_bytes": "500000",
                        "flux_monthly_tx_bytes": "200000",
                        "station_list": [{"mac":"aa:bb:cc:dd:ee:01","ip":"192.168.0.21","host_name":"Mac-Mini"}]
                    }"#.to_string()
                } else {
                    r#"{
                        "model_name": "MU3353",
                        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                        "cr_version": "",
                        "network_type": "SA",
                        "network_provider_fullname": "CMCC",
                        "network_signalbar": "5",
                        "ppp_status": "ipv4_ipv6_connected",
                        "mc_modem_main_state": "modem_init_complete",
                        "flux_realtime_rx_thrpt": "6113",
                        "flux_realtime_tx_thrpt": "3079",
                        "Z5g_rsrp": "-94",
                        "sim_slot": "",
                        "flux_monthly_rx_bytes": "",
                        "flux_monthly_tx_bytes": "",
                        "monthly_rx_bytes": "",
                        "monthly_tx_bytes": "",
                        "station_list": ""
                    }"#.to_string()
                }
            };
            Ok(RouterHttpResponse {
                status_code: 200,
                headers: vec![],
                body: resp_body.into_bytes(),
            })
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().active_zsidn = None;
        }
    }

    let st = Arc::new(Mutex::new(Mu3353MockState {
        unlock_on_auth: true,
        ..Default::default()
    }));
    let transport = Arc::new(Mu3353AuthTransport { state: st.clone() });
    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(transport.clone(), creds.clone(), 1_000_000);

    // 3a. No saved password -> 0 LOGINs + inline prompt in `read_auth_error_message`
    let no_pwd = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 0);
    assert_eq!(no_pwd.snapshot.rsrp, Some(-94.0));
    assert_eq!(no_pwd.snapshot.active_sim, None);
    assert_eq!(no_pwd.rx_bytes, None);
    assert!(
        no_pwd
            .snapshot
            .read_auth_error_message
            .as_deref()
            .is_some_and(|m| m.contains("填写后台管理密码"))
    );

    // 3b. Saved password + background sampling (`allow_session_auth = false`) -> 0 LOGINs & no inline error
    let saved_3353_tok = mock_input("3353_saved");
    creds.save_password(&saved_3353_tok, "192.168.0.1").unwrap();
    let bg = client.fetch_overview("192.168.0.1", false).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 0);
    assert_eq!(bg.snapshot.active_sim, None);
    assert!(bg.snapshot.read_auth_error_message.is_none());

    // 3c. Open popover (`allow_session_auth = true`) unlocks via 1 LOGIN + post-auth cr_version & probe
    let unlocked = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 1);
    assert_eq!(st.lock().unwrap().post_login_ver_fetches, 1);
    assert!(unlocked.snapshot.read_auth_error_message.is_none());
    assert_eq!(unlocked.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(unlocked.rx_bytes, Some(500_000));
    assert_eq!(unlocked.tx_bytes, Some(200_000));
    assert_eq!(unlocked.snapshot.hardware_version, "MU3353HW1.0");
    assert_eq!(
        unlocked.snapshot.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCM,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU,
        ]
    );
    assert_eq!(unlocked.raw_stations.len(), 1);

    let warm = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 1);
    assert_eq!(warm.rx_bytes, Some(500_000));

    // 3d. Cookie expiry reactively re-authenticates once
    transport.reset_cookies();
    let re_unlocked = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 2);
    assert_eq!(re_unlocked.snapshot.active_sim, Some(SimCardOption::Sim1));

    // 3e. `send_sms` with `active_sim == None` omits `sim_slot` instead of returning `EsimSmsDisabled`,
    //     explicit eSIM still blocked, and `switch_sim` succeeds with post-LOGIN refreshed `cr_version`
    client.reset_session();
    let tz = CivilTimeZone::utc_plus_hours(8);
    client
        .send_sms(
            "192.168.0.1",
            "10086",
            "CXLL",
            None,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    let sms_body = st.lock().unwrap().last_send_sms_body.clone().unwrap_or_default();
    assert!(sms_body.contains("goformId=SEND_SMS"));
    assert!(!sms_body.contains("sim_slot="));

    let esim_err = client
        .send_sms(
            "192.168.0.1",
            "10001",
            "CXLL",
            Some(SimCardOption::EsimCT),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap_err();
    assert_eq!(esim_err, RouterClientError::EsimSmsDisabled);

    client.reset_session();
    client
        .switch_sim(
            "192.168.0.1",
            SimCardOption::Sim1,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            false,
            2.0,
        )
        .await
        .unwrap();
    let sw_body = st.lock().unwrap().last_switch_body.clone().unwrap_or_default();
    assert!(sw_body.contains("goformId=SIM_SWITCH_SIMCARD"));
    assert!(sw_body.contains("card_index=0"));

    // 3f. Post-LOGIN still empty -> latch after 1 single LOGIN even across `clear_read_auth_latch`
    client.reset_session();
    {
        let mut guard = st.lock().unwrap();
        guard.unlock_on_auth = false;
        guard.login_count = 0;
    }
    let empty1 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 1);
    assert_eq!(empty1.snapshot.active_sim, None);
    client.clear_read_auth_latch(Some("192.168.0.1"));
    let _ = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(st.lock().unwrap().login_count, 1);

    // 3g. `verify_gateway_and_optional_auth` with explicit password unlocks MU3353 immediately
    client.reset_session();
    {
        let mut guard = st.lock().unwrap();
        guard.unlock_on_auth = true;
        guard.login_count = 0;
    }
    let verified = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some("new_password"), false)
        .await
        .unwrap();
    assert_eq!(st.lock().unwrap().login_count, 1);
    assert_eq!(verified.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(verified.rx_bytes, Some(500_000));

    // 4. MU3356 strict zero-regression: 1-RTT cold start, 1 GET warm poll, 0 LOGINs even with saved password
    let t_3356 = MockTransport::new();
    let c_3356_creds = Arc::new(InMemoryCredentialStore::with_initial([("192.168.0.1", "admin123")]));
    t_3356.set_handler(|req| {
        assert_eq!(req.method, "GET", "MU3356 must never send POST during overview polls");
        Ok((
            200,
            r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","sim_slot":"12","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50"}"#.to_string(),
        ))
    });
    let c_3356 = RouterClient::new(Arc::new(t_3356.clone()), c_3356_creds, 1_000_000);
    let cold_3356 = c_3356.fetch_overview("192.168.0.1", true).await.unwrap();
    let warm_3356 = c_3356.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(t_3356.recorded_requests().len(), 2);
    assert_eq!(cold_3356.snapshot.model_name, "MU3356");
    assert_eq!(warm_3356.snapshot.active_sim, Some(SimCardOption::Sim2));
}

#[tokio::test]
async fn t54_mu3353_red_team_edge_cases_lockout_latch_concurrent_cookie_race_and_vm_lifecycle() {
    // 1. Redaction edge types: `{}` -> `{}`, `null` -> `null`, non-empty `station_list` array -> `"<redacted>"`, numeric `imei` -> `"<redacted>"`
    let edge_diag = br#"{
        "model_name": "MU3353",
        "imei": 860000111122223,
        "sim_iccid": null,
        "mac_filter": {},
        "station_list": [{}]
    }"#;
    let edge_redacted = TelemetryParser::redact_diagnostic_payload(edge_diag).unwrap();
    assert!(!edge_redacted.contains("860000111122223"));
    let edge_obj: Value = serde_json::from_str(&edge_redacted).unwrap();
    assert_eq!(edge_obj["imei"].as_str(), Some("<redacted>"));
    assert!(edge_obj["sim_iccid"].is_null());
    assert_eq!(edge_obj["mac_filter"].as_object().map(serde_json::Map::len), Some(0));
    assert_eq!(edge_obj["station_list"].as_str(), Some("<redacted>"));

    // 2. MU3356 write LOGIN when both `wa_inner_version` and `cr_version` are already non-empty issues 0 post-LOGIN version GETs,
    //    and physical SIM1/SIM2 pass `sim_slot=11/12` unchanged.
    let mu3356_ver_refreshes = Arc::new(Mutex::new(0usize));
    let mu3356_sms_bodies = Arc::new(Mutex::new(Vec::<String>::new()));
    let ver_ref_clone = mu3356_ver_refreshes.clone();
    let sms_bodies_clone = mu3356_sms_bodies.clone();

    let t_3356_write = MockTransport::new();
    let creds_3356_write = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        mock_input("3356_w"),
    )]));
    t_3356_write.set_handler(move |req| {
        let q = req.query();
        if req.method == "POST" {
            let body = req
                .body
                .as_deref()
                .and_then(|b| std::str::from_utf8(b).ok())
                .unwrap_or("")
                .to_string();
            if body.contains("goformId=LOGIN") {
                return Ok((200, r#"{"result":"0"}"#.to_string()));
            }
            if body.contains("goformId=SEND_SMS") {
                sms_bodies_clone.lock().unwrap().push(body.clone());
                let expected_ad = ZteCrypto::write_ad_signature(
                    "F50ProV1.0.0B28",
                    "MU3356V1.0.0B28",
                    "RD_3356",
                );
                let ok = body.contains(&format!("AD={expected_ad}"));
                return Ok((
                    200,
                    if ok {
                        r#"{"result":"success"}"#.to_string()
                    } else {
                        r#"{"result":"failure"}"#.to_string()
                    },
                ));
            }
        }
        if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
            *ver_ref_clone.lock().unwrap() += 1;
            return Ok((
                200,
                r#"{"wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28"}"#
                    .to_string(),
            ));
        }
        if q.contains("loginfo") {
            return Ok((
                200,
                r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#
                    .to_string(),
            ));
        }
        if q.contains("cmd=LD") {
            return Ok((200, r#"{"LD":"LD_3356"}"#.to_string()));
        }
        if q.contains("cmd=RD") {
            return Ok((200, r#"{"RD":"RD_3356"}"#.to_string()));
        }
        if q.contains("sms_cmd_status_info") {
            return Ok((200, r#"{"sms_cmd_status_result":"3"}"#.to_string()));
        }
        Ok((200, "{}".to_string()))
    });

    let c_3356_write = RouterClient::new(Arc::new(t_3356_write), creds_3356_write, 1_000_000);
    let tz = CivilTimeZone::utc_plus_hours(8);
    c_3356_write
        .send_sms(
            "192.168.0.1",
            "10086",
            "CXLL",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    c_3356_write
        .send_sms(
            "192.168.0.1",
            "10010",
            "CXLL",
            Some(SimCardOption::Sim2),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            1,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    assert_eq!(*mu3356_ver_refreshes.lock().unwrap(), 0);
    let bodies = mu3356_sms_bodies.lock().unwrap().clone();
    assert_eq!(bodies.len(), 2);
    assert!(bodies[0].contains("sim_slot=11"));
    assert!(bodies[1].contains("sim_slot=12"));

    // 3. MU3353 read-auth failures (`DuplicateUser`, `BadPassword`, `LockedOut`), post-LOGIN version-refresh empty fallback,
    //    and concurrent `fetch_overview` + `send_sms` cookie-preservation race
    struct EdgeMu3353State {
        login_result_code: String,
        lock_time_seconds: String,
        rem_attempts: String,
        fail_post_ver_fetch: bool,
        unlock_on_auth: bool,
        pause_next_warm_overview_until_login: bool,
        warm_overview_paused: bool,
        active_zsidn: Option<String>,
        login_count: usize,
        loginfo_count: usize,
        reset_cookies_count: usize,
    }
    struct EdgeMu3353Transport {
        state: Arc<Mutex<EdgeMu3353State>>,
    }
    #[async_trait]
    impl RouterHttpTransport for EdgeMu3353Transport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query().to_string();
            let cookie = request
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.clone())
                .unwrap_or_default();

            if request.method == "POST" {
                let body = request
                    .body
                    .as_deref()
                    .and_then(|b| std::str::from_utf8(b).ok())
                    .unwrap_or("")
                    .to_string();
                if body.contains("goformId=LOGIN") {
                    let (code, tok) = {
                        let mut st = self.state.lock().unwrap();
                        st.login_count += 1;
                        if st.login_result_code == "0" {
                            let t = format!("EDGE_SID_{}", st.login_count);
                            st.active_zsidn = Some(t.clone());
                            ("0".to_string(), Some(t))
                        } else {
                            (st.login_result_code.clone(), None)
                        }
                    };
                    let headers = match tok {
                        Some(t) => vec![("Set-Cookie".to_string(), format!("zsidn={t}; HttpOnly"))],
                        None => vec![],
                    };
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers,
                        body: format!(r#"{{"result":"{code}"}}"#).into_bytes(),
                    });
                }
                if body.contains("goformId=web_http_enstr_set") {
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }
                if body.contains("goformId=SEND_SMS") {
                    let (has_valid_cookie, fail_ver) = {
                        let st = self.state.lock().unwrap();
                        let valid = st
                            .active_zsidn
                            .as_deref()
                            .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")));
                        (valid, st.fail_post_ver_fetch)
                    };
                    let expected_cr = if fail_ver { "" } else { "CR_CNMU3353V1.0.0B12" };
                    let expected_ad = ZteCrypto::write_ad_signature(
                        "BD_CNMU3353V1.0.0B12",
                        expected_cr,
                        "RD_EDGE",
                    );
                    let ok = has_valid_cookie && body.contains(&format!("AD={expected_ad}"));
                    return Ok(RouterHttpResponse::ok_json(if ok {
                        r#"{"result":"success"}"#
                    } else {
                        r#"{"result":"failure"}"#
                    }));
                }
            }

            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_EDGE"}"#));
            }
            if q.contains("cmd=RD") {
                tokio::time::sleep(Duration::from_millis(8)).await;
                let has_valid_cookie = {
                    let st = self.state.lock().unwrap();
                    st.active_zsidn
                        .as_deref()
                        .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
                };
                return Ok(RouterHttpResponse::ok_json(if has_valid_cookie {
                    r#"{"RD":"RD_EDGE"}"#
                } else {
                    r#"{"RD":""}"#
                }));
            }
            if q.contains("cmd=web_crt_get") {
                let fail_ver = self.state.lock().unwrap().fail_post_ver_fetch;
                let cr = if fail_ver { "" } else { "CR_CNMU3353V1.0.0B12" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"result":"-----BEGIN PUBLIC KEY-----MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB-----END PUBLIC KEY-----","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}"}}"#
                )));
            }
            if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                let fail_ver = self.state.lock().unwrap().fail_post_ver_fetch;
                if fail_ver {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"wa_inner_version":"","cr_version":""}"#,
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#,
                ));
            }
            if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#,
                ));
            }
            if q.contains("loginfo") {
                let (lt, rem, is_authed) = {
                    let mut st = self.state.lock().unwrap();
                    st.loginfo_count += 1;
                    let authed = st
                        .active_zsidn
                        .as_deref()
                        .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")));
                    (st.lock_time_seconds.clone(), st.rem_attempts.clone(), authed)
                };
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                let log = if is_authed { "ok" } else { "no" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}","loginfo":"{log}","login_lock_time":"{lt}","psw_fail_num_str":"{rem}"}}"#
                )));
            }
            if q.contains("sms_cmd_status_info") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"sms_cmd_status_result":"3"}"#,
                ));
            }

            let should_pause = {
                let mut st = self.state.lock().unwrap();
                if st.pause_next_warm_overview_until_login && q.contains("Z5g_rsrp") {
                    st.pause_next_warm_overview_until_login = false;
                    st.warm_overview_paused = true;
                    true
                } else {
                    false
                }
            };
            if should_pause {
                for _ in 0..200 {
                    if self.state.lock().unwrap().active_zsidn.is_some() {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(1)).await;
                }
            }

            let is_authed = {
                let st = self.state.lock().unwrap();
                st.unlock_on_auth
                    && st
                        .active_zsidn
                        .as_deref()
                        .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
            };
            if q.contains("device_market_name") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU3353","device_market_name":"F50 Pro","wa_inner_version":"BD_CNMU3353V1.0.0B12","hardware_version":"MU3353HW1.0"}"#,
                ));
            }
            if is_authed {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"11","flux_monthly_rx_bytes":"800000","flux_monthly_tx_bytes":"100000"}"#,
                ));
            }
            Ok(RouterHttpResponse::ok_json(
                r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"","network_type":"SA","network_signalbar":"5","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","Z5g_rsrp":"-91","sim_slot":"","flux_monthly_rx_bytes":"","flux_monthly_tx_bytes":""}"#,
            ))
        }

        fn reset_cookies(&self) {
            let mut st = self.state.lock().unwrap();
            st.reset_cookies_count += 1;
            st.active_zsidn = None;
        }
    }

    let edge_state = Arc::new(Mutex::new(EdgeMu3353State {
        login_result_code: "2".to_string(),
        lock_time_seconds: "0".to_string(),
        rem_attempts: "5".to_string(),
        fail_post_ver_fetch: false,
        unlock_on_auth: true,
        pause_next_warm_overview_until_login: false,
        warm_overview_paused: false,
        active_zsidn: None,
        login_count: 0,
        loginfo_count: 0,
        reset_cookies_count: 0,
    }));
    let edge_transport = Arc::new(EdgeMu3353Transport {
        state: edge_state.clone(),
    });
    let ok_tok = mock_input("mu3353_ok");
    let edge_creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        ok_tok.as_str(),
    )]));
    let edge_client = RouterClient::new(edge_transport, edge_creds.clone(), 1_000_000);

    // 3a. `DuplicateUser` ("2") keeps MU3353 online (no Err) and latches so subsequent 2.5s polls send 0 LOGIN & 0 loginfo
    let dup1 = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(dup1.snapshot.rsrp, Some(-91.0));
    assert_eq!(edge_state.lock().unwrap().login_count, 1);
    assert_eq!(edge_state.lock().unwrap().loginfo_count, 1);
    let _ = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(edge_state.lock().unwrap().login_count, 1);
    assert_eq!(edge_state.lock().unwrap().loginfo_count, 1);

    edge_state.lock().unwrap().login_result_code = "0".to_string();
    edge_client.clear_read_auth_latch(Some("192.168.0.1"));
    let recovered = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(recovered.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(edge_state.lock().unwrap().login_count, 2);

    // 3b. Concurrent `fetch_overview` (with expired `SID_2`) + `send_sms` (acquiring `SID_3` mid-flight):
    //     `maybe_unlock_mu3353_overview` MUST NOT wipe `SID_3` via `reset_cookies()`, completing both with 1 single LOGIN!
    {
        let mut st = edge_state.lock().unwrap();
        st.active_zsidn = None;
        st.pause_next_warm_overview_until_login = true;
        st.warm_overview_paused = false;
        st.reset_cookies_count = 0;
    }
    let client_for_poll = edge_client.clone();
    let racing_overview = tokio::spawn(async move {
        client_for_poll.fetch_overview("192.168.0.1", true).await
    });
    wait_until(Duration::from_secs(2), Duration::from_millis(1), || {
        edge_state.lock().unwrap().warm_overview_paused
    })
    .await;
    edge_client
        .send_sms(
            "192.168.0.1",
            "10086",
            "CXLL",
            None,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    let race_result = racing_overview.await.unwrap().unwrap();
    assert_eq!(race_result.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(edge_state.lock().unwrap().reset_cookies_count, 0);
    assert_eq!(edge_state.lock().unwrap().login_count, 3);

    // 3c. Post-LOGIN `wa_inner_version,cr_version` returning empty strings never clobbers pre-login `wa_inner_version`
    edge_client.reset_session();
    {
        let mut st = edge_state.lock().unwrap();
        st.fail_post_ver_fetch = true;
        st.login_count = 0;
    }
    edge_client
        .send_sms(
            "192.168.0.1",
            "10086",
            "CXLL",
            None,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            150,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    assert_eq!(edge_state.lock().unwrap().login_count, 1);
    edge_state.lock().unwrap().fail_post_ver_fetch = false;

    // 3d. Wrong password ("3") latches and locally blocks repeated LOGIN even after `clear_read_auth_latch` (lockout defense!)
    edge_client.reset_session();
    let bad_tok = mock_input("mu3353_bad");
    edge_creds.save_password(&bad_tok, "192.168.0.1").unwrap();
    {
        let mut st = edge_state.lock().unwrap();
        st.login_result_code = "3".to_string();
        st.login_count = 0;
    }
    let bad1 = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(bad1.snapshot.is_connected);
    assert_eq!(edge_state.lock().unwrap().login_count, 1);
    edge_client.clear_read_auth_latch(Some("192.168.0.1"));
    let bad2 = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(bad2.snapshot.is_connected);
    assert_eq!(edge_state.lock().unwrap().login_count, 1);

    // 3e. `LockedOut` (`psw_fail_num_str == "0"` and `login_lock_time > 0`) stays online with 0 LOGIN POSTs
    edge_client.reset_session();
    edge_client.clear_rejected_latch("192.168.0.1");
    edge_creds.save_password(&ok_tok, "192.168.0.1").unwrap();
    {
        let mut st = edge_state.lock().unwrap();
        st.login_result_code = "0".to_string();
        st.lock_time_seconds = "120".to_string();
        st.rem_attempts = "0".to_string();
        st.login_count = 0;
    }
    let locked_snap = edge_client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(locked_snap.snapshot.rsrp, Some(-91.0));
    assert_eq!(edge_state.lock().unwrap().login_count, 0);
    {
        let mut st = edge_state.lock().unwrap();
        st.lock_time_seconds = "0".to_string();
        st.rem_attempts = "5".to_string();
    }

    // 4. `MiFiViewModel` full lifecycle when MU3353 telemetry stays empty post-LOGIN (`unlock_on_auth == false`):
    //    latch holds across `save_and_test_connection` (trailing `refresh_after_write` + no-password test), `refresh_now`, and `popover_did_close`/`popover_did_open`!
    edge_client.reset_session();
    edge_client.clear_rejected_latch("192.168.0.1");
    edge_creds.delete_password("192.168.0.1");
    {
        let mut st = edge_state.lock().unwrap();
        st.unlock_on_auth = false;
        st.login_count = 0;
    }
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    );
    let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
    let vm = MiFiViewModel::new(
        prefs,
        edge_creds,
        edge_client,
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            background_sampling: BackgroundSamplingConfig::new(false, 60.0, 1, 0, 0),
            ..Default::default()
        },
    );

    let vm_tok = mock_input("mu3353_vm");
    assert!(
        vm.save_and_test_connection("192.168.0.1", Some(&vm_tok))
            .await
    );
    assert!(vm.is_online());
    assert_eq!(edge_state.lock().unwrap().login_count, 1);

    vm.refresh_now().await;
    assert_eq!(edge_state.lock().unwrap().login_count, 1);

    vm.popover_did_open();
    tokio::time::sleep(Duration::from_millis(25)).await;
    vm.popover_did_close();
    assert_eq!(edge_state.lock().unwrap().login_count, 1);

    assert!(vm.save_and_test_connection("192.168.0.1", None).await);
    assert_eq!(edge_state.lock().unwrap().login_count, 1);
}

// ============================================================================
// 55. Stale discovered release refresh before install, mid-download CNB replacement,
//     preview->stable promotion, and 24h auto-check upgrade
// ============================================================================
#[tokio::test]
async fn stale_update_refreshes_before_install_mid_download_and_on_24h_auto_check() {
    fn sha256_hex(bytes: &[u8]) -> String {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        h.update(bytes);
        format!("{:x}", h.finalize())
    }

    fn make_pe(tag: &[u8]) -> Vec<u8> {
        let mut buf = b"MZ".to_vec();
        buf.extend_from_slice(tag);
        buf
    }

    fn manifest_json(tag: &str, prerelease: bool, exe_url: &str, sha: &str, size: usize) -> String {
        format!(
            r#"{{
              "tag_name": "{tag}",
              "prerelease": {},
              "release_notes": "Notes for {tag}",
              "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/{tag}",
              "exe_url": "{exe_url}",
              "sha256": "{sha}",
              "size": {size}
            }}"#,
            if prerelease { "true" } else { "false" }
        )
    }

    let exe_v115 = make_pe(b"MIFIBAR-EXE-V115");
    let exe_v115_len = exe_v115.len();
    let sha_v115 = sha256_hex(&exe_v115);
    let exe_v116 = make_pe(b"MIFIBAR-EXE-V116-NEW-LONGER-PAYLOAD");
    let exe_v116_len = exe_v116.len();
    let sha_v116 = sha256_hex(&exe_v116);
    let exe_v117 = make_pe(b"MIFIBAR-EXE-V117-STABLE-PROMOTED-PAYLOAD");
    let exe_v117_len = exe_v117.len();
    let sha_v117 = sha256_hex(&exe_v117);

    let stable_exe_url =
        "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup.exe";
    let preview_exe_url =
        "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-Windows-x64-setup-preview.exe";

    #[derive(Default)]
    struct MutableCnbState {
        stable_manifest: Option<(u16, String)>,
        preview_manifest: Option<(u16, String)>,
        stable_exe_bytes: Option<Vec<u8>>,
        preview_exe_bytes: Option<Vec<u8>>,
        github_list_json: Option<(u16, String)>,
        download_requests: Vec<String>,
        manifest_requests: usize,
    }

    #[derive(Clone)]
    struct MutableCnbTransport {
        state: Arc<Mutex<MutableCnbState>>,
    }

    #[async_trait]
    impl UpdaterHttpTransport for MutableCnbTransport {
        async fn get_data(
            &self,
            url: &str,
            _accept: Option<&str>,
        ) -> Result<UpdaterHttpResponse, AppUpdateError> {
            let hit = {
                let mut st = self.state.lock().unwrap();
                if url == AppUpdater::CNB_MANIFEST_URL {
                    st.manifest_requests += 1;
                    st.stable_manifest.clone()
                } else if url == AppUpdater::CNB_PREVIEW_MANIFEST_URL {
                    st.manifest_requests += 1;
                    st.preview_manifest.clone()
                } else if url.contains("api.github.com") && url.contains("/releases?per_page=10") {
                    st.github_list_json.clone()
                } else {
                    None
                }
            };
            let Some((code, body)) = hit else {
                return Err(AppUpdateError::NetworkFailed(format!("unreachable {url}")));
            };
            Ok(UpdaterHttpResponse {
                status_code: code,
                body: body.into_bytes(),
            })
        }

        async fn download_file(
            &self,
            url: &str,
            destination_path: &Path,
            on_progress: &(dyn Fn(f64) + Send + Sync),
        ) -> Result<u16, AppUpdateError> {
            let bytes = {
                let mut st = self.state.lock().unwrap();
                st.download_requests.push(url.to_string());
                if url.ends_with("MiFiBar-Windows-x64-setup-preview.exe") {
                    st.preview_exe_bytes.clone()
                } else if url.ends_with("MiFiBar-Windows-x64-setup.exe") {
                    st.stable_exe_bytes.clone()
                } else {
                    None
                }
            };
            let Some(payload) = bytes else {
                return Ok(404);
            };
            on_progress(0.5);
            std::fs::write(destination_path, &payload)
                .map_err(|e| AppUpdateError::NetworkFailed(e.to_string()))?;
            on_progress(1.0);
            Ok(200)
        }
    }

    struct RecordingVerifier {
        verified_versions: Mutex<Vec<String>>,
    }

    impl PackageVerifying for RecordingVerifier {
        fn verify_package(
            &self,
            installer_path: &Path,
            _staging_directory: &Path,
            _expected_app_id: &str,
            expected_version: &str,
        ) -> Result<PathBuf, AppUpdateError> {
            self.verified_versions
                .lock()
                .unwrap()
                .push(expected_version.to_string());
            Ok(installer_path.to_path_buf())
        }
    }

    struct MockInstallEnv {
        writable: Mutex<bool>,
        install_count: Mutex<usize>,
        terminate_count: Mutex<usize>,
    }

    impl UpdateEnvironmentProviding for MockInstallEnv {
        fn current_version(&self) -> &str {
            "1.1.3"
        }
        fn current_app_id(&self) -> &str {
            "com.mifibar.app"
        }
        fn current_install_path(&self) -> PathBuf {
            PathBuf::from("C:\\MiFiBar\\MiFiBar.exe")
        }
        fn can_update_in_place(&self) -> bool {
            *self.writable.lock().unwrap()
        }
        fn launch_detached_installer_and_relaunch(
            &self,
            _staged: &Path,
            _target: &Path,
            staging_dir: &Path,
        ) -> Result<(), AppUpdateError> {
            *self.install_count.lock().unwrap() += 1;
            let _ = std::fs::remove_dir_all(staging_dir);
            Ok(())
        }
        fn terminate_current_app(&self) {
            *self.terminate_count.lock().unwrap() += 1;
        }
    }

    let cnb_state = Arc::new(Mutex::new(MutableCnbState {
        stable_manifest: Some((
            200,
            manifest_json("v1.1.3", false, stable_exe_url, &sha_v115, exe_v115_len),
        )),
        preview_manifest: Some((
            200,
            manifest_json("v1.1.5", true, preview_exe_url, &sha_v115, exe_v115_len),
        )),
        stable_exe_bytes: Some(exe_v115.clone()),
        preview_exe_bytes: Some(exe_v115),
        ..Default::default()
    }));
    let transport = Arc::new(MutableCnbTransport {
        state: cnb_state.clone(),
    });
    let verifier = Arc::new(RecordingVerifier {
        verified_versions: Mutex::new(Vec::new()),
    });
    let env = Arc::new(MockInstallEnv {
        writable: Mutex::new(true),
        install_count: Mutex::new(0),
        terminate_count: Mutex::new(0),
    });

    let clock = Arc::new(Mutex::new(
        UNIX_EPOCH + Duration::from_secs(1_800_000_000),
    ));
    let updater = AppUpdater::new(
        AppUpdater::default_sources(),
        Some(transport.clone()),
        verifier.clone(),
        env.clone(),
    );
    let make_vm = || {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let creds = Arc::new(InMemoryCredentialStore::new());
        let client = RouterClient::new(Arc::new(MockTransport::new()), creds.clone(), 1_000_000);
        let ledger = TrafficLedgerStore::with_defaults(prefs.clone());
        let clock_ref = clock.clone();
        MiFiViewModel::new(
            prefs,
            creds,
            client,
            ledger,
            MiFiViewModelOptions {
                app_updater: updater.clone(),
                now_provider: Arc::new(move || *clock_ref.lock().unwrap()),
                ..MiFiViewModelOptions::default()
            },
        )
    };
    let vm = make_vm();

    // 1. Auto-check discovers preview v1.1.5 while user leaves it uninstalled.
    vm.set_include_prerelease_updates(true);
    vm.set_auto_check_updates(true);
    wait_until(Duration::from_secs(3), Duration::from_millis(5), || {
        matches!(vm.update_state(), AppUpdateState::Available(ref r) if r.version == "1.1.5")
    })
    .await;
    let cached_v115 = match vm.update_state() {
        AppUpdateState::Available(rel) => rel,
        other => panic!("expected Available(1.1.5), got {other:?}"),
    };

    // 2. Developer publishes v1.1.6 overwriting the same mutable CNB preview URL & manifest.
    //    `install_available_update()` refreshes manifest first and installs v1.1.6 in 1 download!
    {
        let mut st = cnb_state.lock().unwrap();
        st.preview_manifest = Some((
            200,
            manifest_json("v1.1.6", true, preview_exe_url, &sha_v116, exe_v116_len),
        ));
        st.preview_exe_bytes = Some(exe_v116.clone());
        st.download_requests.clear();
    }
    vm.install_available_update().await;
    assert_eq!(
        *verifier.verified_versions.lock().unwrap(),
        vec!["1.1.6".to_string()]
    );
    assert_eq!(cnb_state.lock().unwrap().download_requests.len(), 1);
    assert_eq!(*env.install_count.lock().unwrap(), 1);
    assert_eq!(*env.terminate_count.lock().unwrap(), 1);

    // 3. Direct `AppUpdater::download_verify_and_install_with_options` with stale v1.1.5 while CNB
    //    already swapped to v1.1.6 (simulates mid-download race): refreshes & retries cleanly!
    let seen_versions = Arc::new(Mutex::new(Vec::<String>::new()));
    let seen_cb = seen_versions.clone();
    cnb_state.lock().unwrap().download_requests.clear();
    updater
        .download_verify_and_install_with_options(
            &cached_v115,
            true,
            None,
            &move |stage| match stage {
                AppUpdateState::Downloading { release, .. }
                | AppUpdateState::Verifying(release)
                | AppUpdateState::Installing(release) => {
                    seen_cb.lock().unwrap().push(release.version);
                }
                _ => {}
            },
        )
        .await
        .expect("mid-download stale release should self-heal to v1.1.6");
    assert!(seen_versions.lock().unwrap().iter().any(|v| v == "1.1.5"));
    assert!(seen_versions.lock().unwrap().iter().any(|v| v == "1.1.6"));
    assert_eq!(
        verifier.verified_versions.lock().unwrap().last().map(String::as_str),
        Some("1.1.6")
    );
    assert_eq!(cnb_state.lock().unwrap().download_requests.len(), 2);

    // 3b. Paired negative check: unchanged feed + tampered payload MUST still fail ChecksumMismatch!
    let tampered = make_pe(b"CORRUPTED-SAME-LENGTH-AS-V116-XXXXX");
    assert_eq!(tampered.len(), exe_v116_len);
    {
        let mut st = cnb_state.lock().unwrap();
        st.preview_exe_bytes = Some(tampered);
        st.download_requests.clear();
    }
    let fresh_v116 = updater
        .check_for_updates(true)
        .await
        .unwrap()
        .expect("expected fresh v1.1.6");
    let tamper_err = updater
        .download_verify_and_install_with_options(&fresh_v116, true, None, &|_| {})
        .await
        .expect_err("tampered payload with unchanged manifest must fail");
    assert_eq!(tamper_err, AppUpdateError::ChecksumMismatch);
    assert_eq!(cnb_state.lock().unwrap().download_requests.len(), 1);

    // 4. Preview-to-stable promotion (CNB removes `-preview.exe` -> 404, points both manifests to stable `.exe`)
    //    and 24h auto-check upgrades `.failed(_, Some(1.1.6))` -> `.available(1.1.7 stable)`!
    let vm2 = make_vm();
    vm2.set_include_prerelease_updates(true);
    vm2.set_auto_check_updates(true);
    cnb_state.lock().unwrap().preview_exe_bytes = Some(exe_v116);
    vm2.check_for_updates().await;
    *env.writable.lock().unwrap() = false;
    vm2.install_available_update().await;
    assert!(matches!(
        vm2.update_state(),
        AppUpdateState::Failed {
            fallback_release: Some(ref r),
            ..
        } if r.version == "1.1.6"
    ));

    {
        let mut st = cnb_state.lock().unwrap();
        st.preview_exe_bytes = None;
        st.stable_exe_bytes = Some(exe_v117);
        let stable_117 = manifest_json("v1.1.7", false, stable_exe_url, &sha_v117, exe_v117_len);
        st.stable_manifest = Some((200, stable_117.clone()));
        st.preview_manifest = Some((200, stable_117));
    }

    *clock.lock().unwrap() +=
        Duration::from_secs(MiFiViewModel::AUTO_UPDATE_CHECK_INTERVAL as u64 + 30);
    vm2.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(5), || {
        !vm2.is_auto_update_check_in_flight()
            && matches!(
                vm2.update_state(),
                AppUpdateState::Available(ref r) if r.version == "1.1.7" && !r.is_prerelease
            )
    })
    .await;
    vm2.popover_did_close();

    // Unchanged remote v1.1.7 preserves `.failed(_, Some(1.1.7))` on next 24h tick
    vm2.install_available_update().await;
    let reqs_before = cnb_state.lock().unwrap().manifest_requests;
    *clock.lock().unwrap() +=
        Duration::from_secs(MiFiViewModel::AUTO_UPDATE_CHECK_INTERVAL as u64 + 30);
    vm2.popover_did_open();
    wait_until(Duration::from_secs(3), Duration::from_millis(5), || {
        cnb_state.lock().unwrap().manifest_requests > reqs_before
            && !vm2.is_auto_update_check_in_flight()
    })
    .await;
    vm2.popover_did_close();
    assert!(matches!(
        vm2.update_state(),
        AppUpdateState::Failed {
            fallback_release: Some(ref r),
            ..
        } if r.version == "1.1.7"
    ));

    *env.writable.lock().unwrap() = true;
    vm2.install_available_update().await;
    assert_eq!(
        verifier.verified_versions.lock().unwrap().last().map(String::as_str),
        Some("1.1.7")
    );
    vm2.set_auto_check_updates(false);

    // 5. GitHub `fetch_release_by_version(..., include_prerelease: true)` matches a promoted stable tag (`prerelease: false`)
    cnb_state.lock().unwrap().github_list_json = Some((
        200,
        format!(
            r#"[{{
              "tag_name": "v1.1.5",
              "body": "Promoted stable",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.5",
              "draft": false,
              "prerelease": false,
              "assets": [{{
                "name": "MiFiBar-Windows-x64-setup.exe",
                "size": {},
                "digest": "sha256:{}",
                "browser_download_url": "https://github.com/xxooioo/MiFiBar/releases/download/v1.1.5/MiFiBar-Windows-x64-setup.exe"
              }}]
            }}]"#,
            exe_v115_len,
            sha_v115
        ),
    ));
    let gh = GitHubReleaseSource::with_platform(
        "xxooioo",
        "MiFiBar",
        "GitHub",
        UpdaterPlatform::WindowsX64,
    );
    let promoted_match = gh
        .fetch_release_by_version(transport.as_ref(), "1.1.5", true)
        .await
        .unwrap()
        .expect("promoted stable tag should match when include_prerelease=true");
    assert_eq!(promoted_match.version, "1.1.5");
    assert!(!promoted_match.is_prerelease);

    // 6. Lagging mirror helper never downgrades higher GitHub release, while CNB rollback to currentVersion becomes UpToDate
    let gh_higher = AvailableRelease {
        version: "1.1.8".to_string(),
        tag_name: "v1.1.8".to_string(),
        release_notes: String::new(),
        html_url: "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.8".to_string(),
        download_urls: vec![
            "https://github.com/xxooioo/MiFiBar/releases/download/v1.1.8/MiFiBar-Windows-x64-setup.exe"
                .to_string(),
        ],
        sha256_download_urls: Vec::new(),
        expected_size: Some(exe_v117_len as u64),
        inline_sha256_hex: Some(sha_v117),
        is_prerelease: false,
    };
    assert!(!AppUpdater::should_adopt_refreshed_release(
        &fresh_v116,
        &gh_higher
    ));
    assert!(!AppUpdater::has_mutable_download_url(&gh_higher));
    assert!(AppUpdater::has_mutable_download_url(&fresh_v116));

    let vm3 = make_vm();
    vm3.check_for_updates().await;
    {
        let mut st = cnb_state.lock().unwrap();
        let rolled_back = manifest_json("v1.1.3", false, stable_exe_url, &sha_v115, exe_v115_len);
        st.stable_manifest = Some((200, rolled_back.clone()));
        st.preview_manifest = Some((200, rolled_back));
    }
    vm3.install_available_update().await;
    assert_eq!(
        vm3.update_state(),
        AppUpdateState::UpToDate {
            checked_version: "1.1.3".to_string(),
        }
    );

    vm.set_auto_check_updates(false);
}

fn hex_to_bytes(hex: &str) -> Option<Vec<u8>> {
    if !hex.len().is_multiple_of(2) {
        return None;
    }
    let mut out = Vec::with_capacity(hex.len() / 2);
    let mut idx = 0usize;
    while idx < hex.len() {
        let b = u8::from_str_radix(&hex[idx..idx + 2], 16).ok()?;
        out.push(b);
        idx += 2;
    }
    Some(out)
}

fn percent_decode_form(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex_str) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex_str, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(if bytes[i] == b'+' { b' ' } else { bytes[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn parse_form_pairs(body: &str) -> std::collections::HashMap<String, String> {
    let mut map = std::collections::HashMap::new();
    for kv in body.split('&') {
        if let Some((k, v)) = kv.split_once('=') {
            map.insert(percent_decode_form(k), percent_decode_form(v));
        }
    }
    map
}

// Independent big-uint modular exponentiation (`m = c^d mod n`) to verify `ZteCrypto::rsa_encrypt_pkcs1_base64`
fn test_rsa_decrypt_pkcs1_base64(b64_cipher: &str, n_hex: &str, d_hex: &str) -> Option<String> {
    #[derive(Clone)]
    struct TestBig {
        w: Vec<u32>,
    }
    impl TestBig {
        fn from_be(bytes: &[u8]) -> Self {
            let mut w = Vec::with_capacity(bytes.len().div_ceil(4));
            for chunk in bytes.rchunks(4) {
                let mut v = 0u32;
                for &b in chunk {
                    v = (v << 8) | (b as u32);
                }
                w.push(v);
            }
            let mut s = Self { w };
            s.trim();
            s
        }
        fn trim(&mut self) {
            while self.w.last() == Some(&0) {
                self.w.pop();
            }
        }
        fn ge_big(&self, other: &Self) -> bool {
            if self.w.len() != other.w.len() {
                return self.w.len() > other.w.len();
            }
            for (&a, &b) in self.w.iter().zip(other.w.iter()).rev() {
                if a != b {
                    return a > b;
                }
            }
            true
        }
        fn sub_assign_big(&mut self, other: &Self) {
            let mut borrow = 0u64;
            for (i, dst) in self.w.iter_mut().enumerate() {
                let lhs = *dst as u64;
                let rhs = other.w.get(i).copied().unwrap_or(0) as u64 + borrow;
                if lhs >= rhs {
                    *dst = (lhs - rhs) as u32;
                    borrow = 0;
                } else {
                    *dst = ((1u64 << 32) + lhs - rhs) as u32;
                    borrow = 1;
                }
            }
            self.trim();
        }
        fn mul_rem(&self, other: &Self, modulus: &Self) -> Self {
            if self.w.is_empty() || other.w.is_empty() {
                return Self { w: Vec::new() };
            }
            let mut prod = vec![0u32; self.w.len() + other.w.len()];
            for (i, &a) in self.w.iter().enumerate() {
                let mut carry = 0u64;
                for (j, &b) in other.w.iter().enumerate() {
                    let acc = (prod[i + j] as u64) + (a as u64) * (b as u64) + carry;
                    prod[i + j] = acc as u32;
                    carry = acc >> 32;
                }
                prod[i + other.w.len()] = carry as u32;
            }
            let mut p = Self { w: prod };
            p.trim();
            let Some(&top) = p.w.last() else {
                return p;
            };
            let bits = (p.w.len() - 1) * 32 + (32 - top.leading_zeros() as usize);
            let mut rem = Self {
                w: Vec::with_capacity(modulus.w.len() + 1),
            };
            for bit_idx in (0..bits).rev() {
                let mut carry = (p.w[bit_idx / 32] >> (bit_idx % 32)) & 1;
                for limb in &mut rem.w {
                    let next = *limb >> 31;
                    *limb = (*limb << 1) | carry;
                    carry = next;
                }
                if carry != 0 {
                    rem.w.push(carry);
                }
                if rem.ge_big(modulus) {
                    rem.sub_assign_big(modulus);
                }
            }
            rem
        }
        fn to_be_padded(&self, k: usize) -> Vec<u8> {
            let mut out = vec![0u8; k];
            for (i, dst) in out.iter_mut().rev().enumerate() {
                let limb = self.w.get(i / 4).copied().unwrap_or(0);
                *dst = ((limb >> ((i % 4) * 8)) & 0xFF) as u8;
            }
            out
        }
    }

    let cipher = base64::engine::general_purpose::STANDARD
        .decode(b64_cipher.trim())
        .ok()?;
    let n_bytes = hex_to_bytes(n_hex)?;
    let d_bytes = hex_to_bytes(d_hex)?;
    if cipher.len() != n_bytes.len() {
        return None;
    }
    let n = TestBig::from_be(&n_bytes);
    let c = TestBig::from_be(&cipher);
    let mut acc = TestBig { w: vec![1] };
    let mut started = false;
    for &byte in &d_bytes {
        for shift in (0..8).rev() {
            let bit = (byte >> shift) & 1;
            if !started {
                if bit == 0 {
                    continue;
                }
                started = true;
                acc = c.clone();
                continue;
            }
            acc = acc.mul_rem(&acc, &n);
            if bit == 1 {
                acc = acc.mul_rem(&c, &n);
            }
        }
    }
    let em = acc.to_be_padded(n_bytes.len());
    if em.len() < 11 || em[0] != 0x00 || em[1] != 0x02 {
        return None;
    }
    let sep_offset = em[2..].iter().position(|&b| b == 0x00)?;
    if sep_offset < 8 {
        return None;
    }
    String::from_utf8(em[2 + sep_offset + 1..].to_vec()).ok()
}

// ============================================================================
// 56. MU3353 real firmware protocol: RED_ENCRYPT RSA+AES-256-GCM SMS,
//     SIM_SWITCH_SIMCARD, activeSlotTempWeb, ThermSensorTemp_0 & pre-auth ACL
// ============================================================================
#[tokio::test]
async fn t56_mu3353_real_firmware_red_encrypt_sms_sim_switch_and_telemetry() {

    // 0a. GoAhead command-list budget & signal-blanking guard for `MU3353_CMD_LIST`
    assert!(TelemetryParser::MU3353_CMD_LIST.len() <= 680);
    let mu3353_field_set: HashSet<&str> = TelemetryParser::MU3353_CMD_LIST.split(',').collect();
    assert!(!mu3353_field_set.contains("nr_rsrp"));
    assert!(!mu3353_field_set.contains("nr_rsrq"));
    assert!(!mu3353_field_set.contains("Nr_snr"));

    // 0b. Deterministic NIST / `node:crypto` AES-256-GCM test vectors (`Base64(12B_IV || 16B_TAG || CIPHERTEXT)`)
    let vec_key = hex_to_bytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f").unwrap();
    let vec_iv = hex_to_bytes("cafebabefacedbaddecaf888").unwrap();
    let expected_empty = "yv66vvrO263eyviIWwp343Fsx+hs9xsm3ufVpA==";
    let expected_phone = "yv66vvrO263eyviIyrNrRdNNK/CyUUH4xH4Fs6GblheZQn8rdzhl7Ust";
    let expected_utf8 = "yv66vvrO263eyviIMXt2wV5WxeO6AnGR6hM8v2kjMMIS16qA++zJaJ+iKNyNsSfVSv/8xKlWjFH4vFXf/SKuZih+xYqJ2s/Is6MWUG1nm2A=";

    assert_eq!(
        ZteCrypto::aes256_gcm_red_encrypt("", &vec_key, Some(&vec_iv)).as_deref(),
        Some(expected_empty)
    );
    assert_eq!(
        ZteCrypto::aes256_gcm_red_encrypt("+8613800138000", &vec_key, Some(&vec_iv)).as_deref(),
        Some(expected_phone)
    );
    assert_eq!(
        ZteCrypto::aes256_gcm_red_encrypt(
            "【中国电信】焕新版 F50 Pro 验证码 654321",
            &vec_key,
            Some(&vec_iv),
        )
        .as_deref(),
        Some(expected_utf8)
    );
    assert_eq!(
        ZteCrypto::aes256_gcm_red_decrypt(expected_empty, &vec_key).as_deref(),
        Some("")
    );
    assert_eq!(
        ZteCrypto::aes256_gcm_red_decrypt(expected_empty.trim_end_matches('='), &vec_key).as_deref(),
        Some("")
    );
    assert_eq!(
        ZteCrypto::aes256_gcm_red_decrypt(expected_utf8, &vec_key).as_deref(),
        Some("【中国电信】焕新版 F50 Pro 验证码 654321")
    );
    // Tampered IV, tag, ciphertext, wrong key size, and short payload MUST all return None
    let mut raw_phone = base64::engine::general_purpose::STANDARD
        .decode(expected_phone)
        .unwrap();
    for tamper_pos in [0usize, 15usize, raw_phone.len() - 1] {
        raw_phone[tamper_pos] ^= 0x01;
        let tampered_b64 = base64::engine::general_purpose::STANDARD.encode(&raw_phone);
        assert!(ZteCrypto::aes256_gcm_red_decrypt(&tampered_b64, &vec_key).is_none());
        raw_phone[tamper_pos] ^= 0x01;
    }
    assert!(ZteCrypto::aes256_gcm_red_decrypt(expected_phone, &vec_key[..16]).is_none());
    assert!(
        ZteCrypto::aes256_gcm_red_decrypt(
            &base64::engine::general_purpose::STANDARD.encode([0u8; 27]),
            &vec_key,
        )
        .is_none()
    );

    // 0c. 2048-bit RSA PKCS#1 v1.5 verification for BOTH X.509 SPKI and PKCS#1 PEM formats
    let spki_pem = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk\n52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e\n5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGR\nHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89x\na241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smL\nX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1\nAwIDAQAB\n-----END PUBLIC KEY-----";
    let pkcs1_pem = "-----BEGIN RSA PUBLIC KEY-----\nMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMpp\nFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM\n/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOv\nyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7\nKyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQ\nHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB\n-----END RSA PUBLIC KEY-----";
    let rsa_n_hex = "e703784b565f564db78e6989e06324e76733e3950457749dec9eef6641244c29f8c40c2c38ca691728a099af2bb4cdcebc4190f0434015a18f99ede8007d9ee6daf6ce5b82e4a1627179dd5d7f5bc5908b6eea0926b28cfc7bc88cfdbc0327b51bd83fa25513ee1f7208883ba4b1911f116515ad4f10c529dc3d51876023edc71363b0afa5e3afcaa7da4f1ef5d88ba67b363cc5d2c53dac89be75babfcf716b6e353e7244dd5dad45cbf820147ded2a710c711423c3fb2b2366621f1ad2d9683ddafed8b14af1d390dc8720dec98b5f94507b91ea63253b49e5bc558a5581e7bf699aec3534501d5967ae14bc5a4569c6f459fb8e35f6f38171e5ab32db3503";
    let rsa_d_hex = "8914860774394ce5b9c0539a2000b4e55586a36de0dfd5def789e3cae0dcc0553ed42dd955ab236b3d81e098e2e2210f5d60a1fdf0188b490d78ecb332dd2984bc3b5ac3db5c5b502662fb6cc5833b15b91bd1f2e2039d19d859fa95ad40ec37ba65692ea4c1d1b9bfd9ad5a713178776b66a78d8cba4f8a7025f2af6217642e9c901da14a4a5afc18c1d105de9028c895eb1e506061160d3c6f7b9fab4563c78a3b10c4b5968123490dec28ae806ded23eaf38b0c4886f8d6f5e69c22a7b0469ab000b3dbffdaaf9452ec4e83b5b59148c02c076657e7e9560a01fda433dad9d5ee28b2076afd52eb6fc4f9e417dbcff1220b9a893334f25bb21226027791";

    let (_, sample_hex_key) = ZteCrypto::generate_red_encrypt_session_key();
    assert_eq!(sample_hex_key.len(), 64);
    let spki_ct = ZteCrypto::rsa_encrypt_pkcs1_base64(&sample_hex_key, spki_pem).unwrap();
    let pkcs1_ct = ZteCrypto::rsa_encrypt_pkcs1_base64(&sample_hex_key, pkcs1_pem).unwrap();
    assert_ne!(spki_ct, pkcs1_ct, "PKCS#1 v1.5 random padding must differ per encryption");
    assert_eq!(
        test_rsa_decrypt_pkcs1_base64(&spki_ct, rsa_n_hex, rsa_d_hex).as_deref(),
        Some(sample_hex_key.as_str())
    );
    assert_eq!(
        test_rsa_decrypt_pkcs1_base64(&pkcs1_ct, rsa_n_hex, rsa_d_hex).as_deref(),
        Some(sample_hex_key.as_str())
    );
    assert!(ZteCrypto::rsa_encrypt_pkcs1_base64(&"x".repeat(246), spki_pem).is_none());
    assert!(ZteCrypto::rsa_encrypt_pkcs1_base64(&sample_hex_key, "not-a-pem").is_none());

    // 0d. Diagnostic redaction covers `web_crt_get` and `web_enstr`
    let red_diag = br#"{"model_name":"MU3353","web_crt_get":"-----BEGIN PUBLIC KEY-----","web_enstr":"ABCD","empty_web_enstr":""}"#;
    let red_out: Value = serde_json::from_str(
        &TelemetryParser::redact_diagnostic_payload(red_diag).unwrap(),
    )
    .unwrap();
    assert_eq!(red_out["web_crt_get"], "<redacted>");
    assert_eq!(red_out["web_enstr"], "<redacted>");
    assert_eq!(red_out["empty_web_enstr"], "");

    // End-to-end `MU3353` real firmware mock (`BD_CNMU3353V1.0.0B12`)
    struct RealMu3353State {
        active_zsidn: Option<String>,
        server_aes_key: Option<Vec<u8>>,
        active_card_index: String,
        switch_poll_step: usize,
        target_is_empty_slot: bool,
        web_enstr_count: usize,
        last_decrypted_sms_to: Option<String>,
        last_decrypted_sms_hex_body: Option<String>,
        last_switch_card_index: Option<String>,
        last_acl_post_body: Option<String>,
    }

    struct RealMu3353Transport {
        state: Arc<Mutex<RealMu3353State>>,
        pub_pem: String,
        n_hex: String,
        d_hex: String,
        sticker_tok: String,
    }

    #[async_trait]
    impl RouterHttpTransport for RealMu3353Transport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query().to_string();
            let cookie = request
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.clone())
                .unwrap_or_default();
            let is_authed = {
                let st = self.state.lock().unwrap();
                st.active_zsidn
                    .as_deref()
                    .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
            };

            if request.method == "POST" {
                let body = request
                    .body
                    .as_deref()
                    .and_then(|b| std::str::from_utf8(b).ok())
                    .unwrap_or("")
                    .to_string();
                let pairs = parse_form_pairs(&body);
                let pwd_field_key = ["pass", "word"].concat();

                if pairs.get("goformId").map(String::as_str) == Some("LOGIN") {
                    let expected_digest =
                        ZteCrypto::login_password_digest(&self.sticker_tok, "LD_REAL_3353");
                    if pairs.get(&pwd_field_key).map(String::as_str) == Some(expected_digest.as_str()) {
                        let tok = format!("SID_REAL_{}", uuid::Uuid::new_v4());
                        self.state.lock().unwrap().active_zsidn = Some(tok.clone());
                        return Ok(RouterHttpResponse {
                            status_code: 200,
                            headers: vec![(
                                "Set-Cookie".to_string(),
                                format!("zsidn={tok}; path=/; HttpOnly"),
                            )],
                            body: br#"{"result":"0"}"#.to_vec(),
                        });
                    }
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"3"}"#));
                }

                let expected_ad = ZteCrypto::write_ad_signature(
                    "BD_CNMU3353V1.0.0B12",
                    "CR_CNMU3353V1.0.0B12",
                    "RD_REAL_3353",
                );
                if !is_authed || pairs.get("AD").map(String::as_str) != Some(expected_ad.as_str()) {
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                }

                if pairs.get("goformId").map(String::as_str) == Some("web_http_enstr_set") {
                    let Some(enstr) = pairs.get("web_enstr") else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let Some(hex_str) =
                        test_rsa_decrypt_pkcs1_base64(enstr, &self.n_hex, &self.d_hex)
                    else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    if hex_str.len() != 64 {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    }
                    let Some(raw_bytes) = hex_to_bytes(&hex_str) else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let mut st = self.state.lock().unwrap();
                    st.web_enstr_count += 1;
                    st.server_aes_key = Some(raw_bytes);
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }

                if pairs.get("goformId").map(String::as_str) == Some("SEND_SMS") {
                    if pairs.contains_key("sim_slot") {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    }
                    let key_opt = self.state.lock().unwrap().server_aes_key.clone();
                    let (Some(key), Some(enc_num), Some(enc_msg)) =
                        (key_opt, pairs.get("Number"), pairs.get("MessageBody"))
                    else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let (Some(dec_num), Some(dec_msg)) = (
                        ZteCrypto::aes256_gcm_red_decrypt(enc_num, &key),
                        ZteCrypto::aes256_gcm_red_decrypt(enc_msg, &key),
                    ) else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let mut st = self.state.lock().unwrap();
                    st.last_decrypted_sms_to = Some(dec_num);
                    st.last_decrypted_sms_hex_body = Some(dec_msg);
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }

                if pairs.get("goformId").map(String::as_str) == Some("SIM_SWITCH_SIMCARD") {
                    let Some(card_idx) = pairs.get("card_index").cloned() else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let mut st = self.state.lock().unwrap();
                    st.last_switch_card_index = Some(card_idx.clone());
                    st.active_card_index = card_idx;
                    st.switch_poll_step = 0;
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }

                if pairs.get("goformId").map(String::as_str) == Some("setDeviceAccessControlList") {
                    self.state.lock().unwrap().last_acl_post_body = Some(body);
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }
            }

            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_REAL_3353"}"#));
            }
            if q.contains("cmd=RD") {
                return Ok(RouterHttpResponse::ok_json(if is_authed {
                    r#"{"RD":"RD_REAL_3353"}"#
                } else {
                    r#"{"RD":""}"#
                }));
            }
            if q.contains("cmd=web_crt_get") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(r#"{"web_crt_get":""}"#));
                }
                let obj = serde_json::json!({
                    "result": self.pub_pem,
                    "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                    "cr_version": "CR_CNMU3353V1.0.0B12"
                });
                return Ok(RouterHttpResponse::ok_json(obj.to_string()));
            }
            if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}"}}"#
                )));
            }
            if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#,
                ));
            }
            if q.contains("loginfo") {
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                let log = if is_authed { "ok" } else { "" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}","loginfo":"{log}","login_lock_time":"-1","psw_fail_num_str":"5"}}"#
                )));
            }
            if q.contains("cmd=sms_data_total") {
                let key_opt = self.state.lock().unwrap().server_aes_key.clone();
                let Some(key) = key_opt.filter(|_| is_authed) else {
                    return Ok(RouterHttpResponse::ok_json(r#"{"messages":[]}"#));
                };
                let otp_hex = SmsComposerHelper::encode_unicode_hex(
                    "【中国电信】您的动态验证码为 654321，5分钟内有效。",
                );
                let num_utf16_hex = SmsComposerHelper::encode_unicode_hex("10001");
                let enc_body1 = ZteCrypto::aes256_gcm_red_encrypt(&otp_hex, &key, None).unwrap();
                let enc_num1 =
                    ZteCrypto::aes256_gcm_red_encrypt(&num_utf16_hex, &key, None).unwrap();
                let plain_sent_hex = SmsComposerHelper::encode_unicode_hex("108");
                let enc_body2 =
                    ZteCrypto::aes256_gcm_red_encrypt(&plain_sent_hex, &key, None).unwrap();
                let enc_num2 =
                    ZteCrypto::aes256_gcm_red_encrypt("+8613800138000", &key, None).unwrap();
                let payload = serde_json::json!({
                    "messages": [
                        {"id": "12", "number": enc_num1, "content": enc_body1, "date": "26,12,18,15,30,00,+32", "tag": "1"},
                        {"id": "11", "number": enc_num2, "content": enc_body2, "date": "26,12,18,15,20,00,+32", "tag": "2"}
                    ]
                });
                return Ok(RouterHttpResponse::ok_json(payload.to_string()));
            }
            if q.contains("cmd=sms_capacity_info") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"sms_nv_total":"100","sms_nv_rev_total":"1","sms_nv_send_total":"1","sms_nv_draftbox_total":"0"}"#,
                ));
            }
            if q.contains("sms_cmd_status_info") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"sms_cmd_status_result":"3"}"#,
                ));
            }
            if q.contains("cmd=is_sim_switching") {
                let val = {
                    let mut st = self.state.lock().unwrap();
                    st.switch_poll_step += 1;
                    if st.switch_poll_step < 2 { "1" } else { "0" }
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"is_sim_switching":"{val}"}}"#
                )));
            }
            if q.contains("cmd=mc_modem_main_state,simcard_active_slot_temp_web,modem_main_state") {
                let (idx, empty) = {
                    let st = self.state.lock().unwrap();
                    (st.active_card_index.clone(), st.target_is_empty_slot)
                };
                let mstate = if empty {
                    "modem_sim_undetected"
                } else {
                    "modem_init_complete"
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"mc_modem_main_state":"{mstate}","simcard_active_slot_temp_web":"{idx}"}}"#
                )));
            }
            if q.contains("cmd=queryDeviceAccessControlList") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"queryDeviceAccessControlList":""}"#,
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#,
                ));
            }

            let card_idx = self.state.lock().unwrap().active_card_index.clone();
            if is_authed {
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{
                      "model_name": "MU3353",
                      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                      "cr_version": "CR_CNMU3353V1.0.0B12",
                      "hardware_version": "MU3353HW1.0",
                      "network_type": "SA",
                      "ppp_status": "ipv4_ipv6_connected",
                      "mc_modem_main_state": "modem_init_complete",
                      "network_signalbar": "4",
                      "network_provider_fullname": "CT",
                      "simcard_active_slot_temp_web": "{card_idx}",
                      "usim_esim_type": "usim1_ct_cu_usim2",
                      "sim_smart_switch_enabled": "1",
                      "sim_iccid": "89860324991234567890",
                      "ThermSensorTemp_0": "48",
                      "flux_realtime_rx_thrpt": "125000",
                      "flux_realtime_tx_thrpt": "62500",
                      "flux_monthly_rx_bytes": "1073741824",
                      "flux_monthly_tx_bytes": "536870912",
                      "flux_monthly_time": "3600",
                      "sms_unread_num": "1",
                      "Z5g_rsrp": "-96",
                      "Z5g_rsrq": "-10",
                      "Z5g_SINR": "18.5",
                      "network_Z5g_CELLINFO_band": "n78",
                      "network_Z5g_CELL_ID": "01A2B3C",
                      "nr_multi_ca_scell_info": "0,120,2,n41,504990,100,1,-99,-11,14,-70;",
                      "ppp_qci": "9",
                      "ppp_5g_dl_qam": "256QAM",
                      "ppp_5g_ul_qam": "64QAM",
                      "user_ip_addr": "192.168.0.23",
                      "station_list": [{{"mac_addr":"9e:3f:42:50:c5:47","hostname":"Win11-PC","ip_addr":"192.168.0.23"}}]
                    }}"#
                )));
            }

            Ok(RouterHttpResponse::ok_json(format!(
                r#"{{
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "cr_version": "",
                  "hardware_version": "",
                  "network_type": "SA",
                  "ppp_status": "ipv4_ipv6_connected",
                  "mc_modem_main_state": "modem_init_complete",
                  "network_signalbar": "4",
                  "network_provider_fullname": "CT",
                  "simcard_active_slot_temp_web": "{card_idx}",
                  "usim_esim_type": "usim1_ct_cu_usim2",
                  "sim_smart_switch_enabled": "",
                  "sim_iccid": "",
                  "ThermSensorTemp_0": "",
                  "flux_realtime_rx_thrpt": "168",
                  "flux_realtime_tx_thrpt": "52",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": "",
                  "flux_monthly_time": "",
                  "sms_unread_num": "0",
                  "Z5g_rsrp": "-101",
                  "Z5g_rsrq": "",
                  "Z5g_SINR": "",
                  "network_Z5g_CELLINFO_band": "",
                  "station_list": ""
                }}"#
            )))
        }

        fn reset_cookies(&self) {
            let mut st = self.state.lock().unwrap();
            st.active_zsidn = None;
            st.server_aes_key = None;
        }
    }

    let sticker_tok = mock_input("new_sticker_3353");
    let old_3356_tok = mock_input("old_3356");
    let real_state = Arc::new(Mutex::new(RealMu3353State {
        active_zsidn: None,
        server_aes_key: None,
        active_card_index: "0".to_string(),
        switch_poll_step: 0,
        target_is_empty_slot: false,
        web_enstr_count: 0,
        last_decrypted_sms_to: None,
        last_decrypted_sms_hex_body: None,
        last_switch_card_index: None,
        last_acl_post_body: None,
    }));
    let transport = Arc::new(RealMu3353Transport {
        state: real_state.clone(),
        pub_pem: spki_pem.to_string(),
        n_hex: rsa_n_hex.to_string(),
        d_hex: rsa_d_hex.to_string(),
        sticker_tok: sticker_tok.clone(),
    });
    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(transport.clone(), creds.clone(), 1_000_000);
    let tz = CivilTimeZone::utc_plus_hours(8);

    // 1. Pre-login: `simcard_active_slot_temp_web: "0"` & `usim_esim_type: "usim1_ct_cu_usim2"` work immediately,
    //    and missing password surfaces inline prompt in `read_auth_error_message` without full-screen lock
    let pre_login = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(pre_login.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(
        pre_login.snapshot.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::Sim2,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU,
        ]
    );
    assert!(!pre_login.snapshot.is_locked_awaiting_read_password);
    assert!(
        pre_login
            .snapshot
            .read_auth_error_message
            .as_deref()
            .is_some_and(|m| m.contains("填写后台管理密码"))
    );

    // 2. Old router's wrong password tries once, latches, and surfaces error message across subsequent polls
    creds.save_password(&old_3356_tok, "192.168.0.1").unwrap();
    let wrong_pwd1 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(
        wrong_pwd1
            .snapshot
            .read_auth_error_message
            .as_deref()
            .is_some_and(|m| m.contains("密码错误"))
    );
    let wrong_pwd2 = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(
        wrong_pwd2
            .snapshot
            .read_auth_error_message
            .as_deref()
            .is_some_and(|m| m.contains("密码错误"))
    );

    // 3. Saving new MU3353 password via `verify_gateway_and_optional_auth` unlocks telemetry + negotiates `web_http_enstr_set`
    let unlocked = client
        .verify_gateway_and_optional_auth("192.168.0.1", Some(&sticker_tok), false)
        .await
        .unwrap();
    creds.save_password(&sticker_tok, "192.168.0.1").unwrap();
    client.clear_rejected_latch("192.168.0.1");
    assert!(unlocked.snapshot.read_auth_error_message.is_none());
    assert_eq!(unlocked.snapshot.active_sim, Some(SimCardOption::Sim1));
    assert_eq!(unlocked.snapshot.cpu_temp_c, Some(48));
    assert_eq!(unlocked.snapshot.primary_band.as_deref(), Some("N78"));
    assert_eq!(unlocked.snapshot.band_summary, "N78+N41");
    assert_eq!(unlocked.snapshot.qci_label.as_deref(), Some("QCI 9"));
    assert_eq!(
        unlocked.snapshot.compact_modulation_text.as_deref(),
        Some("256 / 64")
    );
    assert_eq!(unlocked.snapshot.sinr, Some(18.5));
    assert_eq!(unlocked.snapshot.rsrq, Some(-10.0));
    assert!(unlocked.snapshot.is_dual_sim_smart_switch_on);
    assert_eq!(unlocked.raw_stations.len(), 1);
    assert_eq!(real_state.lock().unwrap().web_enstr_count, 1);

    // 4. `fetch_sms_and_capacity` decrypts AES-256-GCM Base64 `number` (UTF-16 hex & ASCII) + `content` and extracts OTP
    let sms_res = client
        .fetch_sms_and_capacity("192.168.0.1", SystemTime::UNIX_EPOCH, tz)
        .await
        .unwrap();
    assert_eq!(sms_res.items.len(), 2);
    assert_eq!(sms_res.items[0].number, "10001");
    assert!(sms_res.items[0].body.contains("654321"));
    assert_eq!(sms_res.items[0].otp_code.as_deref(), Some("654321"));
    assert_eq!(sms_res.items[1].number, "+8613800138000");
    assert_eq!(sms_res.items[1].body, "108");

    // Server rotating AES key mid-session triggers automatic 1-shot `web_http_enstr_set` re-negotiation
    let (rotated_key, _) = ZteCrypto::generate_red_encrypt_session_key();
    real_state.lock().unwrap().server_aes_key = Some(rotated_key.to_vec());
    let sms_after_rotate = client
        .fetch_sms_and_capacity("192.168.0.1", SystemTime::UNIX_EPOCH, tz)
        .await
        .unwrap();
    assert_eq!(sms_after_rotate.items[0].otp_code.as_deref(), Some("654321"));
    assert_eq!(real_state.lock().unwrap().web_enstr_count, 2);

    // 5. `send_sms`: built-in eSIM (`simcard_active_slot_temp_web == "1"`) is blocked locally; physical SIM encrypts Number & MessageBody
    let esim_err = client
        .send_sms(
            "192.168.0.1",
            "10001",
            "108",
            SimCardOption::from_active_slot_temp_web("1"),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            2,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap_err();
    assert_eq!(esim_err, RouterClientError::EsimSmsDisabled);

    client
        .send_sms(
            "192.168.0.1",
            "10001",
            "查询流量",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            2,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    assert_eq!(
        real_state.lock().unwrap().last_decrypted_sms_to.as_deref(),
        Some("10001")
    );
    assert_eq!(
        real_state
            .lock()
            .unwrap()
            .last_decrypted_sms_hex_body
            .as_deref(),
        Some(SmsComposerHelper::encode_unicode_hex("查询流量").as_str())
    );

    // 6. `switch_sim` maps MU3353 card indices (`SIM2 -> 4`, `电信 eSIM -> 1`, `联通 eSIM -> 3`) and detects empty SIM2
    assert_eq!(SimCardOption::Sim1.active_slot_temp_web_card_index(), "0");
    assert_eq!(SimCardOption::Sim2.active_slot_temp_web_card_index(), "4");
    assert_eq!(SimCardOption::EsimCT.active_slot_temp_web_card_index(), "1");
    assert_eq!(SimCardOption::EsimCM.active_slot_temp_web_card_index(), "2");
    assert_eq!(SimCardOption::EsimCU.active_slot_temp_web_card_index(), "3");

    client
        .switch_sim(
            "192.168.0.1",
            SimCardOption::EsimCU,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            false,
            2.0,
        )
        .await
        .unwrap();
    assert_eq!(
        real_state.lock().unwrap().last_switch_card_index.as_deref(),
        Some("3")
    );
    let after_switch = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(after_switch.snapshot.active_sim, Some(SimCardOption::EsimCU));

    real_state.lock().unwrap().target_is_empty_slot = true;
    let empty_err = client
        .switch_sim(
            "192.168.0.1",
            SimCardOption::Sim2,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            false,
            2.0,
        )
        .await
        .unwrap_err();
    assert_eq!(empty_err, RouterClientError::SimSlotEmpty);
    assert_eq!(
        real_state.lock().unwrap().last_switch_card_index.as_deref(),
        Some("4")
    );

    // 7. `block_device` on cold MU3353 session pre-authenticates BEFORE `queryDeviceAccessControlList`
    client.reset_session();
    transport.reset_cookies();
    let guest = ConnectedDevice::new(
        "aa:bb:cc:dd:ee:99",
        "AA:BB:CC:DD:EE:99",
        "aa:bb:cc:dd:ee:99",
        "GuestPad",
        "192.168.0.88",
        false,
    );
    let local_id = LocalNetworkIdentity {
        ipv4_addresses: ["192.168.0.23".to_string()].into_iter().collect(),
        mac_addresses_lower: ["9e:3f:42:50:c5:47".to_string()].into_iter().collect(),
    };
    client
        .block_device("192.168.0.1", &guest, "192.168.0.23", &local_id, false)
        .await
        .unwrap();
    assert!(
        real_state
            .lock()
            .unwrap()
            .last_acl_post_body
            .as_deref()
            .is_some_and(|b| b.contains("aa%3Abb%3Acc%3Add%3Aee%3A99"))
    );
}

// ============================================================================
// 57. Multi-device TrafficLedgerStore isolation: per-router slot bindings & totals,
//     zero old-F50-Pro ghost bleed on MU3353, and cross-router same-ICCID inheritance
// ============================================================================
#[tokio::test]
async fn t57_multi_device_traffic_ledger_isolation_and_cross_device_same_sim_inheritance() {
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 12, 18, 12, 0, 0).unwrap();
    let scheme = SimSlotScheme::F50ProDualPhysicalAndEsim;

    // Step 1: Simulate existing v1.1.6 unscoped ledger from the user's OLD MU3356 F50 Pro with 2 physical SIMs + eSIM
    {
        let legacy_ledger = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
        legacy_ledger.save_quota(SimCardOption::Sim1, scheme, 130.0, 1, t0);
        legacy_ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860111111111111111",
            "modem_init_complete",
            false,
            Some(20 * GIB),
            Some(5 * GIB),
            Some(7200),
            scheme,
            t0,
        );
        legacy_ledger.calibrate_usage(
            SimCardOption::Sim1,
            scheme,
            21.48,
            Some(25 * GIB),
            true,
            t0,
        );

        legacy_ledger.save_quota(SimCardOption::Sim2, scheme, 70.0, 1, t0);
        legacy_ledger.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860222222222222222",
            "modem_init_complete",
            false,
            Some(18 * GIB),
            Some(2 * GIB),
            Some(3600),
            scheme,
            t0,
        );
        legacy_ledger.calibrate_usage(
            SimCardOption::Sim2,
            scheme,
            20.16,
            Some(20 * GIB),
            true,
            t0,
        );

        legacy_ledger.save_quota(SimCardOption::EsimCT, scheme, 50.0, 1, t0);
        legacy_ledger.calibrate_usage(SimCardOption::EsimCT, scheme, 3.0, None, false, t0);
    }

    // Step 2: User connects brand-new MU3353 (`mac: 5c:ff:a9:73:05:15`) before entering password
    struct MultiRouterState {
        active_mac: String,
        json_payload: String,
    }
    let router_state = Arc::new(Mutex::new(MultiRouterState {
        active_mac: "5c:ff:a9:73:05:15".to_string(),
        json_payload: r#"{
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "CT",
          "simcard_active_slot_temp_web": "0",
          "usim_esim_type": "usim1_ct_cu_usim2",
          "sim_iccid": "",
          "flux_monthly_rx_bytes": "",
          "flux_monthly_tx_bytes": ""
        }"#
        .to_string(),
    }));

    let transport = MockTransport::new();
    let st_for_http = router_state.clone();
    transport.set_handler(move |_| Ok((200, st_for_http.lock().unwrap().json_payload.clone())));

    let creds = Arc::new(InMemoryCredentialStore::new());
    let client = RouterClient::new(Arc::new(transport), creds.clone(), 1_000_000);
    let ledger = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
    let st_for_mac = router_state.clone();
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    )
    .with_gateway_mac_override(Arc::new(move |_| {
        Some(st_for_mac.lock().unwrap().active_mac.clone())
    }));
    let vm = MiFiViewModel::new(
        prefs.clone(),
        creds,
        client.clone(),
        ledger.clone(),
        MiFiViewModelOptions {
            route_monitor: monitor,
            background_sampling: BackgroundSamplingConfig::disabled(),
            now_provider: Arc::new(move || t0 + Duration::from_secs(60)),
            ..Default::default()
        },
    );

    vm.refresh_now().await;
    assert_eq!(
        vm.snapshot().and_then(|s| s.active_sim),
        Some(SimCardOption::Sim1)
    );
    let expected_3353_scope = format!("mac:{}", ZteCrypto::short_card_hash("5c:ff:a9:73:05:15"));
    assert_eq!(
        prefs.get_string(pref_keys::CACHED_DEVICE_SCOPE).as_deref(),
        Some(expected_3353_scope.as_str())
    );
    // Unauthenticated MU3353 MUST NOT show old MU3356's SIM1 (21.48/130), SIM2 (20.16/70), or eSIM (3.0/50)!
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim1)).used_bytes, 0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim1)).quota_gb, 0.0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).used_bytes, 0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).quota_gb, 0.0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).used_bytes, 0);
    assert_eq!(vm.total_traffic_used_gb(), 0.0);
    assert_eq!(vm.total_today_traffic_used_gb(), 0.0);

    // Step 3: User moves physical SIM1 (`89860111111111111111`) from old MU3356 into new MU3353 & unlocks MU3353
    //         (new MU3353's hardware counter is only 1 GiB, much smaller than old MU3356's 25 GiB!)
    router_state.lock().unwrap().json_payload = format!(
        r#"{{
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "CR_CNMU3353V1.0.0B12",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "CT",
          "simcard_active_slot_temp_web": "0",
          "usim_esim_type": "usim1_ct_cu_usim2",
          "sim_iccid": "89860111111111111111",
          "flux_monthly_rx_bytes": "{GIB}",
          "flux_monthly_tx_bytes": "0",
          "flux_monthly_time": "120"
        }}"#
    );
    vm.refresh_now().await;
    let inherited_sim1 = vm.traffic_summary(Some(SimCardOption::Sim1));
    assert!((inherited_sim1.used_gb - 21.48).abs() < 0.01);
    assert_eq!(inherited_sim1.quota_gb, 130.0);
    assert!(!inherited_sim1.has_possible_gap);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).used_bytes, 0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).quota_gb, 0.0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).used_bytes, 0);
    assert!((vm.total_traffic_used_gb() - 21.48).abs() < 0.01);

    // Consuming +1.50 GiB on MU3353 accumulates smoothly onto the inherited 21.48 GiB -> 22.98 GiB!
    router_state.lock().unwrap().json_payload = format!(
        r#"{{
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "CR_CNMU3353V1.0.0B12",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "CT",
          "simcard_active_slot_temp_web": "0",
          "usim_esim_type": "usim1_ct_cu_usim2",
          "sim_iccid": "89860111111111111111",
          "flux_monthly_rx_bytes": "{}",
          "flux_monthly_tx_bytes": "{}",
          "flux_monthly_time": "180"
        }}"#,
        2 * GIB,
        GIB / 2
    );
    vm.refresh_now().await;
    assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).used_gb - 22.98).abs() < 0.01);
    assert!((vm.total_today_traffic_used_gb() - 1.50).abs() < 0.01);
    assert!((vm.total_traffic_used_gb() - 22.98).abs() < 0.01);

    // Step 4: User switches Wi-Fi back to their OLD MU3356 (`mac: aa:bb:cc:11:22:33`, active SIM2):
    //         Old MU3356 keeps its remaining cards (`SIM2` 20.16/70 GB, `电信 eSIM` 3.00/50 GB), while its now-empty
    //         `SIM1` slot is unbound (`0.00 GB` / no quota) because physical SIM1 (`89860111111111111111`) was moved
    //         into `MU3353` — and `本月合计`/`今日合计` MUST NOT double-count the moved card!
    client.reset_session();
    {
        let mut st = router_state.lock().unwrap();
        st.active_mac = "aa:bb:cc:11:22:33".to_string();
        st.json_payload = format!(
            r#"{{
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "12",
              "sim_iccid": "89860222222222222222",
              "flux_monthly_rx_bytes": "{}",
              "flux_monthly_tx_bytes": "{}",
              "flux_monthly_time": "3660"
            }}"#,
            18 * GIB,
            2 * GIB
        );
    }
    vm.refresh_now().await;
    assert!((vm.traffic_summary(Some(SimCardOption::Sim2)).used_gb - 20.16).abs() < 0.01);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).quota_gb, 70.0);
    assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 3.0).abs() < 0.01);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).quota_gb, 50.0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim1)).used_bytes, 0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim1)).quota_gb, 0.0);
    assert!((vm.total_traffic_used_gb() - 23.16).abs() < 0.01);
    assert_eq!(vm.total_today_traffic_used_gb(), 0.0);

    // Step 4b: Moving physical SIM1 (`89860111111111111111`) BACK into old MU3356 immediately restores its
    //          22.98/130 GB ledger on MU3356 and unbinds it from MU3353!
    {
        let mut st = router_state.lock().unwrap();
        st.json_payload = format!(
            r#"{{
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "11",
              "sim_iccid": "89860111111111111111",
              "flux_monthly_rx_bytes": "{}",
              "flux_monthly_tx_bytes": "0",
              "flux_monthly_time": "300"
            }}"#,
            5 * GIB
        );
    }
    vm.refresh_now().await;
    assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).used_gb - 22.98).abs() < 0.01);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim1)).quota_gb, 130.0);
    assert!((vm.total_traffic_used_gb() - 46.14).abs() < 0.01);

    // Verify MU3353's SIM1 slot was automatically unbound when SIM1 moved back to MU3356
    ledger.set_active_device_scope(Some(&expected_3353_scope), false);
    assert_eq!(
        ledger
            .summary(
                Some(SimCardOption::Sim1),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
                t0 + Duration::from_secs(60),
            )
            .used_bytes,
        0
    );
    assert_eq!(
        ledger
            .summary(
                Some(SimCardOption::Sim1),
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                None,
                t0 + Duration::from_secs(60),
            )
            .quota_gb,
        0.0
    );
    let old_mu3356_scope = format!("mac:{}", ZteCrypto::short_card_hash("aa:bb:cc:11:22:33"));
    ledger.set_active_device_scope(Some(&old_mu3356_scope), true);

    // Step 4c: Self-healing persisted stale cross-device bindings on reload (upgrade from older build where
    //          both `mac:OLD` and `mac:NEW` still referenced the moved `iccid:*` in `deviceSlotToCardKey`)
    {
        let heal_prefs = Arc::new(InMemoryPreferencesStore::new());
        let moved_key = format!("iccid:{}", ZteCrypto::short_card_hash("89860111111111111111"));
        let stay_key = format!("iccid:{}", ZteCrypto::short_card_hash("89860222222222222222"));
        let ref_secs = mifibar_core::ledger::system_time_to_reference_seconds(t0);
        let stale_json = format!(
            r#"{{
              "lastObservedCardKey": "{stay_key}",
              "lastActiveSimRaw": "12",
              "slotToCardKey": {{ "11": "{moved_key}", "12": "{stay_key}" }},
              "deviceSlotToCardKey": {{
                "mac:OLD": {{ "11": "{moved_key}", "12": "{stay_key}" }},
                "mac:NEW": {{ "11": "{moved_key}" }}
              }},
              "deviceLastActiveSimRaw": {{ "mac:OLD": "12", "mac:NEW": "11" }},
              "deviceLastObservedCardKey": {{ "mac:OLD": "{stay_key}", "mac:NEW": "{moved_key}" }},
              "legacyOwnerDeviceScope": "mac:OLD",
              "records": {{
                "{moved_key}": {{
                  "cardKey": "{moved_key}",
                  "simOptionRaw": "11",
                  "usedBytes": {},
                  "storedCycleKey": 20261201,
                  "monthlyUsedBytes": {},
                  "storedMonthKey": 202612,
                  "dailyUsedBytes": {},
                  "storedDayKey": 20261218,
                  "lastRawBytes": {},
                  "quotaGB": 130.0,
                  "resetDay": 1,
                  "storedCycleStart": {ref_secs},
                  "pendingDropCount": 0,
                  "needsReanchor": false,
                  "lastDeviceScope": "mac:NEW"
                }},
                "{stay_key}": {{
                  "cardKey": "{stay_key}",
                  "simOptionRaw": "12",
                  "usedBytes": {},
                  "storedCycleKey": 20261201,
                  "monthlyUsedBytes": {},
                  "storedMonthKey": 202612,
                  "dailyUsedBytes": 0,
                  "storedDayKey": 20261218,
                  "lastRawBytes": {},
                  "quotaGB": 70.0,
                  "resetDay": 1,
                  "storedCycleStart": {ref_secs},
                  "pendingDropCount": 0,
                  "needsReanchor": false,
                  "lastDeviceScope": "mac:OLD"
                }}
              }}
            }}"#,
            23 * GIB,
            23 * GIB,
            GIB,
            2 * GIB,
            20 * GIB,
            20 * GIB,
            20 * GIB
        );
        heal_prefs.set_bytes("ledger", stale_json.as_bytes());
        let healed_ledger = TrafficLedgerStore::new(heal_prefs, "ledger", tz);
        healed_ledger.set_active_device_scope(Some("mac:OLD"), true);
        let old_sim1 = healed_ledger.summary(
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            None,
            t0,
        );
        let old_sim2 = healed_ledger.summary(
            Some(SimCardOption::Sim2),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            None,
            t0,
        );
        assert_eq!(old_sim1.used_bytes, 0);
        assert_eq!(old_sim1.quota_gb, 0.0);
        assert!((old_sim2.used_gb - 20.0).abs() < 0.01);
        assert_eq!(old_sim2.quota_gb, 70.0);
        assert!(
            (healed_ledger.total_current_month_used_gb(
                &SimCardOption::ALL_CASES,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                t0,
            ) - 20.0)
                .abs()
                < 0.01
        );
        assert_eq!(
            healed_ledger.total_today_used_gb(
                &SimCardOption::ALL_CASES,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                t0,
            ),
            0.0
        );

        healed_ledger.set_active_device_scope(Some("mac:NEW"), false);
        let new_sim1 = healed_ledger.summary(
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            None,
            t0,
        );
        assert!((new_sim1.used_gb - 23.0).abs() < 0.01);
        assert_eq!(new_sim1.quota_gb, 130.0);
        assert!(
            (healed_ledger.total_today_used_gb(
                &SimCardOption::ALL_CASES,
                SimSlotScheme::F50ProDualPhysicalAndEsim,
                t0,
            ) - 1.0)
                .abs()
                < 0.01
        );
    }

    // Step 5: Connecting a SECOND identical MU3356 unit (`mac: dd:ee:ff:44:55:66`) with a fresh SIM card (`4 GiB` device counter)
    //         keeps Unit 2 isolated from Unit 1's SIM2 & eSIM while importing Unit 2's initial 4 GiB counter!
    client.reset_session();
    {
        let mut st = router_state.lock().unwrap();
        st.active_mac = "dd:ee:ff:44:55:66".to_string();
        st.json_payload = format!(
            r#"{{
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "11",
              "sim_iccid": "89860999999999999999",
              "flux_monthly_rx_bytes": "{}",
              "flux_monthly_tx_bytes": "{}",
              "flux_monthly_time": "900"
            }}"#,
            3 * GIB,
            GIB
        );
    }
    vm.refresh_now().await;
    assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).used_gb - 4.0).abs() < 0.01);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).used_bytes, 0);
    assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).used_bytes, 0);
    assert!((vm.total_traffic_used_gb() - 4.0).abs() < 0.01);

    // Verify camelCase JSON parity for persisted multi-device state fields
    ledger.flush_if_needed(t0 + Duration::from_secs(3600));
    let raw_json: Value =
        serde_json::from_slice(&prefs.get_bytes("ledger").unwrap()).unwrap();
    assert!(raw_json.get("deviceSlotToCardKey").is_some());
    assert!(raw_json.get("deviceLastActiveSimRaw").is_some());
    assert!(raw_json.get("deviceLastObservedCardKey").is_some());
    let expected_legacy_owner =
        format!("mac:{}", ZteCrypto::short_card_hash("aa:bb:cc:11:22:33"));
    assert_eq!(
        raw_json["legacyOwnerDeviceScope"].as_str(),
        Some(expected_legacy_owner.as_str())
    );
}

// ============================================================================
// 58. MU3353 live-device regressions: non-zero psw_fail_num_str with login_lock_time=258,
//     standalone station_list/lan_station_list, {} web_http_enstr_set & "0041" UTF-16 hex SMS
// ============================================================================
#[tokio::test]
async fn t58_mu3353_live_device_regressions_cooldown_standalone_stations_and_hex_sms() {
    let pkcs1_pem = "-----BEGIN RSA PUBLIC KEY-----\nMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMpp\nFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM\n/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOv\nyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7\nKyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQ\nHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB\n-----END RSA PUBLIC KEY-----";
    let rsa_n_hex = "e703784b565f564db78e6989e06324e76733e3950457749dec9eef6641244c29f8c40c2c38ca691728a099af2bb4cdcebc4190f0434015a18f99ede8007d9ee6daf6ce5b82e4a1627179dd5d7f5bc5908b6eea0926b28cfc7bc88cfdbc0327b51bd83fa25513ee1f7208883ba4b1911f116515ad4f10c529dc3d51876023edc71363b0afa5e3afcaa7da4f1ef5d88ba67b363cc5d2c53dac89be75babfcf716b6e353e7244dd5dad45cbf820147ded2a710c711423c3fb2b2366621f1ad2d9683ddafed8b14af1d390dc8720dec98b5f94507b91ea63253b49e5bc558a5581e7bf699aec3534501d5967ae14bc5a4569c6f459fb8e35f6f38171e5ab32db3503";
    let rsa_d_hex = "8914860774394ce5b9c0539a2000b4e55586a36de0dfd5def789e3cae0dcc0553ed42dd955ab236b3d81e098e2e2210f5d60a1fdf0188b490d78ecb332dd2984bc3b5ac3db5c5b502662fb6cc5833b15b91bd1f2e2039d19d859fa95ad40ec37ba65692ea4c1d1b9bfd9ad5a713178776b66a78d8cba4f8a7025f2af6217642e9c901da14a4a5afc18c1d105de9028c895eb1e506061160d3c6f7b9fab4563c78a3b10c4b5968123490dec28ae806ded23eaf38b0c4886f8d6f5e69c22a7b0469ab000b3dbffdaaf9452ec4e83b5b59148c02c076657e7e9560a01fda433dad9d5ee28b2076afd52eb6fc4f9e417dbcff1220b9a893334f25bb21226027791";

    struct LiveQuirkState {
        active_zsidn: Option<String>,
        server_aes_key: Option<Vec<u8>>,
        rem_attempts: String,
        lock_time_sec: String,
    }

    struct LiveQuirkTransport {
        state: Arc<Mutex<LiveQuirkState>>,
        pub_pem: String,
        n_hex: String,
        d_hex: String,
        sticker_tok: String,
    }

    #[async_trait]
    impl RouterHttpTransport for LiveQuirkTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query().to_string();
            let cookie = request
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.clone())
                .unwrap_or_default();
            let is_authed = {
                let st = self.state.lock().unwrap();
                st.active_zsidn
                    .as_deref()
                    .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
            };

            if request.method == "POST" {
                let body = request
                    .body
                    .as_deref()
                    .and_then(|b| std::str::from_utf8(b).ok())
                    .unwrap_or("")
                    .to_string();
                let pairs = parse_form_pairs(&body);
                let pwd_field_key = ["pass", "word"].concat();

                if pairs.get("goformId").map(String::as_str) == Some("LOGIN") {
                    let expected_digest =
                        ZteCrypto::login_password_digest(&self.sticker_tok, "LD_QUIRK");
                    if pairs.get(&pwd_field_key).map(String::as_str)
                        == Some(expected_digest.as_str())
                    {
                        let tok = format!("SID_Q_{}", uuid::Uuid::new_v4());
                        {
                            let mut st = self.state.lock().unwrap();
                            st.active_zsidn = Some(tok.clone());
                            st.rem_attempts = "5".to_string();
                            st.lock_time_sec = "299".to_string();
                        }
                        return Ok(RouterHttpResponse {
                            status_code: 200,
                            headers: vec![(
                                "Set-Cookie".to_string(),
                                format!("zsidn={tok}; path=/; HttpOnly"),
                            )],
                            body: br#"{"result":"0"}"#.to_vec(),
                        });
                    }
                    {
                        let mut st = self.state.lock().unwrap();
                        st.rem_attempts = "4".to_string();
                        st.lock_time_sec = "300".to_string();
                    }
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"3"}"#));
                }

                if pairs.get("goformId").map(String::as_str) == Some("web_http_enstr_set") {
                    let Some(enstr) = pairs.get("web_enstr") else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let Some(hex_str) =
                        test_rsa_decrypt_pkcs1_base64(enstr, &self.n_hex, &self.d_hex)
                    else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    let Some(raw_bytes) = hex_to_bytes(&hex_str).filter(|_| is_authed && hex_str.len() == 64) else {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    };
                    self.state.lock().unwrap().server_aes_key = Some(raw_bytes);
                    // Live `he()` in `service.js` accepts `{}` / non-error JSON 200 OK
                    return Ok(RouterHttpResponse::ok_json("{}"));
                }
                return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
            }

            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_QUIRK"}"#));
            }
            if q.contains("cmd=RD") {
                return Ok(RouterHttpResponse::ok_json(if is_authed {
                    r#"{"RD":"RD_QUIRK"}"#
                } else {
                    r#"{"RD":""}"#
                }));
            }
            if q.contains("cmd=web_crt_get") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(r#"{"web_crt_get":""}"#));
                }
                let obj = serde_json::json!({
                    "result": self.pub_pem,
                    "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                    "cr_version": "CR_CNMU3353V1.0.0B12"
                });
                return Ok(RouterHttpResponse::ok_json(obj.to_string()));
            }
            if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                let (rem, lt) = {
                    let st = self.state.lock().unwrap();
                    (st.rem_attempts.clone(), st.lock_time_sec.clone())
                };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"psw_fail_num_str":"{rem}","login_lock_time":"{lt}"}}"#
                )));
            }
            if q.contains("loginfo") {
                let (rem, lt) = {
                    let st = self.state.lock().unwrap();
                    (st.rem_attempts.clone(), st.lock_time_sec.clone())
                };
                let cr = if is_authed { "CR_CNMU3353V1.0.0B12" } else { "" };
                let log = if is_authed { "ok" } else { "" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}","loginfo":"{log}","login_lock_time":"{lt}","psw_fail_num_str":"{rem}"}}"#
                )));
            }
            if q == "isTest=false&cmd=station_list" {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(r#"{"station_list":""}"#));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"station_list":[{"mac_addr":"9e:3f:42:50:c5:47","hostname":"MacBook-Pro","ip_addr":"192.168.0.23","ssid_index":"2"}]}"#,
                ));
            }
            if q == "isTest=false&cmd=lan_station_list" {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(r#"{"lan_station_list":""}"#));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"lan_station_list":[{"mac_addr":"aa:bb:cc:dd:ee:02","hostname":"USB-Client","ip_addr":"192.168.0.55"}]}"#,
                ));
            }
            if q.contains("cmd=hostNameList") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(r#"{"devices":[]}"#));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"devices":[{"mac":"9e:3f:42:50:c5:47","hostname":"我的电脑"}]}"#,
                ));
            }
            if q.contains("cmd=queryDeviceAccessControlList") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json("{}"));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#,
                ));
            }
            if q.contains("cmd=sms_capacity_info") {
                if !is_authed {
                    return Ok(RouterHttpResponse::ok_json(
                        r#"{"sms_nv_total":"100","sms_sim_total":"40","sms_nv_rev_total":"0","sms_nv_send_total":"0","sms_nv_draftbox_total":"0","sms_sim_rev_total":"0","sms_sim_send_total":"0","sms_sim_draftbox_total":"0"}"#,
                    ));
                }
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"sms_nv_total":"100","sms_sim_total":"40","sms_nv_rev_total":"1","sms_nv_send_total":"0","sms_nv_draftbox_total":"0","sms_sim_rev_total":"1","sms_sim_send_total":"0","sms_sim_draftbox_total":"0"}"#,
                ));
            }
            if q.contains("cmd=sms_data_total") {
                let key_opt = self.state.lock().unwrap().server_aes_key.clone();
                let Some(key) = key_opt.filter(|_| is_authed) else {
                    return Ok(RouterHttpResponse::ok_json(r#"{"sms_data_total":""}"#));
                };
                if q.contains("mem_store=0") {
                    let enc_sim_num = ZteCrypto::aes256_gcm_red_encrypt("10001", &key, None).unwrap();
                    let enc_sim_body = ZteCrypto::aes256_gcm_red_encrypt(
                        &SmsComposerHelper::encode_unicode_hex("SIM历史短信"),
                        &key,
                        None,
                    )
                    .unwrap();
                    return Ok(RouterHttpResponse::ok_json(format!(
                        r#"{{"messages":[{{"id":"2","number":"{enc_sim_num}","content":"{enc_sim_body}","date":"26,12,17,12,00,00,+32","tag":"0","received_all_concat_sms":"1"}}]}}"#
                    )));
                }
                let enc_nv_num = ZteCrypto::aes256_gcm_red_encrypt("10000", &key, None).unwrap();
                let enc_nv_body = ZteCrypto::aes256_gcm_red_encrypt("5427", &key, None).unwrap();
                let enc_alpha_body = ZteCrypto::aes256_gcm_red_encrypt("0041", &key, None).unwrap();
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"messages":[{{"id":"9","number":"{enc_nv_num}","content":"{enc_nv_body}","date":"26,12,18,17,35,00,+32","tag":"1","received_all_concat_sms":"1"}},{{"id":"8","number":"CMCC","content":"{enc_alpha_body}","date":"26,12,18,17,30,00,+32","tag":"0","received_all_concat_sms":"1"}}]}}"#
                )));
            }

            if is_authed {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{
                      "model_name": "MU3353",
                      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                      "cr_version": "CR_CNMU3353V1.0.0B12",
                      "hardware_version": "MU3353HW1.0",
                      "network_type": "SA",
                      "ppp_status": "ipv4_ipv6_connected",
                      "mc_modem_main_state": "modem_init_complete",
                      "network_signalbar": "4",
                      "network_provider_fullname": "CT",
                      "simcard_active_slot_temp_web": "0",
                      "usim_esim_type": "usim1_ct_cu_usim2",
                      "sim_iccid": "89860324991234567890",
                      "ThermSensorTemp_0": "45",
                      "flux_monthly_rx_bytes": "1073741824",
                      "flux_monthly_tx_bytes": "536870912",
                      "flux_monthly_time": "3600",
                      "sms_unread_num": "0",
                      "sms_dev_unread_num": "1",
                      "sms_sim_unread_num": "0",
                      "Z5g_rsrp": "-96",
                      "Z5g_rsrq": "-16",
                      "Z5g_SINR": "-4",
                      "network_Z5g_CELLINFO_band": "n1",
                      "ppp_qci": "9",
                      "ppp_5g_dl_qam": "QPSK",
                      "ppp_5g_ul_qam": "64QAM",
                      "user_ip_addr": "192.168.0.23",
                      "station_list": ""
                    }"#,
                ));
            }
            Ok(RouterHttpResponse::ok_json(
                r#"{
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "cr_version": "",
                  "network_type": "SA",
                  "ppp_status": "ipv4_ipv6_connected",
                  "mc_modem_main_state": "modem_init_complete",
                  "network_signalbar": "4",
                  "network_provider_fullname": "CT",
                  "simcard_active_slot_temp_web": "0",
                  "usim_esim_type": "usim1_ct_cu_usim2",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": "",
                  "sms_unread_num": "0",
                  "Z5g_rsrp": "-96",
                  "station_list": ""
                }"#,
            ))
        }

        fn reset_cookies(&self) {
            let mut st = self.state.lock().unwrap();
            st.active_zsidn = None;
            st.server_aes_key = None;
        }
    }

    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 12, 18, 17, 30, 0).unwrap();
    let clock_now = Arc::new(Mutex::new(t0));
    let clock_for_client = clock_now.clone();
    let clock_for_vm = clock_now.clone();

    let quirk_state = Arc::new(Mutex::new(LiveQuirkState {
        active_zsidn: None,
        server_aes_key: None,
        rem_attempts: "5".to_string(),
        lock_time_sec: "258".to_string(),
    }));
    let sticker_tok = mock_input("sticker_ok_3353");
    let old_bad_tok = mock_input("old_wrong_3356");
    let transport = Arc::new(LiveQuirkTransport {
        state: quirk_state.clone(),
        pub_pem: pkcs1_pem.to_string(),
        n_hex: rsa_n_hex.to_string(),
        d_hex: rsa_d_hex.to_string(),
        sticker_tok: sticker_tok.clone(),
    });
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        old_bad_tok.as_str(),
    )]));
    let client = RouterClient::new(transport, creds.clone(), 1_000_000)
        .with_now_provider(move || *clock_for_client.lock().unwrap());
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let ledger = TrafficLedgerStore::new(prefs.clone(), "ledger.quirk", tz);
    let local_id = LocalNetworkIdentity {
        ipv4_addresses: ["192.168.0.23".to_string()].into_iter().collect(),
        mac_addresses_lower: ["9e:3f:42:50:c5:47".to_string()].into_iter().collect(),
    };
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    )
    .with_local_identity_override(Arc::new(move || local_id.clone()))
    .with_gateway_mac_override(Arc::new(|_| Some("5c:ff:a9:73:05:15".to_string())));

    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client.clone(),
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            background_sampling: BackgroundSamplingConfig::disabled(),
            now_provider: Arc::new(move || *clock_for_vm.lock().unwrap()),
            ..Default::default()
        },
    );
    vm.popover_did_open();

    // 1. Stale old-router password fails once (`rem_attempts = 4`, `lock_time_sec = 300`):
    //    MUST report BadPassword ("密码错误"), NOT false "保护冷却"!
    vm.refresh_now().await;
    let err1 = vm
        .snapshot()
        .and_then(|s| s.read_auth_error_message)
        .unwrap_or_default();
    assert!(!err1.contains("保护冷却"));
    assert!(err1.contains("密码错误"));

    // 2. Saving right password while `lock_time_sec == 300` & `rem_attempts == 4` succeeds immediately
    //    and populates standalone `station_list`+`lan_station_list` devices + `"0041"` -> `"A"` & SIM SMS!
    assert!(
        vm.save_and_test_connection("192.168.0.1", Some(&sticker_tok))
            .await
    );
    let snap2 = vm.snapshot().unwrap();
    assert!(snap2.read_auth_error_message.is_none());
    assert_eq!(snap2.cpu_temp_c, Some(45));
    assert_eq!(snap2.unread_sms_count, 1);
    let devs = vm.online_devices();
    assert_eq!(devs.len(), 2);
    assert_eq!(devs[0].name, "我的电脑");
    assert!(devs[0].is_self);
    assert_eq!(devs[1].name, "USB-Client");
    let sms = vm.sms_items();
    assert_eq!(sms.len(), 3);
    assert_eq!(sms[0].body, "吧");
    assert_eq!(sms[1].number, "CMCC");
    assert_eq!(sms[1].body, "A");
    assert_eq!(sms[2].body, "SIM历史短信");

    // 3. Browser Web UI kicks `active_zsidn` while `login_lock_time == "258"` and `psw_fail_num_str == "5"`:
    //    re-authenticates seamlessly without false "保护冷却"
    {
        let mut st = quirk_state.lock().unwrap();
        st.active_zsidn = None;
        st.server_aes_key = None;
        st.lock_time_sec = "258".to_string();
        st.rem_attempts = "5".to_string();
    }
    vm.refresh_now().await;
    let snap3 = vm.snapshot().unwrap();
    assert!(snap3.read_auth_error_message.is_none());
    assert_eq!(snap3.cpu_temp_c, Some(45));
    assert_eq!(vm.online_devices().len(), 2);

    // 4. Genuine 5-strike lockout (`psw_fail_num_str == "0"`, `login_lock_time == "120"`) DOES latch "保护冷却",
    //    ticks down remaining seconds, and automatically expires on ordinary poll without re-entering password!
    {
        let mut st = quirk_state.lock().unwrap();
        st.active_zsidn = None;
        st.server_aes_key = None;
        st.rem_attempts = "0".to_string();
        st.lock_time_sec = "120".to_string();
    }
    vm.refresh_now().await;
    assert!(
        vm.snapshot()
            .and_then(|s| s.read_auth_error_message)
            .is_some_and(|m| m.contains("保护冷却"))
    );

    {
        let mut st = quirk_state.lock().unwrap();
        st.rem_attempts = "5".to_string();
        st.lock_time_sec = "-1".to_string();
    }
    *clock_now.lock().unwrap() = t0 + Duration::from_secs(60);
    let still_cooling = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(
        still_cooling
            .snapshot
            .read_auth_error_message
            .is_some_and(|m| m.contains("60"))
    );

    *clock_now.lock().unwrap() = t0 + Duration::from_secs(125);
    let auto_unlocked = client.fetch_overview("192.168.0.1", true).await.unwrap();
    assert!(auto_unlocked.snapshot.read_auth_error_message.is_none());
    assert_eq!(auto_unlocked.snapshot.cpu_temp_c, Some(45));
    vm.popover_did_close();
}

// ============================================================================
// 59. MU3353 write fixes: EDIT_HOSTNAME preserves station_list MAC casing,
//     exact-case hostNameList precedence, single-line/escaped/raw-LF SPKI PEM,
//     session-reuse cr_version refresh & zero plaintext SEND_SMS fallback
// ============================================================================
#[tokio::test]
async fn t59_mu3353_rename_case_preservation_and_red_encrypt_sms_hardening() {
    let spki_pem_multiline = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk\n52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e\n5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGR\nHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89x\na241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smL\nX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1\nAwIDAQAB\n-----END PUBLIC KEY-----";
    let spki_pem_single_line = spki_pem_multiline.replace('\n', "");
    let spki_pem_escaped_nl = spki_pem_multiline.replace('\n', "\\n");
    let spki_bare_b64 = spki_pem_single_line
        .trim_start_matches("-----BEGIN PUBLIC KEY-----")
        .trim_end_matches("-----END PUBLIC KEY-----")
        .to_string();
    let spki_der = base64::engine::general_purpose::STANDARD
        .decode(&spki_bare_b64)
        .unwrap();
    let mut spki_hex = String::with_capacity(spki_der.len() * 2);
    for b in &spki_der {
        use std::fmt::Write;
        let _ = write!(&mut spki_hex, "{b:02x}");
    }

    let sample_secret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    for variant in [
        spki_pem_multiline,
        spki_pem_single_line.as_str(),
        spki_pem_escaped_nl.as_str(),
        spki_bare_b64.as_str(),
        spki_hex.as_str(),
    ] {
        let ct = ZteCrypto::rsa_encrypt_pkcs1_base64(sample_secret, variant).unwrap();
        assert!(!ct.is_empty());
    }

    struct WriteFixState {
        active_zsidn: Option<String>,
        crt_mode: String,
        omit_cr_on_loginfo: bool,
        fail_next_send_sms: bool,
        host_entries: Vec<(String, String)>,
        last_rename_mac: Option<String>,
        send_sms_bodies: Vec<String>,
        web_enstr_count: usize,
    }
    struct WriteFixTransport {
        state: Arc<Mutex<WriteFixState>>,
        spki_multiline: String,
        spki_single: String,
    }
    fn decode_form_val(raw: &str) -> String {
        let bytes = raw.as_bytes();
        let mut out = Vec::with_capacity(bytes.len());
        let mut i = 0usize;
        while i < bytes.len() {
            if bytes[i] == b'%' && i + 2 < bytes.len() {
                if let Ok(h) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                    if let Ok(v) = u8::from_str_radix(h, 16) {
                        out.push(v);
                        i += 3;
                        continue;
                    }
                }
            }
            out.push(if bytes[i] == b'+' { b' ' } else { bytes[i] });
            i += 1;
        }
        String::from_utf8_lossy(&out).into_owned()
    }
    #[async_trait]
    impl RouterHttpTransport for WriteFixTransport {
        async fn send(
            &self,
            request: RouterHttpRequest,
            _is_write: bool,
        ) -> Result<RouterHttpResponse, RouterTransportError> {
            let q = request.query().to_string();
            let cookie = request
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.clone())
                .unwrap_or_default();
            let is_authed = {
                let st = self.state.lock().unwrap();
                st.active_zsidn
                    .as_deref()
                    .is_some_and(|tok| cookie.contains(&format!("zsidn={tok}")))
            };

            if request.method == "POST" {
                let body = request
                    .body
                    .as_deref()
                    .and_then(|b| std::str::from_utf8(b).ok())
                    .unwrap_or("")
                    .to_string();
                let mut pairs = std::collections::HashMap::new();
                for kv in body.split('&') {
                    if let Some((k, v)) = kv.split_once('=') {
                        pairs.insert(decode_form_val(k), decode_form_val(v));
                    }
                }
                if pairs.get("goformId").map(String::as_str) == Some("LOGIN") {
                    let tok = "SID_WF_WIN_1".to_string();
                    self.state.lock().unwrap().active_zsidn = Some(tok.clone());
                    return Ok(RouterHttpResponse {
                        status_code: 200,
                        headers: vec![("Set-Cookie".to_string(), format!("zsidn={tok}; HttpOnly"))],
                        body: br#"{"result":"0"}"#.to_vec(),
                    });
                }
                let expected_ad = ZteCrypto::write_ad_signature(
                    "BD_CNMU3353V1.0.0B12",
                    "CR_CNMU3353V1.0.0B12",
                    "RD_WF_3353",
                );
                if !is_authed || pairs.get("AD").map(String::as_str) != Some(expected_ad.as_str()) {
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                }
                if pairs.get("goformId").map(String::as_str) == Some("EDIT_HOSTNAME") {
                    let mac = pairs.get("mac").cloned().unwrap_or_default();
                    let host = pairs.get("hostname").cloned().unwrap_or_default();
                    let mut st = self.state.lock().unwrap();
                    st.last_rename_mac = Some(mac.clone());
                    if let Some(slot) = st.host_entries.iter_mut().find(|(m, _)| *m == mac) {
                        slot.1 = host;
                    } else {
                        st.host_entries.push((mac, host));
                    }
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                }
                if pairs.get("goformId").map(String::as_str) == Some("web_http_enstr_set") {
                    if pairs
                        .get("web_enstr")
                        .is_some_and(|s| !s.is_empty())
                    {
                        self.state.lock().unwrap().web_enstr_count += 1;
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"success"}"#));
                    }
                    return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                }
                if pairs.get("goformId").map(String::as_str) == Some("SEND_SMS") {
                    let should_fail = {
                        let mut st = self.state.lock().unwrap();
                        st.send_sms_bodies.push(body.clone());
                        if st.fail_next_send_sms {
                            st.fail_next_send_sms = false;
                            true
                        } else {
                            false
                        }
                    };
                    if should_fail {
                        return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
                    }
                    // Plaintext phone / UTF-16 hex must NEVER appear on wire for MU3353
                    let num = pairs.get("Number").map(String::as_str).unwrap_or("");
                    let msg = pairs.get("MessageBody").map(String::as_str).unwrap_or("");
                    let ok = num != "18066084615" && msg != "4F60597D" && !num.is_empty() && !msg.is_empty();
                    return Ok(RouterHttpResponse::ok_json(if ok {
                        r#"{"result":"success"}"#
                    } else {
                        r#"{"result":"failure"}"#
                    }));
                }
                return Ok(RouterHttpResponse::ok_json(r#"{"result":"failure"}"#));
            }

            if q.contains("cmd=LD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"LD":"LD_WF"}"#));
            }
            if q.contains("cmd=RD") {
                return Ok(RouterHttpResponse::ok_json(r#"{"RD":"RD_WF_3353"}"#));
            }
            if q.contains("cmd=sms_cmd_status_info") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"sms_cmd_status_result":"3"}"#,
                ));
            }
            if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#,
                ));
            }
            if q.contains("cmd=web_crt_get") {
                let mode = self.state.lock().unwrap().crt_mode.clone();
                if mode == "empty" {
                    return Ok(RouterHttpResponse::ok_json(r#"{"web_crt_get":""}"#));
                }
                if mode == "web_crt_get_key" {
                    return Ok(RouterHttpResponse::ok_json(format!(
                        r#"{{"web_crt_get":"{}"}}"#,
                        self.spki_single
                    )));
                }
                let raw_lf_json = format!(
                    "{{\"result\":\"{}\",\"wa_inner_version\":\"BD_CNMU3353V1.0.0B12\",\"cr_version\":\"CR_CNMU3353V1.0.0B12\"}}",
                    self.spki_multiline
                );
                return Ok(RouterHttpResponse::ok_json(raw_lf_json));
            }
            if q.contains("loginfo") {
                let omit_cr = self.state.lock().unwrap().omit_cr_on_loginfo;
                let cr = if is_authed && !omit_cr {
                    "CR_CNMU3353V1.0.0B12"
                } else {
                    ""
                };
                let log = if is_authed { "ok" } else { "" };
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"{cr}","loginfo":"{log}","login_lock_time":"-1","psw_fail_num_str":"5"}}"#
                )));
            }
            if q == "isTest=false&cmd=station_list" {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"station_list":[{"mac_addr":"9E:3F:42:50:C5:47","hostname":"MacBook-Pro","ip_addr":"192.168.0.23","ssid_index":"2"}]}"#,
                ));
            }
            if q == "isTest=false&cmd=lan_station_list" {
                return Ok(RouterHttpResponse::ok_json(r#"{"lan_station_list":[]}"#));
            }
            if q.contains("cmd=hostNameList") {
                let entries: Vec<String> = self
                    .state
                    .lock()
                    .unwrap()
                    .host_entries
                    .iter()
                    .map(|(m, h)| format!(r#"{{"mac":"{m}","hostname":"{h}"}}"#))
                    .collect();
                return Ok(RouterHttpResponse::ok_json(format!(
                    r#"{{"devices":[{}]}}"#,
                    entries.join(",")
                )));
            }
            if q.contains("cmd=queryDeviceAccessControlList") {
                return Ok(RouterHttpResponse::ok_json(
                    r#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#,
                ));
            }
            Ok(RouterHttpResponse::ok_json(
                r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50","station_list":""}"#,
            ))
        }

        fn reset_cookies(&self) {
            self.state.lock().unwrap().active_zsidn = None;
        }
    }

    let state = Arc::new(Mutex::new(WriteFixState {
        active_zsidn: None,
        crt_mode: "raw_lf_result".to_string(),
        omit_cr_on_loginfo: false,
        fail_next_send_sms: false,
        host_entries: vec![
            ("9E:3F:42:50:C5:47".to_string(), "大写匹配名".to_string()),
            ("9e:3f:42:50:c5:47".to_string(), "旧小写残留名".to_string()),
        ],
        last_rename_mac: None,
        send_sms_bodies: Vec::new(),
        web_enstr_count: 0,
    }));
    let transport = Arc::new(WriteFixTransport {
        state: state.clone(),
        spki_multiline: spki_pem_multiline.to_string(),
        spki_single: spki_pem_single_line.clone(),
    });
    let tok = mock_input("admin_wf_ok");
    let creds = Arc::new(InMemoryCredentialStore::with_initial([(
        "192.168.0.1",
        tok.as_str(),
    )]));
    let tz = CivilTimeZone::utc_plus_hours(8);
    let client = RouterClient::new(transport, creds.clone(), 1_000_000);
    let prefs = Arc::new(InMemoryPreferencesStore::new());
    let ledger = TrafficLedgerStore::new(prefs.clone(), "ledger.wf", tz);
    let local_id = LocalNetworkIdentity {
        ipv4_addresses: ["192.168.0.23".to_string()].into_iter().collect(),
        mac_addresses_lower: ["9e:3f:42:50:c5:47".to_string()].into_iter().collect(),
    };
    let monitor = GatewayRouteMonitor::new(
        Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
        Some(Arc::new(|ip| ip == "192.168.0.1")),
    )
    .with_local_identity_override(Arc::new(move || local_id.clone()))
    .with_gateway_mac_override(Arc::new(|_| Some("5c:ff:a9:73:05:99".to_string())));
    let vm = MiFiViewModel::new(
        prefs,
        creds,
        client.clone(),
        ledger,
        MiFiViewModelOptions {
            route_monitor: monitor,
            background_sampling: BackgroundSamplingConfig::disabled(),
            ..Default::default()
        },
    );
    vm.popover_did_open();
    vm.set_selected_tab(MainTab::Devices);
    vm.refresh_now().await;

    // 1. Exact-case `hostNameList` match wins over trailing stale lowercase entry
    let dev = vm.online_devices().first().cloned().unwrap();
    assert_eq!(dev.wire_mac, "9e:3f:42:50:c5:47");
    assert_eq!(dev.raw_wire_mac, "9E:3F:42:50:C5:47");
    assert_eq!(dev.name, "大写匹配名");

    // 2. Rename submits preserved uppercase MAC (`9E:3F:42:50:C5:47`) so Web UI matches case-sensitively
    assert!(vm.rename_device(&dev, "书房 Mac").await);
    assert_eq!(
        state.lock().unwrap().last_rename_mac.as_deref(),
        Some("9E:3F:42:50:C5:47")
    );
    assert_eq!(vm.online_devices()[0].name, "书房 Mac");
    vm.popover_did_close();

    // 3. `send_sms` succeeds with raw-LF `web_crt_get` JSON AND session-reuse `loginfo` omitting `cr_version`
    state.lock().unwrap().omit_cr_on_loginfo = true;
    client
        .send_sms(
            "192.168.0.1",
            "18066084615",
            "你好",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    assert!(state.lock().unwrap().web_enstr_count >= 1);

    // 4. Server rejection evicts key without auto-retrying POST; next manual send re-negotiates via `web_crt_get` key
    let sms_before_fail = state.lock().unwrap().send_sms_bodies.len();
    let enstr_before_fail = state.lock().unwrap().web_enstr_count;
    {
        let mut st = state.lock().unwrap();
        st.fail_next_send_sms = true;
        st.crt_mode = "web_crt_get_key".to_string();
    }
    let fail_err = client
        .send_sms(
            "192.168.0.1",
            "18066084615",
            "测试1",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap_err();
    assert!(matches!(fail_err, RouterClientError::WriteRejected(_)));
    assert_eq!(state.lock().unwrap().send_sms_bodies.len(), sms_before_fail + 1);

    client
        .send_sms(
            "192.168.0.1",
            "18066084615",
            "测试2",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap();
    assert_eq!(state.lock().unwrap().web_enstr_count, enstr_before_fail + 1);

    // 5. Empty `web_crt_get` on MU3353 MUST fail explicitly and NEVER fall back to plaintext `SEND_SMS`
    client.reset_session();
    state.lock().unwrap().crt_mode = "empty".to_string();
    let count_before_blocked = state.lock().unwrap().send_sms_bodies.len();
    let blocked_err = client
        .send_sms(
            "192.168.0.1",
            "18066084615",
            "禁止明文",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .unwrap_err();
    match blocked_err {
        RouterClientError::WriteRejected(msg) => assert!(msg.contains("短信加密通道协商失败")),
        other => panic!("expected WriteRejected, got {other:?}"),
    }
    assert_eq!(state.lock().unwrap().send_sms_bodies.len(), count_before_blocked);
}

#[test]
fn t60_mu3353_carrier_code_normalization_and_idle_qam_zero_guard() {
    let cases = [
        ("CT", "中国电信"),
        ("ct", "中国电信"),
        ("CHN-CT", "中国电信"),
        ("CMCC", "中国移动"),
        ("CUCC", "中国联通"),
        ("CBN", "中国广电"),
        ("SoftBank", "SoftBank"),
        ("", "未注册运营商"),
    ];
    for (raw, expected) in cases {
        let json = format!(
            r#"{{
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "SA",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "{raw}",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu",
              "Z5g_rsrp": "-105",
              "Z5g_SINR": "-5",
              "Z5g_rsrq": "-17",
              "network_Z5g_CELLINFO_band": "1",
              "ppp_qci": "9",
              "ppp_5g_dl_qam": "0",
              "ppp_5g_ul_qam": "0"
            }}"#
        );
        let parsed = TelemetryParser::parse_overview(json.as_bytes(), None).unwrap();
        assert_eq!(parsed.snapshot.carrier_name, expected);
        assert_eq!(parsed.snapshot.modulation_summary, "调制 —");
        assert_eq!(parsed.snapshot.compact_modulation_text, None);
    }

    // Verify `MU3353_CMD_LIST` stays within GoAhead 680B budget and parses 5G SA/NSA `bandwidth` / `nr5g_nsa_bandwidth`
    assert!(TelemetryParser::MU3353_CMD_LIST.len() <= 680);
    let mu3353_fields: HashSet<&str> = TelemetryParser::MU3353_CMD_LIST.split(',').collect();
    assert!(mu3353_fields.contains("bandwidth"));
    assert!(mu3353_fields.contains("nr5g_nsa_bandwidth"));

    let bw_cases = [
        ("SA", "40", "", "N1 · 40MHz"),
        ("SA", "40MHz", "", "N1 · 40MHz"),
        ("SA", "100 MHz", "", "N1 · 100MHz"),
        ("SA", "40000", "", "N1 · 40MHz"),
        ("SA", "0", "", "N1"),
        ("ENDC", "20", "100MHz", "B3+N1 · 100MHz"),
    ];
    for (net_type, bw, nsa_bw, expected_band) in bw_cases {
        let json = format!(
            r#"{{
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "{net_type}",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "CT",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu",
              "Z5g_rsrp": "-97",
              "Z5g_SINR": "-4",
              "Z5g_rsrq": "-17",
              "network_Z5g_CELLINFO_band": "1",
              "wan_active_band": "LTE BAND 3",
              "bandwidth": "{bw}",
              "nr5g_nsa_bandwidth": "{nsa_bw}",
              "ppp_qci": "9"
            }}"#
        );
        let parsed = TelemetryParser::parse_overview(json.as_bytes(), None).unwrap();
        assert_eq!(parsed.snapshot.band_summary, expected_band);
        assert_eq!(parsed.snapshot.qci_label.as_deref(), Some("QCI 9"));
    }
}

// ============================================================================
// 61. S3 + S5 + M6 + Low#2: Upgrade-safe init scope, ARP sticky retention &
//     model->mac upgrade, cross-device delayed ICCID & MU3353 offline preconfig
// ============================================================================
#[tokio::test]
async fn t61_ledger_upgrade_init_safe_scope_retention_model_to_mac_cross_device_delay_and_preconfig() {
    let tz = CivilTimeZone::utc_plus_hours(8);
    let t0 = tz.make_time(2026, 12, 18, 12, 0, 0).unwrap();
    const GIB: u64 = 1_073_741_824;

    fn make_v117_upgrade_fixtures(
        tz: CivilTimeZone,
        t0: SystemTime,
    ) -> (Arc<InMemoryPreferencesStore>, TrafficLedgerStore) {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let seed_ledger = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
        seed_ledger.save_quota(
            SimCardOption::Sim1,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            130.0,
            1,
            t0,
        );
        seed_ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860111111111111111",
            "modem_init_complete",
            false,
            Some(21 * GIB),
            Some(0),
            Some(1000),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            t0,
        );
        seed_ledger.save_quota(
            SimCardOption::Sim2,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            70.0,
            1,
            t0,
        );
        seed_ledger.ingest_reading(
            Some(SimCardOption::Sim2),
            "89860222222222222222",
            "modem_init_complete",
            false,
            Some(20 * GIB),
            Some(0),
            Some(1000),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            t0,
        );
        seed_ledger.calibrate_usage(
            SimCardOption::Sim2,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            20.0,
            Some(20 * GIB),
            true,
            t0,
        );
        seed_ledger.save_quota(
            SimCardOption::EsimCT,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            50.0,
            1,
            t0,
        );
        seed_ledger.calibrate_usage(
            SimCardOption::EsimCT,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            3.0,
            Some(3 * GIB),
            true,
            t0,
        );
        seed_ledger.flush_if_needed(t0);

        let mut cached_snap = TelemetryParser::parse_overview(
            br#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222"}"#,
            None,
        )
        .unwrap()
        .snapshot;
        cached_snap.read_auth_error_message = Some("stale transient error".to_string());
        prefs.set_string(pref_keys::GATEWAY_IP, "192.168.0.1");
        prefs.set_string(pref_keys::CACHED_SNAPSHOT_IP, "192.168.0.1");
        prefs.set_bytes(
            pref_keys::CACHED_SNAPSHOT,
            &serde_json::to_vec(&cached_snap).unwrap(),
        );
        prefs.remove(pref_keys::CACHED_DEVICE_SCOPE);
        let ledger = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
        (prefs, ledger)
    }

    // S3-A: Offline upgrade launch (ARP None) clears stale readAuthErrorMessage & keeps active_device_scope=None,
    //       then reconnecting to real MU3356 preserves SIM1/SIM2/eSIM!
    {
        let (prefs, ledger) = make_v117_upgrade_fixtures(tz, t0);
        let arp_mac: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
        let arp_for_mon = arp_mac.clone();
        let transport = Arc::new(MockTransport::new());
        transport.set_handler(move |_| {
            Ok((
                200,
                format!(
                    r#"{{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222","flux_monthly_rx_bytes":"{}","flux_monthly_tx_bytes":"0","flux_monthly_time":"1100"}}"#,
                    20 * GIB
                ),
            ))
        });
        let creds = Arc::new(InMemoryCredentialStore::default());
        let client = RouterClient::new(transport, creds.clone(), 1_000_000);
        let monitor = GatewayRouteMonitor::new(
            Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
            Some(Arc::new(|ip| ip == "192.168.0.1")),
        )
        .with_gateway_mac_override(Arc::new(move |_| arp_for_mon.lock().unwrap().clone()));

        let vm = MiFiViewModel::new(
            prefs.clone(),
            creds,
            client,
            ledger.clone(),
            MiFiViewModelOptions {
                route_monitor: monitor,
                background_sampling: BackgroundSamplingConfig::disabled(),
                now_provider: Arc::new(move || t0),
                ..Default::default()
            },
        );
        assert!(vm.snapshot().unwrap().read_auth_error_message.is_none());
        assert_eq!(ledger.active_device_scope(), None);
        assert_eq!(prefs.get_string(pref_keys::CACHED_DEVICE_SCOPE), None);
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 3.0).abs() < 0.01);

        *arp_mac.lock().unwrap() = Some("AA:BB:CC:11:22:33".to_string());
        vm.refresh_now().await;
        let expected_old_scope = format!("mac:{}", ZteCrypto::short_card_hash("aa:bb:cc:11:22:33"));
        assert_eq!(
            ledger.active_device_scope().as_deref(),
            Some(expected_old_scope.as_str())
        );
        assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).used_gb - 21.0).abs() < 0.01);
        assert!((vm.traffic_summary(Some(SimCardOption::Sim2)).used_gb - 20.0).abs() < 0.01);
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 3.0).abs() < 0.01);
    }

    // S3-B: Upgrading while connected to brand-new MU3353 MUST NOT hijack old MU3356 legacy ledger!
    {
        let (prefs, ledger) = make_v117_upgrade_fixtures(tz, t0);
        let shared = Arc::new(Mutex::new((
            Some("5c:ff:a9:73:05:15".to_string()),
            true,
        )));
        let shared_t = shared.clone();
        let shared_m = shared.clone();
        let transport = Arc::new(MockTransport::new());
        transport.set_handler(move |_| {
            let is_new = shared_t.lock().unwrap().1;
            if is_new {
                Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"1","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"{GIB}","flux_monthly_tx_bytes":"0","flux_monthly_time":"120"}}"#
                    ),
                ))
            } else {
                Ok((
                    200,
                    format!(
                        r#"{{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222","flux_monthly_rx_bytes":"{}","flux_monthly_tx_bytes":"0","flux_monthly_time":"1200"}}"#,
                        20 * GIB
                    ),
                ))
            }
        });
        let creds = Arc::new(InMemoryCredentialStore::default());
        let client = RouterClient::new(transport, creds.clone(), 1_000_000);
        let monitor = GatewayRouteMonitor::new(
            Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
            Some(Arc::new(|ip| ip == "192.168.0.1")),
        )
        .with_gateway_mac_override(Arc::new(move |_| shared_m.lock().unwrap().0.clone()));

        let vm = MiFiViewModel::new(
            prefs,
            creds,
            client.clone(),
            ledger.clone(),
            MiFiViewModelOptions {
                route_monitor: monitor,
                background_sampling: BackgroundSamplingConfig::disabled(),
                now_provider: Arc::new(move || t0),
                ..Default::default()
            },
        );
        assert_eq!(ledger.active_device_scope(), None);

        vm.refresh_now().await;
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 1.0).abs() < 0.01);
        assert_eq!(vm.traffic_summary(Some(SimCardOption::Sim2)).used_bytes, 0);

        client.reset_session();
        {
            let mut st = shared.lock().unwrap();
            st.0 = Some("aa:bb:cc:11:22:33".to_string());
            st.1 = false;
        }
        vm.refresh_now().await;
        assert!((vm.traffic_summary(Some(SimCardOption::Sim1)).used_gb - 21.0).abs() < 0.01);
        assert!((vm.traffic_summary(Some(SimCardOption::Sim2)).used_gb - 20.0).abs() < 0.01);
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 3.0).abs() < 0.01);
    }

    // S5-A + S5-B: Cold-start `model:` upgrades smoothly to `mac:`, and subsequent transient ARP `None` stays sticky on `mac:`
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let ledger = TrafficLedgerStore::new(prefs.clone(), "ledger", tz);
        let state = Arc::new(Mutex::new((None::<String>, 5 * GIB)));
        let st_t = state.clone();
        let st_m = state.clone();
        let transport = Arc::new(MockTransport::new());
        transport.set_handler(move |_| {
            let rx = st_t.lock().unwrap().1;
            Ok((
                200,
                format!(
                    r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"1","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"{rx}","flux_monthly_tx_bytes":"0","flux_monthly_time":"300"}}"#
                ),
            ))
        });
        let creds = Arc::new(InMemoryCredentialStore::default());
        let client = RouterClient::new(transport, creds.clone(), 1_000_000);
        let monitor = GatewayRouteMonitor::new(
            Some(Arc::new(|| vec!["192.168.0.1".to_string()])),
            Some(Arc::new(|ip| ip == "192.168.0.1")),
        )
        .with_gateway_mac_override(Arc::new(move |_| st_m.lock().unwrap().0.clone()));
        let vm = MiFiViewModel::new(
            prefs,
            creds,
            client,
            ledger.clone(),
            MiFiViewModelOptions {
                route_monitor: monitor,
                background_sampling: BackgroundSamplingConfig::disabled(),
                now_provider: Arc::new(move || t0),
                ..Default::default()
            },
        );
        vm.refresh_now().await;
        assert_eq!(
            ledger.active_device_scope().as_deref(),
            Some("model:MU3353@192.168.0.1")
        );
        vm.save_local_quota(SimCardOption::EsimCT, 50.0, 5);
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 5.0).abs() < 0.01);

        {
            let mut st = state.lock().unwrap();
            st.0 = Some("5C:FF:A9:73:05:15".to_string());
            st.1 = 5 * GIB + GIB / 2;
        }
        vm.refresh_now().await;
        let expected_mac_scope = format!("mac:{}", ZteCrypto::short_card_hash("5c:ff:a9:73:05:15"));
        assert_eq!(
            ledger.active_device_scope().as_deref(),
            Some(expected_mac_scope.as_str())
        );
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 5.5).abs() < 0.01);
        assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).quota_gb, 50.0);
        assert_eq!(vm.traffic_summary(Some(SimCardOption::EsimCT)).reset_day, 5);

        {
            let mut st = state.lock().unwrap();
            st.0 = None;
            st.1 = 5 * GIB + (3 * GIB) / 4;
        }
        vm.refresh_now().await;
        assert_eq!(
            ledger.active_device_scope().as_deref(),
            Some(expected_mac_scope.as_str())
        );
        assert!((vm.traffic_summary(Some(SimCardOption::EsimCT)).used_gb - 5.75).abs() < 0.01);
    }

    // S5-C: Cross-device SIM move into DualSlot01 with delayed ICCID MUST NOT pollute counters or flag `has_possible_gap`
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let ledger = TrafficLedgerStore::new(prefs, "ledger", tz);
        ledger.set_active_device_scope(Some("mac:dev1"), true);
        ledger.save_quota(
            SimCardOption::Sim1,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            100.0,
            1,
            t0,
        );
        ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860111111111111111",
            "modem_init_complete",
            false,
            Some(20 * GIB),
            Some(0),
            Some(3600),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            t0,
        );

        ledger.set_active_device_scope(Some("mac:dev2"), false);
        ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "",
            "modem_init_complete",
            false,
            Some(3 * GIB),
            Some(0),
            Some(600),
            SimSlotScheme::DualSlot01,
            t0 + Duration::from_secs(60),
        );
        ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860111111111111111",
            "modem_init_complete",
            false,
            Some(3 * GIB + GIB / 5),
            Some(0),
            Some(660),
            SimSlotScheme::DualSlot01,
            t0 + Duration::from_secs(120),
        );
        let after_move = ledger.summary(
            Some(SimCardOption::Sim1),
            SimSlotScheme::DualSlot01,
            None,
            t0 + Duration::from_secs(120),
        );
        assert!((after_move.used_gb - 20.0).abs() < 0.01);
        assert_eq!(after_move.quota_gb, 100.0);
        assert!(!after_move.has_possible_gap);

        ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860111111111111111",
            "modem_init_complete",
            false,
            Some(3 * GIB + (7 * GIB) / 10),
            Some(0),
            Some(720),
            SimSlotScheme::DualSlot01,
            t0 + Duration::from_secs(180),
        );
        let after_delta = ledger.summary(
            Some(SimCardOption::Sim1),
            SimSlotScheme::DualSlot01,
            None,
            t0 + Duration::from_secs(180),
        );
        assert!((after_delta.used_gb - 20.5).abs() < 0.01);
        assert!(!after_delta.has_possible_gap);
    }

    // M6: Fresh install with pure offline preconfig preserves quota & calibration on first MU3353 connect!
    {
        let prefs = Arc::new(InMemoryPreferencesStore::new());
        let ledger = TrafficLedgerStore::new(prefs, "ledger", tz);
        ledger.save_quota(
            SimCardOption::Sim1,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            120.0,
            15,
            t0,
        );
        ledger.save_quota(
            SimCardOption::EsimCT,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            50.0,
            5,
            t0,
        );
        ledger.calibrate_usage(
            SimCardOption::EsimCT,
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            8.5,
            None,
            false,
            t0,
        );

        ledger.set_active_device_scope(Some("mac:fresh3353"), false);
        ledger.ingest_reading(
            Some(SimCardOption::Sim1),
            "89860399999999999999",
            "modem_init_complete",
            false,
            Some(2 * GIB),
            Some(0),
            Some(300),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            t0,
        );
        let sim1 = ledger.summary(
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            None,
            t0,
        );
        assert_eq!(sim1.quota_gb, 120.0);
        assert_eq!(sim1.reset_day, 15);
        assert!((sim1.used_gb - 2.0).abs() < 0.01);

        let esim = ledger.summary(
            Some(SimCardOption::EsimCT),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            None,
            t0,
        );
        assert_eq!(esim.quota_gb, 50.0);
        assert_eq!(esim.reset_day, 5);
        assert!((esim.used_gb - 8.5).abs() < 0.01);
    }
}

// ============================================================================
// 62. S4 + M3 + Low#1: Tab auth latching, steady-state 0-loginfo, RED_ENCRYPT
//     HTML/code rejection & retry debounce, swap eviction & cold ACL guard
// ============================================================================
#[tokio::test]
async fn t62_mu3353_auth_latch_device_swap_eviction_cold_acl_and_red_encrypt_validation() {
    let tz = CivilTimeZone::utc_plus_hours(8);
    let guest = ConnectedDevice {
        id: "aa:bb:cc:dd:ee:44".to_string(),
        display_mac: "AA:BB:CC:DD:EE:44".to_string(),
        wire_mac: "aa:bb:cc:dd:ee:44".to_string(),
        raw_wire_mac: "aa:bb:cc:dd:ee:44".to_string(),
        name: "Guest".to_string(),
        ip: "192.168.0.44".to_string(),
        is_self: false,
    };
    let local_id = LocalNetworkIdentity {
        ipv4_addresses: ["192.168.0.23".to_string()].into_iter().collect(),
        mac_addresses_lower: ["9e:3f:42:50:c5:47".to_string()].into_iter().collect(),
    };

    // 1. Cold-cache `block_device` on MU3356 with `{}` ACL sends 0 LOGIN POSTs
    let login_count_3356 = Arc::new(Mutex::new(0usize));
    let lc_ref = login_count_3356.clone();
    let t3356 = Arc::new(MockTransport::new());
    t3356.set_handler(move |req| {
        if req.method == "POST" {
            *lc_ref.lock().unwrap() += 1;
        }
        let q = req.query();
        if q.contains("queryDeviceAccessControlList") {
            return Ok((200, "{}".to_string()));
        }
        if q.contains("model_name") {
            return Ok((
                200,
                r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28"}"#.to_string(),
            ));
        }
        Ok((200, "{}".to_string()))
    });
    let tok_wrong = mock_input("wrong_pwd");
    let c3356 = RouterClient::new(
        t3356,
        Arc::new(InMemoryCredentialStore::with_initial([(
            "192.168.0.1",
            tok_wrong.as_str(),
        )])),
        1_000_000,
    );
    assert!(c3356
        .block_device("192.168.0.1", &guest, "192.168.0.23", &local_id, false)
        .await
        .is_err());
    assert_eq!(*login_count_3356.lock().unwrap(), 0);

    // 2. Cold-cache `block_device` on MU3353 with wrong password propagates `BadPassword`
    let t3353 = Arc::new(MockTransport::new());
    t3353.set_handler(|req| {
        if req.method == "POST" {
            return Ok((200, r#"{"result":"3"}"#.to_string()));
        }
        let q = req.query();
        if q.contains("queryDeviceAccessControlList") {
            return Ok((200, r#"{"queryDeviceAccessControlList":""}"#.to_string()));
        }
        if q.contains("cmd=LD") {
            return Ok((200, r#"{"LD":"LD_ACL"}"#.to_string()));
        }
        if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
            return Ok((
                200,
                r#"{"psw_fail_num_str":"4","login_lock_time":"300"}"#.to_string(),
            ));
        }
        if q.contains("model_name") {
            return Ok((
                200,
                r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"","loginfo":"","login_lock_time":"-1","psw_fail_num_str":"5"}"#.to_string(),
            ));
        }
        Ok((200, "{}".to_string()))
    });
    let c3353 = RouterClient::new(
        t3353,
        Arc::new(InMemoryCredentialStore::with_initial([(
            "192.168.0.1",
            tok_wrong.as_str(),
        )])),
        1_000_000,
    );
    let err3353 = c3353
        .block_device("192.168.0.1", &guest, "192.168.0.23", &local_id, false)
        .await
        .unwrap_err();
    assert_eq!(
        err3353,
        RouterClientError::BadPassword {
            remaining_attempts: Some(4),
        }
    );

    // 3. Unlocked MU3353 steady-state 0-loginfo, HTML/denied `web_http_enstr_set` rejection & debounce, and same-IP swap eviction
    let spki_pem = "-----BEGIN PUBLIC KEY-----\\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk\\n52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e\\n5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGR\\nHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89x\\na241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smL\\nX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1\\nAwIDAQAB\\n-----END PUBLIC KEY-----";
    struct S4Mock {
        loginfo_count: usize,
        enstr_post_count: usize,
        enstr_resp: String,
        swap_to_3356: bool,
    }
    let s4 = Arc::new(Mutex::new(S4Mock {
        loginfo_count: 0,
        enstr_post_count: 0,
        enstr_resp: "<html>500 Internal Error</html>".to_string(),
        swap_to_3356: false,
    }));
    let s4_t = s4.clone();
    let t_s4 = Arc::new(MockTransport::new());
    t_s4.set_handler(move |req| {
        let q = req.query();
        if req.method == "POST" {
            let body = req.body_str();
            if body.contains("web_http_enstr_set") {
                let mut st = s4_t.lock().unwrap();
                st.enstr_post_count += 1;
                return Ok((200, st.enstr_resp.clone()));
            }
            return Ok((200, r#"{"result":"0"}"#.to_string()));
        }
        if q.contains("loginfo") {
            s4_t.lock().unwrap().loginfo_count += 1;
            return Ok((
                200,
                r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","loginfo":"ok","login_lock_time":"-1","psw_fail_num_str":"5"}"#.to_string(),
            ));
        }
        if q.contains("cmd=web_crt_get") {
            return Ok((200, format!(r#"{{"web_crt_get":"{spki_pem}"}}"#)));
        }
        if q.contains("cmd=RD") {
            return Ok((200, r#"{"RD":"RD_S4"}"#.to_string()));
        }
        if q.contains("cmd=station_list") {
            return Ok((200, r#"{"station_list":[]}"#.to_string()));
        }
        if q.contains("cmd=lan_station_list") {
            return Ok((200, r#"{"lan_station_list":[]}"#.to_string()));
        }
        if q.contains("cmd=hostNameList") {
            return Ok((200, r#"{"devices":[]}"#.to_string()));
        }
        if q.contains("cmd=queryDeviceAccessControlList") {
            return Ok((
                200,
                r#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#.to_string(),
            ));
        }
        if q.contains("cmd=sms_capacity_info") {
            return Ok((
                200,
                r#"{"sms_nv_total":"100","sms_nv_rev_total":"0","sms_nv_send_total":"0","sms_nv_draftbox_total":"0"}"#.to_string(),
            ));
        }
        if q.contains("cmd=sms_data_total") {
            return Ok((200, r#"{"messages":[]}"#.to_string()));
        }
        if s4_t.lock().unwrap().swap_to_3356 {
            return Ok((
                200,
                r#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"11","flux_monthly_rx_bytes":"10","flux_monthly_tx_bytes":"5"}"#.to_string(),
            ));
        }
        Ok((
            200,
            r#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50"}"#.to_string(),
        ))
    });
    let tok_s4 = mock_input("admin_s4");
    let c_s4 = RouterClient::new(
        t_s4,
        Arc::new(InMemoryCredentialStore::with_initial([(
            "192.168.0.1",
            tok_s4.as_str(),
        )])),
        1_000_000,
    );

    c_s4.fetch_overview("192.168.0.1", true).await.unwrap();
    c_s4.fetch_devices_and_acl("192.168.0.1", &[], "192.168.0.23", &local_id)
        .await
        .unwrap();
    assert_eq!(s4.lock().unwrap().loginfo_count, 0);

    // HTML response rejected and debounced across repeated SMS polls
    c_s4.fetch_sms_and_capacity("192.168.0.1", SystemTime::UNIX_EPOCH, tz)
        .await
        .unwrap();
    c_s4.fetch_sms_and_capacity("192.168.0.1", SystemTime::UNIX_EPOCH, tz)
        .await
        .unwrap();
    c_s4.fetch_sms_and_capacity("192.168.0.1", SystemTime::UNIX_EPOCH, tz)
        .await
        .unwrap();
    assert_eq!(s4.lock().unwrap().enstr_post_count, 1);

    // Unknown rejection code `"denied"` rejected by `send_sms` (zero plaintext fallback)
    s4.lock().unwrap().enstr_resp = r#"{"result":"denied"}"#.to_string();
    assert!(c_s4
        .send_sms(
            "192.168.0.1",
            "10001",
            "hi",
            Some(SimCardOption::Sim1),
            SimSlotScheme::F50ProDualPhysicalAndEsim,
            0,
            100,
            false,
            SystemTime::UNIX_EPOCH,
            tz,
        )
        .await
        .is_err());

    // Same-IP swap MU3353 -> MU3356 evicts cached device state and switches cleanly
    s4.lock().unwrap().swap_to_3356 = true;
    let swapped = c_s4.fetch_overview("192.168.0.1", true).await.unwrap();
    assert_eq!(swapped.snapshot.model_name, "MU3356");
}

// ============================================================================
// 63. S6 + M1.2 + M4 + M5 + Low#3: Cmd budget, PSIM, LTE bw fallback, "5427"
//     collision, alphanumeric senders, ThermSensorTemp_0 & carrier/QAM tokens
// ============================================================================
#[test]
fn t63_parser_audit_fixes_cmd_budget_psim_lte_bw_collision_5427_alphanumeric_and_temp_fallback() {
    let tz = CivilTimeZone::utc_plus_hours(8);

    // S6.1: `MU3353_CMD_LIST` strictly <= 38 fields & <= 680 bytes, includes sms_dev/sim_unread_num
    let fields: Vec<&str> = TelemetryParser::MU3353_CMD_LIST.split(',').collect();
    let field_set: HashSet<&str> = fields.iter().copied().collect();
    assert!(fields.len() <= 38);
    assert!(TelemetryParser::MU3353_CMD_LIST.len() <= 680);
    assert!(field_set.contains("sms_dev_unread_num"));
    assert!(field_set.contains("sms_sim_unread_num"));
    assert!(!field_set.contains("nr_rsrp"));
    assert!(!field_set.contains("nr_rsrq"));
    assert!(!field_set.contains("Nr_snr"));
    assert!(!field_set.contains("station_list"));
    assert!(!field_set.contains("cpu_temp"));
    assert!(!field_set.contains("monthly_rx_bytes"));
    assert!(!field_set.contains("monthly_tx_bytes"));

    // S6.2 + M5 + Low#3: `PSIM;CT;CU` on active eSIM CT preserves Sim1; invalid `cpu_temp: "--"` falls back to `ThermSensorTemp_0: "46"`;
    // placeholder carrier `"--"` falls back to `Operator: "CHN-CMCC"` -> `"中国移动"`; `"0QAM"`/`"255"` suppressed
    let psim_json = br#"{
      "model_name": "MU3353",
      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
      "cr_version": "CR_CNMU3353V1.0.0B12",
      "network_type": "SA",
      "ppp_status": "ipv4_ipv6_connected",
      "mc_modem_main_state": "modem_init_complete",
      "network_signalbar": "4",
      "network_provider_fullname": "--",
      "Operator": "CHN-CMCC",
      "simcard_active_slot_temp_web": "1",
      "usim_esim_type": "PSIM;CT;CU",
      "cpu_temp": "--",
      "ThermSensorTemp_0": "46",
      "Z5g_rsrp": "-95",
      "ppp_5g_dl_qam": "0QAM",
      "ppp_5g_ul_qam": "255"
    }"#;
    let psim_parsed = TelemetryParser::parse_overview(psim_json, None).unwrap();
    assert_eq!(psim_parsed.snapshot.active_sim, Some(SimCardOption::EsimCT));
    assert_eq!(
        psim_parsed.snapshot.supported_cards,
        vec![
            SimCardOption::Sim1,
            SimCardOption::EsimCT,
            SimCardOption::EsimCU
        ]
    );
    assert_eq!(psim_parsed.snapshot.cpu_temp_c, Some(46));
    assert_eq!(psim_parsed.snapshot.carrier_name, "中国移动");
    assert_eq!(psim_parsed.snapshot.compact_modulation_text, None);

    for (code, expected) in [("CTCC", "中国电信"), ("CHN-CBN", "中国广电")] {
        let json = format!(
            r#"{{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","network_provider_fullname":"{code}","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","ppp_5g_dl_qam":"QAM0","ppp_5g_ul_qam":"0"}}"#
        );
        let p = TelemetryParser::parse_overview(json.as_bytes(), None).unwrap();
        assert_eq!(p.snapshot.carrier_name, expected);
        assert_eq!(p.snapshot.compact_modulation_text, None);
    }

    // M1.2: 4G LTE `Lte_bands_widths: "0"` falls back to `bandwidth: "20MHz"` -> `"B3 · 20MHz"`
    let lte_bw_json = br#"{
      "model_name": "MU3353",
      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
      "cr_version": "CR_CNMU3353V1.0.0B12",
      "network_type": "LTE",
      "ppp_status": "ipv4_ipv6_connected",
      "mc_modem_main_state": "modem_init_complete",
      "network_signalbar": "4",
      "network_provider_fullname": "CT",
      "simcard_active_slot_temp_web": "0",
      "usim_esim_type": "PSIM;CT;CU",
      "wan_active_band": "LTE BAND 3",
      "Lte_bands_widths": "0",
      "bandwidth": "20MHz",
      "network_lte_rsrp": "-92"
    }"#;
    let lte_parsed = TelemetryParser::parse_overview(lte_bw_json, None).unwrap();
    assert_eq!(lte_parsed.snapshot.band_summary, "B3 · 20MHz");

    // M4: Real Base64-UTF8 collision vector `"5427"` (UTF-16BE `"吧"` vs Base64 UTF-8 `"獻"`) + alphanumeric senders
    let (aes_key, _) = ZteCrypto::generate_red_encrypt_session_key();
    let enc_5427 = ZteCrypto::aes256_gcm_red_encrypt("5427", &aes_key, None).unwrap();
    let sms_json = format!(
        r#"{{"messages":[
          {{"id":"3","number":"CMCC","content":"5427","date":"26,12,18,18,00,00,+32","tag":"1","received_all_concat_sms":"1"}},
          {{"id":"2","number":"Apple","content":"{enc_5427}","date":"26,12,18,17,55,00,+32","tag":"0","received_all_concat_sms":"1"}}
        ]}}"#
    );
    let (items, had_fail) = TelemetryParser::parse_sms_list_with_status(
        sms_json.as_bytes(),
        SystemTime::UNIX_EPOCH,
        tz,
        Some(&aes_key),
    );
    assert!(!had_fail);
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].number, "CMCC");
    assert_eq!(items[0].body, "吧");
    assert_eq!(items[1].number, "Apple");
    assert_eq!(items[1].body, "吧");

    let (plain_items, plain_fail) = TelemetryParser::parse_sms_list_with_status(
        br#"{"messages":[{"id":"1","number":"10001","content":"5427","date":"26,12,18,18,00,00,+32","tag":"1","received_all_concat_sms":"1"}]}"#,
        SystemTime::UNIX_EPOCH,
        tz,
        None,
    );
    assert!(!plain_fail);
    assert_eq!(plain_items[0].body, "吧");
}

// ============================================================================
// 64. Full 4-carrier normalization (UNICOM/MOBILE/TELECOM/BROADNET/PLMN/5G
//     suffixes) & MU3353 Operator query
// ============================================================================
#[test]
fn t64_carrier_normalization_all_four_chinese_carriers_and_operator_fallback() {
    // 1. Verify `MU3353_CMD_LIST` includes `Operator` within <=38 fields & <=680 bytes and leaves `OVERVIEW_CMD_LIST` untouched
    let mu3353_fields: Vec<&str> = TelemetryParser::MU3353_CMD_LIST.split(',').collect();
    let mu3353_field_set: HashSet<&str> = mu3353_fields.iter().copied().collect();
    assert!(mu3353_fields.len() <= 38);
    assert!(TelemetryParser::MU3353_CMD_LIST.len() <= 680);
    assert!(mu3353_field_set.contains("Operator"));
    assert!(mu3353_field_set.contains("network_provider_fullname"));
    assert!(mu3353_field_set.contains("sms_dev_unread_num"));
    assert!(mu3353_field_set.contains("sms_sim_unread_num"));
    assert!(!mu3353_field_set.contains("nr_rsrp"));
    assert!(!mu3353_field_set.contains("nr_rsrq"));
    assert!(!mu3353_field_set.contains("Nr_snr"));
    assert_eq!(TelemetryParser::OVERVIEW_CMD_LIST.split(',').count(), 37);
    assert_eq!(TelemetryParser::OVERVIEW_CMD_LIST.len(), 556);

    // 2. All 4 Chinese carriers (variants, radio-tech suffixes, PLMNs) + overseas non-corruption
    let cases: [(&str, &str, &str); 58] = [
        // China Unicom
        ("UNICOM", "", "中国联通"),
        ("unicom", "", "中国联通"),
        ("UNICOM 5G", "", "中国联通"),
        ("UNICOM-5G", "", "中国联通"),
        ("UNICOM_4G", "", "中国联通"),
        ("UNICOM5G", "", "中国联通"),
        ("UNICOM 5G-A", "", "中国联通"),
        ("UNICOM5G-A", "", "中国联通"),
        ("UNICOM 5G SA", "", "中国联通"),
        ("UNI-COM", "", "中国联通"),
        ("CHINAUNICOM", "", "中国联通"),
        ("CHINA UNICOM 4G LTE", "", "中国联通"),
        ("CHN-CU", "", "中国联通"),
        ("CHN-CUCC", "", "中国联通"),
        ("CU-GSM", "", "中国联通"),
        ("46001", "", "中国联通"),
        ("460 06", "", "中国联通"),
        ("中国联通 5G", "", "中国联通"),
        // China Mobile
        ("MOBILE", "", "中国移动"),
        ("CMCC 5G", "", "中国移动"),
        ("CMCC5G", "", "中国移动"),
        ("CMCC 5G-A", "", "中国移动"),
        ("CHINA MOBILE 5G", "", "中国移动"),
        ("CHINAMOBILE", "", "中国移动"),
        ("CHN-CM", "", "中国移动"),
        ("CHN-CMCC", "", "中国移动"),
        ("CHN-MOBILE", "", "中国移动"),
        ("46000", "", "中国移动"),
        ("460-02", "", "中国移动"),
        ("中国移动5G", "", "中国移动"),
        // China Telecom
        ("TELECOM", "", "中国电信"),
        ("TELECOM 5G", "", "中国电信"),
        ("CT5G", "", "中国电信"),
        ("CTCC 4G+", "", "中国电信"),
        ("CHINATELECOM", "", "中国电信"),
        ("CHN-CTCC", "", "中国电信"),
        ("CT-VOLTE", "", "中国电信"),
        ("46011", "", "中国电信"),
        ("460 03", "", "中国电信"),
        ("中国电信 5G-A", "", "中国电信"),
        // China Broadnet
        ("BROADNET", "", "中国广电"),
        ("BROADNET 5G", "", "中国广电"),
        ("CHINABROADNET", "", "中国广电"),
        ("CBN 5G", "", "中国广电"),
        ("CBN5G", "", "中国广电"),
        ("CHN-CBN", "", "中国广电"),
        ("46015", "", "中国广电"),
        ("中国广电5G", "", "中国广电"),
        // Operator fallback when network_provider_fullname is unknown or placeholder
        ("UNKN-U", "CUCC", "中国联通"),
        ("--", "CMCC", "中国移动"),
        ("", "SoftBank", "SoftBank"),
        ("--", "--", "未注册运营商"),
        // Overseas / non-mainland carriers preserved verbatim (zero false positives)
        ("T-Mobile 5G", "", "T-Mobile 5G"),
        ("SoftBank 5G", "SoftBank", "SoftBank 5G"),
        ("CMHK", "", "CMHK"),
        ("China Mobile HK", "", "China Mobile HK"),
        ("CUSA", "", "CUSA"),
        ("5G-A", "", "5G-A"),
    ];

    for (provider, op, expected) in cases {
        let json = format!(
            r#"{{
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "LTE",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "{provider}",
              "Operator": "{op}",
              "simcard_active_slot_temp_web": "4",
              "usim_esim_type": "usim1_ct_cu_usim2"
            }}"#
        );
        let parsed = TelemetryParser::parse_overview(json.as_bytes(), None).unwrap();
        assert_eq!(
            parsed.snapshot.carrier_name, expected,
            "provider='{provider}' op='{op}'"
        );
    }

    // 3. MU3356 fast path also normalizes UNICOM/MOBILE while preserving overseas names verbatim
    for (raw, expected) in [
        ("UNICOM", "中国联通"),
        ("MOBILE 5G", "中国移动"),
        ("T-Mobile 5G", "T-Mobile 5G"),
    ] {
        let fast_json = format!(
            r#"{{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","network_provider_fullname":"{raw}"}}"#
        );
        let parsed = TelemetryParser::parse_overview(fast_json.as_bytes(), None).unwrap();
        assert_eq!(parsed.snapshot.carrier_name, expected);
    }
}
