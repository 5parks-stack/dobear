// The Chrome extension's worker against a stand-in for Chrome and DoBear. Run: node Tests/worker.test.cjs
const fs = require("fs"), vm = require("vm"), assert = require("assert/strict"), path = require("path");
const root = path.join(__dirname, "../ChromeExtension");
function browser() {
  const event = () => ({addListener() {}}), world = {rules: [], alarms: {}, data: {"dobear.token": "t".repeat(43)}, now: 1_800_000_000_000, answer: null};
  class Clock extends Date { constructor(...a) { super(...(a.length ? a : [world.now])); } static now() { return world.now; } }
  const context = {
    URL, URLSearchParams, AbortSignal, Error, Promise, console, Date: Clock,
    fetch: async () => { if (!world.answer) throw Error("closed"); return {ok: world.answer.status === 200, status: world.answer.status, json: async () => world.answer.body}; },
    chrome: {
      declarativeNetRequest: {getDynamicRules: async () => world.rules, updateDynamicRules: async ({addRules}) => { world.rules = addRules; }},
      storage: {local: {
        get: async keys => { const o = {}; for (const k of [].concat(keys)) if (k in world.data) o[k] = structuredClone(world.data[k]); return o; },
        set: async v => { Object.assign(world.data, structuredClone(v)); }, remove: async keys => { for (const k of [].concat(keys)) delete world.data[k]; }}},
      alarms: {create: async (n, v) => { world.alarms[n] = v; }, clear: async n => { delete world.alarms[n]; }, onAlarm: event()},
      tabs: {query: async () => [], update: async () => {}, onActivated: event(), onUpdated: event()},
      windows: {onFocusChanged: event()}, action: {onClicked: event()},
      runtime: {id: "x", getURL: p => "chrome-extension://x/" + p, openOptionsPage() {}, onStartup: event(), onInstalled: event(), onMessage: event()}
    }
  };
  vm.createContext(context);
  context.importScripts = f => vm.runInContext(fs.readFileSync(path.join(root, f), "utf8"), context);
  vm.runInContext(fs.readFileSync(path.join(root, "worker.js"), "utf8"), context);
  world.refresh = () => vm.runInContext("refresh()", context);
  world.policy = (more = {}) => ({status: 200, body: {active: true, locked: false, mode: "soft", domains: ["example.com"], lockedDomains: [],
    endsAt: new Date(world.now + 7_200_000).toISOString(), unlockedUntil: {}, ...more}});
  return world;
}
(async () => {
  // DoBear quits during a two hour session that isn't locked. Its session has ended, so the site must come back.
  let w = browser(); w.answer = w.policy(); await w.refresh(); assert.equal(w.rules.length, 1);
  w.answer = null; w.now += 60_000; await w.refresh(); assert.equal(w.rules.length, 1, "a short gap changes nothing");
  w.now += 120_000; await w.refresh(); assert.equal(w.rules.length, 0, "freed after DoBear quits");
  // Unpairing in DoBear during a session that isn't locked.
  w = browser(); w.answer = w.policy(); await w.refresh();
  w.answer = {status: 401}; await w.refresh(); assert.equal(w.rules.length, 0, "freed after unpairing");
  // A locked session holds until its end, whatever happens to DoBear, and not a moment longer.
  w = browser(); w.answer = w.policy({locked: true}); await w.refresh();
  w.answer = null; w.now += 3_600_000; await w.refresh(); assert.equal(w.rules.length, 1, "locked stays");
  w.now += 3_600_001; await w.refresh(); assert.equal(w.rules.length, 0, "locked ends on time");
  // A session's end passes while DoBear can't answer, within the short gap.
  w = browser(); w.answer = w.policy({endsAt: new Date(w.now + 30_000).toISOString()}); await w.refresh();
  w.answer = null; w.now += 31_000; await w.refresh(); assert.equal(w.rules.length, 0, "ends on time");
  // A five minute unlock ends by itself, also while DoBear is closed for a moment.
  w = browser(); w.answer = w.policy({unlockedUntil: {"example.com": new Date(w.now + 60_000).toISOString()}}); await w.refresh();
  assert.equal(w.rules[0].action.type, "allow"); w.answer = null; w.now += 61_000; await w.refresh(); assert.equal(w.rules[0].action.type, "redirect");
  // Paused: no end time. Held for two minutes only.
  w = browser(); w.answer = w.policy({endsAt: null}); await w.refresh();
  w.answer = null; w.now += 119_000; await w.refresh(); assert.equal(w.rules.length, 1); w.now += 2_000; await w.refresh(); assert.equal(w.rules.length, 0);
  console.log("worker: ok");
})().catch(e => { console.error(e.message); process.exit(1); });
