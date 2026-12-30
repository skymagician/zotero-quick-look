// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import PDFKit

// Thumbnail rendering gets its own PDFDocument and serial queue so it never
// competes with PDFView for the same PDFPage during a scroll.
private final class ThumbnailSource {
    let queue = OperationQueue()
    private let url: URL
    private lazy var document = PDFDocument(url: url)
    private let images = NSCache<NSNumber, NSImage>()

    init(_ url: URL) {
        self.url = url
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        images.countLimit = 60
    }

    func fill(_ cell: ThumbnailCell, page: Int) {
        let key = NSNumber(value: page)
        cell.request?.cancel()
        cell.picture.image = images.object(forKey: key)
        cell.label.stringValue = String(page + 1)
        guard cell.picture.image == nil else { return }
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task, weak cell] in
            guard let self, let task, !task.isCancelled,
                  let page = self.document?.page(at: page) else { return }
            let image = page.thumbnail(of: NSSize(width: 196, height: 246), for: .cropBox)
            self.images.setObject(image, forKey: key)
            DispatchQueue.main.async {
                guard let cell, cell.request === task, !task.isCancelled else { return }
                cell.picture.image = image
            }
        }
        cell.request = task
        queue.addOperation(task)
    }
}

private final class ThumbnailImage: NSImageView {
    var darkPaper = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard darkPaper, let size = image?.size, size.width > 0, size.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        shadePaper(in: context, rect: NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
    }
}

private final class ThumbnailCell: NSView {
    var request: Operation?
    let picture = ThumbnailImage()
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        picture.imageScaling = .scaleProportionallyUpOrDown
        label.alignment = .center
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        addSubview(picture)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        picture.frame = bounds.insetBy(dx: 10, dy: 8).divided(atDistance: 20, from: .minYEdge).remainder
        label.frame = NSRect(x: 0, y: 5, width: bounds.width, height: 16)
    }
}

private final class ThumbnailRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        ring.fill()
        NSColor.controlAccentColor.setStroke()
        ring.lineWidth = 2
        ring.stroke()
    }
}

final class Thumbnails: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    let table = NSTableView()
    var onClick: ((Int) -> Void)?
    var darkPaper = false {
        didSet {
            table.enumerateAvailableRowViews { row, _ in
                (row.view(atColumn: 0) as? ThumbnailCell)?.picture.darkPaper = self.darkPaper
            }
        }
    }
    private var count = 0
    private var source: ThumbnailSource?
    private let cellID = NSUserInterfaceItemIdentifier("page")

    override init() {
        super.init()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: cellID)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 154
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.focusRingType = .none
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(selectThumbnail)
        scroll.documentView = table
    }

    func load(_ url: URL?, count: Int) {
        source?.queue.cancelAllOperations()
        source = url.map(ThumbnailSource.init)
        self.count = count
        table.reloadData()
    }

    func follow(_ index: Int) {
        guard index >= 0 && index < count else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    @objc private func selectThumbnail() {
        if table.clickedRow >= 0 { onClick?(table.clickedRow) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ThumbnailRow()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: cellID, owner: self) as? ThumbnailCell ?? ThumbnailCell()
        cell.identifier = cellID
        cell.picture.darkPaper = darkPaper
        source?.fill(cell, page: row)
        return cell
    }
}
