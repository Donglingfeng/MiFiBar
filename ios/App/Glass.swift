import SwiftUI
import UIKit

extension Color {
    /// Interactive controls and the download series use pure Apple System Blue.
    static let downlink = Color(uiColor: .systemBlue)

    /// Upload series uses vivid violet-purple, paired with a dashed stroke in charts
    /// so download/upload stay clearly distinct from each other and from alert states.
    static let uplink = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 0.84, green: 0.60, blue: 1.0, alpha: 1)
                : UIColor(red: 0.75, green: 0.45, blue: 1.0, alpha: 1)
        }
        return highContrast
            ? UIColor(red: 0.44, green: 0.15, blue: 0.72, alpha: 1)
            : UIColor(red: 0.56, green: 0.24, blue: 0.85, alpha: 1)
    })

    /// Healthy / good signal status (accessible pure Apple Green, no teal or cyan cast).
    static let signalGood = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 0.25, green: 0.88, blue: 0.42, alpha: 1)
                : .systemGreen
        }
        return highContrast
            ? UIColor(red: 0.08, green: 0.42, blue: 0.17, alpha: 1)
            : UIColor(red: 0.12, green: 0.54, blue: 0.24, alpha: 1)
    })

    /// Caution / fair signal and advisory warning states.
    static let caution = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 1.0, green: 0.70, blue: 0.25, alpha: 1)
                : .systemOrange
        }
        return highContrast
            ? UIColor(red: 0.60, green: 0.26, blue: 0.0, alpha: 1)
            : UIColor(red: 0.76, green: 0.35, blue: 0.0, alpha: 1)
    })

    /// Critical / poor signal, over-quota, and error states.
    static let critical = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 1.0, green: 0.41, blue: 0.38, alpha: 1)
                : .systemRed
        }
        return highContrast
            ? UIColor(red: 0.67, green: 0.07, blue: 0.09, alpha: 1)
            : UIColor(red: 0.82, green: 0.14, blue: 0.14, alpha: 1)
    })
}

extension SignalGrade {
    var tintColor: Color {
        switch self {
        case .excellent, .good: .signalGood
        case .fair: .caution
        case .poor: .critical
        }
    }
}

extension View {
    // NavigationStack and TabView supply their own system material. Only style actions here.
    @ViewBuilder func primaryAction() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
        #else
        self.buttonStyle(.borderedProminent)
        #endif
    }

    func glassPage() -> some View {
        self
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
    }

    func neutralTag() -> some View {
        font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

struct AccessHint: View {
    @EnvironmentObject private var m: Dashboard

    var body: some View {
        if m.info?.writeSupportTier == .verified {
            Button { m.page = .settings } label: {
                Label("只读模式，登录后可管理", systemImage: "lock")
                    .font(.subheadline)
            }
        } else {
            Text("当前机型仅支持查看").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
