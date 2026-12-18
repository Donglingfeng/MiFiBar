use crate::models::{SmsCounterInfo, SmsTag};
use base64::Engine;
use chrono::{Datelike, Duration, FixedOffset, Local, NaiveDate, TimeZone, Timelike};
use regex::Regex;
use sha2::{Digest, Sha256};
use std::borrow::Cow;
use std::cmp::Ordering;
use std::fmt;
use std::sync::OnceLock;
use std::time::{SystemTime, UNIX_EPOCH};

// MARK: - Device Name Validator

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeviceNameValidationError {
    Empty,
    TooLong { max: usize },
    ForbiddenCharacters,
    ControlCharacters,
}

impl fmt::Display for DeviceNameValidationError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => write!(f, "设备名称不能为空"),
            Self::TooLong { max } => write!(f, "设备名称不能超过 {max} 个字符"),
            Self::ForbiddenCharacters => write!(f, "设备名称不能包含 + ; \" \\ 字符"),
            Self::ControlCharacters => write!(f, "设备名称不能包含控制字符或换行"),
        }
    }
}

impl std::error::Error for DeviceNameValidationError {}

pub struct DeviceNameValidator;

impl DeviceNameValidator {
    fn is_control_scalar(c: char) -> bool {
        let v = c as u32;
        v < 0x20 || v == 0x7F || c.is_control()
    }

    /// Matches native F50 Pro `station_info.html` (`maxlength="32"`) + `device_name_check` (`/[\+;"\\]/`, trimmed).
    pub fn validate(raw: &str) -> Result<String, DeviceNameValidationError> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return Err(DeviceNameValidationError::Empty);
        }
        if trimmed.chars().count() > 32 {
            return Err(DeviceNameValidationError::TooLong { max: 32 });
        }
        if trimmed.chars().any(Self::is_control_scalar) {
            return Err(DeviceNameValidationError::ControlCharacters);
        }
        if trimmed.chars().any(|c| matches!(c, '+' | ';' | '"' | '\\')) {
            return Err(DeviceNameValidationError::ForbiddenCharacters);
        }
        Ok(trimmed.to_string())
    }

    /// Sanitizes an existing hostname before inserting into `;`-delimited `BlackNameList`.
    pub fn sanitize_for_blacklist(raw: &str) -> String {
        let cleaned: String = raw
            .chars()
            .filter(|&c| !Self::is_control_scalar(c))
            .map(|c| if c == ';' { '_' } else { c })
            .collect();
        let trimmed = cleaned.trim();
        if trimmed.is_empty() {
            return "Unknown".to_string();
        }
        trimmed.chars().take(32).collect()
    }
}

// MARK: - Gateway IP Validator

pub struct GatewayIPValidator;

impl GatewayIPValidator {
    /// Strict 4 dotted-decimal octets, no leading zeros (prevents octal ambiguity), no port/scheme, RFC1918 only.
    pub fn is_valid_rfc1918(raw: &str) -> bool {
        if raw.is_empty() {
            return false;
        }
        let mut octets = [0u8; 4];
        let mut count = 0usize;
        for part in raw.split('.') {
            if count >= 4 {
                return false;
            }
            if !(1..=3).contains(&part.len()) {
                return false;
            }
            if !part.bytes().all(|b| b.is_ascii_digit()) {
                return false;
            }
            if part.len() > 1 && part.as_bytes()[0] == b'0' {
                return false;
            }
            let Ok(val) = part.parse::<u16>() else {
                return false;
            };
            if val > 255 {
                return false;
            }
            octets[count] = val as u8;
            count += 1;
        }
        if count != 4 {
            return false;
        }

        let o0 = octets[0];
        let o1 = octets[1];
        o0 == 10 || (o0 == 172 && (16..=31).contains(&o1)) || (o0 == 192 && o1 == 168)
    }
}

// MARK: - SMS Composer Helper (UTF-16 Code Units)

pub struct SmsComposerHelper;

impl SmsComposerHelper {
    pub const SINGLE_PART_LIMIT: usize = 70;
    pub const CONCAT_PART_SIZE: usize = 67;
    pub const MAX_PARTS: usize = 5;
    pub const MAX_CODE_UNITS: usize = 335; // 5 * 67

    fn normalize_newlines_cow(text: &str) -> Cow<'_, str> {
        if !text.contains('\r') {
            return Cow::Borrowed(text);
        }
        Cow::Owned(text.replace("\r\n", "\n").replace('\r', "\n"))
    }

    pub fn normalize_newlines(text: &str) -> String {
        Self::normalize_newlines_cow(text).into_owned()
    }

    pub fn counter_info(text: &str) -> SmsCounterInfo {
        let normalized = Self::normalize_newlines_cow(text);
        let units = normalized.encode_utf16().count();
        if units <= Self::SINGLE_PART_LIMIT {
            return SmsCounterInfo {
                code_units: units,
                current_cap: Self::SINGLE_PART_LIMIT,
                parts: 1,
                max_parts: Self::MAX_PARTS,
                is_over_limit: false,
            };
        }
        let parts = units.div_ceil(Self::CONCAT_PART_SIZE);
        let over = units > Self::MAX_CODE_UNITS;
        let cap = if over {
            Self::MAX_CODE_UNITS
        } else {
            parts * Self::CONCAT_PART_SIZE
        };
        SmsCounterInfo {
            code_units: units,
            current_cap: cap,
            parts,
            max_parts: Self::MAX_PARTS,
            is_over_limit: over,
        }
    }

    pub fn is_valid_recipient(raw: &str) -> bool {
        let trimmed = raw.trim();
        let char_count = trimmed.chars().count();
        if !(1..=20).contains(&char_count) {
            return false;
        }
        let has_digit = trimmed.bytes().any(|b| b.is_ascii_digit());
        let all_allowed = trimmed
            .chars()
            .all(|c| c.is_ascii_digit() || matches!(c, '+' | '*' | '#'));
        has_digit && all_allowed
    }

    /// Encodes SMS body from UTF-16 code units (after `\r\n` -> `\n` normalization) into 4-digit uppercase hex.
    pub fn encode_unicode_hex(text: &str) -> String {
        let normalized = Self::normalize_newlines_cow(text);
        let mut out = String::with_capacity(normalized.len() * 4);
        for unit in normalized.encode_utf16() {
            use std::fmt::Write;
            let _ = write!(&mut out, "{unit:04X}");
        }
        out
    }
}

// MARK: - OTP Extractor (UTF-16 Offset Exact Parity with NSString)

pub struct OtpExtractor;

impl OtpExtractor {
    const EXCLUDED_HOTLINES: [&'static str; 16] = [
        "10000", "10001", "10010", "10086", "10099", "12306", "12345", "95588", "95533", "95599",
        "95566", "95555", "95559", "95568", "95577", "95508",
    ];

    fn keyword_regex() -> &'static Regex {
        static RE: OnceLock<Regex> = OnceLock::new();
        RE.get_or_init(|| {
            Regex::new(r"(?i)(?:验证码|校验码|动态码|动态密码|确认码|安全码|取件码|提货码|激活码|登录码|随机码|verification\s*code|security\s*code|auth(?:entication)?\s*code|passcode|\botp\b)").unwrap()
        })
    }

    fn g_code_regex() -> &'static Regex {
        static RE: OnceLock<Regex> = OnceLock::new();
        RE.get_or_init(|| Regex::new(r"(?i)\bG-(\d{6})\b").unwrap())
    }

    fn trailing_unit_regex() -> &'static Regex {
        static RE: OnceLock<Regex> = OnceLock::new();
        RE.get_or_init(|| {
            Regex::new(r"(?i)^\s*(?:年|月|日|号|时|分|秒|分钟|小时|天|元|块|角|GB|MB|KB|TB|M|G|%|折)").unwrap()
        })
    }

    fn leading_noise_regex() -> &'static Regex {
        static RE: OnceLock<Regex> = OnceLock::new();
        RE.get_or_init(|| {
            Regex::new(r"(?i)(?:尾号|末四位|后四位|卡号|订单|单号|编号|客服|致电|拨打|热线|电话|¥|￥|\$)\s*[:：为是]?\s*$").unwrap()
        })
    }

    pub fn extract_code(body: &str, tag: SmsTag) -> Option<String> {
        if tag != SmsTag::Read && tag != SmsTag::Unread {
            return None;
        }

        if let Some(caps) = Self::g_code_regex().captures(body) {
            if let Some(m) = caps.get(1) {
                return Some(m.as_str().to_string());
            }
        }

        // Short-circuit before building UTF-16 offset tables when no keyword or digit run exists.
        let kw_byte_ranges: Vec<(usize, usize)> = Self::keyword_regex()
            .find_iter(body)
            .map(|m| (m.start(), m.end()))
            .collect();
        if kw_byte_ranges.is_empty() {
            return None;
        }

        // Scan 4..=8 digit runs bounded by non-ASCII-alphanumeric characters (`(?<![0-9A-Za-z])\d{4,8}(?![0-9A-Za-z])`).
        let bytes = body.as_bytes();
        let mut digit_runs: Vec<(usize, usize)> = Vec::new();
        let mut i = 0usize;
        while i < bytes.len() {
            if bytes[i].is_ascii_digit() {
                let start = i;
                while i < bytes.len() && bytes[i].is_ascii_digit() {
                    i += 1;
                }
                let end = i;
                let len = end - start;
                let prev_alnum = start > 0 && bytes[start - 1].is_ascii_alphanumeric();
                let next_alnum = end < bytes.len() && bytes[end].is_ascii_alphanumeric();
                if (4..=8).contains(&len) && !prev_alnum && !next_alnum {
                    digit_runs.push((start, end));
                }
            } else {
                i += 1;
            }
        }
        if digit_runs.is_empty() {
            return None;
        }

        // Build UTF-8 byte index -> UTF-16 code unit offset table for exact NSString distance parity.
        let mut byte_to_u16 = vec![0usize; body.len() + 1];
        let mut u16_pos = 0usize;
        for (byte_idx, ch) in body.char_indices() {
            byte_to_u16[byte_idx] = u16_pos;
            u16_pos += ch.len_utf16();
        }
        byte_to_u16[body.len()] = u16_pos;
        let units: Vec<u16> = body.encode_utf16().collect();

        let kw_ranges_u16: Vec<(usize, usize)> = kw_byte_ranges
            .into_iter()
            .map(|(s, e)| (byte_to_u16[s], byte_to_u16[e]))
            .collect();

        struct Candidate {
            code: String,
            distance: usize,
            preferred_len_score: u8,
        }

        let mut candidates: Vec<Candidate> = Vec::new();
        for (b_start, b_end) in digit_runs {
            let token = &body[b_start..b_end];
            if Self::EXCLUDED_HOTLINES.contains(&token) {
                continue;
            }
            let r_loc = byte_to_u16[b_start];
            let r_end = byte_to_u16[b_end];

            if token.len() == 4 {
                if let Ok(yr) = token.parse::<i32>() {
                    if (2020..=2035).contains(&yr) {
                        let after_end = (r_end + 6).min(units.len());
                        if after_end > r_end {
                            let after_str = String::from_utf16_lossy(&units[r_end..after_end]);
                            if after_str.starts_with('-')
                                || after_str.starts_with('/')
                                || after_str.starts_with('.')
                            {
                                continue;
                            }
                        }
                    }
                }
            }

            // Check trailing units (up to 8 UTF-16 code units after token)
            let after_end = (r_end + 8).min(units.len());
            if after_end > r_end {
                let after_slice = String::from_utf16_lossy(&units[r_end..after_end]);
                if Self::trailing_unit_regex().is_match(&after_slice) {
                    continue;
                }
            }

            // Check leading noise (up to 10 UTF-16 code units before token)
            let before_start = r_loc.saturating_sub(10);
            if r_loc > before_start {
                let before_slice = String::from_utf16_lossy(&units[before_start..r_loc]);
                if Self::leading_noise_regex().is_match(&before_slice) {
                    continue;
                }
            }

            let min_dist = kw_ranges_u16
                .iter()
                .map(|&(k_start, k_end)| {
                    if r_loc >= k_end {
                        r_loc - k_end
                    } else {
                        k_start.saturating_sub(r_end)
                    }
                })
                .min()
                .unwrap_or(usize::MAX);

            let len_score = match token.len() {
                6 => 0,
                4 => 1,
                _ => 2,
            };
            candidates.push(Candidate {
                code: token.to_string(),
                distance: min_dist,
                preferred_len_score: len_score,
            });
        }

        candidates.sort_by(|a, b| {
            a.distance
                .cmp(&b.distance)
                .then_with(|| a.preferred_len_score.cmp(&b.preferred_len_score))
        });
        candidates.into_iter().next().map(|c| c.code)
    }
}

// MARK: - ZTE Crypto Helpers

pub struct ZteCrypto;

impl ZteCrypto {
    pub fn sha256_upper_hex(input: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(input.as_bytes());
        let digest = hasher.finalize();
        let mut out = String::with_capacity(64);
        for b in digest {
            use std::fmt::Write;
            let _ = write!(&mut out, "{b:02X}");
        }
        out
    }

    pub fn sha256_lower_hex_bytes(data: &[u8]) -> String {
        let mut hasher = Sha256::new();
        hasher.update(data);
        let digest = hasher.finalize();
        let mut out = String::with_capacity(64);
        for b in digest {
            use std::fmt::Write;
            let _ = write!(&mut out, "{b:02x}");
        }
        out
    }

    pub fn login_password_digest(password: &str, ld: &str) -> String {
        let inner = Self::sha256_upper_hex(password);
        Self::sha256_upper_hex(&format!("{inner}{ld}"))
    }

    pub fn write_ad_signature(wa_inner_version: &str, cr_version: &str, rd: &str) -> String {
        let inner = Self::sha256_upper_hex(&format!("{wa_inner_version}{cr_version}"));
        Self::sha256_upper_hex(&format!("{inner}{rd}"))
    }

    pub fn short_card_hash(iccid: &str) -> String {
        let full = Self::sha256_lower_hex_bytes(iccid.as_bytes());
        full[..16].to_string()
    }

    /// Fills `out` with untouched OS CSPRNG bytes extracted from `Uuid::new_v4()`
    /// (12 untouched bytes `[0..=5, 9..=14]` per v4 UUID — zero version/variant bits).
    fn fill_csprng_bytes(out: &mut [u8]) {
        let mut written = 0usize;
        while written < out.len() {
            let b = uuid::Uuid::new_v4().into_bytes();
            let pool = [
                b[0], b[1], b[2], b[3], b[4], b[5], b[9], b[10], b[11], b[12], b[13], b[14],
            ];
            let take = (out.len() - written).min(pool.len());
            out[written..written + take].copy_from_slice(&pool[..take]);
            written += take;
        }
    }

    /// Generates a 32-byte random AES-256 session key and its 64-character lowercase ASCII hex representation
    /// for ZTE `IS_SUPPORT_RED_ENCRYPT` (`MU3353` `web_http_enstr_set`).
    pub fn generate_red_encrypt_session_key() -> ([u8; 32], String) {
        let mut key = [0u8; 32];
        Self::fill_csprng_bytes(&mut key);
        let mut hex = String::with_capacity(64);
        for b in key {
            use std::fmt::Write;
            let _ = write!(&mut hex, "{b:02x}");
        }
        (key, hex)
    }

    /// RSAES-PKCS1-v1_5 encrypts UTF-8 bytes of `plaintext_utf8` using a PEM/Base64 RSA public key (`web_crt_get`)
    /// and returns standard Base64 (`web_enstr`), matching `JSEncrypt.encrypt` on `MU3353`.
    pub fn rsa_encrypt_pkcs1_base64(
        plaintext_utf8: &str,
        public_key_pem: &str,
    ) -> Option<String> {
        let der = decode_pem_or_base64_der(public_key_pem)?;
        let (n_bytes, e_bytes) = parse_rsa_public_key_der(&der)?;
        let k = n_bytes.len();
        if !(64..=512).contains(&k) {
            return None;
        }
        // Modulus `n` must be non-zero (top byte != 0 after stripping leading 0x00) and odd.
        if n_bytes[0] == 0 || (n_bytes[k - 1] & 1) == 0 {
            return None;
        }
        // Public exponent `e` must satisfy `e >= 3`, odd, and `e < n`.
        if e_bytes.is_empty()
            || e_bytes[0] == 0
            || (e_bytes.len() == 1 && e_bytes[0] < 3)
            || (e_bytes[e_bytes.len() - 1] & 1) == 0
            || e_bytes.len() > k
            || (e_bytes.len() == k && e_bytes >= n_bytes)
        {
            return None;
        }

        let pt = plaintext_utf8.as_bytes();
        if pt.len().checked_add(11)? > k {
            return None;
        }
        let ps_len = k - 3 - pt.len();
        let mut em = Vec::with_capacity(k);
        em.push(0x00);
        em.push(0x02);
        while em.len() < 2 + ps_len {
            let mut rnd = [0u8; 24];
            Self::fill_csprng_bytes(&mut rnd);
            for b in rnd {
                if b != 0 {
                    em.push(b);
                    if em.len() == 2 + ps_len {
                        break;
                    }
                }
            }
        }
        em.push(0x00);
        em.extend_from_slice(pt);

        let ct = rsa_biguint_mod_pow_be(&em, e_bytes, n_bytes);
        Some(base64::engine::general_purpose::STANDARD.encode(ct))
    }

    /// AES-256-GCM encrypts `plaintext` into `Base64(12B_IV || 16B_TAG || CIPHERTEXT)`,
    /// matching `MU3353` `service.js` `l(e)`.
    pub fn aes256_gcm_red_encrypt(
        plaintext: &str,
        key: &[u8],
        iv: Option<&[u8]>,
    ) -> Option<String> {
        let key_arr: &[u8; 32] = key.try_into().ok()?;
        let iv_arr: [u8; 12] = match iv {
            Some(explicit_iv) => explicit_iv.try_into().ok()?,
            None => {
                let mut rnd_iv = [0u8; 12];
                Self::fill_csprng_bytes(&mut rnd_iv);
                rnd_iv
            }
        };
        let (ciphertext, tag) = aes256_gcm_crypt_and_tag(key_arr, &iv_arr, plaintext.as_bytes())?;
        let mut wire = Vec::with_capacity(28 + ciphertext.len());
        wire.extend_from_slice(&iv_arr);
        wire.extend_from_slice(&tag);
        wire.extend_from_slice(&ciphertext);
        Some(base64::engine::general_purpose::STANDARD.encode(wire))
    }

    /// AES-256-GCM decrypts `Base64(12B_IV || 16B_TAG || CIPHERTEXT)` from `MU3353` `service.js` `d(e)`.
    pub fn aes256_gcm_red_decrypt(base64_wire: &str, key: &[u8]) -> Option<String> {
        let key_arr: &[u8; 32] = key.try_into().ok()?;
        let cleaned = base64_wire.trim();
        if cleaned.is_empty() {
            return None;
        }
        let raw = decode_base64_lenient_padding(cleaned)?;
        if raw.len() < 28 {
            return None;
        }
        let iv_arr: &[u8; 12] = raw[0..12].try_into().ok()?;
        let tag_slice = &raw[12..28];
        let ciphertext = &raw[28..];

        let (plaintext_bytes, expected_tag) =
            aes256_gcm_decrypt_and_expected_tag(key_arr, iv_arr, ciphertext)?;
        let mut diff = 0u8;
        for (&a, &b) in expected_tag.iter().zip(tag_slice.iter()) {
            diff |= a ^ b;
        }
        if std::hint::black_box(diff) != 0 {
            return None;
        }
        if raw.len() == 28 {
            return Some(String::new());
        }
        String::from_utf8(plaintext_bytes).ok()
    }
}

// MARK: - Pure-Rust RSA DER + BigUint Modular Exponentiation & NIST SP 800-38D AES-256-GCM

fn decode_base64_lenient_padding(input: &str) -> Option<Vec<u8>> {
    let mut b64: String = input
        .chars()
        .filter(|c| !c.is_ascii_whitespace())
        .collect();
    if b64.is_empty() {
        return None;
    }
    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(&b64) {
        return Some(bytes);
    }
    let rem = b64.len() % 4;
    if rem == 2 || rem == 3 {
        for _ in 0..(4 - rem) {
            b64.push('=');
        }
        return base64::engine::general_purpose::STANDARD.decode(&b64).ok();
    }
    None
}

fn decode_pem_or_base64_der(pem: &str) -> Option<Vec<u8>> {
    let normalized = pem
        .replace("\\r\\n", "\n")
        .replace("\\n", "\n")
        .replace("\\r", "\n");
    let trimmed = normalized.trim();
    if trimmed.is_empty() {
        return None;
    }

    if let Some(begin_idx) = trimmed.find("-----BEGIN") {
        let after_begin = &trimmed[begin_idx + 10..];
        let begin_close = after_begin.find("-----")?;
        let content_start = begin_idx + 10 + begin_close + 5;
        let rest = &trimmed[content_start..];
        let end_idx = rest.find("-----END")?;
        if !rest[end_idx + 8..].contains("-----") {
            return None;
        }
        return decode_base64_lenient_padding(&rest[..end_idx]);
    }
    if trimmed.contains("-----END") {
        return None;
    }

    let compact: String = trimmed.chars().filter(|c| !c.is_ascii_whitespace()).collect();
    if compact.len() >= 128
        && compact.len().is_multiple_of(2)
        && compact.bytes().all(|b| b.is_ascii_hexdigit())
    {
        let mut out = Vec::with_capacity(compact.len() / 2);
        let bytes = compact.as_bytes();
        for chunk in bytes.as_chunks::<2>().0 {
            let s = std::str::from_utf8(chunk).ok()?;
            out.push(u8::from_str_radix(s, 16).ok()?);
        }
        return Some(out);
    }

    decode_base64_lenient_padding(&compact)
}

fn der_read_tlv(input: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let &tag = input.first()?;
    let &len_b0 = input.get(1)?;
    let (len, hdr_len) = if (len_b0 & 0x80) == 0 {
        (len_b0 as usize, 2usize)
    } else {
        let num_octets = (len_b0 & 0x7F) as usize;
        if num_octets == 0 || num_octets > 4 || input.len() < 2 + num_octets {
            return None;
        }
        let mut acc = 0usize;
        for &b in &input[2..2 + num_octets] {
            acc = (acc << 8) | (b as usize);
        }
        (acc, 2 + num_octets)
    };
    let end = hdr_len.checked_add(len)?;
    if input.len() < end {
        return None;
    }
    Some((tag, &input[hdr_len..end], &input[end..]))
}

fn der_strip_positive_integer(raw: &[u8]) -> Option<&[u8]> {
    let &first = raw.first()?;
    if (first & 0x80) != 0 {
        return None;
    }
    let mut stripped = raw;
    while stripped.first() == Some(&0) {
        stripped = &stripped[1..];
    }
    if stripped.is_empty() {
        return None;
    }
    Some(stripped)
}

/// Parses X.509 `SubjectPublicKeyInfo`, PKCS#1 `RSAPublicKey`, or X.509 `Certificate` DER
/// (`rsaEncryption` OID `1.2.840.113549.1.1.1`) into big-endian unsigned `(n, e)` byte slices.
fn parse_rsa_public_key_der(der: &[u8]) -> Option<(&[u8], &[u8])> {
    const RSA_ENCRYPTION_OID: [u8; 9] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];

    fn parse_spki_value(outer_val: &[u8]) -> Option<(&[u8], &[u8])> {
        let (first_tag, first_val, after_first) = der_read_tlv(outer_val)?;
        let pkcs1_seq_body = if first_tag == 0x02 {
            outer_val
        } else if first_tag == 0x30 {
            let (oid_tag, oid_val, _) = der_read_tlv(first_val)?;
            if oid_tag != 0x06 || oid_val != RSA_ENCRYPTION_OID {
                return None;
            }
            let (bs_tag, bs_val, after_bs) = der_read_tlv(after_first)?;
            if bs_tag != 0x03 || !after_bs.is_empty() || bs_val.first() != Some(&0x00) {
                return None;
            }
            let (inner_tag, inner_val, inner_rest) = der_read_tlv(&bs_val[1..])?;
            if inner_tag != 0x30 || !inner_rest.is_empty() {
                return None;
            }
            inner_val
        } else {
            return None;
        };

        let (n_tag, n_raw, after_n) = der_read_tlv(pkcs1_seq_body)?;
        if n_tag != 0x02 {
            return None;
        }
        let (e_tag, e_raw, after_e) = der_read_tlv(after_n)?;
        if e_tag != 0x02 || !after_e.is_empty() {
            return None;
        }
        let n_bytes = der_strip_positive_integer(n_raw)?;
        let e_bytes = der_strip_positive_integer(e_raw)?;
        Some((n_bytes, e_bytes))
    }

    let (outer_tag, outer_val, outer_rest) = der_read_tlv(der)?;
    if outer_tag != 0x30 || !outer_rest.is_empty() {
        return None;
    }
    if let Some(parsed) = parse_spki_value(outer_val) {
        return Some(parsed);
    }

    // X.509 Certificate fallback: SEQUENCE { TBSCertificate SEQUENCE, sigAlg SEQUENCE, sigVal BIT STRING }
    let (tbs_tag, tbs_val, _) = der_read_tlv(outer_val)?;
    if tbs_tag == 0x30 {
        let mut cursor = tbs_val;
        while !cursor.is_empty() {
            let (child_tag, child_val, next) = der_read_tlv(cursor)?;
            if child_tag == 0x30 {
                if let Some(parsed) = parse_spki_value(child_val) {
                    return Some(parsed);
                }
            }
            cursor = next;
        }
    }
    None
}

#[derive(Clone)]
struct SimpleBigUint {
    /// Little-endian 32-bit limbs with no trailing zero limbs.
    limbs: Vec<u32>,
}

impl SimpleBigUint {
    fn from_be_bytes(bytes: &[u8]) -> Self {
        let mut limbs = Vec::with_capacity(bytes.len().div_ceil(4));
        for chunk in bytes.rchunks(4) {
            let mut val = 0u32;
            for &b in chunk {
                val = (val << 8) | (b as u32);
            }
            limbs.push(val);
        }
        let mut out = Self { limbs };
        out.trim();
        out
    }

    fn to_be_bytes_padded(&self, k: usize) -> Vec<u8> {
        let mut out = vec![0u8; k];
        for (i, dst) in out.iter_mut().rev().enumerate() {
            let limb = self.limbs.get(i / 4).copied().unwrap_or(0);
            let shift = (i % 4) * 8;
            *dst = ((limb >> shift) & 0xFF) as u8;
        }
        out
    }

    fn trim(&mut self) {
        while self.limbs.last() == Some(&0) {
            self.limbs.pop();
        }
    }

    fn bit_len(&self) -> usize {
        let Some(&top) = self.limbs.last() else {
            return 0;
        };
        (self.limbs.len() - 1) * 32 + (32 - top.leading_zeros() as usize)
    }

    fn cmp_uint(&self, other: &Self) -> Ordering {
        match self.limbs.len().cmp(&other.limbs.len()) {
            Ordering::Equal => {
                for (&a, &b) in self.limbs.iter().zip(other.limbs.iter()).rev() {
                    match a.cmp(&b) {
                        Ordering::Equal => continue,
                        non_eq => return non_eq,
                    }
                }
                Ordering::Equal
            }
            non_eq => non_eq,
        }
    }

    fn sub_assign_uint(&mut self, other: &Self) {
        let mut borrow = 0u64;
        for (i, limb) in self.limbs.iter_mut().enumerate() {
            let lhs = *limb as u64;
            let rhs = other.limbs.get(i).copied().unwrap_or(0) as u64 + borrow;
            if lhs >= rhs {
                *limb = (lhs - rhs) as u32;
                borrow = 0;
            } else {
                *limb = ((1u64 << 32) + lhs - rhs) as u32;
                borrow = 1;
            }
        }
        self.trim();
    }

    fn shl1_add_bit(&mut self, bit: u32) {
        let mut carry = bit;
        for limb in &mut self.limbs {
            let next_carry = *limb >> 31;
            *limb = (*limb << 1) | carry;
            carry = next_carry;
        }
        if carry != 0 {
            self.limbs.push(carry);
        }
    }

    fn mul_uint(&self, other: &Self) -> Self {
        if self.limbs.is_empty() || other.limbs.is_empty() {
            return Self { limbs: Vec::new() };
        }
        let mut out = vec![0u32; self.limbs.len() + other.limbs.len()];
        for (i, &a) in self.limbs.iter().enumerate() {
            let mut carry = 0u64;
            let a64 = a as u64;
            for (j, &b) in other.limbs.iter().enumerate() {
                let acc = (out[i + j] as u64) + a64 * (b as u64) + carry;
                out[i + j] = acc as u32;
                carry = acc >> 32;
            }
            out[i + other.limbs.len()] = carry as u32;
        }
        let mut res = Self { limbs: out };
        res.trim();
        res
    }

    fn rem_uint(&self, modulus: &Self) -> Self {
        if self.cmp_uint(modulus) == Ordering::Less {
            return self.clone();
        }
        let total_bits = self.bit_len();
        let mut rem = Self {
            limbs: Vec::with_capacity(modulus.limbs.len() + 1),
        };
        for bit_idx in (0..total_bits).rev() {
            let bit = (self.limbs[bit_idx / 32] >> (bit_idx % 32)) & 1;
            rem.shl1_add_bit(bit);
            if rem.cmp_uint(modulus) != Ordering::Less {
                rem.sub_assign_uint(modulus);
            }
        }
        rem
    }
}

fn rsa_biguint_mod_pow_be(base_be: &[u8], exp_be: &[u8], mod_be: &[u8]) -> Vec<u8> {
    let modulus = SimpleBigUint::from_be_bytes(mod_be);
    let base_mod = SimpleBigUint::from_be_bytes(base_be).rem_uint(&modulus);
    let mut acc = SimpleBigUint { limbs: vec![1] };
    let mut started = false;
    for &byte in exp_be {
        for shift in (0..8).rev() {
            let bit = (byte >> shift) & 1;
            if !started {
                if bit == 0 {
                    continue;
                }
                started = true;
                acc = base_mod.clone();
                continue;
            }
            acc = acc.mul_uint(&acc).rem_uint(&modulus);
            if bit == 1 {
                acc = acc.mul_uint(&base_mod).rem_uint(&modulus);
            }
        }
    }
    acc.to_be_bytes_padded(mod_be.len())
}

const AES_SBOX: [u8; 256] = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

const AES_RCON: [u8; 7] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40];

#[inline]
fn aes_xtime(x: u8) -> u8 {
    (x << 1) ^ (if (x & 0x80) != 0 { 0x1b } else { 0 })
}

fn aes256_expand_key(key: &[u8; 32]) -> [[u8; 16]; 15] {
    let mut w = [[0u8; 4]; 60];
    for (dst, chunk) in w.iter_mut().take(8).zip(key.as_chunks::<4>().0) {
        dst.copy_from_slice(chunk);
    }
    for i in 8..60 {
        let mut temp = w[i - 1];
        if i.is_multiple_of(8) {
            temp = [
                AES_SBOX[temp[1] as usize],
                AES_SBOX[temp[2] as usize],
                AES_SBOX[temp[3] as usize],
                AES_SBOX[temp[0] as usize],
            ];
            temp[0] ^= AES_RCON[i / 8 - 1];
        } else if i % 8 == 4 {
            temp = [
                AES_SBOX[temp[0] as usize],
                AES_SBOX[temp[1] as usize],
                AES_SBOX[temp[2] as usize],
                AES_SBOX[temp[3] as usize],
            ];
        }
        let prev = w[i - 8];
        w[i] = [
            prev[0] ^ temp[0],
            prev[1] ^ temp[1],
            prev[2] ^ temp[2],
            prev[3] ^ temp[3],
        ];
    }
    let mut round_keys = [[0u8; 16]; 15];
    for (r, rk) in round_keys.iter_mut().enumerate() {
        for (c, dst) in rk.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            dst.copy_from_slice(&w[r * 4 + c]);
        }
    }
    round_keys
}

fn aes256_encrypt_block(round_keys: &[[u8; 16]; 15], block: &[u8; 16]) -> [u8; 16] {
    let mut s = *block;
    for (sb, &rkb) in s.iter_mut().zip(round_keys[0].iter()) {
        *sb ^= rkb;
    }
    for (round, rk) in round_keys.iter().enumerate().skip(1) {
        for sb in &mut s {
            *sb = AES_SBOX[*sb as usize];
        }
        s = [
            s[0], s[5], s[10], s[15], s[4], s[9], s[14], s[3], s[8], s[13], s[2], s[7], s[12],
            s[1], s[6], s[11],
        ];
        if round < 14 {
            for col in s.as_chunks_mut::<4>().0 {
                let (a0, a1, a2, a3) = (col[0], col[1], col[2], col[3]);
                let t = a0 ^ a1 ^ a2 ^ a3;
                col[0] ^= t ^ aes_xtime(a0 ^ a1);
                col[1] ^= t ^ aes_xtime(a1 ^ a2);
                col[2] ^= t ^ aes_xtime(a2 ^ a3);
                col[3] ^= t ^ aes_xtime(a3 ^ a0);
            }
        }
        for (sb, &rkb) in s.iter_mut().zip(rk.iter()) {
            *sb ^= rkb;
        }
    }
    s
}

/// Constant-time GF(2^128) multiplication per NIST SP 800-38D §6.3 Algorithm 1 (`R = 0xE1 || 0^120`).
#[inline]
fn ghash_gf128_mul(x: u128, h: u128) -> u128 {
    const R: u128 = 0xE100_0000_0000_0000_0000_0000_0000_0000;
    let mut z = 0u128;
    let mut v = h;
    for i in 0..128 {
        let x_bit = (x >> (127 - i)) & 1;
        let mask = 0u128.wrapping_sub(x_bit);
        z ^= v & mask;
        let lsb = v & 1;
        let r_mask = 0u128.wrapping_sub(lsb);
        v = (v >> 1) ^ (R & r_mask);
    }
    z
}

fn ghash_empty_aad(h: u128, ciphertext: &[u8]) -> u128 {
    let mut y = 0u128;
    for chunk in ciphertext.chunks(16) {
        let mut blk = [0u8; 16];
        blk[..chunk.len()].copy_from_slice(chunk);
        y = ghash_gf128_mul(y ^ u128::from_be_bytes(blk), h);
    }
    let ct_bits = (ciphertext.len() as u64) * 8;
    let mut len_blk = [0u8; 16];
    len_blk[8..16].copy_from_slice(&ct_bits.to_be_bytes());
    ghash_gf128_mul(y ^ u128::from_be_bytes(len_blk), h)
}

fn aes256_gcm_gctr(
    round_keys: &[[u8; 16]; 15],
    j0: &[u8; 16],
    input: &[u8],
) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(input.len());
    for (blk_idx, chunk) in input.chunks(16).enumerate() {
        let blk_u32 = u32::try_from(blk_idx).ok()?;
        let ctr = 2u32.checked_add(blk_u32)?;
        let mut cb = *j0;
        cb[12..16].copy_from_slice(&ctr.to_be_bytes());
        let ks = aes256_encrypt_block(round_keys, &cb);
        for (&b, &k) in chunk.iter().zip(ks.iter()) {
            out.push(b ^ k);
        }
    }
    Some(out)
}

fn aes256_gcm_crypt_and_tag(
    key: &[u8; 32],
    iv: &[u8; 12],
    plaintext: &[u8],
) -> Option<(Vec<u8>, [u8; 16])> {
    let round_keys = aes256_expand_key(key);
    let h = u128::from_be_bytes(aes256_encrypt_block(&round_keys, &[0u8; 16]));
    let mut j0 = [0u8; 16];
    j0[..12].copy_from_slice(iv);
    j0[15] = 1;

    let ciphertext = aes256_gcm_gctr(&round_keys, &j0, plaintext)?;
    let ghash = ghash_empty_aad(h, &ciphertext);
    let s_j0 = u128::from_be_bytes(aes256_encrypt_block(&round_keys, &j0));
    let tag = (ghash ^ s_j0).to_be_bytes();
    Some((ciphertext, tag))
}

fn aes256_gcm_decrypt_and_expected_tag(
    key: &[u8; 32],
    iv: &[u8; 12],
    ciphertext: &[u8],
) -> Option<(Vec<u8>, [u8; 16])> {
    let round_keys = aes256_expand_key(key);
    let h = u128::from_be_bytes(aes256_encrypt_block(&round_keys, &[0u8; 16]));
    let mut j0 = [0u8; 16];
    j0[..12].copy_from_slice(iv);
    j0[15] = 1;

    let ghash = ghash_empty_aad(h, ciphertext);
    let s_j0 = u128::from_be_bytes(aes256_encrypt_block(&round_keys, &j0));
    let expected_tag = (ghash ^ s_j0).to_be_bytes();
    let plaintext = aes256_gcm_gctr(&round_keys, &j0, ciphertext)?;
    Some((plaintext, expected_tag))
}

// MARK: - Civil TimeZone & ZTE Date Formatter

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CivilTimeZone {
    offset_seconds: i32,
}

impl CivilTimeZone {
    pub fn from_offset_seconds(offset_seconds: i32) -> Self {
        let clamped = offset_seconds.clamp(-14 * 3600, 14 * 3600);
        Self {
            offset_seconds: clamped,
        }
    }

    pub fn utc_plus_hours(hours: i32) -> Self {
        Self::from_offset_seconds(hours * 3600)
    }

    pub fn current() -> Self {
        let sec = Local::now().offset().local_minus_utc();
        Self::from_offset_seconds(sec)
    }

    pub fn offset_seconds(self) -> i32 {
        self.offset_seconds
    }

    pub fn fixed_offset(self) -> FixedOffset {
        FixedOffset::east_opt(self.offset_seconds)
            .unwrap_or_else(|| FixedOffset::east_opt(0).unwrap())
    }

    pub fn to_datetime(self, time: SystemTime) -> chrono::DateTime<FixedOffset> {
        let dur = time
            .duration_since(UNIX_EPOCH)
            .unwrap_or_else(|_| std::time::Duration::from_secs(0));
        let secs = dur.as_secs() as i64;
        let nsecs = dur.subsec_nanos();
        self.fixed_offset()
            .timestamp_opt(secs, nsecs)
            .single()
            .unwrap_or_else(|| self.fixed_offset().timestamp_opt(0, 0).unwrap())
    }

    pub fn make_time(
        self,
        year: i32,
        month: u32,
        day: u32,
        hour: u32,
        min: u32,
        sec: u32,
    ) -> Option<SystemTime> {
        let date = NaiveDate::from_ymd_opt(year, month, day)?;
        let naive = date.and_hms_opt(hour, min, sec)?;
        let dt = self.fixed_offset().from_local_datetime(&naive).single()?;
        let ts = dt.timestamp();
        let nsecs = dt.timestamp_subsec_nanos();
        if ts >= 0 {
            Some(UNIX_EPOCH + std::time::Duration::new(ts as u64, nsecs))
        } else {
            UNIX_EPOCH.checked_sub(std::time::Duration::new((-ts) as u64, 0))
        }
    }
}

impl Default for CivilTimeZone {
    fn default() -> Self {
        Self::current()
    }
}

pub struct ZteDateFormatter;

impl ZteDateFormatter {
    fn parse_timezone_offset_seconds(raw: &str) -> Option<i32> {
        if raw.is_empty() {
            return None;
        }
        let (sign, digits) = if let Some(rest) = raw.strip_prefix('+') {
            (1, rest)
        } else if let Some(rest) = raw.strip_prefix('-') {
            (-1, rest)
        } else {
            (1, raw)
        };
        if digits.is_empty() {
            return None;
        }
        if digits.len() >= 3 {
            if let Ok(val) = digits.parse::<i32>() {
                let hh = val / 100;
                let mm = val % 100;
                if (0..=14).contains(&hh) && (0..60).contains(&mm) {
                    return Some(sign * (hh * 3600 + mm * 60));
                }
            }
        }
        if let Ok(hours) = digits.parse::<i32>() {
            if hours.abs() <= 14 {
                return Some(sign * hours * 3600);
            }
        }
        None
    }

    /// Parses `"26,11,27,23,15,57,+0800"` or `"26;11;27;23;15;57;+8"` into `SystemTime`.
    pub fn parse_sms_date(raw: &str) -> Option<SystemTime> {
        Self::parse_sms_date_in_tz(raw, CivilTimeZone::current())
    }

    pub fn parse_sms_date_in_tz(raw: &str, default_tz: CivilTimeZone) -> Option<SystemTime> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        let sep = if trimmed.contains(';') { ';' } else { ',' };
        let parts: Vec<&str> = trimmed.split(sep).collect();
        if parts.len() < 6 {
            return None;
        }

        let mut year = parts[0].trim().parse::<i32>().ok()?;
        let month = parts[1].trim().parse::<u32>().ok()?;
        let day = parts[2].trim().parse::<u32>().ok()?;
        let hour = parts[3].trim().parse::<u32>().ok()?;
        let minute = parts[4].trim().parse::<u32>().ok()?;
        let second = parts[5].trim().parse::<u32>().ok()?;

        if (0..100).contains(&year) {
            year += 2000;
        }

        let mut tz = default_tz;
        if parts.len() >= 7 {
            let tz_raw = parts[6].trim();
            if let Some(parsed_sec) = Self::parse_timezone_offset_seconds(tz_raw) {
                tz = CivilTimeZone::from_offset_seconds(parsed_sec);
            }
        }

        tz.make_time(year, month, day, hour, minute, second)
    }

    pub fn format_display_time(raw: &str, now: SystemTime, tz: CivilTimeZone) -> String {
        let Some(date) = Self::parse_sms_date_in_tz(raw, tz) else {
            return raw.to_string();
        };
        let dt_date = tz.to_datetime(date);
        let dt_now = tz.to_datetime(now);

        let hm = format!("{:02}:{:02}", dt_date.hour(), dt_date.minute());
        if dt_date.date_naive() == dt_now.date_naive() {
            return hm;
        }
        if let Some(yesterday) = dt_now.date_naive().checked_sub_signed(Duration::days(1)) {
            if dt_date.date_naive() == yesterday {
                return format!("昨天 {hm}");
            }
        }
        if dt_date.year() == dt_now.year() {
            format!(
                "{:02}/{:02} {}",
                dt_date.month(),
                dt_date.day(),
                hm
            )
        } else {
            let yy = dt_date.year().rem_euclid(100);
            format!("{yy:02}/{:02}/{:02} {hm}", dt_date.month(), dt_date.day())
        }
    }

    /// Formats local time as `"YY;MM;DD;HH;mm;ss;+8"` matching ZTE `getCurrentTimeString()`.
    pub fn make_send_sms_time_string(date: SystemTime, tz: CivilTimeZone) -> String {
        let dt = tz.to_datetime(date);
        let yy = dt.year().rem_euclid(100);
        let mm = dt.month();
        let dd = dt.day();
        let hh = dt.hour();
        let mi = dt.minute();
        let ss = dt.second();
        let offset_hours = tz.offset_seconds() / 3600;
        let tz_part = if offset_hours >= 0 {
            format!("+{offset_hours}")
        } else {
            format!("{offset_hours}")
        };
        format!("{yy:02};{mm:02};{dd:02};{hh:02};{mi:02};{ss:02};{tz_part}")
    }
}
