import Foundation

enum DeviceBrand: String, CaseIterable {
    case apple, samsung, xiaomi, huawei, honor, oppo, vivo, oneplus, google, sony, dell, lenovo, asus, nintendo, tplink

    var name: String {
        switch self {
        case .apple: "Apple"
        case .samsung: "三星"
        case .xiaomi: "小米"
        case .huawei: "华为"
        case .honor: "荣耀"
        case .oppo: "OPPO"
        case .vivo: "vivo"
        case .oneplus: "一加"
        case .google: "Google"
        case .sony: "索尼"
        case .dell: "戴尔"
        case .lenovo: "联想"
        case .asus: "华硕"
        case .nintendo: "任天堂"
        case .tplink: "TP-Link"
        }
    }

    static func load(_ data: String) -> [String: DeviceBrand] {
        var result: [String: DeviceBrand] = [:]
        for line in data.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard let first = fields.first, let brand = DeviceBrand(rawValue: String(first)) else { continue }
            for prefix in fields.dropFirst() { result[String(prefix)] = brand }
        }
        return result
    }

    private static let vendors: [String: DeviceBrand] = {
        guard let url = Bundle.main.url(forResource: "Vendors", withExtension: "txt"),
              let data = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return load(data)
    }()

    static func lookup(_ mac: String, in table: [String: DeviceBrand] = vendors) -> DeviceBrand? {
        let hex = mac.filter { $0 != ":" && $0 != "-" }.uppercased()
        // The locally administered and multicast bits both disqualify a vendor match.
        guard hex.count == 12, hex.allSatisfy(\.isHexDigit),
              let byte = UInt8(hex.prefix(2), radix: 16), byte & 3 == 0 else { return nil }
        for length in [9, 7, 6] {
            if let brand = table[String(hex.prefix(length))] { return brand }
        }
        return nil
    }
}

enum DeviceKind: String, CaseIterable {
    case phone = "手机", tablet = "平板", laptop = "电脑", tv = "电视", console = "游戏机"
    case watch = "手表", audio = "音箱", camera = "摄像头", network = "网络设备", unknown = "未知设备"

    var icon: String {
        switch self {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .laptop: "laptopcomputer"
        case .tv: "tv"
        case .console: "gamecontroller"
        case .watch: "applewatch"
        case .audio: "hifispeaker"
        case .camera: "web.camera"
        case .network: "wifi.router"
        case .unknown: "questionmark"
        }
    }

    static func guess(_ name: String) -> DeviceKind {
        let value = name.lowercased()
        let rules: [(DeviceKind, [String])] = [
            (.tablet, ["ipad", "tablet", "平板", "matepad"]), (.watch, ["watch", "手表"]),
            (.tv, ["tv", "电视"]), (.console, ["playstation", "nintendo", "xbox", "ps5"]),
            (.audio, ["homepod", "speaker", "音箱"]), (.camera, ["camera", "摄像"]),
            (.laptop, ["macbook", "mac-mini", "imac", "macmini", "laptop", "desktop", "电脑", "thinkpad"]),
            (.network, ["router", "路由"]), (.phone, ["iphone", "手机", "phone", "pixel", "redmi"])
        ]
        return rules.first { $0.1.contains(where: { value.contains($0) }) }?.0 ?? .unknown
    }
}
