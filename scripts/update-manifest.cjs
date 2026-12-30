// SPDX-License-Identifier: GPL-3.0-or-later
// Run after building the release. Hash exactly the bytes users will receive.
const { readFileSync, writeFileSync } = require("node:fs");
const { execFileSync } = require("node:child_process");
const { createHash } = require("node:crypto");
const { join } = require("node:path");
const assert = require("node:assert/strict");
const dir = join(__dirname, "../dist");
const name = "zotero-quick-look.xpi";
const xpi = join(dir, name);
const extract = path => execFileSync("unzip", ["-p", xpi, path], { encoding: "utf8" });
const manifest = JSON.parse(extract("manifest.json"));
assert.deepEqual(manifest, require("../plugin/manifest.json"));
const { version, homepage_url: home } = manifest;
assert.match(version, /^\d+\.\d+\.\d+$/);
assert.match(home, /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+$/);
const plist = extract("QuickLookPanel.app/Contents/Info.plist");
assert.equal(plist.match(/<key>CFBundleVersion<\/key>\s*<string>([^<]+)/)?.[1], version);
const { id, update_url, strict_min_version, strict_max_version } = manifest.applications.zotero;
assert.equal(update_url, home + "/releases/latest/download/updates.json");
const sha256 = createHash("sha256").update(readFileSync(xpi)).digest("hex");
const update = {
  version,
  update_link: home + "/releases/download/v" + version + "/" + name,
  update_hash: "sha256:" + sha256,
  applications: { zotero: { strict_min_version, strict_max_version } }
};
const data = { addons: { [id]: { updates: [update] } } };
writeFileSync(join(dir, "updates.json"), JSON.stringify(data, null, 2) + "\n");
console.log("Prepared v" + version + " for " + id + " (" + update.update_hash + ")");
