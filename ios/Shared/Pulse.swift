import Foundation
import ActivityKit
import SwiftUI

struct PulseAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var network: String
        var band: String
        var down: Double?
        var up: Double?
        var rsrp: Double?
        var sinr: Double?
        var temperature: Int?
        var bytes: UInt64?
        var sampled: Date
        var paused = false

        init(_ s: OverviewSnapshot, at date: Date) {
            network = s.networkBadge
            band = s.primaryBand ?? ""
            down = s.downloadMbps.flatMap { $0.isFinite ? $0 : nil }
            up = s.uploadMbps.flatMap { $0.isFinite ? $0 : nil }
            rsrp = s.rsrp.flatMap { $0.isFinite ? $0 : nil }
            sinr = s.sinr.flatMap { $0.isFinite ? $0 : nil }
            temperature = s.cpuTempC
            bytes = s.hasValidDeviceRawBytes == true ? s.deviceRawUsedBytes : nil
            sampled = date
        }

        var title: String { [network, band].filter { !$0.isEmpty }.joined(separator: " · ") }
        var level: String { rsrp.map { String(format: "%.0f dBm", $0) } ?? "—" }
        var quality: String { sinr.map { String(format: "%.1f dB", $0) } ?? "—" }
        var usage: String { bytes.map { String(format: "%.2f GB", Double($0) / 1073741824) } ?? "—" }
    }
    let device: String
}

typealias Pulse = PulseAttributes.ContentState

func rate(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: value >= 100 ? "%.0f" : "%.1f", value)
}

extension View {
    @ViewBuilder func crystal(_ radius: CGFloat = 20, tinted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(tinted ? .regular.tint(Color.teal.opacity(0.22)) : .regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
        #else
        self.background(.ultraThinMaterial, in: shape)
        #endif
    }
}
