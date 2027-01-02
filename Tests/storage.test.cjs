const assert = require("node:assert/strict");
const fs = require("node:fs");
const factory = require("node:vm").runInNewContext(fs.readFileSync("ChromeExtension/storage.js", "utf8") + "\nproductStorage");
(async () => {
  const data = { token: "old", "dobear.token": "new", offline: false, policy: {active: true}, lastSeen: 123 };
  const fake = {
    get: async () => ({...data}),
    set: async values => Object.assign(data, values),
    remove: async names => [names].flat().forEach(name => delete data[name])
  };
  const storage = factory(fake);
  assert.equal((await storage.get("token")).token, "new");
  assert.deepEqual(data, {"dobear.token":"new", "dobear.offline":false, "dobear.policy":{active:true}, "dobear.lastSeen":123});
  await storage.remove("token");
  assert.equal((await factory(fake).get("token")).token, undefined);
  const failing = factory({...fake, get: async () => ({token:"old"}), set: async () => {throw Error("full")}, remove: () => assert.fail()});
  await assert.rejects(failing.get("token"), /full/);
})();
