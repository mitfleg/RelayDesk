// Disposable home and a local stand-in for GuardGateway. No model or account access.
import {spawn} from "node:child_process"
import net from "node:net"
import {fileURLToPath} from "node:url"
import assert from "node:assert/strict"

const launcher = fileURLToPath(new URL("../../../scripts/isolation/launch.mjs", import.meta.url))
const gateway = net.createServer()
await new Promise(resolve => gateway.listen(0, "127.0.0.1", resolve))
const port = gateway.address().port
let accept = true, seen = 0
gateway.on("connection", socket => {
  socket.on("error", () => socket.destroy())
  socket.once("data", data => {
    assert.match(data.toString(), /^CONNECT api\.anthropic\.com:443 HTTP\/1\.1\r\n/)
    seen++
    if (accept) socket.write("HTTP/1.1 200 Connection established\r\n\r\n")
    else socket.destroy()
  })
})
function check() {
  const task = spawn(process.execPath, [launcher, String(port), String(process.pid), "--check-isolation"],
                     {stdio:"inherit", timeout:60000})
  return new Promise((resolve, reject) => {
    task.once("error", reject)
    task.once("close", resolve)
  })
}
try {
  assert.equal(await check(), 0)
  accept = false
  assert.equal(await check(), 1)
  assert.equal(seen, 2)
  console.log("PASS: verified gateway allowed the test, closed gateway blocked it.")
} finally { gateway.close() }
