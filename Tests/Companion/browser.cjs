// Run with a local Playwright install. A temporary Chromium profile talks only to test fixtures.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const http = require("node:http");
const {chromium} = require("playwright");
const root = path.resolve(__dirname, "../..");
const live = process.argv.includes("--live-bridge");
const out = path.join(root, "outputs/companion/after");
fs.mkdirSync(out, {recursive:true});
const src = process.env.COMPANION_DIR || path.join(root, "extensions/relaydesk-companion");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "relaydesk-extension-"));
const ext = path.join(tmp, "companion");
fs.cpSync(src, ext, {recursive:true});
const fixture = {version:"2.5.3",guardEnabled:true,claudeAllowed:true,routes:{claude:true,antigravity:true,bb:false},
    protectedDomains:["claude.ai","claude.com","anthropic.com","claudeusercontent.com","claude.app","claudemcpcontent.com","clau.de","relay.example.test"]};
let status = 200, calls = 0;
const server = http.createServer((req,res)=>{
  if(req.url==="/v1/status") {
    calls++;
    res.writeHead(status,{"content-type":"application/json","Cache-Control":"no-store"});res.end(JSON.stringify(fixture));return;
  }
  res.setHeader("Content-Type","text/html;charset=utf-8");
  res.end('<!doctype html><html lang="ru"><title>Local fixture</title><body style="background:#e8edf4;padding:32px"><h1>Диалог</h1><button>Новый чат</button></body></html>');
});
let browser;
(async()=>{
  await new Promise((resolve,reject)=>server.on("error",reject).listen(0,"127.0.0.1",resolve));
  const port = server.address().port;
  const file = path.join(ext,"background.js");
  const code=fs.readFileSync(file,"utf8");
  assert(code.includes("127.0.0.1:47891/"));
  if (!live) fs.writeFileSync(file,code.replace("127.0.0.1:47891/","127.0.0.1:"+port+"/"));
  browser=await chromium.launchPersistentContext(path.join(tmp,"profile"),{
    headless:true,channel:"chromium",viewport:{width:940,height:620},deviceScaleFactor:2,colorScheme:"dark",locale:"ru-RU",
    args:["--disable-extensions-except="+ext,"--load-extension="+ext,"--no-first-run","--no-default-browser-check",
      "--host-resolver-rules=MAP *.test 127.0.0.1, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1","--no-proxy-server","--disable-background-networking"]
  });
  let worker=browser.serviceWorkers()[0]||await browser.waitForEvent("serviceworker",{timeout:8000});
  const id=new URL(worker.url()).hostname;
  const popup=await browser.newPage();
  const errors=[];
  popup.on("pageerror",e=>errors.push(e.message));
  const tab=browser.pages()[0];
  const site="http://relay.example.test:"+port;
  if (!live) await tab.goto(site);
  await popup.goto("chrome-extension://"+id+"/popup.html");
  popup.setDefaultTimeout(4500);
  await tab.bringToFront();
  const poll=async()=>popup.evaluate(()=>chrome.runtime.sendMessage({type:"POLL_NOW"}));
  const rules=async()=>popup.evaluate(()=>chrome.declarativeNetRequest.getDynamicRules());
  if(live){
    const state=await poll();
    assert.equal(state.connected,true);
    assert.equal(state.rulesApplied,true);
    assert.equal(state.paused,!state.claudeAllowed);
    assert.equal((await rules()).length,state.paused ? state.protectedDomains.length : 0);
    assert.deepEqual(Object.keys(state.routes).sort(),["antigravity","bb","claude"]);
    await popup.waitForFunction(()=>!document.querySelector("#routes-strip").hidden);
    assert.equal(await popup.locator("#domains-summary").innerText(),String(state.protectedDomains.length));
    assert.deepEqual(errors,[]);
    console.log("PASS Live bridge and Chromium worker, popup and network rules agree. Domains:",state.protectedDomains.length);
    return;
  }
  const update=async()=>{
    await popup.evaluate(()=>refreshUI());
    await popup.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
  };
  const capture=async(name)=>{
    const dim=await popup.evaluate(()=>({width:document.body.offsetWidth,height:document.body.offsetHeight,overflow:[...document.querySelectorAll("button,input,div,main,section,summary,span")].filter(e=>e.clientWidth>0 && e.scrollWidth>e.clientWidth+2 && getComputedStyle(e).overflowX==="visible").map(e=>[e.tagName,e.id,e.className,e.clientWidth,e.scrollWidth,e.innerText?.slice(0,34)]).slice(0,5)}));
    console.log(name,dim);
    await popup.screenshot({path:path.join(out,name+".png"),clip:{x:0,y:0,width:dim.width,height:dim.height},animations:"disabled"});
    assert(dim.height<=600);
    assert.deepEqual(dim.overflow,[]);
  };
  await update();
  assert.equal((await poll()).connected,true);
  assert.equal((await rules()).length,0);
  await capture("popup-dark");
  console.log("active host",await popup.locator("#tab-host").innerText());
  await popup.emulateMedia({colorScheme:"light"});await capture("popup-light");
  fixture.claudeAllowed=false;
  await update();
  assert((await rules()).length>0);
  console.log("active rules",(await rules()).length);
  await capture("paused");
  assert.equal(await popup.locator("#route-claude.online").count(),0);
  assert.equal(await popup.locator("#route-claude.paused").count(),1);
  assert.equal(await popup.locator("#route-antigravity.online").count(),1);
  const cover=tab.locator("#relaydesk-pause-overlay");
  await cover.waitFor({state:"visible",timeout:4000});
  await tab.screenshot({path:path.join(out,"pause-overlay.png")});
  const fetchLocal=()=>tab.evaluate(async()=>{try{return (await fetch("/content",{cache:"no-store"})).ok}catch{return false}});
  assert.equal(await fetchLocal(),false);
  await cover.getByRole("button").click();
  await cover.getByText(/пока не подтверждён/).waitFor({timeout:2000});
  fixture.claudeAllowed=true;
  await cover.getByRole("button").click();
  await cover.waitFor({state:"detached",timeout:4000});
  assert.equal(await fetchLocal(),true);
  status=503;await update();
  await capture("offline");
  assert.equal((await poll()).paused,true);
  assert.equal(await fetchLocal(),false);
  status=200;await update();
  await popup.locator("details summary").click();
  await popup.locator("#custom-domains").fill("news.example.test");
  await popup.locator("#save-domains").click();
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("customDomains")).customDomains?.includes("news.example.test"));
  await popup.locator("#custom-domains").fill("draft.example.test");
  await update();
  assert.equal(await popup.locator("#custom-domains").inputValue(),"draft.example.test");
  await capture("domains");
  await popup.locator("#custom-domains").fill("https://invalid.test/path");
  await popup.locator("#save-domains").click();
  assert.equal(await popup.locator("#custom-domains").getAttribute("aria-invalid"),"true");
  assert.deepEqual(await popup.evaluate(async()=>(await chrome.storage.local.get("customDomains")).customDomains),["news.example.test"]);
  await popup.locator('button[aria-label="Удалить news.example.test"]').click();
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("customDomains")).customDomains?.length===0);
  await popup.locator("details summary").click();
  await tab.goto("http://chat.other.test:"+port+"/");
  await update();
  await popup.locator("#tab-action button").click();
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("customDomains")).customDomains?.includes("chat.other.test"));
  await update();
  await popup.locator("#tab-action button").click();
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("customDomains")).customDomains?.length===0);
  await popup.locator("#fail-closed").uncheck({force:true});
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("failClosed")).failClosed===false);
  status=503;await update();assert.equal((await rules()).length,0);
  assert.equal((await poll()).paused,false);
  await capture("offline-unblocked");
  status=200;fixture.claudeAllowed=false;await update();assert((await rules()).length>0);
  assert.equal(await fetchLocal(),true);
  fixture.claudeAllowed=true;await update();assert.equal((await rules()).length,0);
  await popup.locator("#fail-closed").check({force:true});
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("failClosed")).failClosed===true);
  fixture.claudeAllowed="false";await update();
  assert.equal((await poll()).connected,false);
  assert((await rules()).length>0);
  fixture.claudeAllowed=true;
  await update();
  assert.equal((await rules()).length,0);
  assert.equal(await popup.locator("#webrtc-toggle").isChecked(),true);
  await popup.locator("#webrtc-toggle").uncheck({force:true});
  await popup.waitForFunction(async()=> (await chrome.storage.local.get("webrtcUserOverridden")).webrtcUserOverridden===true);
  await update();
  assert.equal(await popup.locator("#webrtc-toggle").isChecked(),false);
  assert.deepEqual(errors,[]);
  console.log("PASS Chromium companion",calls,"bridge requests, no UI errors");
})().catch(e=>{console.error(e);process.exitCode=1;}).finally(async()=>{
  if(browser)await browser.close();
  server.close();
  fs.rmSync(tmp,{force:true,recursive:true});
});
