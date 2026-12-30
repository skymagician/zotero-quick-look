// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa

struct Message: Decodable {
    let action: String
    let files: [PreviewEntry]?
    let noteID: Int?
    let html: String?
    let anchor: [CGFloat]?
    let settings: PreviewSettings?
    let revision: Int?
}

struct NoteRequest: Encodable {
    let revision: Int
    let noteID: Int
}

struct PreviewStatus: Encodable {
    let revision: Int
    let pdf: Bool
}

let app = NSApplication.shared
// Finish launching before creating the accessory UI, so macOS does not
// make this process frontmost just as Zotero opens the first preview.
app.setActivationPolicy(.prohibited)
app.finishLaunching()
app.setActivationPolicy(.accessory)
let panel = PreviewPanel(chinese: CommandLine.arguments.contains("--zh"))
func report(_ value: some Encodable) {
    guard var line = try? JSONEncoder().encode(value) else { return }
    line.append(0x0A)
    try? FileHandle.standardOutput.write(contentsOf: line)
}
panel.onFrameChange = { report($0) }

let parent = NSRunningApplication(processIdentifier: getppid())
func returnFocusIfNeeded() {
    guard app.isActive, !panel.openWith.choosingApplication, let parent,
          parent.bundleIdentifier?.hasPrefix("org.zotero.") == true else { return }
    app.yieldActivation(to: parent)
    parent.activate(options: [])
}
panel.openWith.onDismissPicker = returnFocusIfNeeded

let activated = NotificationCenter.default.addObserver(
    forName: NSApplication.didBecomeActiveNotification, object: app, queue: .main
) { _ in returnFocusIfNeeded() }
returnFocusIfNeeded()

// Hide when the user goes elsewhere, not during a transient focus change
// between Zotero and this panel. Don't take focus from other applications.
let switched = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
) { event in
    guard let active = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
          active.processIdentifier != getpid() else { return }
    if active.processIdentifier == parent?.processIdentifier {
        if panel.isVisible == false && !panel.title.isEmpty { panel.orderFrontRegardless() }
    } else if panel.isVisible {
        panel.orderOut(nil)
    }
}

// The only input channel is a private pipe owned by the plugin. EOF also
// closes the window if Zotero exits unexpectedly.
DispatchQueue.global(qos: .userInitiated).async {
    while let line = readLine() {
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)) else { continue }
        DispatchQueue.main.async {
            switch message.action {
            case "show":
                panel.onPreviewChange = { [revision = message.revision] pdf in
                    if let revision { report(PreviewStatus(revision: revision, pdf: pdf)) }
                }
                panel.onRequestNote = { [revision = message.revision] id in
                    if let revision { report(NoteRequest(revision: revision, noteID: id)) }
                }
                panel.show(entries: message.files ?? [], revision: message.revision, anchor: message.anchor, settings: message.settings)
            case "note":
                if let id = message.noteID, let revision = message.revision {
                    panel.receiveNote(id: id, revision: revision, html: message.html)
                }
            case "nextPage": panel.nextPage()
            case "previousPage": panel.previousPage()
            case "toggleSidebar": panel.toggleSidebar()
            case "nextFile": panel.nextFile()
            case "previousFile": panel.previousFile()
            default: break
            }
        }
    }
    DispatchQueue.main.async { panel.close() }
}
app.run()
