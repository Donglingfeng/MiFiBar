import AppKit

/// Deterministic TextKit 1 configuration and width-constrained height measurement for
/// read-only release notes containers.
///
/// Always construct the backing `NSTextView` via `NSTextView(usingTextLayoutManager: false)`
/// and keep `widthTracksTextView = false` so pre-`layout()` SwiftUI `sizeThatFits` calls
/// (when `textView.frame == .zero`) never have `textContainer.containerSize.width` clobbered
/// to `-2 * insetW` by AppKit's width-tracking or lazy TextKit 2 -> TextKit 1 fallback.
@MainActor
public enum ReleaseNotesTextLayout {
    public static let maxContainerHeight: CGFloat = 10_000_000
    public static let defaultHorizontalInset: CGFloat = 10
    public static let defaultVerticalInset: CGFloat = 8
    public static let minBoxHeight: CGFloat = 24
    public static let defaultFontSize: CGFloat = 11
    public static let defaultLineSpacing: CGFloat = 2.5

    public static func configureReadOnlyTextView(_ textView: NSTextView) {
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.textContainerInset = NSSize(
            width: defaultHorizontalInset,
            height: defaultVerticalInset
        )
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.heightTracksTextView = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: maxContainerHeight, height: maxContainerHeight)
    }

    public static func makeAttributedText(_ text: String, textColor: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = defaultLineSpacing
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: defaultFontSize),
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
        return NSAttributedString(string: text, attributes: attrs)
    }

    @discardableResult
    public static func syncContainerWidth(for textView: NSTextView, boxWidth: CGFloat) -> CGFloat {
        let cleanWidth = floor(boxWidth)
        let insetW = textView.textContainerInset.width * 2
        let targetContainerW = max(16, cleanWidth - insetW)
        if let container = textView.textContainer {
            if container.widthTracksTextView {
                container.widthTracksTextView = false
            }
            if container.heightTracksTextView {
                container.heightTracksTextView = false
            }
            let targetSize = NSSize(width: targetContainerW, height: maxContainerHeight)
            if abs(container.containerSize.width - targetSize.width) > 0.25
                || abs(container.containerSize.height - targetSize.height) > 0.25 {
                container.containerSize = targetSize
            }
        }
        return targetContainerW
    }

    public static func measureDocumentHeight(textView: NSTextView, forWidth width: CGFloat) -> CGFloat {
        _ = syncContainerWidth(for: textView, boxWidth: width)
        guard let container = textView.textContainer, let layoutManager = textView.layoutManager else {
            return minBoxHeight
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let totalH = ceil(used.height + textView.textContainerInset.height * 2)
        return max(minBoxHeight, totalH)
    }

    public static func clampedHeight(documentHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        min(maxHeight, max(minBoxHeight, documentHeight))
    }
}
