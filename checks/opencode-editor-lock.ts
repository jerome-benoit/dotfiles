import assert from "node:assert/strict"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { managedEndpoint, readEditorLock } from "./packages/tui/src/editor-lock"

const dir = mkdtempSync(join(tmpdir(), "opencode-editor-lock-"))
try {
  const first = join(dir, "43101.lock")
  const second = join(dir, "43102.lock")
  const lock = { workspaceFolders: [dir], ideName: "neovim", transport: "ws" }
  writeFileSync(first, JSON.stringify({ ...lock, pid: 101, authToken: "first-token" }))
  writeFileSync(second, JSON.stringify({ ...lock, pid: 102, authToken: "second-token" }))

  const firstConnection = readEditorLock(first, 101)
  const secondConnection = readEditorLock(second, 102)
  assert.equal(firstConnection.url, "ws://127.0.0.1:43101")
  assert.equal(firstConnection.authToken, "first-token")
  assert.equal(secondConnection.url, "ws://127.0.0.1:43102")
  assert.equal(secondConnection.authToken, "second-token")

  assert.throws(() => readEditorLock(second, 101))
  rmSync(first)
  assert.throws(() => readEditorLock(first, 101))
  writeFileSync(first, JSON.stringify({ ...lock, pid: 101 }))
  assert.throws(() => readEditorLock(first, 101))
} finally {
  rmSync(dir, { recursive: true, force: true })
}

function service(name: string) {
  const headers = { authorization: `Basic ${btoa(`opencode:${name}`)}` }
  const requests: { path: string; directory: string; authorized: boolean }[] = []
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    fetch(request) {
      const path = new URL(request.url).pathname
      const authorized = request.headers.get("authorization") === headers.authorization
      const directory = decodeURIComponent(request.headers.get("x-opencode-directory") ?? "")
      requests.push({ path, directory, authorized })
      if (!authorized) return new Response("Unauthorized", { status: 401 })
      if (path === "/api/info") return Response.json({ version: "test" })
      if (path === "/api/event") {
        return new Response(
          new ReadableStream({
            start(controller) {
              controller.enqueue(new TextEncoder().encode('data: {"type":"server.connected"}\n\n'))
            },
          }),
          { headers: { "content-type": "text/event-stream" } },
        )
      }
      return new Response(null, { status: 404 })
    },
  })
  return { server, requests, headers, url: server.url.origin }
}

const root = realpathSync(mkdtempSync(join(tmpdir(), "opencode-managed-routing-")))
const first = service("first-fixture")
const second = service("second-fixture")
const unrelated = service("unrelated-fixture")
mkdirSync(join(root, "opencode"))
writeFileSync(join(root, "opencode", "service-newest.json"), JSON.stringify({ url: unrelated.url }))
const child = Bun.spawn(["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-l", "neovim-routing.lua"], {
  env: {
    ...process.env,
    HOME: root,
    XDG_STATE_HOME: root,
    CLAUDE_CODE_SSE_PORT: "",
    OPENCODE_EDITOR_SSE_PORT: "",
    OPENCODE_TEST_ROOT: root,
    OPENCODE_TEST_FIRST: first.url,
    OPENCODE_TEST_SECOND: second.url,
  },
  stdout: "pipe",
  stderr: "pipe",
})
const stdout = new Response(child.stdout).text()
const stderr = new Response(child.stderr).text()
const sockets: WebSocket[] = []

async function until(label: string, ready: () => boolean) {
  const deadline = Date.now() + 5000
  while (!ready()) {
    assert.equal(child.exitCode, null, `Neovim exited while waiting for ${label}`)
    assert.ok(Date.now() < deadline, `Timed out waiting for ${label}`)
    await Bun.sleep(10)
  }
}

try {
  const launchPath = join(root, "launch.json")
  await until("editor lock", () => existsSync(launchPath))
  const launch = JSON.parse(readFileSync(launchPath, "utf8")) as { lock: string; pid: number; token: string }
  const lock = readEditorLock(launch.lock, launch.pid)

  async function connect() {
    // Match the TUI's real authenticated editor WebSocket transport.
    const socket = new WebSocket(lock.url, {
      headers: { "x-claude-code-ide-authorization": lock.authToken },
    })
    sockets.push(socket)
    const messages: { id?: number; method?: string; params?: { filePath: string } }[] = []
    socket.addEventListener("message", (event) => messages.push(JSON.parse(event.data)))
    await until("authenticated WebSocket", () => socket.readyState === WebSocket.OPEN)
    socket.send(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {} }))
    await until("editor initialize response", () => messages.some((message) => message.id === 1))
    return {
      socket,
      async ping() {
        socket.send(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "ping" }))
        await until("editor acknowledgment", () => messages.some((message) => message.id === 2))
      },
      mentions: () => messages.filter((message) => message.method === "at_mentioned"),
      announce(endpoint: typeof first) {
        socket.send(
          JSON.stringify({
            jsonrpc: "2.0",
            method: "neovim/endpoint",
            params: managedEndpoint(launch.token, endpoint.url, endpoint.headers),
          }),
        )
      },
    }
  }

  const standalone = await connect()
  writeFileSync(join(root, "standalone"), "")
  await until("standalone routing check", () => existsSync(join(root, "allow-managed")))

  const managed = await connect()
  managed.announce(first)
  await until("managed mention", () => managed.mentions().length > 0)
  assert.deepEqual(managed.mentions().map((message) => message.params?.filePath), [join(root, "project", "note")])

  managed.announce(second)
  await until("pinned SSE retry", () => existsSync(join(root, "retried")))
  const replacement = await connect()
  replacement.announce(second)
  // Process the replacement before closing the original socket: a round trip on
  // the replacement socket confirms that Neovim saw the endpoint announcement.
  await replacement.ping()
  managed.announce(unrelated)
  await managed.ping()
  managed.socket.close()
  writeFileSync(join(root, "replacement"), "")
  await until("replacement mention", () => existsSync(join(root, "finished")) && replacement.mentions().length > 0)
  assert.deepEqual(replacement.mentions().map((message) => message.params?.filePath), [join(root, "project", "note")])
  assert.deepEqual(standalone.mentions(), [])

  assert.equal(first.requests.filter(({ path }) => path === "/api/event").length, 1)
  assert.ok(second.requests.filter(({ path }) => path === "/api/event").length >= 2)
  assert.equal(unrelated.requests.length, 0)
  for (const request of [...first.requests, ...second.requests]) {
    assert.ok(request.authorized, "managed request lacked endpoint authentication")
    assert.equal(request.directory, join(root, "project"))
  }
  writeFileSync(join(root, "accepted"), "")
  assert.equal(await child.exited, 0, (await stderr) + (await stdout))
} catch (error) {
  if (child.exitCode === null) child.kill()
  await child.exited
  throw new Error("OpenCode routing check failed:\n" + (await stderr) + (await stdout), { cause: error })
} finally {
  for (const socket of sockets) socket.close()
  first.server.stop(true)
  second.server.stop(true)
  unrelated.server.stop(true)
  rmSync(root, { recursive: true, force: true })
}
