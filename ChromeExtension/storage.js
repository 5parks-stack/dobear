// All worker reads and writes wait for the same migration, including cold starts.
function productStorage(local) {
  const key = name => "dobear." + name;
  const names = ["token", "policy", "offline", "lastSeen"];
  const ready = (async () => {
    const values = await local.get([...names, ...names.map(key)]);
    const old = names.filter(name => Object.hasOwn(values, name));
    if (!old.length) return;
    const missing = old.filter(name => !Object.hasOwn(values, key(name)));
    if (missing.length) await local.set(Object.fromEntries(missing.map(name => [key(name), values[name]])));
    await local.remove(old);
  })();
  return {
    async get(input) {
      await ready;
      const list = [input].flat();
      const values = await local.get(list.map(key));
      return Object.fromEntries(list.map(name => [name, values[key(name)]]));
    },
    async set(values) {
      await ready;
      await local.set(Object.fromEntries(Object.entries(values).map(([name, value]) => [key(name), value])));
    },
    async remove(name) {
      await ready;
      await local.remove(key(name));
    }
  };
}
