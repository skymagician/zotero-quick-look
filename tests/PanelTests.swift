// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import PDFKit
import WebKit

extension PreviewPanel {
    func show(files: [String], anchor: [CGFloat]? = nil, settings: PreviewSettings? = nil) {
        show(entries: files.map { .file(URL(fileURLWithPath: $0)) }, anchor: anchor, settings: settings)
    }
}

@main
struct PanelTests {
    static func spin(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    static func check(_ condition: Bool, _ name: String) {
        if !condition {
            fputs("FAIL: " + name + "\n", stderr)
            exit(1)
        }
        print("PASS: " + name)
    }

    static func makePDF(_ url: URL, count: Int = 32) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for n in 1...count {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("Quick Look   /   \(n)" as NSString).draw(at: NSPoint(x: 70, y: 665),
                                               withAttributes: [.font: NSFont.systemFont(ofSize: 32)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            spin(0.04)
        }
        return false
    }

    // Read metrics from a synthetic, offline HTML fixture in WebKit.
    static func metric(_ expression: String, _ web: Snapshot) -> Double {
        var value: Double?
        web.evaluateJavaScript(expression) { result, error in
            if let error { print(error) }
            value = (result as? NSNumber)?.doubleValue
        }
        check(waitUntil { value != nil }, "snapshot metric " + expression)
        return value!
    }

    static func testWeb(_ panel: PreviewPanel, _ dir: URL, _ pdf: URL) throws {
        let html = dir.appendingPathComponent("Local article.HTML")
        let markup = """
        <!doctype html><html><head><title>Local snapshot</title></head>
        <body style="background:white;color:black;height:6500px">
        <script>document.body.id='unexpected';</script>
        <h1>Quick Look</h1><p>A locally saved article</p>
        </body></html>
        """
        try markup.write(to: html, atomically: true, encoding: .utf8)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.show(files: [html.path, pdf.path])
        panel.nextPage()
        check(waitUntil { panel.snapshot?.ready == true && panel.snapshot?.isHidden == false }, "local HTML rendered")
        let web = panel.snapshot!
        check(!panel.isKeyWindow && panel.thumbnails.scroll.isHidden && panel.pdf.isHidden, "snapshot keeps library focus")
        check(!panel.paperButton.isHidden && panel.paperButton.title.isEmpty &&
              panel.paperButton.toolTip == "显示网页原色", "web page has an icon-only color button")
        check(metric("Number(document.body.id === '')", web) == 1, "snapshot scripts are disabled")
        let step = round(metric("document.scrollingElement.clientHeight", web) * 0.90)
        check(step > 100 && abs(metric("scrollY", web) - step) < 2, "Right pressed during load is honored")
        panel.nextPage()
        spin()
        check(abs(metric("scrollY", web) - 2 * step) < 2, "Right scrolls another 90 percent")
        panel.previousPage()
        spin()
        check(abs(metric("scrollY", web) - step) < 2, "Left reverses a web page turn")
        check(metric("Number(getComputedStyle(document.body).filter.includes('invert'))", web) == 1,
              "dark system appearance recolors a light snapshot")
        let darkWidth = metric("document.documentElement.clientWidth", web)
        panel.paperButton.performClick(nil)
        spin()
        check(metric("document.documentElement.clientWidth", web) == darkWidth, "web color toggle preserves line width")
        check(metric("Number(getComputedStyle(document.body).filter === 'none')", web) == 1 &&
              abs(metric("scrollY", web) - step) < 2 && panel.pdf.pages.darkPaper &&
              panel.paperButton.toolTip == "使用网页深色模式", "web override preserves reading position and PDF mode")
        panel.paperButton.performClick(nil)
        spin()
        check(metric("Number(getComputedStyle(document.body).filter.includes('invert'))", web) == 1,
              "second web click returns to automatic colors")
        panel.appearance = NSAppearance(named: .aqua)
        spin()
        check(metric("Number(getComputedStyle(document.body).filter === 'none')", web) == 1,
              "web preview updates on a system appearance change")
        let normal = panel.frame
        panel.expandButton.performClick(nil)
        spin()
        check(panel.frame == panel.screen!.visibleFrame && panel.snapshot === web && panel.expandButton.image != nil,
              "expand web window without replacing the snapshot")
        panel.expandButton.performClick(nil)
        spin()
        check(panel.frame == normal, "restore web window")
        panel.paperButton.performClick(nil)
        spin()
        check(web.darkPaper && web.effectiveAppearance.name == .darkAqua && !panel.pdf.pages.darkPaper,
              "dark web pages and scrollers work on a light panel")
        panel.nextFile()
        spin()
        check(panel.snapshot == nil && panel.counter.stringValue == "1 / 32" &&
              !panel.pdf.pages.darkPaper && panel.paperButton.toolTip == "使用 PDF 深色模式", "PDF restored after snapshot")
        panel.previousPage()
        check(waitUntil { panel.snapshot?.isHidden == false }, "back from PDF opens the preceding web page")
        let end = panel.snapshot!
        check(end.darkPaper && abs(metric("document.scrollingElement.scrollHeight - innerHeight - scrollY", end)) < 2,
              "return to the bottom of a web page with its own color preference")
        panel.nextPage()
        check(waitUntil { panel.counter.stringValue == "1 / 32" }, "turning past web end returns to first PDF page")
        panel.show(files: [pdf.path, html.path])
        panel.jump(to: 31)
        panel.nextPage()
        check(waitUntil { panel.snapshot?.isHidden == false }, "PDF end opens the next web page")
        check(metric("scrollY", panel.snapshot!) == 0, "new web preview starts at top")
        panel.previousPage()
        check(waitUntil { panel.counter.stringValue == "32 / 32" }, "web top returns to last PDF page")
        panel.nextPage()
        panel.previousFile()
        spin(0.3)
        check(panel.snapshot == nil && !panel.pdf.isHidden, "a slow web load cannot replace a newer PDF")
    }

    static func testBoundaries(_ panel: PreviewPanel, _ dir: URL, _ pdf: URL) throws {
        let appendix = dir.appendingPathComponent("Appendix.pdf")
        makePDF(appendix, count: 1)
        let another = dir.appendingPathComponent("Data.pdf")
        makePDF(another, count: 2)
        panel.show(files: [pdf.path, appendix.path, another.path])
        panel.previousPage()
        check(panel.counter.stringValue == "1 / 32", "first document does not wrap backwards")
        panel.jump(to: 30)
        panel.nextPage()
        check(panel.counter.stringValue == "32 / 32", "reach last page before crossing")
        panel.nextPage()
        check(panel.counter.stringValue == "1 / 1" && panel.title == "Appendix.pdf" &&
              panel.thumbnails.table.selectedRow == 0, "next page opens a one-page appendix")
        panel.previousPage()
        check(panel.counter.stringValue == "32 / 32" && panel.thumbnails.table.selectedRow == 31,
              "previous page returns to the preceding last page")
        panel.nextPage()
        panel.nextPage()
        check(panel.counter.stringValue == "1 / 2" && panel.title == "Data.pdf", "continue forward after a single page")
        panel.nextPage()
        panel.nextPage()
        check(panel.counter.stringValue == "2 / 2", "final document does not wrap forwards")
        panel.previousFile()
        panel.previousFile()
        check(panel.counter.stringValue == "1 / 32", "explicit previous-file shortcut still opens first page")
        var gate = WheelGate()
        check(gate.begin(1, time: 1, phase: .began, momentum: [], precise: true) &&
              !gate.begin(1, time: 1.1, phase: .changed, momentum: [], precise: true),
              "a single trackpad gesture probes only once")
        gate.crossed()
        check(!gate.begin(1, time: 1.2, phase: [], momentum: .changed, precise: true) && gate.suppress,
              "momentum cannot skip the new attachment")
        check(gate.begin(-1, time: 1.3, phase: .began, momentum: [], precise: true) && !gate.suppress,
              "next deliberate swipe is accepted")
        gate.crossed()
        check(!gate.begin(-1, time: 1.4, phase: [], momentum: [], precise: false) &&
              gate.begin(-1, time: 2, phase: [], momentum: [], precise: false),
              "mouse wheel burst cannot skip a one-page supplement")
    }

    static func testOpenWith(_ dir: URL, _ pdf: URL, _ text: URL) throws {
        let html = dir.appendingPathComponent("Local article.HTML")
        let panel = PreviewPanel(chinese: false)
        let opener = panel.openWith
        var opened: [(URL, URL)] = []
        opener.open = { opened.append(($0, $1)) }
        panel.show(files: [pdf.path, html.path, text.path], settings: PreviewSettings(width: 540, height: 550))
        spin()
        let button = panel.openWithButton
        check(!button.isHiddenOrHasHiddenAncestor && button.title.isEmpty && button.image != nil &&
              button.toolTip == "Open With", "Open With is an icon-only button")
        let body = panel.contentView!
        func checkToolbar(_ label: String, icons: Int) {
            body.layoutSubtreeIfNeeded()
            let tools = panel.counter.superview as! NSStackView
            let views = tools.arrangedSubviews.filter { !$0.isHidden } + [button]
            let buttons = views.compactMap { $0 as? NSButton }
            // AppKit includes different amounts of invisible padding in each
            // symbol's raw frame. Measure the same alignment rects as Auto Layout.
            let rects = views.map { $0.superview!.convert($0.alignmentRect(forFrame: $0.frame), to: body) }
            let gaps = zip(rects, rects.dropFirst()).map { $1.minX - $0.maxX }
            check(buttons.count == icons && buttons.allSatisfy { $0.alignmentRect(forFrame: $0.frame).width == 28 && $0.title.isEmpty }
                  && gaps.allSatisfy { abs($0 - 4) <= 0.5 }, "\(label) icon widths and gaps \(gaps)")
            let centers = buttons.map { $0.convert($0.bounds, to: body).midY }
            check(centers.allSatisfy { abs($0 - centers[0]) <= 0.5 }, "\(label) icons share a center line")
        }
        checkToolbar("narrow PDF", icons: 8)
        let frame = button.convert(button.bounds, to: body)
        check(frame.maxX <= body.bounds.maxX && frame.width == 28 &&
              frame.minX > panel.paperButton.convert(panel.paperButton.bounds, to: body).maxX,
              "Open With fits beside PDF controls in a narrow, multi-file window")
        let menu = opener.menu()
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: pdf)!.standardizedFileURL
        let handlers = menu.items.compactMap { $0.toolTip }
        check(!handlers.isEmpty && handlers.first == preferred.path &&
              menu.items.first!.title.hasSuffix("(default)"), "system default PDF app appears first")
        check(handlers.count == Set(handlers).count && menu.items.first?.image != nil &&
              menu.items.last?.title == "Other…", "application icons, unique paths, and Other picker")
        check(opened.isEmpty, "listing applications never opens a file")
        menu.performActionForItem(at: 0)
        check(opened.count == 1 && opened[0].0 == pdf && opened[0].1 == preferred,
              "chosen handler gets the exact original PDF URL")
        panel.jump(to: 31)
        panel.nextPage()
        check(waitUntil { panel.snapshot?.ready == true }, "web page present after crossing PDF boundary")
        spin()
        checkToolbar("narrow web", icons: 7)
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.minY, width: 890, height: 600), display: true)
        spin()
        checkToolbar("wide web", icons: 7)
        menu.performActionForItem(at: 0)
        check(opened.count == 1, "ignore an old PDF menu after a file switch")
        let webMenu = opener.menu()
        check(webMenu.items.compactMap { $0.toolTip }.allSatisfy {
            let url = URL(fileURLWithPath: $0)
            return url.pathExtension.lowercased() == "app" && !url.lastPathComponent.hasPrefix(".")
        }, "exclude hidden application installer remnants")
        webMenu.performActionForItem(at: 0)
        check(opened.count == 2 && opened.last!.0 == html &&
              opened.last!.1 == NSWorkspace.shared.urlForApplication(toOpen: html)?.standardizedFileURL &&
              !button.isHiddenOrHasHiddenAncestor, "open local snapshot with the current HTML handler")
        panel.nextFile()
        spin()
        check(!button.isHiddenOrHasHiddenAncestor && opener.file == text, "Open With survives system Quick Look")
        let options = opener.menu()
        if let other = options.items.firstIndex(where: { $0.toolTip != nil && $0.toolTip != options.items.first?.toolTip }) {
            options.performActionForItem(at: other)
            check(opened.last?.0 == text && opened.last?.1.path == options.items[other].toolTip,
                  "selected non-default handler receives the current file")
        }
        panel.show(files: [pdf.path])
        spin()
        checkToolbar("wide PDF", icons: 8)
        panel.show(files: [])
        check(button.isHidden && opener.file == nil && opener.menu().items.isEmpty, "no stale app actions on empty items")
        panel.orderOut(nil)
        let chinese = OpenWith(chinese: true)
        chinese.file = pdf
        check(chinese.menu().items.last?.title == "其他…", "Chinese application picker label")
        chinese.file = dir.appendingPathComponent("not-found.pdf")
        check(chinese.menu().items.first?.isEnabled == false, "missing attachment cannot be opened")
    }

    static func testNotes(_ file: URL) throws {
        let panel = PreviewPanel(chinese: false)
        var requests = [Int]()
        panel.onRequestNote = { requests.append($0) }
        let payload = Data(#"[{"noteID":99,"title":"Reading notes"},"/sample.pdf"]"#.utf8)
        let entries = try JSONDecoder().decode([PreviewEntry].self, from: payload)
        check(entries.first?.noteID == 99 && entries.last?.url?.path == "/sample.pdf", "mixed IPC message")
        panel.show(entries: [.file(file), entries[0]], revision: 2, settings: PreviewSettings(height: 660, theme: "light"))
        check(requests.isEmpty && panel.attachmentMenu().items.last?.title == "Reading notes", "note title without body")
        panel.jump(to: 31)
        panel.nextPage()
        check(requests == [99] && panel.openWith.file == nil && panel.openWithButton.isHidden &&
              panel.title == "Reading notes" && panel.counter.stringValue == "Note", "note has no external file action")
        let view = panel.snapshot!
        panel.receiveNote(id: 99, revision: 1, html: "<p>old</p>")
        panel.receiveNote(id: 98, revision: 2, html: "<p>wrong</p>")
        spin()
        check(!view.ready, "stale and unrelated notes ignored")
        let text = "<h1>笔记</h1><ul><li>A</li></ul><script>document.body.id='ran'</script>" +
            String(repeating: "<p>Example</p>", count: 85)
        panel.receiveNote(id: 99, revision: 2, html: text)
        check(waitUntil { view.ready && !view.isHidden }, "note is visible")
        check(metric("Number(document.body.id === '' && document.querySelector('h1').textContent === '笔记' && document.querySelectorAll('li').length === 1)", view) == 1, "formatted Unicode note with scripts blocked")
        panel.nextPage()
        spin()
        let y = metric("scrollY", view)
        check(y > 250, "note moves by a screen")
        panel.paperButton.performClick(nil)
        spin()
        check(metric("Number(document.documentElement.classList.contains('dark'))", view) == 1 &&
              abs(metric("scrollY", view) - y) < 1, "note color toggle preserves scroll position")
        panel.previousPage()
        spin()
        panel.previousPage()
        check(waitUntil { panel.counter.stringValue == "32 / 32" && panel.openWith.file == file }, "back to last PDF page from note")
        panel.show(entries: [.note(id: 41, title: "/fake.pdf"), entries[0]], revision: 3)
        panel.receiveNote(id: 41, revision: 3, html: "<div><p><br></p></div>")
        check(waitUntil { panel.snapshot?.isHidden == false }, "empty note loaded")
        check(metric("Number(document.body.innerText.includes('Empty note'))", panel.snapshot!) == 1, "empty note label")
        panel.attachmentMenu().performActionForItem(at: 1)
        check(requests == [99, 41, 99] && panel.title == "Reading notes", "note menu switches between notes")
        panel.receiveNote(id: 99, revision: 3, html: nil)
        check(panel.snapshot == nil && panel.openWith.file == nil, "missing note clears stale content")
        panel.orderOut(nil)
    }

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        spin() // Allow AppKit to apply the system scrollbar preference.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("示例 01.pdf")
        let text = dir.appendingPathComponent("Notes.txt")
        try "Quick Look".write(to: text, atomically: true, encoding: .utf8)
        makePDF(file)
        let panel = PreviewPanel(chinese: true)
        var frames: [[Int]] = []
        panel.onFrameChange = { frames.append($0) }
        panel.show(files: [file.path, text.path])
        spin(0.45)
        check(!panel.canBecomeKey && !panel.isKeyWindow && panel.isVisible, "non-activating window")
        check(panel.title == file.lastPathComponent, "clean file title")
        let table = panel.thumbnails.table
        check(table.numberOfRows == 32 && table.selectedRow == 0, "first thumbnail")
        check(panel.counter.stringValue == "1 / 32", "first page counter")
        panel.nextPage()
        spin()
        check(table.selectedRow == 1, "next page")
        panel.previousPage()
        spin()
        check(table.selectedRow == 0, "previous page")

        // Change the actual scroll offset without invoking any navigation
        // command or explicitly asking the thumbnail list to synchronize.
        let pdf = panel.pdf
        let docView = pdf.documentView!
        let clip = docView.enclosingScrollView!.contentView
        func checkWidth(_ label: String) {
            let page = pdf.pages.frames[pdf.pages.current]
            check(page.minX == 0 && abs(page.width - clip.bounds.width) < 0.1
                  && pdf.pages.frame.width == clip.bounds.width && !pdf.hasHorizontalScroller,
                  "\(label) matches clip, page \(page.width), visible \(clip.bounds.width)")
        }
        checkWidth("automatic PDF width")
        check(abs(pdf.pages.frames[0].height - clip.bounds.height) < 3, "automatic window hugs first page")
        check(!panel.isOpaque && panel.contentView!.subviews.filter { $0 is NSVisualEffectView && !$0.isHidden }.count == 2,
              "glass confined to two chrome strips")
        check(panel.styleMask.contains(.fullSizeContentView) && panel.titlebarAppearsTransparent
              && panel.contentView!.layer!.masksToBounds && panel.contentView!.layer!.cornerRadius > 0
              && panel.contentView!.layer!.maskedCorners == [.layerMinXMinYCorner, .layerMinXMaxYCorner,
                                                            .layerMaxXMinYCorner, .layerMaxXMaxYCorner],
              "title bar and page use the same four rounded corners")
        check(frames.isEmpty, "automatic placement doesn't write to preferences")
        for i in [19, 27, 8, 2] {
            let frame = pdf.pages.frames[i]
            clip.scroll(to: NSPoint(x: 0, y: frame.midY - clip.bounds.height / 2))
            spin()
            check(table.selectedRow == i, "scroll highlights page \(i + 1), selected \(table.selectedRow + 1)")
            check(panel.counter.stringValue == "\(i + 1) / 32", "scroll updates counter")
            check(table.visibleRect.intersects(table.rect(ofRow: i)), "active thumbnail in view")
        }
        let selected = table.view(atColumn: 0, row: 2, makeIfNecessary: false)
        check(selected?.subviews.compactMap { ($0 as? NSImageView)?.image }.first != nil, "thumbnail actually rendered")
        panel.thumbnails.onClick?(23)
        spin()
        check(table.selectedRow == 23, "thumbnail navigation")
        panel.toggleSidebar()
        spin()
        checkWidth("sidebar hidden")
        panel.toggleSidebar()
        pdf.scrollerStyle = .legacy
        panel.setFrame(NSRect(x: panel.screen!.visibleFrame.minX + 30, y: panel.screen!.visibleFrame.minY + 50,
                              width: 784, height: 680), display: true)
        spin(0.4)
        checkWidth("manual resize with legacy scrollbars")
        check(table.selectedRow == 23, "resizing keeps the current page")
        check(frames.last?.suffix(2) == [784,680], "manual changes reported")
        let previous = frames.last!
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 35, y: panel.frame.minY - 25))
        spin(0.3)
        check(frames.last![1] == previous[1] + 35 && frames.last![2] == previous[2] + 25,
              "move without resize saves new coordinates")
        panel.zoomIn()
        spin()
        check(pdf.hasHorizontalScroller && pdf.pages.frame.width > clip.bounds.width, "can pan a zoomed page")
        let beforeFit = panel.frame
        panel.handleExpansion(modifiers: .option)
        spin()
        check(panel.frame == beforeFit, "Option-click resets zoom without expanding the window")
        checkWidth("reset zoom")
        let savedFrame = panel.frame
        let savedCount = frames.count
        panel.expandButton.performClick(nil)
        spin(0.3)
        check(panel.frame == panel.screen!.visibleFrame && panel.expandButton.image != nil &&
              panel.expandButton.toolTip!.contains("还原") && panel.counter.stringValue == "24 / 32",
              "diagonal arrows fill the screen and retain the selected page")
        panel.expandButton.performClick(nil)
        spin(0.3)
        check(panel.frame == savedFrame && frames.count == savedCount && panel.counter.stringValue == "24 / 32",
              "temporary expansion restores the exact frame without writing preferences")
        panel.appearance = NSAppearance(named: .darkAqua)
        spin()
        let scrollPosition = clip.bounds.origin
        check(!panel.paperButton.isHidden && panel.paperButton.title.isEmpty &&
              panel.paperButton.imagePosition == .imageOnly && panel.paperButton.image != nil &&
              panel.paperButton.toolTip == "显示 PDF 原色" && pdf.pages.darkPaper,
              "dark system shows an icon-only original-colors button")
        panel.paperButton.performClick(nil)
        spin()
        check(!pdf.pages.darkPaper && !panel.thumbnails.darkPaper && panel.paperButton.title.isEmpty &&
              panel.paperButton.toolTip == "使用 PDF 深色模式",
              "one click restores the PDF and thumbnails to original colors")
        check(panel.contentView!.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
              && clip.bounds.origin == scrollPosition && panel.counter.stringValue == "24 / 32",
              "manual colors preserve the glass appearance, page and scroll position")
        panel.paperButton.performClick(nil)
        spin()
        check(pdf.pages.darkPaper && panel.thumbnails.darkPaper, "second click restores dark paper")
        panel.appearance = NSAppearance(named: .aqua)
        spin()
        check(!pdf.pages.darkPaper, "system appearance resumes after toggling back")
        panel.paperButton.performClick(nil)
        spin()
        check(pdf.pages.darkPaper && panel.paperButton.toolTip == "显示 PDF 原色", "dark PDF works with light glass")
        panel.paperButton.performClick(nil)
        let restored = PreviewPanel(chinese: false)
        restored.show(files: [file.path], settings: PreviewSettings(thumbnails: false, frosted: false, frame: frames.last))
        spin()
        check(restored.frame == panel.frame, "restore manual size and position in a new panel")
        check(restored.isOpaque && restored.thumbnails.scroll.isHidden, "disable frosted glass and thumbnails")
        restored.setFrame(NSRect(x: 60, y: 80, width: 580, height: 950), display: true)
        for _ in 0..<4 { restored.zoomOut() }
        for flag in [true, false, true] {
            spin()
            check(restored.thumbnails.scroll.isHidden == flag && restored.pdf.pages.frames[0].minY == 0 &&
                  restored.pdf.contentView.bounds.minY == 0 && restored.counter.stringValue == "1 / 32",
                  "top-aligned short first page, sidebar hidden = \(flag)")
            restored.nextPage()
            check(restored.counter.stringValue == "2 / 32", "second short page selectable")
            restored.previousPage()
            restored.toggleSidebar()
        }
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            restored.appearance = NSAppearance(named: name)
            spin()
            check(restored.pdf.pages.darkPaper == (name == .darkAqua)
                  && restored.thumbnails.darkPaper == (name == .darkAqua), "live PDF theme \(name)")
        }
        restored.orderOut(nil)
        let full = PreviewPanel(chinese: false)
        full.show(files: [file.path], settings: PreviewSettings(width: 830, height: 640, position: "left",
                                                               remember: false, fitWidth: false, theme: "light"))
        spin()
        check(full.frame.size == NSSize(width: 830, height: 640)
              && full.pdf.pages.frames[0].height <= full.pdf.contentView.bounds.height + 0.01
              && full.pdf.pages.frames[0].width < full.pdf.contentView.bounds.width,
              "explicit dimensions and optional whole-page fit")
        check(!full.pdf.pages.darkPaper && full.pdf.pages.frames[0].minY == 0, "keep original colors on request")
        full.paperButton.performClick(nil)
        spin()
        check(full.pdf.pages.darkPaper && full.appearance?.name == .aqua, "temporary dark paper on forced light window")
        full.orderOut(nil)
        for theme in ["system", "light", "dark"] {
            let preview = PreviewPanel(chinese: false)
            preview.show(files: [file.path], settings: PreviewSettings(theme: theme))
            spin()
            let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let expected = theme == "dark" || (theme == "system" && systemDark)
            let name = preview.contentView!.effectiveAppearance.name
            check((name == .darkAqua) == expected && preview.pdf.pages.darkPaper == expected,
                  "window and PDF start in \(theme) mode")
            preview.paperButton.performClick(nil)
            spin()
            check(preview.pdf.pages.darkPaper != expected && preview.contentView!.effectiveAppearance.name == name,
                  "button changes paper independently in \(theme) mode")
            preview.orderOut(nil)
        }
        var status: [Bool] = []
        panel.onPreviewChange = { status.append($0) }
        let menu = panel.attachmentMenu()
        check(menu.items.map { $0.title } == [file.lastPathComponent, text.lastPathComponent]
              && menu.items[0].state == .on, "attachment menu lists both filenames and checks current file")
        menu.performActionForItem(at: 1)
        spin(0.35)
        check(panel.title == text.lastPathComponent && panel.attachmentMenu().items[1].state == .on,
              "choose an attachment by name")
        panel.previousFile()
        spin()
        check(status == [false, true], "native file switches update the PDF shortcut state")
        panel.nextFile()
        spin(0.35)
        check(panel.title == "Notes.txt" && pdf.document == nil && table.numberOfRows == 0, "non-PDF uses Quick Look")
        panel.previousPage()
        check(panel.counter.stringValue == "32 / 32", "back from non-paginated Quick Look opens last PDF page")
        panel.nextPage()
        spin()
        check(panel.title == "Notes.txt", "continue from the PDF to a Quick Look attachment")
        panel.previousFile()
        spin()
        check(table.selectedRow == 0 && panel.title == file.lastPathComponent, "PDF selection resets")
        try testWeb(panel, dir, file)
        try testBoundaries(panel, dir, file)
        panel.show(files: [])
        spin()
        check(pdf.document == nil && table.numberOfRows == 0, "empty item clears previous preview")
        panel.orderOut(nil)
        try testOpenWith(dir, file, text)
        try testNotes(file)
        let area = NSRect(x: -1260, y: 200, width: 1200, height: 900)
        var defaults = PreviewSettings(width: 720, height: 630, position: "center", remember: false,
                                       frame: [1, 800, 990, 1600, 1200])
        func initial(_ restore: Bool = true) -> NSRect {
            defaults.initialFrame(in: area, page: nil, chrome: .zero, restore: restore)
        }
        check(initial() == NSRect(x: -1020, y: 335, width: 720, height: 630), "center on a secondary display")
        defaults.position = "left"
        check(initial().minX == area.minX + 10, "left alignment")
        defaults.remember = true
        check(initial() == area, "clamp a saved frame to a smaller visible display")
        defaults.position = "right"
        check(initial(false).maxX == area.maxX - 10, "fall back if the previous monitor is disconnected")
    }
}
