// SPDX-License-Identifier: GPL-3.0-or-later
"use strict";

Zotero_Preferences.QuickLook = {
  init(root) {
    let zh;
    const el = key => root.querySelector("#ql-" + key);
    const get = key => Zotero.Prefs.get("quickLook." + key);
    const set = (key, value) => Zotero.Prefs.set("quickLook." + key, value);
    const dimensions = ["width", "height"];
    const flags = ["remember", "fitWidth", "frosted"];

    function localize() {
      const choice = get("language");
      const language = ["en", "zh"].includes(choice) ? choice : "auto";
      zh = language === "zh" || (language === "auto" && /^zh/i.test(Zotero.locale));
      el("window").textContent = zh ? "预览窗口" : "Preview window";
      el("appearance").textContent = zh ? "阅读与外观" : "Reading and appearance";
      el("auto").textContent = zh
        ? "留空时按屏幕高度和 PDF 页面比例自动计算。更改尺寸或位置会清除窗口记忆。"
        : "Leave blank to size the window to the screen and PDF. Changing size or position clears the saved layout.";
      el("hint").textContent = zh
        ? "下次打开预览时生效。点太阳或月亮可分别临时切换 PDF、网页或笔记的配色，不改变窗口外观。"
        : "Changes apply on the next preview. The sun or moon button temporarily changes PDF, snapshot and note colors.";
      for (const [key, en, cn] of [
        ["language", "Language", "语言"],
        ["width", "Width", "宽度"], ["height", "Height", "高度"],
        ["position", "Open on screen", "屏幕位置"],
        ["theme", "Window appearance", "窗口外观"],
        ["sidebar", "PDF sidebar when opening", "打开预览时的 PDF 侧边栏"],
        ["sidebarKey", "Toggle PDF sidebar with", "切换 PDF 侧边栏的快捷键"]
      ]) {
        el(key + "-label").value = zh ? cn : en;
        if (dimensions.includes(key)) el(key).placeholder = zh ? "自动" : "Auto";
      }
      for (const [key, en, cn] of [
        ["follow", "Follow Zotero", "跟随 Zotero"],
        ["left", "Left", "靠左"], ["center", "Center", "居中"], ["right", "Right", "靠右"],
        ["remember", "Remember the last window size and position", "记住上次手动调整的窗口大小和位置"],
        ["forget", "Forget saved layout", "清除窗口记忆"],
        ["fitWidth", "Fit PDF pages to the available width", "PDF 页面自动适应正文区域宽度"],
        ["visible", "Show", "开启"], ["hidden", "Hide", "关闭"],
        ["noKey", "None", "无"],
        ["system", "Follow System", "跟随系统"], ["light", "Always Light", "始终浅色"], ["dark", "Always Dark", "始终深色"],
        ["frosted", "Frosted glass for the toolbar and sidebar", "工具栏和缩略图栏使用毛玻璃效果"],
        ["reset", "Restore Defaults", "恢复默认设置"]
      ]) el(key).label = zh ? cn : en;
      el("language").value = language;
    }

    for (const key of "ABCDEFGHIJKLMNOPQRSTUVWXYZ") el("sidebarKey").appendItem(key, key);

    function showSaved() {
      let frame;
      try { frame = JSON.parse(get("lastFrame") || "null"); } catch {}
      const saved = Array.isArray(frame) && frame.length === 5;
      el("forget").disabled = !saved;
      el("saved").value = saved
        ? (zh ? "已记住 " : "Saved ") + frame[3] + " × " + frame[4] + " pt"
        : (zh ? "使用上方的默认设置" : "Using the defaults above");
    }

    function populate() {
      localize();
      for (const key of dimensions) el(key).value = get(key) || "";
      el("position").value = get("position");
      el("theme").value = get("theme");
      el("sidebar").value = get("thumbnails") ? "show" : "hide";
      el("sidebarKey").value = get("sidebarKey") || "off";
      for (const key of flags) el(key).checked = get(key);
      showSaved();
    }

    function forget() {
      Zotero.Prefs.clear("quickLook.lastFrame");
      showSaved();
    }

    function change(key, value) {
      if (value === get(key)) return;
      set(key, value);
      if (dimensions.includes(key) || key === "position" || key === "remember") forget();
    }

    populate();
    for (const key of dimensions) {
      const input = el(key);
      const commit = () => {
        const value = input.value === "" ? 0
          : Math.min(+input.max, Math.max(+input.min, Math.round(+input.value)));
        input.value = value || "";
        change(key, value);
      };
      input.addEventListener("change", commit);
      input.addEventListener("keydown", event => { if (event.key === "Enter") input.blur(); });
    }
    el("language").addEventListener("command", () => {
      change("language", el("language").value);
      populate();
    });
    el("position").addEventListener("command", () => change("position", el("position").value));
    el("theme").addEventListener("command", () => change("theme", el("theme").value));
    el("sidebar").addEventListener("command", () => change("thumbnails", el("sidebar").value === "show"));
    el("sidebarKey").addEventListener("command", () => change("sidebarKey", el("sidebarKey").value));
    for (const key of flags) el(key).addEventListener("command", () => change(key, el(key).checked));
    el("forget").addEventListener("command", forget);
    el("reset").addEventListener("command", () => {
      for (const key of [...dimensions, "language", "position", "theme", "thumbnails", "sidebarKey", ...flags, "lastFrame"]) {
        Zotero.Prefs.clear("quickLook." + key);
      }
      populate();
    });
    root.addEventListener("showing", showSaved);
    window.addEventListener("focus", showSaved);
  }
};
