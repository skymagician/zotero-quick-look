// SPDX-License-Identifier: GPL-3.0-or-later
"use strict";

const listeners = new Map();
const navigation = new Map([
  ["ArrowLeft", "previousPage"], ["PageUp", "previousPage"],
  ["ArrowRight", "nextPage"], ["PageDown", "nextPage"],
  ["[", "previousFile"], ["]", "nextFile"]
]);
let rootURI;
let helperDirectory;
let preview;
let frameReader;

function useChinese() {
  const language = Zotero.Prefs.get("quickLook.language");
  return language === "zh" || (language !== "en" && /^zh/i.test(Zotero.locale));
}

function install() {}
function uninstall() {}

function startup(data) {
  rootURI = data.rootURI;
  for (const window of Zotero.getMainWindows()) onMainWindowLoad({ window });
  if (Zotero.isMac && Zotero.PreferencePanes) {
    return Zotero.PreferencePanes.register({
      pluginID: data.id, id: "zotero-prefpane-quick-look",
      label: "Quick Look", image: "icon.svg", src: "settings.xhtml", scripts: ["settings.js"]
    }).catch(error => Zotero.logError(error));
  }
}

function onMainWindowLoad({ window }) {
  if (!Zotero.isMac || listeners.has(window)) return;
  const listener = event => onKeyDown(window, event);
  window.addEventListener("keydown", listener, true);
  listeners.set(window, listener);
}

function onMainWindowUnload({ window }) {
  const listener = listeners.get(window);
  if (listener) {
    window.removeEventListener("keydown", listener, true);
    listeners.delete(window);
  }
  if (preview?.window === window) closePreview();
}

function shutdown() {
  frameReader = null;
  for (const window of listeners.keys()) onMainWindowUnload({ window });
  if (helperDirectory?.exists()) helperDirectory.remove(true);
  helperDirectory = null;
}

function activeTree(window, view) {
  return view?.id && window.ZoteroPane?.itemsView === view &&
    window.Zotero_Tabs?.selectedType === "library" &&
    window.document.activeElement?.id === view.id;
}

function onKeyDown(window, event) {
  if (event.defaultPrevented || event.isComposing || event.keyCode === 229 ||
      event.altKey || event.ctrlKey || event.metaKey || event.shiftKey || Zotero.locked) return;

  const view = window.ZoteroPane?.itemsView;
  const { key } = event;
  const open = preview?.window === window && preview.view === view;
  const toggleSidebar = open && preview.hasPDF && /^[a-z]$/i.test(key)
    && key.toUpperCase() === preview.settings?.sidebarKey;
  if (key !== " " && !toggleSidebar && !(open && (key === "Escape" || navigation.has(key)))) return;
  if (!activeTree(window, view) || event.target !== window.document.activeElement ||
      view.tree?._typingString) return;
  if (!open && !view.getSelectedItems().length) return;

  // Never consume Up/Down. Zotero moves to the next selectable row and the
  // same onSelect listener follows keyboard, mouse and trackpad changes.
  event.preventDefault();
  event.stopPropagation();
  if (toggleSidebar) {
    if (!event.repeat) send(preview, { action: "toggleSidebar" });
    return;
  }
  if (open && navigation.has(key)) {
    send(preview, { action: navigation.get(key) });
    return;
  }
  if (event.repeat) return;
  if (preview) closePreview();
  if (!open) startPreview(window, view);
}

function startPreview(window, view) {
  const session = { window, view, revision: 0, items: null, process: null };
  preview = session;
  session.close = () => { if (preview === session) closePreview(); };
  // A helper launch can briefly deactivate the entire Zotero app. Only
  // close for a real change of focus to another control inside Zotero.
  session.onFocus = event => {
    if (event.target === window.document || event.target === window) return;
    if (!activeTree(window, view)) session.close();
  };
  session.select = () => {
    if (preview !== session) return;
    if (!activeTree(window, view)) return session.close();
    const items = view.getSelectedItems();
    if (sameItems(session.items, items)) return;
    session.items = items;
    session.notes = null;
    const revision = ++session.revision;
    clearTimeout(session.timer);
    // Coalesce key-repeat bursts. The first preview starts immediately.
    const update = () => updatePreview(session, items, revision)
      .catch(error => { if (session.revision === revision) fail(session, error); });
    if (revision === 1) update();
    else session.timer = setTimeout(update, 45);
  };
  view.onSelect.addListener(session.select);
  window.addEventListener("focusin", session.onFocus);
  session.select();
}

function closePreview() {
  const session = preview;
  preview = null;
  clearTimeout(session.timer);
  session.view.onSelect.removeListener(session.select);
  session.window.removeEventListener("focusin", session.onFocus);
  // EOF closes only our own panel, including when Zotero exits.
  if (session.process) {
    session.process.stdin.close().catch(() => {});
  }
}

function sameItems(a, b) {
  return a && a.length === b.length && a.every((item, i) => item.id === b[i].id);
}

// Zotero's recommendation can put an older supplement ahead of the paper.
// Rank only siblings. Avoid opening or indexing every PDF while browsing.
function attachmentRank(parent, attachment, path) {
  if (!/\.pdf$/i.test(path) && !attachment.isPDFAttachment?.()) return 3;
  const clean = value => String(value || "").normalize("NFKC").toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  const title = clean(parent.getField?.("title"));
  const label = clean(attachment.getField?.("title"));
  const name = clean(path.split("/").pop().replace(/\.pdf$/i, ""));
  const url = String(attachment.getField?.("url") || "").split(/[?#]/)[0];
  // Don't confuse an article about e.g. "Attachment" with its appendices.
  const matches = title.length > 3 && (label.includes(title) || name.includes(title));
  const extra = s => title.length > 3 ? s.replace(title, "") : s;
  const hints = [extra(label), extra(name), extra(clean(url.replace(/\.pdf$/i, "").split("/").slice(-2).join("/")))];
  const supplement = hint =>
    /\b(?:appendix|appendices|appx|attachments?|supplements?|supplementary|supplemental|suppl?|sup|si|mmc|esm|supplmat)\d*\b/.test(hint)
    || /\b(?:supporting (?:info(?:rmation)?|material|data)|additional (?:file|material)s?|s\d{1,4}$)\b/.test(hint)
    || /附件|附[录錄表图圖]|[补補]充(?:材料|信息|资料|資料|文件|数据|數據|说明|說明|文[档檔])|附加材料|支持信息/.test(hint);
  if (hints.some(supplement)) return 2;
  const main = /\b(?:full ?text|main|published version|article text|manuscript)\b|^(?:paper|article)(?: pdf)?$|正文|全文|主文/;
  return matches || main.test(label) || main.test(name) ? 0 : 1;
}

// Only send titles while browsing parents. Ask for rich text and local images
// when the user actually reaches the note. A note is never a filesystem path.
function addNote(item, entries, notes) {
  if (!item?.isNote?.() || item.deleted || notes.has(item.id)) return;
  const title = item.getNoteTitle()?.replace(/\s+/g, " ").trim() ||
    (useChinese() ? "无标题笔记" : "Untitled note");
  notes.set(item.id, item);
  entries.set(item.id, { noteID: item.id, title });
}

async function sendNote(session, { revision, noteID }) {
  const item = session.notes?.get(noteID);
  const current = () => preview === session && session.revision === revision &&
    session.notes?.get(noteID) === item;
  if (!item || !current()) return;
  let html;
  try {
    try { html = item.getNote(); }
    catch {
      await item.loadDataType("note");
      if (!current()) return;
      html = item.getNote();
    }
    if (html?.includes("data-attachment-key") && Zotero.Notes?.getExportableNote) {
      // Zotero checks the library and parent before embedding local images.
      // A missing image should not prevent the text from being displayed.
      try { html = await Zotero.Notes.getExportableNote(item) || html; }
      catch { /* retain the original note */ }
    }
  }
  catch { html = null; }
  if (current()) send(session, { action: "note", revision, noteID, html });
}

async function collectFiles(item, entries, notes, isCurrent) {
  if (item.isAnnotation()) item = item.parentItem;
  if (!item) return;
  if (item.isNote?.()) return addNote(item, entries, notes);
  const candidates = item.isRegularItem() ? await item.getBestAttachments() : [item];
  const local = [];
  for (const attachment of candidates) {
    if (!isCurrent()) return;
    if (!attachment.isFileAttachment()) continue;
    try {
      const path = await attachment.getFilePathAsync();
      if (path) local.push({ path, attachment });
    }
    catch (error) {
      Zotero.logError(error);
    }
  }
  if (local.length > 1) {
    for (const file of local) file.rank = attachmentRank(item, file.attachment, file.path);
    local.sort((a, b) => a.rank - b.rank); // Stable ties preserve Zotero's order.
  }
  for (const file of local) entries.set(file.path, file.path);
  if (isCurrent() && item.isRegularItem() && item.getNotes) {
    try {
      const ids = item.getNotes();
      if (ids.length) {
        const children = await Zotero.Items.getAsync(ids);
        for (const child of children) addNote(child, entries, notes);
      }
    }
    catch (error) { Zotero.logError(error); }
  }
}

async function updatePreview(session, items, revision) {
  const { window, view } = session;
  const entries = new Map();
  const notes = new Map();
  const isCurrent = () => preview === session && session.revision === revision;
  for (const item of items) {
    await collectFiles(item, entries, notes, isCurrent);
    if (!isCurrent()) return;
  }
  if (!isCurrent()) return;
  if (!activeTree(window, view)) return session.close();
  if (!sameItems(items, view.getSelectedItems())) return session.select();

  if (!session.launch) session.launch = launch(session);
  await session.launch;
  if (preview !== session || session.revision !== revision) return;
  if (!activeTree(window, view)) return session.close();
  if (!sameItems(items, view.getSelectedItems())) return session.select();
  // An empty list clears the stale PDF but keeps arrow-key browsing alive.
  const files = [...entries.values()];
  session.notes = notes;
  session.hasPDF = typeof files[0] === "string" && /\.pdf$/i.test(files[0]);
  send(session, {
    action: "show", files, revision,
    settings: session.settings,
    anchor: [window.screenX + window.outerWidth / 2, window.screenY + window.outerHeight / 2]
  });
}

function validFrame(frame) {
  // Display number, offsets from its top-left corner, width and height (points).
  return Array.isArray(frame) && frame.length === 5 && frame.every(Number.isSafeInteger)
    && frame[3] > 0 && frame[4] > 0;
}

function readSettings() {
  const settings = {};
  for (const key of ["width", "height", "position", "remember", "fitWidth", "thumbnails", "frosted"]) {
    settings[key] = Zotero.Prefs.get("quickLook." + key);
  }
  const theme = Zotero.Prefs.get("quickLook.theme");
  settings.theme = ["light", "dark"].includes(theme) ? theme : "system";
  const key = Zotero.Prefs.get("quickLook.sidebarKey");
  settings.sidebarKey = /^[A-Z]$/.test(key) ? key : "";
  if (settings.remember) {
    try {
      const frame = JSON.parse(Zotero.Prefs.get("quickLook.lastFrame") || "null");
      if (validFrame(frame)) settings.frame = frame;
    }
    catch {} // A damaged preference should never stop a preview from opening.
  }
  return settings;
}

async function readFrames(session, stdout) {
  let pending = "";
  while (true) {
    const chunk = await stdout.readString();
    if (!chunk) return;
    const lines = (pending + chunk).split("\n");
    pending = lines.pop();
    if (pending.length > 512) pending = "";
    for (const line of lines) {
      if (frameReader !== session) continue;
      let frame;
      try { frame = JSON.parse(line); } catch { continue; }
      if (frame?.revision === session.revision && Number.isSafeInteger(frame.noteID)) {
        sendNote(session, frame).catch(error => fail(session, error));
        continue;
      }
      // Mouse and keyboard file changes can both switch a mixed selection
      // between PDF and non-PDF. Do not capture the sidebar key on a web page.
      if (frame?.revision === session.revision && typeof frame.pdf === "boolean") {
        session.hasPDF = frame.pdf;
        continue;
      }
      if (!session.settings.remember || !validFrame(frame)) continue;
      const current = readSettings();
      if (["remember", "width", "height", "position"].some(k => current[k] !== session.settings[k])) continue;
      Zotero.Prefs.set("quickLook.lastFrame", JSON.stringify(frame));
    }
  }
}

async function launch(session) {
  const { Subprocess } = ChromeUtils.importESModule("resource://gre/modules/Subprocess.sys.mjs");
  const process = await Subprocess.call({
    command: helperPath(),
    arguments: useChinese() ? ["--zh"] : []
  });
  // A quick Space–Space can overlap the previous helper's final frame write.
  if (frameReader?.done) {
    await Promise.race([frameReader.done, new Promise(resolve => setTimeout(resolve, 120))]);
  }
  if (preview !== session) {
    await process.stdin.close();
    return;
  }
  session.process = process;
  session.settings = readSettings();
  frameReader = session;
  session.done = readFrames(session, process.stdout)
    .catch(error => Zotero.logError(error))
    .finally(() => { if (frameReader === session) frameReader = null; });
  process.wait().then(({ exitCode }) => {
    if (preview !== session) return;
    if (exitCode) fail(session, new Error("Zotero Quick Look exited with code " + exitCode));
    else session.close();
  }).catch(error => fail(session, error));
}

function send(session, message) {
  // No shell, network listener or filenames on the command line.
  session.process?.stdin.write(JSON.stringify(message) + "\n")
    .catch(error => fail(session, error));
}

function fail(session, error) {
  if (preview !== session) return;
  session.close();
  Zotero.logError(error);
  const notice = new Zotero.ProgressWindow({ window: session.window });
  notice.changeHeadline("Zotero Quick Look");
  notice.addDescription(useChinese() ? "无法启动预览窗口。" : "Could not start the preview.");
  notice.show();
  notice.startCloseTimer(2500);
}

// The OS needs an executable on disk. Extract only the bundled app's known
// files, once per plugin lifetime, into a private directory with a unique name.
function helperPath() {
  const Ci = Components.interfaces;
  const executable = "QuickLookPanel.app/Contents/MacOS/QuickLookPanel";
  if (helperDirectory?.exists()) return helperDirectory.path + "/" + executable;

  const uri = Services.io.newURI(rootURI);
  const archive = uri.QueryInterface(Ci.nsIJARURI).JARFile.QueryInterface(Ci.nsIFileURL).file;
  const zip = Components.classes["@mozilla.org/libjar/zip-reader;1"].createInstance(Ci.nsIZipReader);
  const dir = Services.dirsvc.get("TmpD", Ci.nsIFile);
  dir.append("zotero-quick-look");
  dir.createUnique(Ci.nsIFile.DIRECTORY_TYPE, 0o700);
  try {
    zip.open(archive);
    try {
      for (const path of ["QuickLookPanel.app", "QuickLookPanel.app/Contents",
        "QuickLookPanel.app/Contents/MacOS", "QuickLookPanel.app/Contents/_CodeSignature"]) {
        Zotero.File.pathToFile(dir.path + "/" + path).create(Ci.nsIFile.DIRECTORY_TYPE, 0o700);
      }
      for (const path of ["QuickLookPanel.app/Contents/Info.plist",
        "QuickLookPanel.app/Contents/_CodeSignature/CodeResources", executable]) {
        const file = Zotero.File.pathToFile(dir.path + "/" + path);
        zip.extract(path, file);
        if (path === executable) file.permissions = 0o700;
      }
    }
    finally { zip.close(); }
  }
  catch (error) {
    dir.remove(true);
    throw error;
  }
  helperDirectory = dir;
  return dir.path + "/" + executable;
}
