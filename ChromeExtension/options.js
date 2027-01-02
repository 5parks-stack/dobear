const form = document.querySelector("form");
const code = document.querySelector("#code");
const statusLine = document.querySelector("[role=status]");
let busy = false;

async function check(type) {
  if (busy) return;
  busy = true;
  form.querySelector("button").disabled = true;
  try {
    const normalized = code.value.toUpperCase().replace("-", "");
    const status = await chrome.runtime.sendMessage({
      type, code: type === "pair" ? normalized.slice(0, 4) + "-" + normalized.slice(4) : undefined
    });
    statusLine.textContent = status;
    form.hidden = status === "Paired";
    if (type === "pair") {
      code.value = "";
      if (status === "Not paired") code.focus();
    }
  } catch {
    statusLine.textContent = "DoBear not running";
  } finally {
    busy = false;
    form.querySelector("button").disabled = false;
  }
}
form.onsubmit = event => { event.preventDefault(); check("pair"); };
chrome.storage.onChanged.addListener(changes => {
  if (changes["dobear.token"] || changes["dobear.offline"]) check("status");
});
window.addEventListener("focus", () => check("status"));
check("status");
