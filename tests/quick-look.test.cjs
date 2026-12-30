// SPDX-License-Identifier: GPL-3.0-or-later
const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");
const { setImmediate: settle } = require("node:timers/promises");

const bootstrap = readFileSync(join(__dirname, "../plugin/bootstrap.js"), "utf8");
const prefs = readFileSync(join(__dirname, "../plugin/prefs.js"), "utf8");

function item(id, path) {
  return {
    id, isAnnotation: () => false, isRegularItem: () => false,
    isFileAttachment: () => true, getFilePathAsync: async () => path
  };
}

function parent(id, ...attachments) {
  return {
    id, isAnnotation: () => false, isRegularItem: () => true,
    getBestAttachments: async () => attachments
  };
}

function fixture(selection = [item(1, "/test.pdf")], mac = true) {
  const handlers = new Map();
  const subscribers = new Set();
  const processes = [];
  const notices = [];
  const errors = [];
  const defaults = new Map();
  const overrides = new Map();
  vm.runInNewContext(prefs, { pref: (key, value) => defaults.set(key.slice("extensions.zotero.".length), value) });
  const view = {
    id: "item-tree-main-second", tree: {}, selection,
    getSelectedItems() { return this.selection; },
    onSelect: {
      addListener: fn => subscribers.add(fn),
      removeListener: fn => subscribers.delete(fn)
    }
  };
  const target = { id: view.id };
  const window = {
    ZoteroPane: { itemsView: view },
    Zotero_Tabs: { selectedType: "library" },
    document: { activeElement: target },
    screenX: 100, screenY: 40, outerWidth: 900, outerHeight: 720,
    addEventListener(type, fn, capture) {
      if (type === "keydown") assert.equal(capture, true);
      assert.equal(handlers.has(type), false);
      handlers.set(type, fn);
    },
    removeEventListener(type, fn, capture) {
      if (type === "keydown") assert.equal(capture, true);
      assert.equal(handlers.get(type), fn);
      handlers.delete(type);
    }
  };
  const Zotero = {
    isMac: mac, locale: "zh-CN", getMainWindows: () => [window],
    Prefs: {
      get: key => overrides.get(key) ?? defaults.get(key),
      set: (key, value) => overrides.set(key, value),
      clear: key => overrides.delete(key)
    },
    PreferencePanes: { async register(options) { Zotero.pane = options; } },
    logError: error => errors.push(error),
    ProgressWindow: class {
      changeHeadline() {}
      addDescription(message) { notices.push(message); }
      show() {}
      startCloseTimer() {}
    }
  };
  const Subprocess = {
    async call(options) {
      const messages = [];
      let finish;
      let output;
      const exit = new Promise(resolve => { finish = resolve; });
      const proc = {
        options, messages, closed: false,
        finish(status) { output?.(""); finish(status); },
        emit(line) { output(line); },
        stdout: { readString() { if (proc.closed) return Promise.resolve(""); return new Promise(resolve => { output = resolve; }); } },
        stdin: {
          async write(line) {
            assert.ok(line.endsWith("\n"));
            messages.push(JSON.parse(line));
          },
          async close() { proc.closed = true; output?.(""); }
        },
        wait: () => exit
      };
      processes.push(proc);
      return proc;
    }
  };
  const ChromeUtils = { importESModule: () => ({ Subprocess }) };
  const plugin = vm.createContext({ Zotero, ChromeUtils, setTimeout, clearTimeout });
  vm.runInContext(bootstrap, plugin);
  plugin.helperPath = () => "/app/QuickLookPanel";
  plugin.startup({ id: "space-preview@zoteroquicklook.local", rootURI: "jar:file:///plugin.xpi!/" });

  function press(fields = {}) {
    const event = {
      key: " ", target, prevented: false, stopped: false,
      preventDefault() { this.prevented = true; },
      stopPropagation() { this.stopped = true; },
      ...fields
    };
    handlers.get("keydown")?.(event);
    assert.equal(event.stopped, event.prevented);
    return event.prevented;
  }

  function select(...items) {
    view.selection = items;
    for (const fn of subscribers) fn();
  }

  return { plugin, window, view, press, select, handlers, subscribers, processes,
    notices, errors, Zotero, Subprocess };
}

const debounce = () => new Promise(resolve => setTimeout(resolve, 75));

test("Space queues every local child in order, quotes and newlines survive as data", async () => {
  const path = "/文献库/Smith's report & (附\n件).pdf";
  const book = parent(4, item(1, false), item(2, path), item(3, "/extra.txt"));
  const f = fixture([book]);
  assert.equal(f.press(), true);
  assert.equal(f.press({ repeat: true }), true);
  await settle();
  assert.equal(f.processes.length, 1);
  const proc = f.processes[0];
  assert.equal(proc.options.command, "/app/QuickLookPanel");
  assert.deepEqual(proc.messages, [{ action: "show", files: [path, "/extra.txt"], revision: 1, anchor: [550, 400], settings: {
    width: 0, height: 0, position: "right", remember: true, frosted: true, fitWidth: true, thumbnails: true, theme: "system",
    sidebarKey: "S"
  } }]);
  assert.deepEqual(f.view.selection, [book]);
  assert.equal(f.press(), true);
  assert.equal(proc.closed, true);
});

test("Up/Down move the native tree, selection changes reuse one panel, including empty items", async () => {
  const f = fixture();
  f.press();
  await settle();
  assert.equal(f.press({ key: "ArrowDown" }), false);
  f.select(item(2, "/next.pdf"));
  await debounce();
  f.select(parent(3));
  await debounce();
  assert.equal(f.press({ key: "ArrowUp" }), false);
  f.select(item(2, "/next.pdf"));
  await debounce();
  assert.equal(f.processes.length, 1);
  assert.deepEqual(f.processes[0].messages.map(m => m.files), [
    ["/test.pdf"], ["/next.pdf"], [], ["/next.pdf"]
  ]);
  assert.equal(f.press({ key: "Escape" }), true);
  assert.equal(f.subscribers.size, 0);
  assert.equal(f.press({ key: "Escape" }), false);
});

test("page and file shortcuts are active only while previewing", async () => {
  const child = item(4, "/image.png");
  const note = { id: 5, isAnnotation: () => true, parentItem: child };
  const f = fixture([child, note, parent(6, item(7, "/article.pdf"))]);
  const keys = ["ArrowLeft", "ArrowRight", "PageDown", "PageUp", "]", "["];
  for (const key of keys) assert.equal(f.press({ key }), false);
  f.press();
  await settle();
  const proc = f.processes[0];
  assert.deepEqual(proc.messages[0].files, ["/image.png", "/article.pdf"]);
  for (const key of keys) assert.equal(f.press({ key }), true);
  assert.deepEqual(proc.messages.slice(1).map(m => m.action), [
    "previousPage", "nextPage", "nextPage", "previousPage", "nextFile", "previousFile"
  ]);
  assert.equal(f.press({ key: "ArrowRight", metaKey: true }), false);
  f.press();
  assert.equal(f.press({ key: "ArrowRight" }), false);
});

test("leave editors, readers, modifiers, composition and type-ahead alone", async () => {
  const f = fixture();
  for (const fields of [
    { target: { id: "search" } }, { target: { id: "note-editor" } },
    { key: "Enter" }, { key: "Escape" }, { ctrlKey: true }, { altKey: true },
    { shiftKey: true }, { metaKey: true }, { defaultPrevented: true },
    { isComposing: true }, { keyCode: 229 }
  ]) assert.equal(f.press(fields), false);
  f.window.Zotero_Tabs.selectedType = "reader";
  assert.equal(f.press(), false);
  f.window.Zotero_Tabs.selectedType = "library";
  f.view.tree._typingString = "a";
  assert.equal(f.press(), false);
  f.view.tree._typingString = "";
  f.Zotero.locked = true;
  assert.equal(f.press(), false);
  assert.equal(fixture([]).press(), false);
  assert.equal(fixture([], false).handlers.size, 0);
  await settle();
  assert.equal(f.processes.length, 0);
});

test("ignore linked URLs and missing files", async () => {
  const link = { ...item(2, "https://example.org"), isFileAttachment: () => false };
  const f = fixture([link, item(3, false), parent(4)]);
  f.press();
  await settle();
  assert.deepEqual(f.processes[0].messages[0].files, []);
  assert.equal(f.view.selection.length, 3);
});

test("only the latest selection wins after a slow or repeated change", async () => {
  let finish;
  const slow = new Promise(resolve => { finish = resolve; });
  const f = fixture([item(1, slow)]);
  f.press();
  f.select(item(2, "/skipped.pdf"));
  f.select(item(3, "/latest.pdf"));
  await debounce();
  finish("/late.pdf");
  await settle();
  assert.deepEqual(f.processes[0].messages.map(m => m.files), [["/latest.pdf"]]);
});

test("a closed window, blur, or tab change cancels a pending preview", async () => {
  for (const cancel of [
    f => f.press(), f => f.plugin.shutdown(),
    f => { f.window.document.activeElement = {}; f.handlers.get("focusin")({ target: {} }); },
    f => { f.window.Zotero_Tabs.selectedType = "reader"; }
  ]) {
    const f = fixture();
    f.press();
    cancel(f);
    await settle();
    assert.equal(f.processes.length, 0);
    assert.equal(f.subscribers.size, 0);
  }
});

test("late process exits cannot close a newer panel and closing by mouse releases shortcuts", async () => {
  const f = fixture();
  f.press();
  await settle();
  f.press();
  f.press();
  await settle();
  f.processes[0].finish({ exitCode: 1 });
  await settle();
  assert.equal(f.subscribers.size, 1);
  assert.equal(f.notices.length, 0);
  f.processes[1].finish({ exitCode: 0 });
  await settle();
  assert.equal(f.subscribers.size, 0);
  assert.equal(f.press({ key: "PageUp" }), false);
});

test("startup is idempotent and unload closes the private pipe", async () => {
  const f = fixture();
  f.plugin.onMainWindowLoad({ window: f.window });
  assert.equal(f.handlers.size, 1);
  f.press();
  await settle();
  f.plugin.onMainWindowUnload({ window: f.window });
  assert.equal(f.processes[0].closed, true);
  assert.equal(f.handlers.size, 0);
  assert.equal(f.subscribers.size, 0);
});

test("a failed launch reports an error and can be retried", async () => {
  const f = fixture();
  const call = f.Subprocess.call;
  f.Subprocess.call = async () => { throw new Error("unavailable"); };
  f.press();
  await settle();
  assert.equal(f.errors.length, 1);
  assert.equal(f.notices.length, 1);
  f.Subprocess.call = call;
  f.press();
  await settle();
  assert.equal(f.processes.length, 1);
});

test("temporary app deactivation during launch does not kill the preview", async () => {
  const f = fixture();
  f.press();
  await settle();
  f.handlers.get("deactivate")?.();
  f.handlers.get("focusin")({ target: f.window.document });
  assert.equal(f.processes[0].closed, false);
  assert.equal(f.press({ key: "ArrowRight" }), true);
  f.press();
});

test("pane is registered and dimension changes survive closing and reopening", async () => {
  const f = fixture();
  const { Prefs, pane } = f.Zotero;
  assert.equal(pane.pluginID, "space-preview@zoteroquicklook.local");
  assert.equal(pane.src, "settings.xhtml");
  Prefs.set("quickLook.position", "center");
  Prefs.set("quickLook.width", 880);
  Prefs.set("quickLook.frosted", false);
  Prefs.set("quickLook.lastFrame", "bad json");
  f.press();
  await settle();
  const proc = f.processes[0];
  const { settings } = proc.messages[0];
  assert.equal(settings.frame, undefined);
  assert.equal(settings.frosted, false);
  assert.equal(settings.width, 880);
  assert.equal(settings.position, "center");
  proc.emit("[1,20,30,900,850]\nnoise\n[1,40,");
  await settle();
  assert.equal(Prefs.get("quickLook.lastFrame"), "[1,20,30,900,850]");
  proc.emit('60,955,808]\n["x",1,1,1,1]\n');
  f.press();
  f.press();
  await settle();
  assert.deepEqual(f.processes[1].messages[0].settings.frame, [1,40,60,955,808]);
  f.press();
});

test("window memory can be disabled or reset without saving the old panel again", async () => {
  const f = fixture();
  const { Prefs } = f.Zotero;
  Prefs.set("quickLook.lastFrame", "[1,10,10,700,800]");
  Prefs.set("quickLook.remember", false);
  f.press();
  await settle();
  assert.equal(f.processes[0].messages[0].settings.frame, undefined);
  f.processes[0].emit("[1,40,40,555,555]\n");
  await settle();
  assert.equal(Prefs.get("quickLook.lastFrame"), "[1,10,10,700,800]");
  f.press();
  Prefs.set("quickLook.remember", true);
  f.press();
  await settle();
  Prefs.set("quickLook.width", 640);
  Prefs.clear("quickLook.lastFrame");
  f.processes[1].emit("[1,50,50,700,600]\n");
  await settle();
  assert.equal(Prefs.get("quickLook.lastFrame"), "");
  f.press();
});

test("sidebar and theme defaults persist and saved webpages get both navigation shortcuts", async () => {
  const f = fixture([item(10, "/library/Snapshot.html")]);
  f.Zotero.Prefs.set("quickLook.thumbnails", false);
  f.Zotero.Prefs.set("quickLook.theme", "light");
  for (let i = 0; i < 2; i++) {
    f.press();
    await settle();
    const {messages} = f.processes[i];
    assert.equal(messages[0].settings.thumbnails, false);
    assert.equal(messages[0].settings.theme, "light");
    assert.deepEqual(messages[0].files, ["/library/Snapshot.html"]);
    for (const key of ["ArrowRight", "ArrowLeft", "PageDown", "PageUp"]) {
      assert.equal(f.press({key}), true);
    }
    assert.deepEqual(messages.slice(1).map(m => m.action), ["nextPage","previousPage","nextPage","previousPage"]);
    assert.equal(f.press({key:"ArrowDown"}), false);
    f.press();
  }
});

test("sidebar shortcut is configurable, PDF-only, ignores repeats and leaves other keyboard input alone", async () => {
  const f = fixture();
  assert.equal(f.press({ key: "s" }), false);
  f.press();
  await settle();
  assert.equal(f.press({ key: "s" }), true);
  assert.equal(f.press({ key: "s", repeat: true }), true);
  assert.equal(f.press({ key: "S" }), true);
  for (const fields of [{metaKey:true},{altKey:true},{ctrlKey:true},{shiftKey:true},{isComposing:true},{target:{id:"search"}}]) {
    assert.equal(f.press({ key: "s", ...fields }), false);
  }
  f.view.tree._typingString = "history";
  assert.equal(f.press({ key: "s" }), false);
  f.view.tree._typingString = "";
  assert.deepEqual(f.processes[0].messages.slice(1).map(x => x.action), ["toggleSidebar","toggleSidebar"]);
  f.select(item(2, "/local.html"));
  await debounce();
  assert.equal(f.press({key:"s"}), false);
  f.press();
  f.Zotero.Prefs.set("quickLook.sidebarKey", "T");
  f.select(item(3, "/file.PDF"));
  f.press();
  await settle();
  assert.equal(f.processes[1].messages[0].settings.sidebarKey, "T");
  assert.equal(f.press({key:"s"}), false);
  assert.equal(f.press({key:"t"}), true);
  f.press();
  f.Zotero.Prefs.set("quickLook.sidebarKey", "off");
  f.press();
  await settle();
  assert.equal(f.processes[2].messages[0].settings.sidebarKey, "");
  assert.equal(f.press({key:"s"}), false);
  assert.equal(f.press({key:"t"}), false);
  f.press();
});

test("multiple attachments skip missing files and duplicates, and switching preserves shortcuts only on PDFs", async () => {
  const pdf = item(1, "/main.pdf"), appendix = item(2, "/appendix.pdf"), web = item(3, "/page.html");
  const broken = item(4, false);
  broken.getFilePathAsync = async () => { throw new Error("missing"); };
  const f = fixture([parent(5, pdf, broken, appendix, web), appendix, parent(6, pdf, item(7, "/other.pdf"))]);
  f.Zotero.Prefs.set("quickLook.remember", false);
  f.Zotero.Prefs.set("quickLook.theme", "dark");
  f.press();
  await settle();
  const proc = f.processes[0];
  assert.deepEqual(proc.messages[0].files, ["/main.pdf", "/appendix.pdf", "/page.html", "/other.pdf"]);
  assert.equal(proc.messages[0].settings.theme, "dark");
  assert.equal(f.errors.length, 1);
  proc.emit('{"revision":1,"pdf":false}\n');
  await settle();
  assert.equal(f.press({key:"s"}), false);
  proc.emit('{"revision":1,"pdf":true}\n');
  await settle();
  assert.equal(f.press({key:"s"}), true);
  f.select(web);
  await debounce();
  assert.deepEqual(proc.messages.at(-1).files, ["/page.html"]);
  proc.emit('{"revision":1,"pdf":true}\n');
  await settle();
  assert.equal(f.press({key:"s"}), false);
  f.press();
});

test("manifest has a concise English description and invalid themes fall back to the system", async () => {
  const manifest = JSON.parse(readFileSync(join(__dirname, "../plugin/manifest.json"), "utf8"));
  assert.match(manifest.description, /^[ -~]{1,65}$/);
  const f = fixture();
  f.Zotero.Prefs.set("quickLook.theme", "unknown");
  f.press();
  await settle();
  assert.equal(f.processes[0].messages[0].settings.theme, "system");
  f.press();
});

test("a late full text outranks earlier snapshots, neutral PDFs, and supplements", async () => {
  const file = (id, name, title = "", url = "") => ({
    ...item(id, "/" + name), getField: key => key === "title" ? title : url
  });
  const record = parent(1,
    file(2, "article.html"), file(3, "a.PDF", "Attachment PDF"),
    file(4, "b.pdf", "补充材料"), file(5, "c.pdf", "PDF", "https://example.org/paper/mmc1.pdf?download"),
    file(6, "Unknown.pdf"), file(7, "Full-text.pdf"), file(8, "A_Online_Appendix.pdf"),
    file(9, "SI.pdf"), file(10, "f.pdf", "正文"), file(11, "Extra.png"));
  const f = fixture([record]);
  f.press();
  await settle();
  assert.deepEqual(f.processes[0].messages[0].files, [
    "/Full-text.pdf", "/f.pdf", "/Unknown.pdf", "/a.PDF", "/b.pdf", "/c.pdf",
    "/A_Online_Appendix.pdf", "/SI.pdf", "/article.html", "/Extra.png"
  ]);
  assert.equal(f.press({ key: "s" }), true);
  f.press();
});

test("match the article title without treating its own words as an appendix marker", async () => {
  const child = item(2, "/Attachment theory - supplementary materials.pdf");
  const paper = parent(1, child, item(3, "/x.pdf"), item(4, "/y.pdf"),
    item(5, "/Smith - 2025 - Attachment Theory.pdf"));
  paper.getField = () => "Attachment theory";
  const f = fixture([paper]);
  f.press();
  await settle();
  assert.deepEqual(f.processes[0].messages[0].files, [
    "/Smith - 2025 - Attachment Theory.pdf", "/x.pdf", "/y.pdf", "/Attachment theory - supplementary materials.pdf"
  ]);
  f.select(child);
  await debounce();
  assert.deepEqual(f.processes[0].messages.at(-1).files, ["/Attachment theory - supplementary materials.pdf"]);
  f.press();
});

function note(id, title, html) {
  return {
    id, isAnnotation: () => false, isNote: () => true,
    getNoteTitle: () => title, getNote: () => html
  };
}

test("preview standalone notes as read-only content, never paths or PDF shortcuts", async () => {
  const html = "<h1>标题</h1>\n<p>quoted \"text\"</p>";
  const f = fixture([note(11, "/a file.pdf", html)]);
  f.press();
  await settle();
  const proc = f.processes[0];
  assert.deepEqual(proc.messages[0].files, [{ noteID: 11, title: "/a file.pdf" }]);
  assert.equal(f.press({ key: "s" }), false);
  proc.emit('{"revision":1,"noteID":12}\n{"revision":0,"noteID":11}\n');
  await settle();
  assert.equal(proc.messages.length, 1);
  proc.emit('{"revision":1,"noteID":11}\n');
  await settle();
  assert.deepEqual(proc.messages[1], { action: "note", revision: 1, noteID: 11, html });
  f.press();
});

test("child notes come after local files, are deduplicated, and load images only on request", async () => {
  const child = note(12, " Reading\n list ", "<img data-attachment-key='K'>");
  const empty = note(13, "", "");
  const book = { ...parent(22, item(4, "/main.pdf")), getNotes: () => [12, 13, 14] };
  const f = fixture([book, child]);
  f.Zotero.Items = { getAsync: async () => [child, empty, { ...note(14), deleted: true }] };
  let calls = 0;
  f.Zotero.Notes = { getExportableNote: async n => {
    assert.equal(n, child);
    calls++;
    return "<img src='data:image/png;base64,abc'>";
  } };
  f.press();
  await settle();
  const proc = f.processes[0];
  assert.deepEqual(proc.messages[0].files,
    ["/main.pdf", { noteID: 12, title: "Reading list" }, { noteID: 13, title: "无标题笔记" }]);
  assert.equal(calls, 0);
  proc.emit('{"revision":1,"noteID":12}\n');
  await settle();
  assert.equal(calls, 1);
  assert.match(proc.messages[1].html, /data:image/);
  f.press();
});

test("a stale note export never replaces a new selection, and unavailable images keep the text", async () => {
  const html = "<p>Body</p><img data-attachment-key='K'>";
  const f = fixture([note(15, "Text", html)]);
  let finish;
  f.Zotero.Notes = { getExportableNote: () => new Promise(resolve => { finish = resolve; }) };
  f.press();
  await settle();
  const proc = f.processes[0];
  proc.emit('{"revision":1,"noteID":15}\n');
  await settle();
  f.select(note(16, "Another", html));
  finish("stale");
  await debounce();
  assert.deepEqual(proc.messages.map(x => x.action), ["show", "show"]);
  f.Zotero.Notes.getExportableNote = async () => { throw new Error("image unavailable"); };
  proc.emit('{"revision":2,"noteID":16}\n');
  await settle();
  assert.equal(proc.messages[2].html, html);
  f.press();
});

test("preview language follows Zotero by default and respects either manual override", async () => {
  const f = fixture([note(31, "", "")]);
  assert.equal(f.Zotero.Prefs.get("quickLook.language"), "auto");
  for (const [locale, pref, chinese] of [
    ["en-US", "auto", false], ["zh-TW", "auto", true], ["fr-FR", "auto", false],
    ["en-US", "zh", true], ["zh-CN", "en", false], ["zh-CN", "invalid", true]
  ]) {
    f.Zotero.locale = locale;
    f.Zotero.Prefs.set("quickLook.language", pref);
    f.press();
    await settle();
    const proc = f.processes.at(-1);
    assert.equal(proc.options.arguments.includes("--zh"), chinese);
    assert.equal(proc.messages[0].files[0].title, chinese ? "无标题笔记" : "Untitled note");
    f.press();
  }
});

test("switching languages redraws the pane without changing window memory or duplicating controls", () => {
  const { Zotero } = fixture();
  const script = readFileSync(join(__dirname, "../plugin/settings.js"), "utf8");
  const markup = readFileSync(join(__dirname, "../plugin/settings.xhtml"), "utf8");
  const fields = new Map();
  for (const [,id] of markup.matchAll(/id="(ql-[^"]+)"/g)) {
    fields.set("#" + id, {
      items: [], appendItem(label) { this.items.push(label); },
      addEventListener(name, fn) { this[name] = fn; }
    });
  }
  const root = { querySelector: id => fields.get(id), addEventListener() {} };
  const pane = {};
  vm.runInNewContext(script, { Zotero, Zotero_Preferences: pane, window: { addEventListener() {} } });
  Zotero.Prefs.set("quickLook.lastFrame", "[1,0,0,770,600]");
  pane.QuickLook.init(root);
  const select = fields.get("#ql-language");
  assert.equal(select.value, "auto");
  assert.equal(fields.get("#ql-follow").label, "跟随 Zotero");
  select.value = "en";
  select.command();
  assert.equal(Zotero.Prefs.get("quickLook.language"), "en");
  assert.equal(fields.get("#ql-window").textContent, "Preview window");
  assert.equal(fields.get("#ql-saved").value, "Saved 770 × 600 pt");
  select.value = "zh";
  select.command();
  assert.equal(fields.get("#ql-language-label").value, "语言");
  assert.equal(fields.get("#ql-saved").value, "已记住 770 × 600 pt");
  Zotero.locale = "en-GB";
  fields.get("#ql-reset").command();
  assert.equal(select.value, "auto");
  assert.equal(fields.get("#ql-follow").label, "Follow Zotero");
  assert.equal(fields.get("#ql-sidebarKey").items.length, 26);
});
