importScripts("domains.js");

const STATUS_URL = "http://127.0.0.1:47891/v1/status";
const POLL_ALARM = "relaydesk-poll";
const DEFAULT_DOMAINS = SiteList.defaults;

let lastState = {
  connected: false,
  paused: true,
  failClosed: true,
  guardEnabled: true,
  claudeAllowed: false,
  routes: {},
  protectedDomains: DEFAULT_DOMAINS
};

let pollChain = Promise.resolve();
let lastNotifiedKey = null;

function isProtectedHost(hostname, domains) {
  return Boolean(SiteList.matching(hostname, domains));
}

function allResourceTypes() {
  if (chrome.declarativeNetRequest?.ResourceType) {
    return Object.values(chrome.declarativeNetRequest.ResourceType);
  }
  return [
    "main_frame",
    "sub_frame",
    "stylesheet",
    "script",
    "image",
    "font",
    "object",
    "xmlhttprequest",
    "ping",
    "csp_report",
    "media",
    "websocket",
    "webtransport",
    "webbundle",
    "other"
  ];
}

function sameRules(existing, addRules) {
  if (existing.length !== addRules.length) return false;
  const existingMap = new Map(existing.map((r) => [r.id, r.condition?.urlFilter || ""]));
  for (const rule of addRules) {
    if (existingMap.get(rule.id) !== rule.condition.urlFilter) return false;
  }
  return true;
}

async function syncBlockingRules(paused, rawDomains) {
  const domains = SiteList.unique(rawDomains);
  const existing = await chrome.declarativeNetRequest.getDynamicRules();
  const resourceTypes = allResourceTypes();
  const addRules = paused
    ? domains.map((domain, idx) => ({
        id: idx + 1,
        priority: 1,
        action: { type: "block" },
        condition: {
          urlFilter: `||${domain}^`,
          resourceTypes
        }
      }))
    : [];

  if (sameRules(existing, addRules)) return;

  const removeRuleIds = Array.from(
    new Set([...existing.map((r) => r.id), ...addRules.map((r) => r.id)])
  );
  await chrome.declarativeNetRequest.updateDynamicRules({
    removeRuleIds,
    addRules
  });
}

async function notifyTabs(paused, domains) {
  const key = `${paused ? "1" : "0"}:${domains.join(",")}`;
  if (key === lastNotifiedKey) return;

  let tabs = [];
  try {
    tabs = await chrome.tabs.query({});
  } catch {
    return;
  }

  lastNotifiedKey = key;
  for (const tab of tabs) {
    if (!tab.id || !tab.url || tab.discarded) continue;
    if (!tab.url.startsWith("http://") && !tab.url.startsWith("https://")) continue;
    try {
      const url = new URL(tab.url);
      const shouldPause = paused && isProtectedHost(url.hostname, domains);
      chrome.tabs.sendMessage(
        tab.id,
        { type: "RELAYDESK_PAUSE_STATE", paused: shouldPause },
        () => {
          void chrome.runtime?.lastError;
        }
      );
    } catch {}
  }
}

function ensureAlarm() {
  if (!chrome.alarms) return;
  try {
    chrome.alarms.get(POLL_ALARM, (alarm) => {
      void chrome.runtime?.lastError;
      if (!alarm) {
        chrome.alarms.create(POLL_ALARM, { periodInMinutes: 1 });
      }
    });
  } catch {}
}

function enableWebRTCProtectionIfDefault() {
  const policy = chrome.privacy?.network?.webRTCIPHandlingPolicy;
  if (!policy) return;
  chrome.storage.local.get({ webrtcUserOverridden: false }, (stored) => {
    void chrome.runtime?.lastError;
    if (stored?.webrtcUserOverridden) return;
    policy.get({}, (details) => {
      void chrome.runtime?.lastError;
      if (details?.levelOfControl === "controllable_by_this_extension" && details.value !== "disable_non_proxied_udp") {
        policy.set({ value: "disable_non_proxied_udp" }, () => {
          void chrome.runtime?.lastError;
        });
      }
    });
  });
}

function companionAccount(value) {
  if (!["signedOut", "checking", "signedIn", "delayed"].includes(value?.state)) return null;
  const plans = value.state === "signedIn" && Array.isArray(value.plans)
    ? ["plus", "private"].filter(plan => value.plans.includes(plan)) : [];
  return {state: value.state, plans};
}

async function fetchStatusWithTimeout(timeoutMs = 1800) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(STATUS_URL, { cache: "no-store", redirect: "error", signal: controller.signal });
    if (!response.ok) return null;
    const data = await response.json();
    return typeof data?.claudeAllowed === "boolean" && typeof data?.guardEnabled === "boolean" ? data : null;
  } finally {
    clearTimeout(timer);
  }
}

async function runPollOnce() {
  ensureAlarm();
  const stored = await chrome.storage.local.get({
    customDomains: [],
    cachedProtectedDomains: DEFAULT_DOMAINS,
    failClosed: true
  });
  const failClosed = stored.failClosed !== false;
  const custom = SiteList.unique(stored.customDomains);
  const data = await fetchStatusWithTimeout().catch(() => null);
  const connected = data !== null;
  const remote = SiteList.unique(data?.protectedDomains);
  const cached = SiteList.unique(stored.cachedProtectedDomains);
  const managed = remote.length ? remote : cached.length ? cached : DEFAULT_DOMAINS;
  const domains = SiteList.unique([...managed, ...custom]);
  // A confirmed route is required even when the optional macOS guard is off.
  const paused = connected ? !data.claudeAllowed : failClosed;
  let rulesApplied = true;
  try {
    await syncBlockingRules(paused, domains);
  } catch {
    rulesApplied = false;
  }
  const next = {
    connected, paused, failClosed, rulesApplied, managedDomains: managed,
    account: connected ? companionAccount(data.account) : null,
    guardEnabled: data?.guardEnabled === true,
    claudeAllowed: data?.claudeAllowed === true,
    routes: data?.routes || {}, protectedDomains: domains, customDomains: custom
  };
  if (JSON.stringify(next) !== JSON.stringify(lastState)) {
    const changes = {relayState: next};
    if (remote.length && JSON.stringify(remote) !== JSON.stringify(cached)) changes.cachedProtectedDomains = remote;
    await chrome.storage.local.set(changes);
    lastState = next;
  }
  if (rulesApplied) await notifyTabs(paused, domains);
  const text = !rulesApplied ? "!" : !connected ? (paused ? "!" : "OFF") : paused ? "!" : "OK";
  const color = !rulesApplied ? "#D83941" : !connected ? (paused ? "#D83941" : "#6B7280") : paused ? "#C97100" : "#008965";
  await chrome.action.setBadgeText({text});
  await chrome.action.setBadgeBackgroundColor({color});
  return lastState;
}

function pollRelayDesk() {
  pollChain = pollChain.then(
    () => runPollOnce(),
    () => runPollOnce()
  );
  return pollChain;
}

chrome.runtime.onInstalled.addListener(() => {
  ensureAlarm();
  enableWebRTCProtectionIfDefault();
  pollRelayDesk();
});

chrome.runtime.onStartup.addListener(() => {
  ensureAlarm();
  enableWebRTCProtectionIfDefault();
  pollRelayDesk();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm?.name === POLL_ALARM) pollRelayDesk();
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === "POLL_NOW") {
    pollRelayDesk().then(
      state => sendResponse(state),
      () => sendResponse({ ...lastState, rulesApplied: false })
    );
    return true;
  }
  if (msg?.type === "GET_TAB_PAUSE") {
    chrome.storage.local.get({ relayState: lastState }, (stored) => {
      void chrome.runtime?.lastError;
      const state = stored?.relayState || lastState;
      const domains = Array.isArray(state.protectedDomains) ? state.protectedDomains : DEFAULT_DOMAINS;
      const paused = Boolean(state.paused) && isProtectedHost(msg.hostname, domains);
      sendResponse({ paused, rulesApplied: state.rulesApplied !== false });
    });
    return true;
  }
});

setInterval(() => {
  pollRelayDesk();
}, 3000);
pollRelayDesk();
