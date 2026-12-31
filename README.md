# Zotero Quick Look

[**Download the plugin**](https://github.com/skymagician/zotero-quick-look/releases/latest/download/zotero-quick-look.xpi) · [Releases](https://github.com/skymagician/zotero-quick-look/releases) · [中文说明](README.zh-CN.md) · [Report a problem](https://github.com/skymagician/zotero-quick-look/issues)

Select a paper or a note in Zotero on your Mac and press **Space**. Use **↑ ↓** to skim the next items in your library while the same preview window stays open. Press **Space** again to close it.

![Pressing the down arrow twice previews three PDFs in the same window. Space closes the preview.](docs/quick-look.gif)

## Install on macOS

1. Download [zotero-quick-look.xpi](https://github.com/skymagician/zotero-quick-look/releases/latest/download/zotero-quick-look.xpi). Keep the file intact. If your browser tries to install it, right-click the link and save the linked file.
2. In Zotero, open **Tools → Plugins**. Click the gear and choose **Install Plugin From File…**.
3. Select the XPI and check that **Zotero Quick Look** is enabled. Click a row in the middle pane and press **Space**.

**Requirements.** macOS 14 or newer. The XPI includes an Apple Silicon and Intel universal helper built from the [Swift source](native/). The helper is ad hoc signed and has not been notarized by Apple. The plugin was tested on Apple Silicon with Zotero 11.0.1 beta 1. Its manifest permits Zotero 7.0 through 11.0.x. Intel and older Zotero releases have not been tested. There is no Windows or Linux build.

**Updates.** Starting with 1.8.0, Zotero's plugin manager checks the [update manifest](https://github.com/skymagician/zotero-quick-look/releases/latest/download/updates.json) on GitHub. Automatic installation follows your Zotero update preferences. To check manually, use the gear menu in **Tools → Plugins**. If you used a local build from this project up to 1.7.0, install the new XPI once over it. Your preferences carry over.

## Try it with one paper

Select an article with a PDF, a supplement and a note. The main PDF usually opens first. Press **]** to jump to the supplement and **]** again to read the note. The counter at the left of the toolbar opens a menu of everything in the selection. You can also expand the article and press Space on just the note.

<table>
  <thead>
    <tr>
      <th width="50%">PDF with synced thumbnails</th>
      <th width="50%">Child note in dark mode</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td width="50%" align="center" valign="top"><a href="docs/pdf.png"><img src="docs/pdf.png" width="100%" alt="Light PDF preview showing the page counter, thumbnails and Open With button"></a></td>
      <td width="50%" align="center" valign="top"><a href="docs/note.png"><img src="docs/note.png" width="100%" alt="Dark note preview with a citation, quotation, list and table"></a></td>
    </tr>
  </tbody>
</table>

*Both examples use the same fictional field report. Select either image for a larger view.*

| Control | What it does |
| --- | --- |
| **Space** / **Esc** | Toggle the preview / close it |
| **↑ ↓** or click another row | Change the selected Zotero item |
| **← →** or **Page Up / Page Down** | Turn a PDF page or move about 90% of a screen in a note or web snapshot |
| **[** / **]** | Go to the start of the previous / next attachment or note |
| **S** | Toggle the PDF sidebar. Change the letter or disable it in Settings |
| Scroll or click a thumbnail | Browse continuously or jump to a PDF page |
| Magnifying glasses | Zoom out or in |
| Diagonal arrows | Expand to the usable screen area or restore the previous window. Option-click to reset page zoom |
| Sun or moon | Temporarily change the reading colors. Snapshots and notes share one choice, PDFs have their own |
| Arrow in a square | Choose a macOS application to open the current file. **Other…** lets you choose an unlisted app |

Turning past the last page takes you to the next attachment or note. Going back from the top returns to the end of the previous one. With a trackpad, lift your fingers and scroll again at the boundary. For other formats handled by macOS Quick Look, the arrow keys switch files.

The shortcuts apply only in the library item list. Editing a note or typing in search keeps the usual behavior. Disable the plugin to restore Zotero's normal Space key behavior. If another plugin also uses Space in the item list, enable just one of the two shortcuts.

## How the preview chooses what to show

- **Papers.** The plugin uses the paper title, attachment title, filename and source URL to rank likely main PDFs ahead of supplements, followed by other local files and then child notes. Zotero's order breaks ties. Names such as “Full Text” and “Appendix” help when the order is ambiguous.
- **Notes.** Standalone and child notes open read-only. The panel requests the body only when you reach a note. It displays rich text, tables, citations and locally available embedded images where possible. Edit notes in Zotero. Notes have no external file action.
- **Specific selections.** Select an attachment to preview just that file, or an annotation to preview its parent attachment. Multiple rows are combined and deduplicated. Items without local files or notes clear the preview. Download cloud-only files in Zotero first.
- **Web snapshots.** Single-file HTML snapshots work best. The preview disables page scripts, external resources and link navigation. Content that relies on those features may be missing.
- **Other files.** macOS supplies previews for supported formats. Some locked PDFs use this fallback and lack the custom page controls. For text selection, annotations and links, open the PDF in a reader.

## Settings

Open **Zotero → Settings → Quick Look**. **Language** defaults to **Follow Zotero**. Choose **English** or **简体中文** to override it. The settings pane switches immediately. Close and reopen the preview to apply the language and other preferences to the panel. macOS controls its own system dialogs.

- Set the initial width and height in points, or leave either blank for automatic sizing. Choose left, center or right on the Zotero display. The window remembers manual moves and resizes by default. Use **Forget saved layout** to start fresh. Temporary expansion leaves the saved layout intact.
- Choose whether PDFs fit the width or the whole page, whether the sidebar opens by default, and which letter toggles it.
- Follow the system appearance or choose a light or dark window. The optional frosted toolbar and sidebar use macOS materials. The reading area stays opaque. A temporary color choice lasts until the preview closes.

## Privacy and implementation

The [plugin](plugin/bootstrap.js) starts a non-activating [AppKit panel](native/Panel.swift) from a private temporary directory. Paths and note content travel through local pipes. PDFKit draws the pages and WebKit renders notes and snapshots in a nonpersistent view. The preview creates no HTML export of a note and uploads no documents. It needs no global keyboard hook or Accessibility permission.

**Open With** hands the original file to the application you select. Saving edits there changes the original. Opening a snapshot externally may allow the browser to load remote resources. The system default application stays unchanged.

## Build and release

On a Mac with Xcode Command Line Tools, run `./build.sh` to create `dist/zotero-quick-look.xpi`. For the full test suite, install Node.js 18+ and run `node --test tests/*.cjs` and `./tests/native.sh` in a graphical session. The native tests briefly show synthetic previews.

For a release, set the same version in [manifest.json](plugin/manifest.json) and [Info.plist](native/Info.plist). Run `./scripts/package-release.sh` to test, build, verify the app signature and produce `dist/updates.json` with the SHA-256 digest of the XPI. Tag the matching commit with `v` followed by the version. Attach **both** files to the same stable GitHub Release and mark it latest. Rebuilding changes the digest. Fork maintainers should change the plugin ID, homepage and update URL before distributing their own builds.

## Credits and license

The Space-to-preview workflow was inspired by [Mikko Rönkkö’s ZoteroQuickLook](https://github.com/mronkko/ZoteroQuickLook) and [404neko’s ZoteroQuickLookReload](https://github.com/404neko/ZoteroQuickLookReload). This independent, community-maintained implementation uses a native macOS panel. It is unaffiliated with Zotero, Apple and the earlier projects.

Released under the [GNU General Public License, version 3 or later](LICENSE) (GPL-3.0-or-later).
