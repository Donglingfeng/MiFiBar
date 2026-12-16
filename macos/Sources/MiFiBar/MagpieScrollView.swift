import AppKit
import MiFiBarCore
import SwiftUI

/// Scroll container with a thin, Magpie-style right-edge overlay scrollbar that NEVER reserves layout width.
/// Content width stays locked at the full container width (`380 pt` -> `348 pt` cards with `16 pt` symmetric margins)
/// regardless of whether the page overflows or whether macOS `AppleShowScrollBars` / external mouse uses `.legacy`.
struct MagpieScrollView<Content: View>: View {
    @Environment(\.magpieTheme) private var theme
    @StateObject private var bridge = ScrollBridge()
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .background(
                    ScrollViewIntrospector(bridge: bridge)
                        .frame(width: 0, height: 0)
                )
        }
        .overlay(alignment: .trailing) {
            MagpieOverlayBarRepresentable(bridge: bridge, isDark: theme.isDark)
                .frame(width: 11)
                .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - Bridge Between Underlying NSScrollView and Thin Overlay Bar

@MainActor
private final class ScrollBridge: ObservableObject {
    weak var scrollView: NSScrollView?
    weak var observedDocumentView: NSView?
    weak var barView: MagpieOverlayScrollBarView?
    private var scrollObservers: [NSObjectProtocol] = []
    private var docObserver: NSObjectProtocol?

    deinit {
        for token in scrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        if let docToken = docObserver {
            NotificationCenter.default.removeObserver(docToken)
        }
    }

    func attach(scrollView sv: NSScrollView) {
        guard scrollView !== sv else {
            observeDocumentViewIfNeeded(sv.documentView)
            refreshMetrics()
            return
        }
        detachObservers()
        scrollView = sv

        // Guarantee native AppKit scrollers stay off and reserve 0 pt even if system scroller preferences change.
        sv.hasVerticalScroller = false
        sv.hasHorizontalScroller = false
        sv.scrollerStyle = .overlay

        let clipView = sv.contentView
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        sv.postsFrameChangedNotifications = true

        let nc = NotificationCenter.default
        scrollObservers.append(
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshMetrics() }
            }
        )
        scrollObservers.append(
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshMetrics() }
            }
        )
        scrollObservers.append(
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: sv, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshMetrics() }
            }
        )
        observeDocumentViewIfNeeded(sv.documentView)

        barView?.scrollView = sv
        refreshMetrics()
    }

    private func observeDocumentViewIfNeeded(_ docView: NSView?) {
        guard observedDocumentView !== docView else { return }
        if let docToken = docObserver {
            NotificationCenter.default.removeObserver(docToken)
            docObserver = nil
        }
        observedDocumentView = docView
        guard let docView else { return }
        docView.postsFrameChangedNotifications = true
        docObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: docView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMetrics() }
        }
    }

    func attach(bar: MagpieOverlayScrollBarView) {
        barView = bar
        bar.scrollView = scrollView
        refreshMetrics()
    }

    func refreshMetrics() {
        guard let sv = scrollView, let bar = barView else { return }
        if sv.hasVerticalScroller {
            sv.hasVerticalScroller = false
        }
        observeDocumentViewIfNeeded(sv.documentView)
        let clipBounds = sv.contentView.bounds
        let viewHeight = clipBounds.height
        let docHeight = sv.documentView?.frame.height ?? 0
        let rawOffsetY: CGFloat
        if sv.contentView.isFlipped {
            rawOffsetY = clipBounds.origin.y
        } else {
            rawOffsetY = max(0, docHeight - viewHeight - clipBounds.origin.y)
        }
        bar.updateMetrics(viewportHeight: viewHeight, documentHeight: docHeight, offsetY: rawOffsetY)
    }

    private func detachObservers() {
        for token in scrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        scrollObservers.removeAll()
        if let docToken = docObserver {
            NotificationCenter.default.removeObserver(docToken)
            docObserver = nil
        }
        observedDocumentView = nil
    }
}

private struct ScrollViewIntrospector: NSViewRepresentable {
    let bridge: ScrollBridge

    func makeNSView(context: Context) -> IntrospectorProbeView {
        let view = IntrospectorProbeView()
        view.bridge = bridge
        return view
    }

    func updateNSView(_ nsView: IntrospectorProbeView, context: Context) {
        nsView.bridge = bridge
        if let sv = nsView.enclosingScrollView,
           (bridge.scrollView !== sv || bridge.observedDocumentView !== sv.documentView) {
            bridge.attach(scrollView: sv)
        }
    }

    final class IntrospectorProbeView: NSView {
        weak var bridge: ScrollBridge?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveScrollView()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolveScrollView()
            DispatchQueue.main.async { [weak self] in
                self?.resolveScrollView()
            }
        }

        func resolveScrollView() {
            if let sv = enclosingScrollView {
                bridge?.attach(scrollView: sv)
            }
        }
    }
}

private struct MagpieOverlayBarRepresentable: NSViewRepresentable {
    let bridge: ScrollBridge
    let isDark: Bool

    func makeNSView(context: Context) -> MagpieOverlayScrollBarView {
        let bar = MagpieOverlayScrollBarView()
        bar.isDark = isDark
        bridge.attach(bar: bar)
        return bar
    }

    func updateNSView(_ nsView: MagpieOverlayScrollBarView, context: Context) {
        if nsView.isDark != isDark {
            nsView.isDark = isDark
            nsView.needsDisplay = true
        }
        if bridge.barView !== nsView || nsView.scrollView !== bridge.scrollView {
            bridge.attach(bar: nsView)
        }
    }
}

// MARK: - AppKit Thin Overlay Scrollbar View (Zero Layout Impact, Wheel Pass-Through & Draggable)

@MainActor
final class MagpieOverlayScrollBarView: NSView {
    weak var scrollView: NSScrollView?
    var isDark: Bool = false

    private var viewportHeight: CGFloat = 0
    private var documentHeight: CGFloat = 0
    private var offsetY: CGFloat = 0

    private var isHovering: Bool = false
    private var isDragging: Bool = false
    private var dragGrabOffsetInThumb: CGFloat = 0
    private var trackingAreaRef: NSTrackingArea?

    private let topInset: CGFloat = 2.0
    private let bottomInset: CGFloat = 4.0
    private let trailingInset: CGFloat = 3.5

    override var isFlipped: Bool { true }

    private var isScrollable: Bool {
        viewportHeight > 16.0 && documentHeight > viewportHeight + 1.0
    }

    func updateMetrics(viewportHeight: CGFloat, documentHeight: CGFloat, offsetY: CGFloat) {
        if abs(self.viewportHeight - viewportHeight) < 0.25,
           abs(self.documentHeight - documentHeight) < 0.25,
           abs(self.offsetY - offsetY) < 0.25 {
            return
        }
        self.viewportHeight = viewportHeight
        self.documentHeight = documentHeight
        self.offsetY = offsetY
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isScrollable else { return nil }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        if let sv = scrollView {
            sv.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        if isScrollable { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        if !isDragging { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        guard isScrollable, let geo = computeThumbGeometry() else { return }
        let loc = convert(event.locationInWindow, from: nil)
        isDragging = true
        if loc.y >= geo.thumbTop && loc.y <= geo.thumbTop + geo.thumbHeight {
            dragGrabOffsetInThumb = loc.y - geo.thumbTop
        } else {
            // Clicking empty track centers thumb around clicked point and scrolls immediately
            dragGrabOffsetInThumb = geo.thumbHeight * 0.5
            scrollToThumbTop(loc.y - dragGrabOffsetInThumb, geometry: geo)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, isScrollable, let geo = computeThumbGeometry() else { return }
        let loc = convert(event.locationInWindow, from: nil)
        scrollToThumbTop(loc.y - dragGrabOffsetInThumb, geometry: geo)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            needsDisplay = true
        }
    }

    private func scrollToThumbTop(_ proposedTop: CGFloat, geometry geo: ThumbGeometry) {
        guard let sv = scrollView, geo.maxThumbTravel > 0.5 else { return }
        let clampedTravel = min(geo.maxThumbTravel, max(0, proposedTop - topInset))
        let fraction = clampedTravel / geo.maxThumbTravel
        let maxContentOffset = max(0, documentHeight - viewportHeight)
        let targetY: CGFloat
        if sv.contentView.isFlipped {
            targetY = fraction * maxContentOffset
        } else {
            targetY = (1.0 - fraction) * maxContentOffset
        }
        sv.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        sv.reflectScrolledClipView(sv.contentView)
    }

    private struct ThumbGeometry {
        var thumbTop: CGFloat
        var thumbHeight: CGFloat
        var maxThumbTravel: CGFloat
    }

    private func computeThumbGeometry() -> ThumbGeometry? {
        guard isScrollable else { return nil }
        let trackHeight = max(0, bounds.height - topInset - bottomInset)
        guard trackHeight > 12 else { return nil }

        let maxOffset = max(1, documentHeight - viewportHeight)
        let overscroll: CGFloat
        if offsetY < 0 {
            overscroll = -offsetY
        } else if offsetY > maxOffset {
            overscroll = offsetY - maxOffset
        } else {
            overscroll = 0
        }

        let baseThumb = max(28.0, min(trackHeight, trackHeight * (viewportHeight / documentHeight)))
        let shrunkThumb = max(18.0, min(trackHeight, baseThumb - overscroll * 0.45))
        let travel = max(0, trackHeight - shrunkThumb)
        let clampedFraction = min(1.0, max(0.0, offsetY / maxOffset))
        let top = topInset + travel * clampedFraction
        return ThumbGeometry(thumbTop: top, thumbHeight: shrunkThumb, maxThumbTravel: travel)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let geo = computeThumbGeometry() else { return }
        let active = isHovering || isDragging
        let thumbWidth: CGFloat = active ? 4.5 : 3.5
        let x = max(0, bounds.width - trailingInset - thumbWidth)
        let rect = NSRect(x: x, y: geo.thumbTop, width: thumbWidth, height: geo.thumbHeight)

        let alpha: CGFloat = active ? 0.68 : (isDark ? 0.40 : 0.45)
        let baseColor = isDark
            ? NSColor(srgbRed: 0.61, green: 0.64, blue: 0.69, alpha: alpha)
            : NSColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: alpha)

        baseColor.setFill()
        let path = NSBezierPath(roundedRect: rect, xRadius: thumbWidth * 0.5, yRadius: thumbWidth * 0.5)
        path.fill()
    }
}

// MARK: - Thin Overlay NSScroller for Embedded AppKit NSTextView (SMS Editor)

final class MagpieThinOverlayScroller: NSScroller {
    var isDark: Bool = false

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        8
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Transparent slot: never draw legacy track background.
    }

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard knobRect.height > 4 else { return }
        let width: CGFloat = 3.0
        let drawRect = NSRect(
            x: knobRect.maxX - width - 2.0,
            y: knobRect.minY + 1.0,
            width: width,
            height: max(4, knobRect.height - 2.0)
        )
        let color = isDark
            ? NSColor(srgbRed: 0.61, green: 0.64, blue: 0.69, alpha: 0.42)
            : NSColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: 0.45)
        color.setFill()
        NSBezierPath(roundedRect: drawRect, xRadius: width * 0.5, yRadius: width * 0.5).fill()
    }
}

// MARK: - Height-Capped Read-Only Release Notes Box (Adaptive Height + Boundary Wheel Pass-Through)

/// Read-only multiline text container with adaptive height up to `maxHeight`:
/// - Short text (`<= maxHeight`): shrinks to exact text height with zero blank space and zero scrollbar.
/// - Long text (`> maxHeight`): caps at `maxHeight`, displays the zero-gutter `MagpieOverlayScrollBarView`
///   (immune to `AppleShowScrollBars=Always` / external mouse `.legacy` scrollers), never steals first-responder focus,
///   and forwards boundary wheel/trackpad gestures to the enclosing `SettingsView` scroll view without trapping scroll.
struct MagpieReleaseNotesBox: NSViewRepresentable {
    let text: String
    var maxHeight: CGFloat = 124
    @Environment(\.magpieTheme) private var theme

    func makeNSView(context: Context) -> CappedReleaseNotesNSView {
        let view = CappedReleaseNotesNSView()
        view.apply(text: text, textColor: NSColor(theme.text), isDark: theme.isDark)
        return view
    }

    func updateNSView(_ nsView: CappedReleaseNotesNSView, context: Context) {
        nsView.apply(text: text, textColor: NSColor(theme.text), isDark: theme.isDark)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CappedReleaseNotesNSView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? 320
        guard proposedWidth.isFinite, proposedWidth > 24 else { return nil }
        let docHeight = nsView.measuredDocumentHeight(forWidth: proposedWidth)
        let clampedHeight = ReleaseNotesTextLayout.clampedHeight(documentHeight: docHeight, maxHeight: maxHeight)
        return CGSize(width: proposedWidth, height: clampedHeight)
    }
}

@MainActor
final class CappedReleaseNotesNSView: NSView {
    private let scrollView = PassThroughNotesScrollView()
    private let textView = NonFocusableNotesTextView(usingTextLayoutManager: false)
    private let barView = MagpieOverlayScrollBarView()
    private var clipBoundsObserver: NSObjectProtocol?

    private var currentText: String = ""
    private var lastAppliedIsDark: Bool?
    private var lastMeasuredWidth: CGFloat = -1
    private var cachedDocHeight: CGFloat = ReleaseNotesTextLayout.minBoxHeight

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupSubviews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupSubviews()
    }

    deinit {
        if let token = clipBoundsObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func setupSubviews() {
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none

        ReleaseNotesTextLayout.configureReadOnlyTextView(textView)

        scrollView.documentView = textView
        barView.scrollView = scrollView

        addSubview(scrollView)
        addSubview(barView)

        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        clipBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshBarMetrics()
            }
        }
    }

    func apply(text: String, textColor: NSColor, isDark: Bool) {
        let textChanged = (currentText != text)
        let darkChanged = (lastAppliedIsDark != isDark)

        if darkChanged {
            lastAppliedIsDark = isDark
            barView.isDark = isDark
            barView.needsDisplay = true
        }

        if textChanged {
            currentText = text
            lastMeasuredWidth = -1
            textView.textStorage?.setAttributedString(
                ReleaseNotesTextLayout.makeAttributedText(text, textColor: textColor)
            )
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            invalidateIntrinsicContentSize()
            needsLayout = true
        } else if let storage = textView.textStorage, storage.length > 0 {
            let existingColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            if existingColor != textColor {
                storage.addAttribute(.foregroundColor, value: textColor, range: NSRange(location: 0, length: storage.length))
                textView.needsDisplay = true
            }
        }
    }

    func measuredDocumentHeight(forWidth width: CGFloat) -> CGFloat {
        let cleanWidth = floor(width)
        if abs(cleanWidth - lastMeasuredWidth) < 0.5 {
            ReleaseNotesTextLayout.syncContainerWidth(for: textView, boxWidth: cleanWidth)
            return cachedDocHeight
        }
        let totalH = ReleaseNotesTextLayout.measureDocumentHeight(textView: textView, forWidth: cleanWidth)
        lastMeasuredWidth = cleanWidth
        cachedDocHeight = totalH
        return cachedDocHeight
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let barW: CGFloat = 10
        barView.frame = NSRect(x: max(0, bounds.width - barW), y: 0, width: barW, height: bounds.height)

        let docW = max(16, bounds.width)
        ReleaseNotesTextLayout.syncContainerWidth(for: textView, boxWidth: docW)
        let docH = max(bounds.height, measuredDocumentHeight(forWidth: docW))
        if abs(textView.frame.width - docW) > 0.25 || abs(textView.frame.height - docH) > 0.25 {
            textView.frame = NSRect(x: 0, y: 0, width: docW, height: docH)
        }
        if docH <= bounds.height + 0.5, scrollView.contentView.bounds.origin.y != 0 {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        refreshBarMetrics()
    }

    private func refreshBarMetrics() {
        if scrollView.hasVerticalScroller {
            scrollView.hasVerticalScroller = false
        }
        let clipBounds = scrollView.contentView.bounds
        let viewH = clipBounds.height
        let docH = textView.frame.height
        let offsetY: CGFloat
        if scrollView.contentView.isFlipped {
            offsetY = clipBounds.origin.y
        } else {
            offsetY = max(0, docH - viewH - clipBounds.origin.y)
        }
        barView.updateMetrics(viewportHeight: viewH, documentHeight: docH, offsetY: offsetY)
    }
}

private final class NonFocusableNotesTextView: NSTextView {
    override var acceptsFirstResponder: Bool { false }

    override func resetCursorRects() {
        // Keep standard arrow cursor on read-only non-selectable release notes.
    }
}

private final class PassThroughNotesScrollView: NSScrollView {
    private var currentVerticalOffset: CGFloat {
        let clipBounds = contentView.bounds
        let docH = documentView?.frame.height ?? 0
        if contentView.isFlipped {
            return clipBounds.origin.y
        }
        return max(0, docH - clipBounds.height - clipBounds.origin.y)
    }

    private func forwardToOuterScrollView(_ event: NSEvent) {
        if let outer = superview?.enclosingScrollView {
            outer.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let viewH = contentView.bounds.height
        let docH = documentView?.frame.height ?? 0
        let maxOffset = docH - viewH

        // When notes fit completely without scrolling, pass 100% of wheel/momentum events to SettingsView.
        guard maxOffset > 0.5 else {
            forwardToOuterScrollView(event)
            return
        }

        // Pass predominantly horizontal gestures upstream.
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else {
            forwardToOuterScrollView(event)
            return
        }

        let offsetY = currentVerticalOffset
        let atTop = offsetY <= 0.5
        let atBottom = offsetY >= maxOffset - 0.5

        // AppKit convention: scrollingDeltaY > 0 scrolls up toward top; scrollingDeltaY < 0 scrolls down toward bottom.
        if (atTop && event.scrollingDeltaY > 0) || (atBottom && event.scrollingDeltaY < 0) {
            // Forward active finger / mouse-wheel input to SettingsView; absorb coasting momentum at boundary so card stays steady.
            if event.momentumPhase.isEmpty {
                forwardToOuterScrollView(event)
            }
            return
        }

        super.scrollWheel(with: event)
    }
}
