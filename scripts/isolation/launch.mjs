// Isolated Linux agent runner supporting Docker (--network=none + stdio TCP bridge).
import {spawn, spawnSync} from "node:child_process"
import {readFileSync, realpathSync, statSync} from "node:fs"
import {randomUUID} from "node:crypto"
import net from "node:net"

const AGENTS = {
  claude: {pkg: "@anthropic-ai/claude-code@2.1.348", bin: "claude", image: "relaydesk-agent-claude:2.5.0"},
  codex: {pkg: "@openai/codex@latest", bin: "codex", image: "relaydesk-agent-codex:2.5.0"},
  gemini: {pkg: "@google/gemini-cli@latest", bin: "gemini", image: "relaydesk-agent-gemini:2.5.0"},
  opencode: {pkg: "opencode-ai@latest", bin: "opencode", image: "relaydesk-agent-opencode:2.5.0"},
  bash: {pkg: "", bin: "bash", image: "relaydesk-agent-bash:2.5.0"}
}

function bridge(net, input, output, port, ready, stop, offline = false) {
  const sockets = new Map()
  let buffer = Buffer.alloc(0)
  let next = 0
  function frame(id, data = Buffer.alloc(0)) {
    const header = Buffer.alloc(8)
    header.writeUInt32BE(id)
    header.writeUInt32BE(data.length, 4)
    if (!output.write(Buffer.concat([header, data]))) {
      for (const socket of sockets.values()) socket.pause()
    }
  }
  output.on("drain", () => { for (const socket of sockets.values()) socket.resume() })
  function add(id, socket) {
    sockets.set(id, socket)
    socket.on("data", data => frame(id, data))
    socket.on("error", () => socket.destroy())
    socket.on("close", () => { if (sockets.delete(id)) frame(id) })
  }
  input.on("data", data => {
    buffer = Buffer.concat([buffer, data])
    while (buffer.length >= 8) {
      const id = buffer.readUInt32BE(), size = buffer.readUInt32BE(4)
      if (size > 1024 * 1024) return stop()
      if (buffer.length < size + 8) return
      const chunk = buffer.subarray(8, size + 8)
      buffer = buffer.subarray(size + 8)
      if (id === 0) { ready(); continue }
      if (!size) {
        const socket = sockets.get(id)
        sockets.delete(id)
        socket?.end()
        continue
      }
      if (!sockets.has(id)) {
        if (offline || !port) { frame(id); continue }
        if (sockets.size >= 96) { frame(id); continue }
        add(id, net.connect(port, "127.0.0.1"))
      }
      const socket = sockets.get(id)
      if (socket.writableLength > 4 * 1024 * 1024) socket.destroy()
      else socket.write(chunk)
    }
  })
  input.on("end", stop)
  output.on("error", stop)
  if (!port && !offline) {
    net.createServer(socket => {
      if (sockets.size >= 96) return socket.destroy()
      add(++next, socket)
    }).listen(8080, "127.0.0.1", () => frame(0))
  } else if (!port && offline) {
    net.createServer(socket => socket.destroy()).listen(8080, "127.0.0.1", () => frame(0))
  }
}

function parseArgs(raw) {
  const opts = {
    agent: "claude",
    runtime: "auto",
    workspace: null,
    workspaceMode: "rw",
    tz: process.env.TZ || "",
    lang: process.env.LANG || "",
    check: false,
    offline: false,
    passthrough: []
  }
  let idx = 0
  while (idx < raw.length) {
    const a = raw[idx]
    if (a === "--") {
      opts.passthrough = raw.slice(idx + 1)
      break
    } else if (a === "--check-isolation") {
      opts.check = true
    } else if (a === "--offline") {
      opts.offline = true
    } else if (a.startsWith("--agent=")) {
      opts.agent = a.slice(8)
    } else if (a.startsWith("--runtime=")) {
      opts.runtime = a.slice(10)
    } else if (a.startsWith("--workspace=")) {
      opts.workspace = a.slice(12)
    } else if (a.startsWith("--workspace-mode=")) {
      opts.workspaceMode = a.slice(17)
    } else if (a.startsWith("--tz=")) {
      opts.tz = a.slice(5)
    } else if (a.startsWith("--lang=")) {
      opts.lang = a.slice(7)
    } else {
      opts.passthrough.push(a)
    }
    idx += 1
  }
  return opts
}

const [gateway, owner, ...rawArgs] = process.argv.slice(2)
const port = Number(gateway)
const opts = parseArgs(rawArgs)
if (!(Number(owner) > 1)) process.exit(2)
if (opts.offline) {
  if (!Number.isInteger(port) || port < 0 || port > 65535) process.exit(2)
} else if (!Number.isInteger(port) || port <= 0 || port > 65535) {
  process.exit(2)
}

if (!Object.hasOwn(AGENTS, opts.agent)) {
  console.error("Неизвестный агент изоляции:", opts.agent)
  process.exit(2)
}
const spec = AGENTS[opts.agent]

let workspaceHost = null
if (opts.workspace) {
  try {
    if (/[\x00-\x1f\x7f,]/.test(opts.workspace)) throw new Error("unsafe chars")
    workspaceHost = realpathSync(opts.workspace)
    if (/[\x00-\x1f\x7f,]/.test(workspaceHost)) throw new Error("unsafe resolved chars")
    if (!statSync(workspaceHost).isDirectory()) throw new Error("not dir")
  } catch {
    console.error("Указанная папка проекта недоступна:", opts.workspace)
    process.exit(2)
  }
}

function docker(...args) { return spawnSync("docker", args, {encoding: "utf8"}) }
function hasAppleContainerIsolatedBridge() {
  const ver = spawnSync("container", ["--version"], {encoding: "utf8"})
  if (ver.status !== 0) return false
  const runHelp = spawnSync("container", ["run", "--help"], {encoding: "utf8"})
  const rootHelp = spawnSync("container", ["--help"], {encoding: "utf8"})
  return runHelp.status === 0 && rootHelp.status === 0 &&
    /--network\b/.test(runHelp.stdout || "") && /\bexec\b/.test(rootHelp.stdout || "")
}
function hasDocker() {
  const endpoint = process.env.DOCKER_HOST ||
    docker("context", "inspect", "--format", "{{.Endpoints.docker.Host}}").stdout?.trim()
  return Boolean(endpoint?.startsWith("unix:///") && !(process.env.DOCKER_CONTEXT && process.env.DOCKER_HOST))
}

let selectedRuntime = opts.runtime
if (selectedRuntime === "auto") {
  selectedRuntime = "docker"
}

if (selectedRuntime === "apple-container") {
  if (!hasAppleContainerIsolatedBridge()) {
    console.error("Apple Container не поддерживает строгий режим --network=none со stdio-мостом. Используйте Docker (--runtime=docker) для защиты от утечки IP.")
    process.exit(1)
  }
  console.error("Apple Container в этой версии RelayDesk не используется из-за отсутствия гарантированного stdio-моста без NAT. Выберите Docker.")
  process.exit(1)
}

if (!hasDocker()) {
  console.error("Для изолированного запуска с нулевой утечкой IP нужен Docker Desktop.")
  process.exit(1)
}

if (docker("image", "inspect", "--format", "{{.Id}}", spec.image).status !== 0) {
  console.error(`Подготовка Linux-образа (${opts.agent}). Docker скачает базовый Node.js${spec.pkg ? " и " + spec.pkg : ""}.`)
  const buildArgs = ["build", "-t", spec.image,
    "--build-arg", `AGENT_PACKAGE=${spec.pkg}`,
    "--build-arg", `AGENT_KIND=${opts.agent}`,
    "-"]
  const build = spawnSync("docker", buildArgs, {
    input: readFileSync(new URL("./Dockerfile", import.meta.url)),
    stdio: ["pipe", "inherit", "inherit"]
  })
  if (build.status !== 0) process.exit(1)
}

const name = "relaydesk-" + randomUUID()
const guest = "(" + bridge.toString() + `)(require("node:net"),process.stdin,process.stdout,0,()=>{},()=>process.exit(),${opts.offline ? "true" : "false"})`
const proxy = "http://127.0.0.1:8080"
const volumeName = `relaydesk-${opts.agent}-home`
const home = opts.check ? ["--tmpfs", "/home/node:uid=1000,gid=1000"] : ["--volume", `${volumeName}:/home/node`]
const mountOpt = opts.workspaceMode === "ro" ? ",readonly" : ""
const workspaceMount = workspaceHost ? ["--mount", `type=bind,src=${workspaceHost},dst=/workspace${mountOpt}`, "--workdir", "/workspace"] : []
const proxyEnv = opts.offline
  ? []
  : [
      ...["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"].flatMap(key => ["-e", key + "=" + proxy]),
      "-e", "NO_PROXY=localhost,127.0.0.1", "-e", "no_proxy=localhost,127.0.0.1",
      "-e", "NODE_USE_ENV_PROXY=1"
    ]
const localeEnv = [
  ...(opts.tz ? ["-e", `TZ=${opts.tz}`] : []),
  ...(opts.lang ? ["-e", `LANG=${opts.lang}`, "-e", `LC_ALL=${opts.lang}`] : [])
]

const container = spawn("docker", [
  "run", "--rm", "-i", "--init", "--name", name,
  "--pull=never", "--network=none", "--read-only", "--cap-drop=ALL",
  "--security-opt=no-new-privileges", "--pids-limit=384", "--user=node",
  "--tmpfs", "/tmp:rw,nosuid,nodev,size=512m", ...home, ...workspaceMount,
  ...proxyEnv,
  ...localeEnv,
  spec.image, "node", "-e", guest
], {stdio: ["pipe", "pipe", "inherit"]})

let client, ending = false
function finish(code = 1) {
  if (ending) return
  ending = true
  clearInterval(parentCheck)
  clearTimeout(startup)
  process.exitCode = code
  container.stdin.end()
  if (container.exitCode === null) {
    const timer = setTimeout(() => { docker("rm", "-f", name) }, 3000)
    container.once("close", () => clearTimeout(timer))
  }
}
const parentCheck = setInterval(() => {
  try { process.kill(Number(owner), 0) } catch { finish() }
}, 1000)
const startup = setTimeout(() => finish(), 30000)
for (const signal of ["SIGHUP", "SIGINT", "SIGTERM"]) process.on(signal, () => finish(130))
container.on("error", () => finish())
container.on("close", () => finish())
bridge(net, container.stdout, container.stdin, opts.offline ? 0 : port, () => {
  if (ending || client) return
  clearTimeout(startup)
  const tty = process.stdin.isTTY && process.stdout.isTTY && !opts.check
  const command = opts.check ? ["node", "-e", "(" + selfTest.toString() + ")()"] : [spec.bin, ...opts.passthrough]
  client = spawn("docker", ["exec", tty ? "-it" : "-i", name, ...command], {stdio: "inherit"})
  client.on("error", () => finish())
  client.on("close", code => finish(code ?? 1))
}, () => finish(), opts.offline)

function selfTest() {
  const net = require("node:net")
  const interfaces = Object.keys(require("node:os").networkInterfaces())
  if (interfaces.some(x => x !== "lo") || process.getuid() === 0) process.exit(1)
  const socket = net.connect(8080, "127.0.0.1", () => {
    socket.write("CONNECT api.anthropic.com:443 HTTP/1.1\r\nHost: api.anthropic.com:443\r\n\r\n")
  })
  socket.setTimeout(8000, () => process.exit(1))
  let reply = ""
  socket.on("data", chunk => {
    reply += chunk.toString()
    if (!reply.includes("\r\n")) return
    if (!/^HTTP\/1\.[01] 200\b/.test(reply)) process.exit(1)
    console.log("Linux: только loopback, обычный пользователь, CONNECT через шлюз прошёл.")
    process.exit(0)
  })
  socket.on("close", () => process.exit(1))
}
