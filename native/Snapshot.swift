// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import WebKit

// Render Zotero's local HTML snapshots in memory. Do not give the page
// access to adjacent files, a network session, or Zotero's browser cookies.
final class Snapshot: WKWebView, WKNavigationDelegate {
    static func supports(_ url: URL) -> Bool {
        ["html", "htm", "xhtml", "xht", "shtml"].contains(url.pathExtension.lowercased())
    }

    private(set) var ready = false
    private var pending = 0
    private var cancelled = false
    private let startAtEnd: Bool
    private let isNote: Bool
    var onFailure: (() -> Void)?
    var onBoundary: ((Int, Bool) -> Void)?
    var darkPaper = false {
        didSet {
            // Match WebKit's native scrollers to the page, independently of
            // the window. Sites with a dark stylesheet can use it directly.
            appearance = NSAppearance(named: darkPaper ? .darkAqua : .aqua)
            underPageBackgroundColor = darkPaper ? NSColor(white: 0.1, alpha: 1) : .white
            if ready { applyTheme() }
        }
    }

    init(url: URL?, startAtEnd: Bool = false) {
        isNote = url == nil
        self.startAtEnd = startAtEnd
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        super.init(frame: .zero, configuration: config)
        appearance = NSAppearance(named: .aqua)
        navigationDelegate = self
        isHidden = true
        guard let url else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let source = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .windowsCP1252))
            DispatchQueue.main.async {
                guard let self, !self.cancelled else { return }
                guard let source else { self.onFailure?(); return }
                self.render(source)
            }
        }
    }

    private func render(_ source: String) {
        let prefix = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline' data:; base-uri 'none'; form-action 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        """
        loadHTMLString(prefix + source, baseURL: nil)
    }

    func loadNote(_ html: String, emptyLabel: String) {
        guard isNote, !cancelled else { return }
        let styles = """
        <style>
          :root { color-scheme: light; background: #fff; color: #24262a;
            --faint: #f3f5f8; --line: #d6dce6; --accent: #205fbd; }
          :root.dark { color-scheme: dark; background: #1d1f23; color: #edf0f5;
            --faint: #292e36; --line: #464c58; --accent: #83b7ff; }
          body { margin: auto; max-width: 68ch; padding: 26px clamp(22px, 6vw, 60px) 40px;
            font: 16px/1.63 -apple-system, sans-serif; overflow-wrap: anywhere; }
          h1,h2,h3,h4 { line-height: 1.25; letter-spacing: -.02em; margin: 1.2em 0 .55em; }
          h1:first-child,h2:first-child,h3:first-child { margin-top: 0; }
          h1 { font-size: 1.85em; } h2 { font-size: 1.4em; } h3 { font-size: 1.16em; }
          p { margin: .66em 0; } ol,ul { padding-left: 1.6em; }
          li::marker,a,.citation { color: var(--accent); }
          li p { margin: .25em 0; }
          img { max-width: 100%; height: auto; border-radius: 5px; }
          blockquote { margin: 1em 0; padding: .35em 1em; border-left: .22em solid var(--accent); }
          table { border-collapse: collapse; width: 100%; }
          td,th { border: 1px solid var(--line); padding: .3em .7em; }
          td p,th p { margin: 0; }
          th,blockquote,pre,code { background: var(--faint); }
          pre,code { font: .92em/1.5 ui-monospace, monospace; white-space: pre-wrap; }
          pre { padding: .8em; } hr { border: 0; border-top: 1px solid var(--line); }
          .dark mark,.dark [style*="background-color"] { color: #1c2028; }
          .dark .highlight { color: inherit; background-color: #685627 !important; }
          .empty { color: gray; text-align: center; }
        </style>
        """
        let blank = html.replacingOccurrences(of: #"<(?!img\b|hr\b)[^>]*>|&nbsp;|\s+"#,
                                              with: "", options: [.regularExpression, .caseInsensitive]).isEmpty
        render(styles + (blank ? "<p class='empty'>\(emptyLabel)</p>" : html))
    }

    required init?(coder: NSCoder) { fatalError() }

    func invalidate() {
        cancelled = true
        onBoundary = nil
        navigationDelegate = nil
        stopLoading()
        removeFromSuperview()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let initial = !ready && action.targetFrame?.isMainFrame == true &&
            action.request.url?.absoluteString == "about:blank" && action.navigationType == .other
        decisionHandler(initial ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFailure?() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFailure?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !cancelled else { return }
        ready = true
        applyTheme()
        if startAtEnd { navigate(0, action: "end") }
        if pending != 0 { turn(pending); pending = 0 }
    }

    // Only trusted preview commands run, in a world isolated from page scripts.
    private func applyTheme() {
        let script = """
        if (isNote) {
          document.documentElement.classList.toggle('dark', dark);
          return;
        }
        window.quickLookStyle?.remove();
        const root = document.documentElement, body = document.body;
        const background = e => getComputedStyle(e).backgroundColor.match(/[.0-9]+/g)?.map(Number);
        const isDark = c => c && c[3] !== 0 && (c[0]*0.21 + c[1]*0.72 + c[2]*0.07) < 120;
        if (dark && body && !isDark(background(body)) && !isDark(background(root))) {
          const style = document.createElement('style');
          style.textContent = `
            html { color-scheme: dark !important; background-color: #191919 !important; color: #171717;
                   scrollbar-color: #808080 #191919 !important; }
            body { color-scheme: light !important; background-color: white !important;
                   filter: invert(90%) hue-rotate(180deg) !important; }
            img:not(header img, [role=banner] img, [class*=logo i], [alt*=logo i]), video, canvas {
              filter: hue-rotate(180deg) invert(100%) !important;
            }
          `;
          root.appendChild(style);
          window.quickLookStyle = style;
        }
        """
        callAsyncJavaScript(script, arguments: ["dark": darkPaper, "isNote": isNote], in: nil, in: .defaultClient) { [weak self] _ in
            self?.isHidden = false
        }
    }

    func turn(_ direction: Int) {
        guard ready else { pending += direction; return }
        navigate(direction, action: "turn")
    }

    func checkWheelBoundary(_ direction: Int) {
        if ready { navigate(direction, action: "probe") }
    }

    private func navigate(_ direction: Int, action: String) {
        let script = """
        let target = document.scrollingElement;
        if (target.scrollHeight <= target.clientHeight + 24 ||
            /hidden|clip/.test(getComputedStyle(target).overflowY)) {
          // Some saved sites use a separate scrolling pane for the article.
          let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
          while (e && e !== document.body) {
            if (e.scrollHeight > e.clientHeight + 2 && /auto|scroll/.test(getComputedStyle(e).overflowY)) {
              target = e; break;
            }
            e = e.parentElement;
          }
        }
        const end = Math.max(0, target.scrollHeight - target.clientHeight);
        if (action === 'end') {
          target.scrollTo({top: end, behavior: 'instant'});
          return false;
        }
        // Only cross on a new turn *after* reaching the boundary. Allow
        // subpixel offsets and small body margins on a one-screen document.
        if (end <= 2 || (direction < 0 ? target.scrollTop <= 1 : target.scrollTop >= end - 1)) {
          return true;
        }
        if (action === 'turn') {
          const step = Math.max(1, Math.round(target.clientHeight * .90));
          target.scrollBy({top: direction * step, behavior: 'instant'});
        }
        return false;
        """
        callAsyncJavaScript(script, arguments: ["direction": direction, "action": action],
                            in: nil, in: .defaultClient) { [weak self] result in
            guard let self, !self.cancelled, case .success(let value) = result,
                  value as? Bool == true else { return }
            self.onBoundary?(direction < 0 ? -1 : 1, action == "probe")
        }
    }
}
