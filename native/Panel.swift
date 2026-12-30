// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import PDFKit
import Quartz

private final class PreviewSurface: NSView {
    var onAppearanceChange: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

// Keep momentum and the tail of a wheel burst in the document where they
// began. A fresh gesture or a reverse turn can cross the next boundary.
struct WheelGate {
    private var lastTime: TimeInterval = -.infinity
    private var lastDirection = 0
    private var fresh = true
    private(set) var suppress = false

    mutating func begin(_ direction: Int, time: TimeInterval, phase: NSEvent.Phase,
                        momentum: NSEvent.Phase, precise: Bool) -> Bool {
        let gap = time - lastTime
        lastTime = time
        guard momentum.isEmpty else { return false }
        if phase.contains(.began) || phase.contains(.mayBegin) ||
            (phase.isEmpty && (gap > 0.25 || direction != lastDirection)) {
            fresh = true
            suppress = false
        }
        guard direction != 0, !suppress, !phase.contains(.ended), !phase.contains(.cancelled) else { return false }
        lastDirection = direction
        defer { fresh = false }
        return fresh || (!precise && phase.isEmpty)
    }

    mutating func crossed() { suppress = true }
}

// A non-activating NSPanel leaves all keyboard input with Zotero. Even after
// clicking a thumbnail, the library's item tree remains the first responder.
final class PreviewPanel: NSPanel, NSWindowDelegate {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    let pdf = PreviewPDFView()
    let thumbnails = Thumbnails()
    let counter = NSTextField(labelWithString: "")
    private let bar = NSStackView()
    private let tools = NSStackView()
    private let filesBar = NSStackView()
    private let fileCounter = NSButton()
    private lazy var previousAttachment = button("chevron.backward", zh ? "上一份附件或笔记  [" : "Previous file or note  [", #selector(previousFile))
    private lazy var nextAttachment = button("chevron.forward", zh ? "下一份附件或笔记  ]" : "Next file or note  ]", #selector(nextFile))
    private let empty = NSTextField(labelWithString: "")
    private let separator = NSBox()
    private var quickLook: QLPreviewView?
    private(set) var snapshot: Snapshot?
    private var sidebarButton: NSButton!
    private let hint = NSTextField(labelWithString: "")
    private(set) lazy var paperButton = button("moon.fill", "", #selector(togglePaper))
    private(set) lazy var expandButton = button("arrow.up.left.and.arrow.down.right", "", #selector(toggleExpansion))
    let openWith: OpenWith
    private(set) lazy var openWithButton = button("arrow.up.forward.app", zh ? "打开方式" : "Open With", #selector(chooseApp))
    private var darkOverride: Bool?
    private var webDarkOverride: Bool?
    private var restoreFrame: NSRect?
    private var changingExpansion = false
    private var entries: [PreviewEntry] = []
    private var revision: Int?
    private var current: PreviewEntry? { entries.indices.contains(index) ? entries[index] : nil }
    var onRequestNote: ((Int) -> Void)?
    private var index = 0
    private var wheel = WheelGate()
    private var page = -1
    private var showSidebar = true
    private var positioned = false
    private var settings = PreviewSettings()
    private var lastFrame: NSRect?
    private var initialScrollWidth: CGFloat?
    private let topGlass = NSVisualEffectView()
    private let sideGlass = NSVisualEffectView()
    private let sidebarWidth: CGFloat = 120
    var onFrameChange: (([Int]) -> Void)?
    var onPreviewChange: ((Bool) -> Void)?
    private let zh: Bool

    init(chinese: Bool) {
        zh = chinese
        openWith = OpenWith(chinese: chinese)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 790, height: 850),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        isMovableByWindowBackground = false
        minSize = PreviewSettings.minimum
        titlebarAppearsTransparent = true
        let body = PreviewSurface(frame: contentView!.bounds)
        contentView = body
        body.onAppearanceChange = { [weak self] in self?.updateTheme() }
        // Include the title bar in the same rounded surface as the sidebar
        // and page. The native title and window buttons remain above it.
        body.wantsLayer = true
        body.layer?.cornerRadius = 17
        body.layer?.cornerCurve = .continuous
        body.layer?.masksToBounds = true
        for glass in [topGlass, sideGlass] {
            glass.blendingMode = .behindWindow
            glass.material = .sidebar
            glass.state = .active
            body.addSubview(glass)
        }
        pdf.onPageChange = { [weak self] in self?.updatePage($0) }
        pdf.onViewportChange = { [weak self] in self?.adjustForScroller() }
        thumbnails.onClick = { [weak self] in self?.jump(to: $0) }
        empty.font = .systemFont(ofSize: 15)
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        separator.boxType = .separator
        for view in [pdf, thumbnails.scroll, empty, bar, separator] as [NSView] {
            body.addSubview(view)
        }
        makeToolbar()
    }

    // Zotero supplies screen coordinates in points measured from the primary
    // screen's top left. Keep the titles on the left of the library visible.
    private func position(_ anchor: [CGFloat]?, page: NSSize?) {
        guard !positioned else { return }
        var screen = NSScreen.main
        if let a = anchor, a.count == 2, let primary = NSScreen.screens.first {
            let point = NSPoint(x: a[0], y: primary.frame.maxY - a[1])
            screen = NSScreen.screens.first { $0.frame.contains(point) } ?? screen
        }
        let priorScreen = settings.saved.flatMap { saved in NSScreen.screens.first { $0.displayNumber == saved[0] } }
        guard let area = (priorScreen ?? screen)?.visibleFrame else { center(); return }
        let scroller = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let chrome = NSSize(width: (showSidebar ? sidebarWidth : 0) + scroller,
                            height: frame.height - contentLayoutRect.height + 41)
        let target = settings.initialFrame(in: area, page: page, chrome: chrome, restore: priorScreen != nil)
        setFrame(target, display: false)
        lastFrame = frame
        positioned = true
        if priorScreen == nil, page != nil, settings.width == 0 {
            initialScrollWidth = scroller
        }
    }

    // The first visible window can make AppKit switch from overlay to
    // permanent scrollers. Account for the exact inset before the first drag.
    private func adjustForScroller() {
        guard let estimate = initialScrollWidth, let area = screen?.visibleFrame,
              frame == lastFrame, !inLiveResize else { return }
        let actual = pdf.frame.width - pdf.contentView.frame.width
        guard actual >= 0, actual < 40, abs(actual - estimate) > 0.5 else { return }
        initialScrollWidth = nil
        var target = frame
        let delta = min(area.width - target.width, actual - estimate)
        target.size.width += delta
        if settings.position == "right" { target.origin.x -= delta }
        if settings.position == "center" { target.origin.x -= (delta / 2).rounded() }
        lastFrame = target
        setFrame(target, display: false)
        lastFrame = frame
    }

    // Initial placement, item switches and hiding the preview are not manual edits.
    private func frameChanged() {
        guard positioned, isVisible, !changingExpansion, frame != lastFrame else { return }
        if restoreFrame != nil {
            restoreFrame = nil
            updateExpandButton()
        }
        initialScrollWidth = nil
        guard settings.remember else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveFrameChange), object: nil)
        perform(#selector(saveFrameChange), with: nil, afterDelay: 0.12)
    }

    @objc private func saveFrameChange() {
        guard positioned, settings.remember, !changingExpansion, restoreFrame == nil,
              frame != lastFrame, let screen else { return }
        let area = screen.visibleFrame
        lastFrame = frame
        onFrameChange?([screen.displayNumber, Int((frame.minX - area.minX).rounded()),
                        Int((area.maxY - frame.maxY).rounded()), Int(frame.width.rounded()), Int(frame.height.rounded())])
    }

    private func updateExpandButton() {
        let expanded = restoreFrame != nil
        let label = expanded ? (zh ? "还原窗口" : "Restore window") : (zh ? "放大窗口" : "Expand window")
        let symbol = expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        expandButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        expandButton.toolTip = label + (zh ? "（按住 ⌥ 点击可重置页面缩放）" : " (Option-click to reset zoom)")
        expandButton.setAccessibilityLabel(label)
    }

    @objc private func toggleExpansion() {
        handleExpansion(modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
    }

    func handleExpansion(modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.option) { fit(); return }
        guard let area = screen?.visibleFrame else { return }
        // Save a just-completed drag, but never persist a temporary expansion.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveFrameChange), object: nil)
        saveFrameChange()
        initialScrollWidth = nil
        changingExpansion = true
        if let original = restoreFrame {
            restoreFrame = nil
            setFrame(constrainFrameRect(original, to: screen), display: true)
        } else if frame == area {
            setFrame(area.insetBy(dx: min(area.width * 0.15, max(0, (area.width - minSize.width) / 2)),
                                  dy: min(area.height * 0.10, max(0, (area.height - minSize.height) / 2))), display: true)
        } else {
            restoreFrame = frame
            setFrame(area, display: true)
        }
        lastFrame = frame
        changingExpansion = false
        updateExpandButton()
    }

    private func button(_ symbol: String, _ hint: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)!
        let button = NSButton(image: image, target: self, action: action)
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.toolTip = hint
        if !hint.isEmpty { button.setAccessibilityLabel(hint) }
        button.focusRingType = .none
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func makeToolbar() {
        // Use the same spacing inside and between stacks. The only flexible
        // gap separates the attachment selector from the reading controls.
        for stack in [bar, filesBar, tools] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 4
        }
        counter.alignment = .center
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        fileCounter.font = counter.font
        fileCounter.isBordered = false
        fileCounter.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        fileCounter.imagePosition = .imageTrailing
        fileCounter.target = self
        fileCounter.action = #selector(chooseFile)
        fileCounter.toolTip = zh ? "选择附件或笔记  [  ]" : "Choose attachment or note  [  ]"
        filesBar.addArrangedSubview(previousAttachment)
        filesBar.addArrangedSubview(fileCounter)
        filesBar.addArrangedSubview(nextAttachment)
        hint.stringValue = zh ? "↑ ↓  切换条目" : "↑ ↓  Switch items"
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        tools.addArrangedSubview(button("chevron.left", zh ? "上一页  ←" : "Previous page  ←", #selector(previousPage)))
        tools.addArrangedSubview(counter)
        tools.addArrangedSubview(button("chevron.right", zh ? "下一页  →" : "Next page  →", #selector(nextPage)))
        tools.addArrangedSubview(button("minus.magnifyingglass", zh ? "缩小" : "Zoom out", #selector(zoomOut)))
        tools.addArrangedSubview(button("plus.magnifyingglass", zh ? "放大" : "Zoom in", #selector(zoomIn)))
        updateExpandButton()
        tools.addArrangedSubview(expandButton)
        tools.addArrangedSubview(paperButton)
        sidebarButton = button("sidebar.right", zh ? "显示或隐藏侧边栏" : "Toggle sidebar", #selector(toggleSidebar))
        tools.addArrangedSubview(sidebarButton)
        // Keep Open With available for system Quick Look formats too.
        for view in [hint, filesBar, spacer, tools, openWithButton] as [NSView] { bar.addArrangedSubview(view) }
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: (contentLayoutGuide as! NSLayoutGuide).topAnchor),
            bar.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -12),
            bar.heightAnchor.constraint(equalToConstant: 40)
        ])
    }

    func windowDidMove(_ notification: Notification) { frameChanged() }
    func windowDidResize(_ notification: Notification) { layoutBody(); frameChanged() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrameChange() }

    private func layoutBody() {
        let size = contentView!.bounds.size
        // Give the color and sidebar controls priority in a narrow window.
        hint.isHidden = !tools.isHidden && !filesBar.isHidden && size.width < 690
        let body = NSRect(x: 0, y: 0, width: size.width, height: max(0, contentLayoutRect.height - 41))
        separator.frame = NSRect(x: 0, y: body.height, width: size.width, height: 1)
        let sidebar: CGFloat = showSidebar && !pdf.isHidden ? sidebarWidth : 0
        topGlass.frame = NSRect(x: 0, y: body.height, width: size.width, height: size.height - body.height)
        sideGlass.frame = NSRect(x: body.width - sidebar, y: 0, width: sidebar, height: body.height)
        sideGlass.isHidden = sidebar == 0 || !settings.frosted
        if !empty.isHidden { topGlass.frame = contentView!.bounds }
        pdf.frame = NSRect(x: 0, y: 0, width: body.width - sidebar, height: body.height)
        thumbnails.scroll.isHidden = sidebar == 0
        thumbnails.scroll.frame = NSRect(x: body.width - sidebar, y: 0, width: sidebarWidth, height: body.height)
        quickLook?.frame = body
        snapshot?.frame = body
        empty.frame = NSRect(x: 0, y: body.midY - 12, width: body.width, height: 24)
        if sidebar > 0 { thumbnails.follow(page) }
    }

    private var automaticDark: Bool {
        contentView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateTheme() {
        let dark = darkOverride ?? automaticDark
        if pdf.pages.darkPaper != dark {
            pdf.pages.darkPaper = dark
            thumbnails.darkPaper = dark
        }
        let webDark = webDarkOverride ?? automaticDark
        if let snapshot, snapshot.darkPaper != webDark { snapshot.darkPaper = webDark }
        let activeDark = snapshot == nil ? dark : webDark
        let tip: String
        if snapshot != nil && current?.noteID != nil {
            tip = activeDark ? (zh ? "使用笔记浅色模式" : "Use light note colors")
                             : (zh ? "使用笔记深色模式" : "Use dark note colors")
        } else if snapshot != nil {
            tip = activeDark ? (zh ? "显示网页原色" : "Use original web page colors")
                             : (zh ? "使用网页深色模式" : "Use dark web page colors")
        } else {
            tip = activeDark ? (zh ? "显示 PDF 原色" : "Use original PDF colors")
                             : (zh ? "使用 PDF 深色模式" : "Use dark PDF colors")
        }
        paperButton.image = NSImage(systemSymbolName: activeDark ? "sun.max" : "moon.fill", accessibilityDescription: nil)
        paperButton.toolTip = tip
        paperButton.setAccessibilityLabel(tip)
    }

    @objc private func togglePaper() {
        if let snapshot {
            let desired = !snapshot.darkPaper
            webDarkOverride = desired == automaticDark ? nil : desired
        } else if pdf.document != nil {
            let desired = !pdf.pages.darkPaper
            darkOverride = desired == automaticDark ? nil : desired
        }
        updateTheme()
    }

    func show(entries: [PreviewEntry], revision: Int? = nil, anchor: [CGFloat]? = nil, settings options: PreviewSettings? = nil) {
        if !positioned {
            settings = options ?? PreviewSettings()
            // nil inherits macOS appearance, including live changes. The
            // paper button never writes to the panel appearance or settings.
            switch settings.theme {
            case "light": appearance = NSAppearance(named: .aqua)
            case "dark": appearance = NSAppearance(named: .darkAqua)
            default: appearance = nil
            }
            showSidebar = settings.thumbnails
            let key = settings.sidebarKey ?? ""
            let tip = (zh ? "显示或隐藏侧边栏" : "Toggle sidebar") + (key.isEmpty ? "" : "  " + key)
            sidebarButton.toolTip = tip
            sidebarButton.setAccessibilityLabel(tip)
            pdf.fitWidth = settings.fitWidth
            isOpaque = !settings.frosted
            backgroundColor = settings.frosted ? .clear : .windowBackgroundColor
            topGlass.isHidden = !settings.frosted
            updateTheme()
        }
        self.entries = entries
        self.revision = revision
        index = 0
        wheel = WheelGate()
        loadFile(anchor: anchor)
        if !isVisible { orderFrontRegardless() }
    }

    private func loadFile(anchor: [CGFloat]? = nil, startAtEnd: Bool = false, fromWheel: Bool = false) {
        defer {
            updateTheme()
            onPreviewChange?(pdf.document != nil)
        }
        pdf.document = nil
        page = -1
        counter.stringValue = ""
        thumbnails.load(nil, count: 0)
        snapshot?.invalidate()
        snapshot = nil
        closeQuickLook()
        let url = current?.url
        openWith.file = url
        openWithButton.isHidden = url == nil
        title = current?.name ?? "Zotero Quick Look"
        filesBar.isHidden = entries.count < 2
        fileCounter.title = "\(index + 1) / \(entries.count)"
        previousAttachment.isEnabled = index > 0
        nextAttachment.isEnabled = index + 1 < entries.count
        empty.isHidden = current != nil
        empty.stringValue = zh ? "没有可预览的本地附件或笔记" : "No local attachment or note to preview"
        pdf.isHidden = url?.pathExtension.lowercased() != "pdf"
        let document = pdf.isHidden ? nil : url.flatMap { PDFDocument(url: $0) }
        let firstPage = document?.isLocked == false ? document?.page(at: 0) : nil
        position(anchor, page: firstPage?.bounds(for: .cropBox).size)
        tools.isHidden = pdf.isHidden
        sidebarButton.isHidden = pdf.isHidden
        paperButton.isHidden = pdf.isHidden
        layoutBody()
        guard let current else { return }
        if let url, let doc = document, firstPage != nil {
            thumbnails.load(url, count: doc.pageCount)
            pdf.document = doc
            if startAtEnd {
                if fromWheel { pdf.showEnd() } else { jump(to: doc.pageCount - 1) }
            }
        } else if current.noteID != nil || url.map(Snapshot.supports) == true {
            let view = Snapshot(url: url, startAtEnd: startAtEnd)
            snapshot = view
            paperButton.isHidden = false
            view.onBoundary = { [weak self, weak view] direction, fromWheel in
                guard let self, self.snapshot === view else { return }
                self.crossBoundary(direction, fromWheel: fromWheel)
            }
            view.onFailure = { [weak self, weak view] in
                guard let self, self.snapshot === view else { return }
                view?.invalidate()
                self.snapshot = nil
                self.tools.isHidden = true
                self.empty.stringValue = current.noteID != nil
                    ? (self.zh ? "无法读取此笔记" : "Could not read this note")
                    : (self.zh ? "无法读取此网页快照" : "Could not read this snapshot")
                self.empty.isHidden = false
                self.layoutBody()
            }
            contentView!.addSubview(view)
            counter.stringValue = current.noteID == nil ? (zh ? "网页" : "Web") : (zh ? "笔记" : "Note")
            tools.isHidden = false
            layoutBody()
            if let id = current.noteID { onRequestNote?(id) }
        } else if let url {
            pdf.isHidden = true
            tools.isHidden = true
            let view = QLPreviewView(frame: contentView!.bounds, style: .normal)
            if let view {
                quickLook = view
                view.shouldCloseWithWindow = false
                view.autostarts = false
                contentView!.addSubview(view)
                view.previewItem = url as NSURL
            } else {
                empty.stringValue = zh ? "无法预览此附件" : "Preview unavailable"
                empty.isHidden = false
            }
            layoutBody()
        }
    }

    func receiveNote(id: Int, revision: Int, html: String?) {
        guard self.revision == revision, current?.noteID == id, let snapshot, !snapshot.ready else { return }
        guard let html else { snapshot.onFailure?(); return }
        snapshot.loadNote(html, emptyLabel: zh ? "空白笔记" : "Empty note")
    }

    private func updatePage(_ row: Int) {
        guard let doc = pdf.document, row != page else { return }
        page = row
        counter.stringValue = "\(row + 1) / \(doc.pageCount)"
        thumbnails.follow(row)
    }

    func jump(to row: Int) { pdf.jump(to: row) }

    private func turn(_ delta: Int) {
        if let snapshot { snapshot.turn(delta); return }
        let next = page + delta
        if pdf.pages.frames.indices.contains(next) { jump(to: next) }
        else { crossBoundary(delta) }
    }

    @discardableResult
    private func crossBoundary(_ direction: Int, fromWheel: Bool = false) -> Bool {
        guard entries.indices.contains(index + direction) else { return false }
        if fromWheel { wheel.crossed() }
        index += direction
        loadFile(startAtEnd: direction < 0, fromWheel: fromWheel)
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, entries.count > 1,
           event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty {
            let point = event.locationInWindow
            let area: NSView = snapshot ?? pdf.contentView
            if (snapshot != nil || pdf.document != nil), area.bounds.contains(area.convert(point, from: nil)) {
                let dy = event.scrollingDeltaY
                let direction = abs(dy) > abs(event.scrollingDeltaX) ? (dy < 0 ? 1 : -1) : 0
                let probe = wheel.begin(direction, time: event.timestamp, phase: event.phase,
                                        momentum: event.momentumPhase, precise: event.hasPreciseScrollingDeltas)
                if wheel.suppress { return }
                if probe && entries.indices.contains(index + direction) {
                    if let snapshot { snapshot.checkWheelBoundary(direction) }
                    else if pdf.atEdge(direction), crossBoundary(direction, fromWheel: true) { return }
                }
            }
        }
        super.sendEvent(event)
    }
    private func resizePage(_ factor: CGFloat) {
        if let snapshot {
            snapshot.pageZoom = factor == 0 ? 1 : min(4, max(0.5, snapshot.pageZoom * factor))
        } else { pdf.resize(by: factor) }
    }
    @objc func previousPage() { turn(-1) }
    @objc func nextPage() { turn(1) }
    @objc func zoomIn() { resizePage(1.2) }
    @objc func zoomOut() { resizePage(1 / 1.2) }
    @objc func fit() { resizePage(0) }
    @objc func toggleSidebar() {
        guard pdf.document != nil else { return }
        showSidebar.toggle()
        layoutBody()
    }
    @objc func previousFile() { if index > 0 { index -= 1; loadFile() } }
    @objc func nextFile() { if index + 1 < entries.count { index += 1; loadFile() } }

    func attachmentMenu() -> NSMenu {
        let menu = NSMenu()
        for (i, content) in entries.enumerated() {
            let entry = menu.addItem(withTitle: content.name, action: #selector(selectFile(_:)), keyEquivalent: "")
            entry.tag = i
            entry.target = self
            entry.state = i == index ? .on : .off
            entry.toolTip = content.url?.path ?? content.name
            if content.noteID != nil {
                entry.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: zh ? "笔记" : "Note")
            }
        }
        return menu
    }

    // NSMenu.popUp runs a nested event loop. Finish the button action first
    // so accessibility clients can interact with the menu while it's open.
    private func presentMenu(_ show: @escaping (PreviewPanel) -> Void) {
        guard let entry = current else { return }
        let sequence = revision
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self, self.isVisible, self.revision == sequence,
                  self.current?.url == entry.url, self.current?.noteID == entry.noteID else { return }
            show(self)
        }
    }

    @objc private func chooseFile() {
        presentMenu { panel in
            let button = panel.fileCounter
            guard !button.isHiddenOrHasHiddenAncestor else { return }
            panel.attachmentMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
    }

    @objc private func chooseApp() {
        presentMenu { $0.openWith.show(from: $0.openWithButton) }
    }

    @objc private func selectFile(_ item: NSMenuItem) {
        guard entries.indices.contains(item.tag), item.tag != index else { return }
        index = item.tag
        loadFile()
    }

    private func closeQuickLook() {
        let view = quickLook
        quickLook = nil
        view?.close()
        view?.removeFromSuperview()
    }

    func windowWillClose(_ notification: Notification) {
        // terminate() closes every window. Avoid re-entering this delegate
        // and deactivating QLPreviewView twice on a non-PDF attachment.
        delegate = nil
        openWith.file = nil
        saveFrameChange()
        snapshot?.invalidate()
        closeQuickLook()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
