(() => {
  let panel, before;
  let sequence = 0;
  const release = () => {
    if (!panel) return;
    panel.remove();
    panel = null;
    if (before instanceof HTMLElement && before.isConnected) before.focus({preventScroll:true});
    before = null;
  };
  function showPause() {
    if (panel?.isConnected) return;
    before = document.activeElement;
    const container = document.createElement("div");
    container.id = "relaydesk-pause-overlay";
    container.style.cssText = "all:initial!important;position:fixed!important;inset:0!important;z-index:2147483647!important";
    const shadow = container.attachShadow({mode:"open"});
    const styles = document.createElement("style");
    styles.textContent = `
:host{color-scheme:light dark}*{box-sizing:border-box}
dialog{padding:30px 26px 26px;width:min(424px,calc(100vw - 36px));max-height:calc(100dvh - 36px);overflow:auto;
font:14px/1.45 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;text-align:center;color:#182031;color-scheme:light dark;
background:linear-gradient(155deg,#e1effff5,#fcfcffeb 65%);border:1px solid #ffffffeb;
border-radius:28px;box-shadow:0 28px 70px #10274d38,inset 0 1px 1px #fff6;backdrop-filter:blur(36px) saturate(1.5)}
dialog::backdrop{background:radial-gradient(ellipse at 20% 0,#758eed59,transparent 60%),#18203552;backdrop-filter:blur(14px)}
h1{font-size:23px;letter-spacing:-.65px;line-height:1.2;margin:12px 0 8px}
p{margin:0 0 20px;color:#515c70}
strong{font-weight:620}
small{display:block;font-size:13px;color:#465773;overflow-wrap:anywhere;margin-top:6px}
.signal{display:grid;place-items:center;margin:0 auto 15px;width:54px;height:54px;border-radius:50%;
background:linear-gradient(155deg,#9de5ff,#3679ec 55%,#3930ad);box-shadow:inset 1px 2px 4px #fff9,0 6px 15px #2d6ddd40}
.signal:after{content:"";width:6px;height:18px;border-inline:5px solid white;border-radius:2px}
button{font:inherit;font-weight:590;cursor:pointer;color:white;background:linear-gradient(#2787ff,#0060de);
border-radius:22px;border:1px solid #85b5ff99;padding:9px 18px;box-shadow:0 2px 8px #1558df26}
button:focus-visible{outline:3px solid #1988ff;outline-offset:3px}
button:disabled{opacity:.7;cursor:progress}
@media(prefers-color-scheme:dark){dialog{color:#f6f8ff;background:linear-gradient(155deg,#273956f7,#1f2128f0 75%);border-color:#ffffff35;box-shadow:0 30px 80px #0005}
dialog::backdrop{background:#101529b8;backdrop-filter:blur(14px)}
p,small{color:#c2cce0}}
@media(prefers-reduced-transparency:reduce){dialog::backdrop{background:#5c6984;backdrop-filter:none}
dialog{background:Canvas;color:CanvasText}
p,small{color:CanvasText}}
`;
    const dialog = document.createElement("dialog");
    dialog.setAttribute("aria-labelledby","title");
    dialog.setAttribute("aria-describedby","detail");
    shadow.append(styles, dialog);
    function append(tag, text) {
      const item = document.createElement(tag);
      item.textContent = text;
      dialog.append(item);
      return item;
    }
    append("div", "").className = "signal";
    append("strong", "RelayDesk");
    append("small", location.hostname);
    append("h1", "Запросы на паузе").id = "title";
    const note = append("p", "Откройте RelayDesk и проверьте маршрут Claude. Когда связь восстановится, пауза снимется автоматически.");
    note.id = "detail";
    note.setAttribute("role", "status");
    const retry = append("button", "Проверить снова");
    dialog.oncancel = e => e.preventDefault();
    retry.onclick = async () => {
      retry.disabled = true;
      retry.textContent = "Проверяем…";
      try {
        const result = await chrome.runtime.sendMessage({type:"POLL_NOW"});
        if (!result?.rulesApplied) throw new Error("rules");
        if (!result.paused) return release();
        note.textContent = result.connected ?
          "Маршрут Claude пока не подтверждён. Проверьте подключение в RelayDesk." :
          "Нет связи с приложением. Откройте RelayDesk и включите локальный мост.";
      } catch {
        note.textContent = "Не удалось проверить правила. Откройте расширение RelayDesk.";
      } finally {
        retry.disabled = false;
        retry.textContent = "Проверить снова";
      }
    };
    panel = container;
    document.documentElement.append(container);
    dialog.showModal();
  }
  chrome.runtime.onMessage.addListener(message => {
    if (message?.type !== "RELAYDESK_PAUSE_STATE") return;
    sequence++;
    if (message.paused) showPause();
    else release();
  });
  async function check() {
    const current = ++sequence;
    try {
      const state = await chrome.runtime.sendMessage({type:"GET_TAB_PAUSE", hostname:location.hostname});
      if (sequence !== current || !state?.rulesApplied) return;
      if (state.paused) showPause();
      else release();
    } catch { /* The extension was reloaded while this page was open. */ }
  }
  window.addEventListener("pageshow", event => { if (event.persisted) check(); });
  check();
})();
