import CryptoKit
import Darwin
import Foundation
import Security

// MARK: - Validators

public enum DeviceNameValidator {
    public enum ValidationError: LocalizedError, Equatable, Sendable {
        case empty
        case tooLong(max: Int)
        case forbiddenCharacters
        case controlCharacters

        public var errorDescription: String? {
            switch self {
            case .empty:
                return "设备名称不能为空"
            case .tooLong(let max):
                return "设备名称不能超过 \(max) 个字符"
            case .forbiddenCharacters:
                return "设备名称不能包含 + ; \" \\ 字符"
            case .controlCharacters:
                return "设备名称不能包含控制字符或换行"
            }
        }
    }

    private static let forbiddenSet: Set<Character> = ["+", ";", "\"", "\\"]

    /// Matches native F50 Pro `station_info.html` (`maxlength="32"`) + `device_name_check` (`/[\+;"\\]/`, trimmed).
    public static func validate(_ raw: String) -> Result<String, Error> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(ValidationError.empty)
        }
        guard trimmed.count <= 32 else {
            return .failure(ValidationError.tooLong(max: 32))
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.generalCategory == .control {
                return .failure(ValidationError.controlCharacters)
            }
        }
        for ch in trimmed {
            if forbiddenSet.contains(ch) {
                return .failure(ValidationError.forbiddenCharacters)
            }
        }
        return .success(trimmed)
    }

    /// Sanitizes an existing hostname before inserting into `;`-delimited `BlackNameList`.
    public static func sanitizeForBlacklist(_ raw: String) -> String {
        let cleanedScalars = raw.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar.properties.generalCategory != .control
        }
        let cleaned = String(String.UnicodeScalarView(cleanedScalars))
            .replacingOccurrences(of: ";", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            return "Unknown"
        }
        return String(cleaned.prefix(32))
    }
}

public enum GatewayIPValidator {
    /// Strict 4 dotted-decimal octets, no leading zeros (prevents octal ambiguity), no port/scheme, RFC1918 only.
    public static func isValidRFC1918(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }

        var octets: [UInt8] = []
        octets.reserveCapacity(4)

        for part in parts {
            guard (1...3).contains(part.count) else { return false }
            guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return false }
            if part.count > 1 && part.first == "0" {
                return false
            }
            guard let val = UInt16(part), val <= 255 else { return false }
            octets.append(UInt8(val))
        }

        var addr = in_addr()
        guard raw.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return false
        }

        let o0 = octets[0]
        let o1 = octets[1]
        if o0 == 10 {
            return true
        }
        if o0 == 172 && (16...31).contains(o1) {
            return true
        }
        if o0 == 192 && o1 == 168 {
            return true
        }
        return false
    }
}

public enum SmsComposerHelper {
    public static let singlePartLimit = 70
    public static let concatPartSize = 67
    public static let maxParts = 5
    public static let maxCodeUnits = 335 // 5 * 67
    private static let allowedRecipientCharacters = CharacterSet(charactersIn: "+*#0123456789")

    /// Normalizes Windows `\r\n` and legacy `\r` line endings into `\n` for consistent cross-platform SMS counting and encoding.
    public static func normalizeNewlines(_ text: String) -> String {
        guard text.contains("\r") else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func counterInfo(for text: String) -> SmsCounterInfo {
        let normalized = normalizeNewlines(text)
        let units = normalized.utf16.count
        if units <= singlePartLimit {
            return SmsCounterInfo(
                codeUnits: units,
                currentCap: singlePartLimit,
                parts: 1,
                maxParts: maxParts,
                isOverLimit: false
            )
        }
        let parts = (units + concatPartSize - 1) / concatPartSize
        let over = units > maxCodeUnits
        let cap = over ? maxCodeUnits : parts * concatPartSize
        return SmsCounterInfo(
            codeUnits: units,
            currentCap: cap,
            parts: parts,
            maxParts: maxParts,
            isOverLimit: over
        )
    }

    public static func isValidRecipient(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...20).contains(trimmed.count) else { return false }
        var hasDigit = false
        for scalar in trimmed.unicodeScalars {
            guard allowedRecipientCharacters.contains(scalar) else { return false }
            if scalar.value >= 0x30 && scalar.value <= 0x39 {
                hasDigit = true
            }
        }
        return hasDigit
    }

    /// Encodes SMS body directly from Swift `String.utf16` code units into 4-digit uppercase hex (fixes ZTE's 5-hex surrogate bug).
    public static func encodeUnicodeHex(_ text: String) -> String {
        let normalized = normalizeNewlines(text)
        var out = String()
        out.reserveCapacity(normalized.utf16.count * 4)
        for unit in normalized.utf16 {
            out += String(format: "%04X", unit)
        }
        return out
    }
}

// MARK: - OTP Extractor

public enum OtpExtractor {
    private static let keywordPattern = "(?:验证码|校验码|动态码|动态密码|确认码|安全码|取件码|提货码|激活码|登录码|随机码|verification\\s*code|security\\s*code|auth(?:entication)?\\s*code|passcode|\\botp\\b)"
    private static let keywordRegex = try! NSRegularExpression(pattern: keywordPattern, options: [.caseInsensitive])
    private static let gCodeRegex = try! NSRegularExpression(pattern: "\\bG-(\\d{6})\\b", options: [.caseInsensitive])
    private static let digitRegex = try! NSRegularExpression(pattern: "(?<![0-9A-Za-z])(\\d{4,8})(?![0-9A-Za-z])", options: [])

    private static let excludedHotlines: Set<String> = [
        "10000", "10001", "10010", "10086", "10099", "12306", "12345",
        "95588", "95533", "95599", "95566", "95555", "95559", "95568", "95577", "95508"
    ]
    private static let trailingUnitRegex = try! NSRegularExpression(
        pattern: "^\\s*(?:年|月|日|号|时|分|秒|分钟|小时|天|元|块|角|GB|MB|KB|TB|M|G|%|折)",
        options: [.caseInsensitive]
    )
    private static let leadingNoiseRegex = try! NSRegularExpression(
        pattern: "(?:尾号|末四位|后四位|卡号|订单|单号|编号|客服|致电|拨打|热线|电话|¥|￥|\\$)\\s*[:：为是]?\\s*$",
        options: [.caseInsensitive]
    )

    public static func extractCode(from body: String, tag: SmsTag) -> String? {
        guard tag == .read || tag == .unread else { return nil }
        let nsBody = body as NSString
        let fullRange = NSRange(location: 0, length: nsBody.length)

        // Check Google-style G-123456
        if let gMatch = gCodeRegex.firstMatch(in: body, options: [], range: fullRange),
           gMatch.numberOfRanges > 1 {
            return nsBody.substring(with: gMatch.range(at: 1))
        }

        let kwMatches = keywordRegex.matches(in: body, options: [], range: fullRange)
        guard !kwMatches.isEmpty else { return nil }

        let digitMatches = digitRegex.matches(in: body, options: [], range: fullRange)
        guard !digitMatches.isEmpty else { return nil }

        struct Candidate {
            let code: String
            let distance: Int
            let preferredLenScore: Int
        }

        var candidates: [Candidate] = []
        for dm in digitMatches {
            let r = dm.range(at: 1)
            let token = nsBody.substring(with: r)
            if excludedHotlines.contains(token) { continue }
            if token.count == 4, let yr = Int(token), (2020...2035).contains(yr) {
                // Reject standalone current-era year tokens unless right next to keyword with no date suffix
                let afterLoc = r.location + r.length
                let afterLen = min(6, nsBody.length - afterLoc)
                if afterLen > 0 {
                    let afterStr = nsBody.substring(with: NSRange(location: afterLoc, length: afterLen))
                    if afterStr.hasPrefix("-") || afterStr.hasPrefix("/") || afterStr.hasPrefix(".") {
                        continue
                    }
                }
            }

            // Check trailing units (date/currency/traffic)
            let afterLoc = r.location + r.length
            let afterLen = min(8, nsBody.length - afterLoc)
            if afterLen > 0 {
                let afterSlice = nsBody.substring(with: NSRange(location: afterLoc, length: afterLen))
                let sliceRange = NSRange(location: 0, length: (afterSlice as NSString).length)
                if trailingUnitRegex.firstMatch(in: afterSlice, options: [], range: sliceRange) != nil {
                    continue
                }
            }

            // Check leading noise (tail digits / hotline / currency)
            let beforeStart = max(0, r.location - 10)
            let beforeLen = r.location - beforeStart
            if beforeLen > 0 {
                let beforeSlice = nsBody.substring(with: NSRange(location: beforeStart, length: beforeLen))
                let sliceRange = NSRange(location: 0, length: (beforeSlice as NSString).length)
                if leadingNoiseRegex.firstMatch(in: beforeSlice, options: [], range: sliceRange) != nil {
                    continue
                }
            }

            let minDist = kwMatches.map { km -> Int in
                let kr = km.range
                if r.location >= kr.location + kr.length {
                    return r.location - (kr.location + kr.length)
                } else if kr.location >= r.location + r.length {
                    return kr.location - (r.location + r.length)
                }
                return 0
            }.min() ?? Int.max

            let lenScore = token.count == 6 ? 0 : (token.count == 4 ? 1 : 2)
            candidates.append(Candidate(code: token, distance: minDist, preferredLenScore: lenScore))
        }

        candidates.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            return a.preferredLenScore < b.preferredLenScore
        }
        return candidates.first?.code
    }
}

// MARK: - ZTE Crypto & Date Helpers

public enum ZteCrypto {
    public static func sha256UpperHex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    public static func loginPasswordDigest(password: String, ld: String) -> String {
        let inner = sha256UpperHex(password)
        return sha256UpperHex(inner + ld)
    }

    public static func writeADSignature(waInnerVersion: String, crVersion: String, rd: String) -> String {
        let inner = sha256UpperHex(waInnerVersion + crVersion)
        return sha256UpperHex(inner + rd)
    }

    public static func shortCardHash(_ iccid: String) -> String {
        let full = SHA256.hash(data: Data(iccid.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(full.prefix(16))
    }

    /// Generates a 32-byte random AES-256 session key and its 64-character lowercase ASCII hex representation
    /// for ZTE `IS_SUPPORT_RED_ENCRYPT` (`MU3353` `web_http_enstr_set`).
    public static func generateRedEncryptSessionKey() -> (rawKey: Data, lowerHex: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let rawKey: Data
        if status == errSecSuccess {
            rawKey = Data(bytes)
        } else {
            let fallback = SymmetricKey(size: .bits256)
            rawKey = fallback.withUnsafeBytes { Data($0) }
        }
        let hex = rawKey.map { String(format: "%02x", $0) }.joined()
        return (rawKey, hex)
    }

    /// RSAES-PKCS1-v1_5 encrypts UTF-8 bytes of `plaintextUTF8` using a PEM/Base64/Hex RSA public key (`web_crt_get`)
    /// and returns standard Base64 (`web_enstr`), matching `JSEncrypt.encrypt` on `MU3353`.
    public static func rsaEncryptPKCS1Base64(plaintextUTF8: String, publicKeyPEM: String) -> String? {
        guard let derData = decodePemOrBase64OrHexDer(publicKeyPEM),
              let secKey = makeRsaPublicSecKey(from: derData),
              SecKeyIsAlgorithmSupported(secKey, .encrypt, .rsaEncryptionPKCS1) else {
            return nil
        }
        let plainData = Data(plaintextUTF8.utf8)
        guard let encrypted = SecKeyCreateEncryptedData(
            secKey,
            .rsaEncryptionPKCS1,
            plainData as CFData,
            nil
        ) as Data? else {
            return nil
        }
        return encrypted.base64EncodedString()
    }

    private static func decodeBase64LenientPadding(_ input: String) -> Data? {
        let compact = String(input.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard !compact.isEmpty else { return nil }
        if let direct = Data(base64Encoded: compact) {
            return direct
        }
        let rem = compact.count % 4
        if rem == 2 || rem == 3 {
            let padded = compact + String(repeating: "=", count: 4 - rem)
            return Data(base64Encoded: padded)
        }
        return nil
    }

    private static func decodePemOrBase64OrHexDer(_ raw: String) -> Data? {
        // Normalize doubly-escaped newline sequences (e.g. `"-----BEGIN PUBLIC KEY-----\\nMII...\\n-----END PUBLIC KEY-----"`)
        let normalized = raw
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        // Support single-line and multi-line PEM armor (matching `JSEncrypt`'s `v.unarmor` regex)
        if let beginRange = normalized.range(of: "-----BEGIN") {
            let afterBegin = normalized[beginRange.upperBound...]
            guard let beginClose = afterBegin.range(of: "-----") else { return nil }
            let rest = normalized[beginClose.upperBound...]
            guard let endRange = rest.range(of: "-----END") else { return nil }
            let afterEnd = rest[endRange.upperBound...]
            guard afterEnd.contains("-----") else { return nil }
            let body = String(rest[..<endRange.lowerBound])
            return decodeBase64LenientPadding(body)
        }
        if normalized.contains("-----END") {
            return nil
        }

        // Match `JSEncrypt.parseKey`: raw hex-encoded DER (at least 64 bytes -> 128 hex chars)
        let compact = String(normalized.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        if compact.count >= 128,
           compact.count.isMultiple(of: 2),
           compact.allSatisfy(\.isHexDigit) {
            var bytes = Data()
            bytes.reserveCapacity(compact.count / 2)
            var idx = compact.startIndex
            while idx < compact.endIndex {
                let next = compact.index(idx, offsetBy: 2)
                guard let byte = UInt8(compact[idx..<next], radix: 16) else { return nil }
                bytes.append(byte)
                idx = next
            }
            return bytes
        }

        return decodeBase64LenientPadding(compact)
    }

    private static func derReadTLV(_ slice: ArraySlice<UInt8>) -> (tag: UInt8, value: ArraySlice<UInt8>, rest: ArraySlice<UInt8>)? {
        guard slice.count >= 2 else { return nil }
        let start = slice.startIndex
        let tag = slice[start]
        let lenB0 = slice[start + 1]
        let len: Int
        let hdrLen: Int
        if (lenB0 & 0x80) == 0 {
            len = Int(lenB0)
            hdrLen = 2
        } else {
            let numOctets = Int(lenB0 & 0x7F)
            guard numOctets >= 1, numOctets <= 4, slice.count >= 2 + numOctets else { return nil }
            var acc = 0
            for i in 0..<numOctets {
                acc = (acc << 8) | Int(slice[start + 2 + i])
            }
            len = acc
            hdrLen = 2 + numOctets
        }
        guard slice.count >= hdrLen + len else { return nil }
        let valStart = start + hdrLen
        let valEnd = valStart + len
        return (tag, slice[valStart..<valEnd], slice[valEnd..<slice.endIndex])
    }

    /// Extracts inner PKCS#1 `RSAPublicKey` DER from an X.509 `SubjectPublicKeyInfo` (`rsaEncryption` OID `1.2.840.113549.1.1.1`).
    private static func unwrapX509SpkiToPkcs1Der(_ der: Data) -> Data? {
        let rsaOid: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        let bytes = Array(der)
        guard let outer = derReadTLV(bytes[...]),
              outer.tag == 0x30,
              outer.rest.isEmpty,
              let algSeq = derReadTLV(outer.value),
              algSeq.tag == 0x30,
              let oid = derReadTLV(algSeq.value),
              oid.tag == 0x06,
              Array(oid.value) == rsaOid,
              let bitStr = derReadTLV(algSeq.rest),
              bitStr.tag == 0x03,
              bitStr.rest.isEmpty,
              let unusedBits = bitStr.value.first,
              unusedBits == 0x00 else {
            return nil
        }
        let innerSlice = bitStr.value.dropFirst()
        guard let innerSeq = derReadTLV(innerSlice),
              innerSeq.tag == 0x30,
              innerSeq.rest.isEmpty else {
            return nil
        }
        return Data(innerSlice)
    }

    private static func makeRsaPublicSecKey(from derData: Data) -> SecKey? {
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic
        ]
        if let direct = SecKeyCreateWithData(derData as CFData, attrs as CFDictionary, nil) {
            return direct
        }
        if let pkcs1Der = unwrapX509SpkiToPkcs1Der(derData),
           let unwrapped = SecKeyCreateWithData(pkcs1Der as CFData, attrs as CFDictionary, nil) {
            return unwrapped
        }
        if let cert = SecCertificateCreateWithData(nil, derData as CFData),
           let certKey = SecCertificateCopyKey(cert) {
            return certKey
        }
        return nil
    }

    /// AES-256-GCM encrypts `plaintext` into `Base64(12B_IV || 16B_TAG || CIPHERTEXT)`, matching `MU3353` `service.js` `l(e)`.
    public static func aes256GcmRedEncrypt(_ plaintext: String, key: Data, iv: Data? = nil) -> String? {
        guard key.count == 32 else { return nil }
        let ivData: Data
        if let iv {
            guard iv.count == 12 else { return nil }
            ivData = iv
        } else {
            var randomIV = [UInt8](repeating: 0, count: 12)
            if SecRandomCopyBytes(kSecRandomDefault, randomIV.count, &randomIV) == errSecSuccess {
                ivData = Data(randomIV)
            } else {
                ivData = Data(AES.GCM.Nonce())
            }
        }
        guard let nonce = try? AES.GCM.Nonce(data: ivData),
              let sealed = try? AES.GCM.seal(Data(plaintext.utf8), using: SymmetricKey(data: key), nonce: nonce) else {
            return nil
        }
        var wire = Data(capacity: 28 + sealed.ciphertext.count)
        wire.append(ivData)
        wire.append(sealed.tag)
        wire.append(sealed.ciphertext)
        return wire.base64EncodedString()
    }

    /// AES-256-GCM decrypts `Base64(12B_IV || 16B_TAG || CIPHERTEXT)` from `MU3353` `service.js` `d(e)`.
    public static func aes256GcmRedDecrypt(_ base64Wire: String, key: Data) -> String? {
        guard key.count == 32 else { return nil }
        let cleaned = base64Wire.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        guard let raw = decodeBase64LenientPadding(cleaned), raw.count >= 28 else {
            return nil
        }
        if raw.count == 28 {
            // `service.js` `d(e)` returns `""` when `hex.length <= 56` (empty plaintext envelope)
            let iv = raw.prefix(12)
            let tag = raw.subdata(in: 12..<28)
            guard let nonce = try? AES.GCM.Nonce(data: iv),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: Data(), tag: tag),
                  (try? AES.GCM.open(box, using: SymmetricKey(data: key))) != nil else {
                return nil
            }
            return ""
        }
        let iv = raw.prefix(12)
        let tag = raw.subdata(in: 12..<28)
        let ciphertext = raw.dropFirst(28)
        guard let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else {
            return nil
        }
        return String(data: plain, encoding: .utf8)
    }
}

public enum ZteDateFormatter {
    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    internal struct DisplayTimeContext {
        let calendar: Calendar
        let todayStart: Date
        let tomorrowStart: Date
        let yesterdayStart: Date
        let yearNow: Int

        init(now: Date, calendar: Calendar = .current) {
            self.calendar = calendar
            let today = calendar.startOfDay(for: now)
            self.todayStart = today
            self.tomorrowStart = calendar.date(byAdding: .day, value: 1, to: today)
                ?? today.addingTimeInterval(86_400.0)
            self.yesterdayStart = calendar.date(byAdding: .day, value: -1, to: today)
                ?? today.addingTimeInterval(-86_400.0)
            self.yearNow = calendar.component(.year, from: now)
        }
    }

    /// Parses `"26,11,27,23,15,57,+0800"` or `"26;11;27;23;15;57;+8"` into `Date`.
    public static func parseSmsDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sep: Character = trimmed.contains(";") ? ";" : ","
        let parts = trimmed.split(separator: sep, omittingEmptySubsequences: false)
        guard parts.count >= 6 else { return nil }

        guard var year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let hour = Int(parts[3]),
              let minute = Int(parts[4]),
              let second = Int(parts[5]) else {
            return nil
        }
        if year < 100 {
            year += 2000
        }

        var tzSeconds = TimeZone.current.secondsFromGMT()
        if parts.count >= 7 {
            let tzRaw = parts[6].trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = parseTimezoneOffsetSeconds(tzRaw) {
                tzSeconds = parsed
            }
        }

        var comps = DateComponents()
        comps.calendar = gregorianCalendar
        comps.timeZone = TimeZone(secondsFromGMT: tzSeconds)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    private static func parseTimezoneOffsetSeconds(_ raw: String) -> Int? {
        guard !raw.isEmpty else { return nil }
        var sign = 1
        var digits = raw
        if digits.hasPrefix("+") {
            digits.removeFirst()
        } else if digits.hasPrefix("-") {
            sign = -1
            digits.removeFirst()
        }
        guard !digits.isEmpty else { return nil }
        if digits.count >= 3, let val = Int(digits) {
            let hh = val / 100
            let mm = val % 100
            if hh <= 14 && mm < 60 {
                return sign * (hh * 3600 + mm * 60)
            }
        }
        if let hours = Int(digits), abs(hours) <= 14 {
            return sign * hours * 3600
        }
        return nil
    }

    public static func formatDisplayTime(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        let ctx = DisplayTimeContext(now: now, calendar: calendar)
        return formatDisplayTime(raw, context: ctx)
    }

    internal static func formatDisplayTime(_ raw: String, context ctx: DisplayTimeContext) -> String {
        guard let date = parseSmsDate(raw) else {
            return raw
        }
        let comps = ctx.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let yearDate = comps.year ?? ctx.yearNow
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0

        if date >= ctx.todayStart && date < ctx.tomorrowStart {
            return String(format: "%02d:%02d", hour, minute)
        }
        if date >= ctx.yesterdayStart && date < ctx.todayStart {
            return String(format: "昨天 %02d:%02d", hour, minute)
        }
        if yearDate == ctx.yearNow {
            return String(format: "%02d/%02d %02d:%02d", month, day, hour, minute)
        }
        let yy = ((yearDate % 100) + 100) % 100
        return String(format: "%02d/%02d/%02d %02d:%02d", yy, month, day, hour, minute)
    }

    /// Formats current local time as `"YY;MM;DD;HH;mm;ss;+8"` matching ZTE `getCurrentTimeString()`.
    public static func makeSendSmsTimeString(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = gregorianCalendar
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let yy = (c.year ?? 2026) % 100
        let mm = c.month ?? 1
        let dd = c.day ?? 1
        let hh = c.hour ?? 0
        let mi = c.minute ?? 0
        let ss = c.second ?? 0
        let offsetHours = timeZone.secondsFromGMT(for: date) / 3600
        let tzPart = offsetHours >= 0 ? "+\(offsetHours)" : "\(offsetHours)"
        return String(format: "%02d;%02d;%02d;%02d;%02d;%02d;%@", yy, mm, dd, hh, mi, ss, tzPart)
    }
}

// MARK: - Wi-Fi Config Validation & QR Payload

public enum WifiConfigValidator {
    public enum ValidationError: LocalizedError, Equatable, Sendable {
        case emptySsid
        case ssidTooLong(maxBytes: Int)
        case ssidControlCharacters
        case passwordTooShort(min: Int)
        case passwordTooLong(max: Int)
        case passwordInvalidCharacters
        case maxStationsBelowConnected(connected: Int)
        case maxStationsExceedsTotal(limit: Int)

        public var errorDescription: String? {
            switch self {
            case .emptySsid:
                return "Wi-Fi 名称不能为空"
            case .ssidTooLong(let maxBytes):
                return "Wi-Fi 名称不能超过 \(maxBytes) 字节"
            case .ssidControlCharacters:
                return "Wi-Fi 名称不能包含控制字符或换行"
            case .passwordTooShort(let min):
                return "Wi-Fi 密码至少需要 \(min) 位字符"
            case .passwordTooLong(let max):
                return "Wi-Fi 密码不能超过 \(max) 位字符"
            case .passwordInvalidCharacters:
                return "Wi-Fi 密码仅支持可见 ASCII 字符（不含中文或控制字符）"
            case .maxStationsBelowConnected(let connected):
                return "最大接入数不能小于当前已连接的 \(connected) 台设备"
            case .maxStationsExceedsTotal(let limit):
                return "主 Wi-Fi 与客人 Wi-Fi 的最大接入数之和不能超过 \(limit)"
            }
        }
    }

    public static func validateSsid(_ raw: String) -> Result<String, Error> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(ValidationError.emptySsid)
        }
        guard trimmed.utf8.count <= 32 else {
            return .failure(ValidationError.ssidTooLong(maxBytes: 32))
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.generalCategory == .control {
                return .failure(ValidationError.ssidControlCharacters)
            }
        }
        return .success(trimmed)
    }

    public static func validatePassword(_ raw: String, securityMode: WifiSecurityMode) -> Result<String, Error> {
        guard securityMode.requiresPassword else {
            return .success("")
        }
        guard raw.count >= 8 else {
            return .failure(ValidationError.passwordTooShort(min: 8))
        }
        guard raw.count <= 63 else {
            return .failure(ValidationError.passwordTooLong(max: 63))
        }
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value > 0x7E {
                return .failure(ValidationError.passwordInvalidCharacters)
            }
        }
        return .success(raw)
    }

    public static func validateMaxStations(
        _ requested: Int,
        connectedCount: Int,
        siblingMaxStations: Int,
        totalLimit: Int,
        enforceSumLimit: Bool
    ) -> Result<Int, Error> {
        if requested < max(1, connectedCount) {
            return .failure(ValidationError.maxStationsBelowConnected(connected: connectedCount))
        }
        if enforceSumLimit && requested + max(0, siblingMaxStations) > totalLimit {
            return .failure(ValidationError.maxStationsExceedsTotal(limit: totalLimit))
        }
        return .success(requested)
    }

    public static func escapeQrField(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\", ";", ",", "\"", ":":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    public static func wifiQrPayload(
        ssid: String,
        password: String,
        securityMode: WifiSecurityMode,
        hidden: Bool
    ) -> String {
        let escapedSsid = escapeQrField(ssid)
        let hiddenFlag = hidden ? "true" : "false"
        if securityMode.requiresPassword {
            let escapedPwd = escapeQrField(password)
            return "WIFI:T:\(securityMode.qrTypeToken);S:\(escapedSsid);P:\(escapedPwd);H:\(hiddenFlag);;"
        }
        return "WIFI:T:nopass;S:\(escapedSsid);H:\(hiddenFlag);;"
    }

    public static func formatRemainingTime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
    }
}
