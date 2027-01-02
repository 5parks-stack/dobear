// Reads the actual Swift bridge JSON on stdin. Chrome APIs stay in memory.
const fs = require("node:fs");
const vm = require("node:vm");
const assert = require("node:assert/strict");
const policy = JSON.parse(fs.readFileSync(0, "utf8"));
const cache = {token: "paired"};
let message, destination, installed = [];
const event = {addListener() {}};
const chrome = {
  storage: {local: {}}, action: {onClicked: event}, windows: {onFocusChanged: event},
  runtime: {id: "fixture", getURL: path => "chrome-extension://fixture/" + path,
    onStartup: event, onInstalled: event, onMessage: {addListener(fn) { message = fn; }}},
  alarms: {onAlarm: event, create() {}, clear() {}},
  tabs: {onActivated: event, onUpdated: event, async query() { return [{id: 7, url: "https://www.news.example/"}]; },
    async update(id, {url}) { assert.equal(id, 7); destination = url; }},
  declarativeNetRequest: {async getDynamicRules() { return installed; },
    async updateDynamicRules({addRules}) { installed = addRules; }}
};
const context = vm.createContext({chrome, URL, URLSearchParams, AbortSignal, importScripts() {},
  productStorage: () => ({get: async () => cache, set: async values => Object.assign(cache, values)}),
  fetch: async (url, options) => {
    assert.equal(options.headers.Authorization, "Bearer paired");
    if (url.endsWith("/unlock")) {
      assert.equal(JSON.parse(options.body).domain, "news.example");
      policy.unlockedUntil["news.example"] = new Date(Date.now() + 300000).toISOString();
    }
    return {ok: true, json: async () => policy};
  }});
vm.runInContext(fs.readFileSync(__dirname + "/../ChromeExtension/worker.js", "utf8"), context);
(async () => {
  await context.refresh();
  assert.equal(installed[0].action.type, "redirect");
  assert.equal(new URL(destination).searchParams.get("d"), "news.example");
  const send = type => new Promise(resolve => message({type}, {id: "fixture", url: destination}, resolve));
  const current = await send("policy");
  assert.equal(current.paired, true);
  assert.equal(current.mode, "soft");
  assert.equal(await send("unlock"), true);
  assert.equal(installed[0].action.type, "allow");
  policy.locked = true;
  await context.refresh();
  assert.equal(new URL(destination).searchParams.get("locked"), "true");
  assert.equal(installed[0].action.type, "redirect");
})().catch(error => { console.error(error); process.exitCode = 1; });
