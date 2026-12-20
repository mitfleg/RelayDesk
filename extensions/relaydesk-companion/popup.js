const el = id => document.getElementById(id);
const drawer = document.querySelector("details");
const input = el("custom-domains");
const domainHelp = el("domain-help").textContent;
const webrtc = chrome.privacy?.network?.webRTCIPHandlingPolicy;
let activeHost = "";
let version = 0;
let previousDomains = "";

function notice(text = "") {
  el("message").textContent = text;
  el("message").hidden = !text;
}

function status(state) {
  if (!state.rulesApplied) return ["error", "Ошибка расширения", "Проверьте правила",
    "Браузер не подтвердил блокировку. Нажмите «Обновить статус»."];
  if (!state.connected) return state.paused
    ? ["paused", "Нет связи с Mac", "Запросы на паузе", "Откройте RelayDesk и проверьте, включён ли локальный мост."]
    : ["offline", "Нет связи с Mac", "Пауза выключена", "Расширение не блокирует запросы к сайтам из списка."];
  if (state.paused) return ["paused", "Маршрут Claude", "Запросы на паузе", "Доступ к сайтам из списка вернётся после проверки маршрута."];
  return ["ok", "Автопауза", "Маршрут проверен", "Если маршрут Claude пропадёт, запросы встанут на паузу."];
}

function paintStatus(state) {
  const [key, label, title, note] = status(state);
  el("hero-card").dataset.state = key;
  el("hero-label").textContent = label;
  el("hero-title").textContent = title;
  el("hero-desc").textContent = note;
  el("bridge-sub").textContent = !state.rulesApplied ? "Проверьте расширение" :
    state.connected ? "Связь с Mac установлена" : "Приложение недоступно";
  const account = state.connected && state.account;
  const link = el("account-link");
  link.hidden = !account;
  const plan = account?.plans?.map(p => p === "plus" ? "Plus" : "Private").join(" + ");
  const accountLabels = {signedOut:"Войти", checking:"Вход…", signedIn:plan || "Аккаунт", delayed:"Проверить"};
  link.querySelector("span").textContent = accountLabels[account?.state] || "";
  if (account && state.rulesApplied) {
    el("bridge-sub").textContent = {signedOut:"Связь с Mac установлена",checking:"Проверяем вход на Mac",
      signedIn:"Вход через Mac",delayed:"Нет связи с кабинетом"}[account.state];
  }
  el("routes-strip").hidden = !state.connected;
  for (const service of ["antigravity","claude","bb"]) {
    const item = el("route-" + service);
    const paused = service === "claude" && state.paused;
    const up = !paused && state.routes?.[service] === true;
    item.classList.toggle("online", up);
    item.classList.toggle("paused", paused);
    item.title = item.textContent + (paused ? " · запросы на паузе" : up ? " подключён" : " без подтверждения связи");
    item.setAttribute("aria-label", item.title);
  }
}

function paintTab(state) {
  const action = el("tab-action");
  const host = SiteList.normalize(activeHost);
  const managed = SiteList.matching(host, state.managedDomains || []);
  const custom = SiteList.matching(host, state.customDomains || []);
  const info = el("tab-status");
  el("tab-host").textContent = activeHost || "Страница браузера";
  el("tab-host").title = activeHost;
  action.replaceChildren();
  if (!host) {
    info.textContent = "Автопауза доступна для сайтов с доменным именем.";
    return;
  }
  const included = managed || custom;
  info.textContent = !included ? "Вне списка автопаузы" : !state.rulesApplied ? "Правила не подтверждены" :
    state.paused ? "Запросы остановлены" : !state.connected ? "Нет связи, запросы разрешены" :
    "Автопауза включена";
  if (managed) {
    const tag = document.createElement("span");
    const ok = state.rulesApplied && state.connected && !state.paused;
    tag.className = ok ? "good" : "warning";
    tag.textContent = !state.rulesApplied ? "Ошибка" : state.paused ? "На паузе" : ok ? "В списке" : "Без паузы";
    tag.title = "Из настроек RelayDesk на Mac";
    action.append(tag);
    return;
  }
  const button = document.createElement("button");
  button.textContent = custom ? "Убрать" : "Добавить";
  button.title = (custom ? "Убрать из списка " : "Добавить в список ") + (custom || host);
  button.onclick = () => changeSites(custom ? [] : [host], custom).catch(reportFailure);
  action.append(button);
}

function paintSites(state) {
  const custom = state.customDomains || [];
  const managed = state.managedDomains || [];
  const signature = JSON.stringify([custom,managed]);
  if (signature === previousDomains) return;
  previousDomains = signature;
  el("domains-summary").textContent = state.protectedDomains.length;
  const chips = el("domains-chips");
  chips.replaceChildren();
  for (const name of custom) {
    const chip = document.createElement("button");
    chip.type = "button";
    chip.textContent = name;
    chip.setAttribute("aria-label","Удалить " + name);
    chip.title = "Удалить " + name;
    chip.onclick = () => changeSites([], name).then(() => input.focus()).catch(reportFailure);
    chips.append(chip);
  }
  for (const name of managed) {
    if (custom.includes(name)) continue;
    const chip = document.createElement("span");
    chip.textContent = name;
    chip.title = "Из настроек RelayDesk на Mac";
    chips.append(chip);
  }
}

function paint(state) {
  if (!state || !Array.isArray(state.protectedDomains)) return reportFailure();
  paintStatus(state);
  paintTab(state);
  paintSites(state);
  el("fail-closed").checked = state.failClosed;
  el("fail-closed").disabled = false;
}

async function updateWebRTC() {
  const policy = await webrtc?.get({}).catch(() => null);
  const editable = ["controlled_by_this_extension","controllable_by_this_extension"].includes(policy?.levelOfControl);
  el("webrtc-toggle").checked = policy?.value === "disable_non_proxied_udp";
  el("webrtc-toggle").disabled = !editable;
  el("webrtc-hint").textContent = editable ? "Отключить прямой UDP для WebRTC" :
    policy ? "Параметром управляет браузер или другое расширение" : "Настройка недоступна в этом браузере";
}

function reportFailure() {
  notice("Не удалось обновить настройки. Повторите проверку.");
}

async function refreshUI() {
  const sequence = ++version;
  el("refresh-btn").setAttribute("aria-busy", "true");
  try {
    const [state, tabs] = await Promise.all([
      chrome.runtime.sendMessage({type:"POLL_NOW"}),
      chrome.tabs.query({active:true,currentWindow:true}),
      updateWebRTC()
    ]);
    if (sequence !== version) return;
    activeHost = /^https?:\/\//.test(tabs[0]?.url || "") ? new URL(tabs[0].url).hostname : "";
    notice();
    paint(state);
  } catch {
    paintStatus({rulesApplied:false});
    reportFailure();
  } finally {
    if (sequence === version) el("refresh-btn").removeAttribute("aria-busy");
  }
}

async function changeSites(additions, remove) {
  const {customDomains, cachedProtectedDomains} = await chrome.storage.local.get({
    customDomains:[], cachedProtectedDomains:SiteList.defaults
  });
  const custom = SiteList.unique(customDomains).filter(name => name !== remove);
  const managed = SiteList.unique(cachedProtectedDomains);
  for (const name of additions) {
    if (!SiteList.matching(name,managed) && !custom.includes(name)) custom.push(name);
  }
  await chrome.storage.local.set({customDomains:custom});
  await refreshUI();
}

function domainHint(text = domainHelp, error = false) {
  el("domain-help").textContent = text;
  el("domain-help").classList.toggle("error",error);
  input.setAttribute("aria-invalid",String(error));
}

el("domain-form").onsubmit = async event => {
  event.preventDefault();
  const raw = input.value.trim();
  const names = raw.split(/[,;\s]+/).map(SiteList.normalize);
  if (!raw || names.includes("")) {
    domainHint("Укажите домен без протокола, порта и пути. Например, example.com.",true);
    input.focus();
    return;
  }
  el("save-domains").disabled = true;
  try {
    await changeSites(names);
    if (input.value.trim() === raw) input.value = "";
    domainHint("Сайты в списке. Нажмите ×, чтобы убрать свой домен.");
    input.focus();
  } catch { reportFailure(); }
  finally { el("save-domains").disabled = false; }
};
input.oninput = () => domainHint();
el("refresh-btn").onclick = refreshUI;
el("fail-closed").onchange = async event => {
  const toggle = event.target;
  toggle.disabled = true;
  try { await chrome.storage.local.set({failClosed:toggle.checked}); await refreshUI(); }
  catch { toggle.checked = !toggle.checked; reportFailure(); }
  finally { toggle.disabled = false; }
};
el("webrtc-toggle").onchange = async event => {
  const toggle = event.target;
  const enabled = toggle.checked;
  toggle.disabled = true;
  try {
    if (enabled) await webrtc.set({value:"disable_non_proxied_udp"});
    else await webrtc.clear({});
    await chrome.storage.local.set({webrtcUserOverridden:!enabled});
    notice();
  } catch { reportFailure(); }
  await updateWebRTC();
  if (toggle.checked !== enabled) notice("Браузер не применил выбранный режим WebRTC.");
};

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.relayState?.newValue) paint(changes.relayState.newValue);
});
webrtc?.onChange?.addListener(updateWebRTC);
drawer.ontoggle = () => { if (drawer.open) input.focus(); };
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && drawer.open) {
    event.preventDefault();
    drawer.open = false;
    drawer.querySelector("summary").focus();
  }
});
refreshUI();
