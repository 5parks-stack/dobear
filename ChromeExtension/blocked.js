const domain = new URL(location.href).searchParams.get("d");
const unlock = document.querySelector("#unlock");
const retry = document.querySelector("#retry");
const validDomain = typeof domain === "string" && domain.length <= 253 &&
  domain.split(".").every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
const homepage = validDomain ? "https://" + domain + "/" : null;
const time = document.querySelector("#time");
let policy;
document.querySelector("h1").textContent = (domain || "Site") + " is blocked";
function render() {
  const taskLocked = (policy?.lockedDomains || []).some(parent =>
    domain === parent || domain?.endsWith("." + parent));
  const locked = policy?.locked || policy?.mode === "hard" || taskLocked;
  const active = policy?.active && policy.domains.includes(domain);
  const temporarilyAllowed = active && !locked && policy.mode === "soft" &&
    Date.parse(policy.unlockedUntil[domain]) > Date.now();
  unlock.hidden = !(homepage && policy?.paired && active && policy.mode === "soft" && !locked && !temporarilyAllowed);
  retry.hidden = !(homepage && policy && (!active || temporarilyAllowed));
  if (taskLocked) {
    time.textContent = "Blocked by a DoBear rule";
    return;
  }
  const minutes = Math.max(0, Math.ceil((Date.parse(policy?.endsAt) - Date.now()) / 60000));
  time.textContent = !active ? "Block ended" : (locked ? "Locked · " : "") +
    (Number.isFinite(minutes) ? minutes + (minutes === 1 ? " minute left" : " minutes left") : "Paused");
}
async function refresh() { policy = await chrome.runtime.sendMessage({type: "policy"}); render(); }
document.querySelector("#back").onclick = async () => {
  if (history.length > 1) history.back();
  else await chrome.tabs.update({url: "chrome://newtab/"});
};
retry.onclick = () => { if (homepage) location.replace(homepage); };
unlock.onclick = async () => {
  unlock.disabled = true;
  try {
    if (homepage && await chrome.runtime.sendMessage({type: "unlock"})) location.replace(homepage);
    else await refresh();
  } finally { unlock.disabled = false; }
};
chrome.runtime.sendMessage({type: "blocked"});
refresh();
setInterval(refresh, 15000);
setInterval(render, 1000);
