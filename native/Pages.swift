// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import PDFKit

// Recolor the preview only. Exclusion with a near-white source gives dark
// paper and soft white type without rasterizing the PDF into another bitmap.
func shadePaper(in context: CGContext, rect: NSRect) {
    context.saveGState()
    context.setBlendMode(.exclusion)
    context.setFillColor(CGColor(gray: 0.90, alpha: 1))
    context.fill(rect)
    context.restoreGState()
}

// A plain AppKit scroll view avoids PDFView's automatic construction of a
// tagged accessibility tree. On some PDFs that path traps in CoreGraphics.
// PDFKit still draws the original vector pages. Only visible pages are drawn.
final class Pages: NSView {
    override var isFlipped: Bool { true }
    var document: PDFDocument?
    var frames: [NSRect] = []
    var current = 0
    var darkPaper = false { didSet { needsDisplay = true } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "PDF" }
    override func accessibilityValue() -> Any? {
        guard let document, frames.indices.contains(current) else { return "" }
        return document.page(at: current)?.string ?? ""
    }

    func page(at y: CGFloat) -> Int {
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].maxY + 5 < y { low = mid + 1 } else { high = mid }
        }
        return min(low, frames.count - 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let document, !frames.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let first = page(at: dirtyRect.minY)
        let last = page(at: dirtyRect.maxY)
        for i in first...last {
            let rect = frames[i]
            guard rect.intersects(dirtyRect), let pdfPage = document.page(at: i) else { continue }
            let bounds = pdfPage.bounds(for: .cropBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            context.saveGState()
            context.setFillColor(NSColor.white.cgColor)
            context.fill(rect)
            context.clip(to: rect)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: rect.width / bounds.width, y: -rect.height / bounds.height)
            pdfPage.draw(with: .cropBox, to: context)
            context.restoreGState()
            if darkPaper { shadePaper(in: context, rect: rect) }
            context.restoreGState()
        }
    }
}

final class PreviewPDFView: NSScrollView {
    let pages = Pages()
    private var sizes: [NSSize] = []
    private var zoom: CGFloat = 1
    private var arranging = false
    private var layoutSize = NSSize.zero
    var fitWidth = true
    var onPageChange: ((Int) -> Void)?
    var onViewportChange: (() -> Void)?
    var document: PDFDocument? {
        get { pages.document }
        set {
            pages.document = newValue
            zoom = 1
            pages.current = 0
            sizes = (0..<(newValue?.pageCount ?? 0)).map { i in
                let size = newValue?.page(at: i)?.bounds(for: .cropBox).size ?? .zero
                return size.width > 0 && size.height > 0 ? size : NSSize(width: 612, height: 792)
            }
            arrange()
        }
    }

    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        // macOS can reserve real space for a scrollbar. Never install a
        // horizontal one while the page fits, even on "Always show" systems.
        hasHorizontalScroller = false
        autohidesScrollers = false
        backgroundColor = .underPageBackgroundColor
        documentView = pages
        contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.frameDidChangeNotification, object: contentView)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { fatalError() }

    // AppKit can tile the clip view a run-loop pass after changing the window
    // or installing a legacy scrollbar. Its final width is authoritative.
    @objc private func viewportChanged() {
        if !sizes.isEmpty && contentView.bounds.size != layoutSize { arrange() }
        DispatchQueue.main.async { [weak self] in self?.onViewportChange?() }
    }

    private func arrange() {
        guard !arranging else { return }
        arranging = true
        if hasHorizontalScroller != (zoom > 1.0001) { hasHorizontalScroller = zoom > 1.0001 }
        let area = contentView.bounds.size
        layoutSize = area
        let width = max(1, area.width * max(1, zoom))
        var y: CGFloat = 0
        pages.frames = sizes.map { size in
            // Each page has its own crop box, including landscape inserts.
            let w = fitWidth ? area.width * zoom : min(area.width, area.height * size.width / size.height) * zoom
            let h = w * size.height / size.width
            let rect = NSRect(x: (width - w) / 2, y: y, width: w, height: h)
            y = rect.maxY + 10
            return rect
        }
        if let last = pages.frames.last {
            // Make the final page reachable even with several short pages
            // on screen. Do not append a trailing inter-page gap.
            y = max(last.maxY, last.midY + area.height - readingOffset)
        }
        pages.setFrameSize(NSSize(width: width, height: max(area.height, y)))
        pages.needsDisplay = true
        arranging = false
        jump(to: pages.current)
    }

    // A short first page is now flush with the top. On a tall viewport keep
    // the reading point inside it, so page 1 remains selectable at any zoom.
    private var readingOffset: CGFloat {
        min(contentView.bounds.height, pages.frames.first?.height ?? 0) / 2
    }

    @objc private func scrolled() {
        guard !arranging, !pages.frames.isEmpty else { return }
        let row = pages.page(at: contentView.bounds.minY + readingOffset)
        if pages.current != row {
            pages.current = row
            NSAccessibility.post(element: pages, notification: .valueChanged)
        }
        onPageChange?(row)
    }

    func jump(to row: Int) {
        guard pages.frames.indices.contains(row) else { return }
        let rect = pages.frames[row]
        let offset = min(rect.minY, rect.midY - readingOffset)
        contentView.scroll(to: NSPoint(x: max(0, rect.midX - contentView.bounds.width / 2), y: max(0, offset)))
        reflectScrolledClipView(contentView)
        scrolled()
    }

    func atEdge(_ direction: Int) -> Bool {
        guard let last = pages.frames.last else { return false }
        return direction < 0 ? contentView.bounds.minY <= 1 : contentView.bounds.maxY >= last.maxY - 1
    }

    func showEnd() {
        guard !pages.frames.isEmpty else { return }
        jump(to: pages.frames.count - 1)
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: pages.frame.height - contentView.bounds.height))
        reflectScrolledClipView(contentView)
        scrolled()
    }

    func resize(by factor: CGFloat) {
        zoom = factor == 0 ? 1 : min(5, max(0.4, zoom * factor))
        arrange()
    }
}
