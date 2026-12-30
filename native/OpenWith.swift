// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import UniformTypeIdentifiers

// Ask Launch Services for applications only when the user clicks.
final class OpenWith: NSObject {
    private struct Choice {
        let file: URL
        let application: URL?
    }

    private let zh: Bool
    private weak var trackingMenu: NSMenu?
    private var picker: NSOpenPanel?
    var choosingApplication: Bool { picker != nil }
    var onDismissPicker: (() -> Void)?
    var file: URL? {
        didSet {
            if oldValue != file {
                trackingMenu?.cancelTracking()
                picker?.cancel(nil)
            }
        }
    }

    init(chinese: Bool) { zh = chinese }

    var open: (URL, URL) -> Void = { file, application in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        // Explicit app + file URLs. No shell, default handler changes, or
        // command-line arguments derived from the attachment name.
        NSWorkspace.shared.open([file], withApplicationAt: application,
                                configuration: configuration, completionHandler: nil)
    }

    func menu() -> NSMenu {
        let menu = NSMenu(title: zh ? "打开方式" : "Open With")
        menu.autoenablesItems = false
        guard let file, file.isFileURL else { return menu }
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            menu.addItem(withTitle: zh ? "附件不可用" : "Attachment unavailable",
                         action: nil, keyEquivalent: "").isEnabled = false
            return menu
        }

        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: file)?.standardizedFileURL
        var seen: Set<URL> = [Bundle.main.bundleURL.standardizedFileURL]
        func displayName(_ app: URL) -> String {
            let name = FileManager.default.displayName(atPath: app.path)
            return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        let candidates = (preferred.map { [$0] } ?? []) + workspace.urlsForApplications(toOpen: file)
        let apps = candidates.compactMap { url -> (URL, String)? in
            let app = url.standardizedFileURL
            // Launch Services can also return hidden in-progress updates.
            guard app.isFileURL, app.pathExtension.lowercased() == "app",
                  !app.lastPathComponent.hasPrefix("."), !app.pathComponents.contains(".Trash"),
                  seen.insert(app).inserted,
                  let metadata = try? app.resourceValues(forKeys: [.isHiddenKey, .isApplicationKey]),
                  metadata.isApplication == true, metadata.isHidden != true else { return nil }
            return (app, displayName(app))
        }.sorted {
            if $0.0 == preferred || $1.0 == preferred { return $0.0 == preferred && $1.0 != preferred }
            return $0.1.localizedStandardCompare($1.1) == .orderedAscending
        }

        func add(_ name: String, _ app: URL?) {
            let entry = menu.addItem(withTitle: name, action: #selector(selectApplication(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = Choice(file: file, application: app)
            if let app {
                let icon = workspace.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                entry.image = icon
                entry.toolTip = app.path
            }
        }
        for (app, name) in apps {
            if app == preferred {
                add(name + (zh ? "（默认）" : " (default)"), app)
                if apps.count > 1 { menu.addItem(.separator()) }
            } else {
                add(name, app)
            }
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        add(zh ? "其他…" : "Other…", nil)
        return menu
    }

    func show(from button: NSButton) {
        guard file != nil, !choosingApplication else { return }
        let options = menu()
        trackingMenu = options
        let x = button.bounds.maxX - options.size.width
        options.popUp(positioning: nil, at: NSPoint(x: x, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func selectApplication(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? Choice, choice.file == file else { return }
        if let app = choice.application {
            open(choice.file, app)
            return
        }
        guard picker == nil else { return }
        let panel = NSOpenPanel()
        panel.message = zh ? "选择应用打开“\(choice.file.lastPathComponent)”" :
            "Choose an application to open “\(choice.file.lastPathComponent)”"
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.level = .modalPanel
        picker = panel
        NSApp.activate()
        panel.begin { [weak self, weak panel] result in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard result == .OK, let app = panel.url, choice.file == self.file,
                  app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else {
                self.onDismissPicker?()
                return
            }
            self.open(choice.file, app)
        }
    }
}
