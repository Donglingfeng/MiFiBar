import Foundation

func usageText(_ gb: Double) -> String {
    guard gb.isFinite, gb >= 0 else { return "—" }
    if gb == 0 { return "0 MB" }
    if gb < 0.01 / 1024 { return "<0.01 MB" }
    let value = gb < 1 ? gb * 1024 : gb
    return value.formatted(.number.precision(.fractionLength(0...2))) + (gb < 1 ? " MB" : " GB")
}

func rate(_ value: Double?) -> String {
    guard let value, value.isFinite, value >= 0 else { return "—" }
    if value == 0 { return "0" }
    if value < 0.01 { return "<0.01" }
    if value < 1 { return String(format: "%.2f", value) }
    return String(format: value >= 100 ? "%.0f" : "%.1f", value)
}
