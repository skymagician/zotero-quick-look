// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa

struct PreviewSettings: Decodable {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var position = "right"
    var remember = true
    var fitWidth = true
    var thumbnails = true
    var frosted = true
    var theme = "system"
    var sidebarKey: String? = "S"
    // Display number, left and top offsets in the visible frame, outer width and height.
    var frame: [Int]?

    static let minimum = NSSize(width: 540, height: 380)

    var saved: [Int]? {
        guard remember, let frame, frame.count == 5, frame[3] > 0, frame[4] > 0 else { return nil }
        return frame
    }

    func initialFrame(in area: NSRect, page: NSSize?, chrome: NSSize, restore: Bool) -> NSRect {
        let prior = restore ? saved : nil
        let wantedHeight = prior.map { CGFloat($0[4]) } ?? (height > 0 ? height : min(area.height - 20, 1300))
        let h = min(area.height, max(Self.minimum.height, wantedHeight.rounded()))
        var automatic = min(1120, max(620, area.width * 0.58))
        if let page, page.height > 0, page.width > 0 {
            automatic = (h - chrome.height) * page.width / page.height + chrome.width
            // Keep the Zotero list accessible even for wide presentation slides.
            automatic = min(automatic, area.width * 0.8)
        }
        let wantedWidth = prior.map { CGFloat($0[3]) } ?? (width > 0 ? width : automatic)
        let w = min(area.width, max(Self.minimum.width, wantedWidth.rounded()))
        var x = area.maxX - w - 10
        var y = area.midY - h / 2
        if let prior {
            x = area.minX + CGFloat(prior[1])
            y = area.maxY - CGFloat(prior[2]) - h
        } else if position == "left" {
            x = area.minX + 10
        } else if position == "center" {
            x = area.midX - w / 2
        }
        return NSRect(x: min(area.maxX - w, max(area.minX, x.rounded())),
                      y: min(area.maxY - h, max(area.minY, y.rounded())), width: w, height: h)
    }
}

extension NSScreen {
    var displayNumber: Int {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
    }
}
