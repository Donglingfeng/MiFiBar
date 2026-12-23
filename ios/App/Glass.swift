import SwiftUI

private struct Aurora: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if !solid {
                LinearGradient(colors: [.cyan.opacity(0.14), .clear, .indigo.opacity(0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                GeometryReader { frame in
                    let w = frame.size.width
                    Circle().fill(.teal.opacity(0.28)).frame(width: w * 0.85)
                        .blur(radius: 45).position(x: w * 0.9, y: 125)
                    Circle().fill(.indigo.opacity(0.22)).frame(width: w * 0.8)
                        .blur(radius: 58).position(x: 10, y: frame.size.height * 0.63)
                }
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}

private struct GlassRow: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    var body: some View {
        if solid { Color(uiColor: .secondarySystemGroupedBackground) }
        else { Color.clear.crystal(14).padding(.vertical, 1) }
    }
}

extension View {
    func glassPage() -> some View {
        scrollContentBackground(.hidden).background(Aurora())
    }

    func glassRows() -> some View {
        listRowSeparator(.hidden).listRowBackground(GlassRow())
    }

    @ViewBuilder func actionGlass() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { self.buttonStyle(.glass) }
        else { self.buttonStyle(.bordered) }
        #else
        self.buttonStyle(.bordered)
        #endif
    }
}
