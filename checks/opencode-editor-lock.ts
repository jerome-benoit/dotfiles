import assert from "node:assert/strict"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { argumentSlash, submitArgumentSlash } from "./packages/tui/src/component/prompt/argument-slash"
import {
  deliverManagedMention,
  managedCommandHandler,
  managedEditorScope,
  managedEndpoint,
  managedHomeLocation,
  managedMentionComposer,
  managedMutationFetch,
  managedSessionLocation,
  readEditorLock,
  requireManagedEditorPairing,
  type ManagedEndpoint,
} from "./packages/tui/src/editor-lock"
import type { WorkspaceSelection } from "./packages/tui/src/component/dialog-workspaces"
import type { Route } from "./packages/tui/src/context/route"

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

const scopePath = "/api/__opencode-neovim/session/"
const capabilityPath = "/api/__opencode-neovim/capability"
const editorActivePath = "/api/__opencode-neovim/active"
const activePath = "/api/session/active"
function sessionMutation(path: string, method: string) {
  if (method === "POST") return /^\/api\/session\/([^/]+)\/(prompt|generate)$/.exec(path)
}

function service(name: string, hostname = "127.0.0.1") {
  const headers = { authorization: `Basic ${btoa(`opencode:${name}`)}` }
  const requests: { path: string; method: string; directory: string; authorized: boolean }[] = []
  const locations = new Map<string, { directory: string; scope?: string }>()
  const lookups = new Map<string, () => Response | Promise<Response>>()
  const active = new Set<string>()
  const settling = new Set<string>()
  const prompts: string[] = []
  const streams = new Set<ReadableStreamDefaultController<Uint8Array>>()
  let infoStatus = 200
  let capability: (() => Response | Promise<Response>) | undefined
  const encode = (event: unknown) => new TextEncoder().encode(`data: ${JSON.stringify(event)}\n\n`)
  const server = Bun.serve({
    hostname,
    port: 0,
    idleTimeout: 0,
    fetch(request) {
      const { pathname: path, search } = new URL(request.url)
      const authorized = request.headers.get("authorization") === headers.authorization
      const directory = decodeURIComponent(request.headers.get("x-opencode-directory") ?? "")
      requests.push({ path, method: request.method, directory, authorized })
      if (!authorized) return new Response("Unauthorized", { status: 401 })
      if (path === "/api/info") return Response.json({ version: "test" }, { status: infoStatus })
      if (path === capabilityPath) {
        if (request.headers.get("x-opencode-neovim") !== "1" || request.headers.has("origin") || search)
          return new Response(null, { status: 404 })
        return capability?.() ?? new Response(null, { status: 404 })
      }
      if (path === activePath) {
        return Response.json({
          data: Object.fromEntries([...active, ...settling].map((id) => [id, { type: "running" }])),
        })
      }
      if (path === editorActivePath) {
        if (request.headers.get("x-opencode-neovim") !== "1" || request.headers.has("origin") || search)
          return new Response(null, { status: 404 })
        return Response.json(
          Object.fromEntries(
            [...active].flatMap((id) => {
              const location = locations.get(id)
              return location?.scope === "local" ? [[id, location.directory]] : []
            }),
          ),
        )
      }
      if (path === "/api/event") {
        let subscription: ReadableStreamDefaultController<Uint8Array>
        return new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              subscription = controller
              streams.add(controller)
              controller.enqueue(encode({ type: "server.connected" }))
            },
            cancel() {
              streams.delete(subscription)
            },
          }),
          { headers: { "content-type": "text/event-stream" } },
        )
      }
      const mutation = sessionMutation(path, request.method)
      if (mutation) {
        const id = mutation[1]!
        const location = locations.get(id)
        const expected = request.headers.get("x-opencode-neovim-directory")
        if (
          request.headers.get("x-opencode-neovim") !== "1" ||
          expected === null ||
          location?.scope !== "local" ||
          decodeURIComponent(expected) !== location.directory
        )
          return new Response(null, { status: 409 })
        if (mutation[2] === "prompt") prompts.push(id)
        return Response.json({})
      }
      const privateLookup = path.startsWith(scopePath)
      const prefix = privateLookup ? scopePath : "/api/session/"
      const id = path.slice(prefix.length)
      if (!path.startsWith(prefix)) return new Response(null, { status: 404 })
      if (privateLookup) {
        if (request.headers.get("x-opencode-neovim") !== "1") return new Response(null, { status: 404 })
        const override = lookups.get(id)
        if (override) return override()
      }
      const location = locations.get(id)
      if (!location) return new Response(null, { status: 404 })
      // Public Session.Info uses Location.PublicRef, which strips workspace identity even for nonlocal sessions.
      if (!privateLookup || id === "ses_rest_shape") {
        return Response.json({ data: { id, location: { directory: location.directory } } })
      }
      return Response.json({ id, location })
    },
  })
  return {
    server,
    requests,
    locations,
    lookups,
    active,
    settling,
    prompts,
    set capability(handler: () => Response | Promise<Response>) {
      capability = handler
    },
    set infoStatus(status: number) {
      infoStatus = status
    },
    headers,
    url: server.url.origin,
    emit(event: unknown) {
      for (const stream of streams) stream.enqueue(encode(event))
    },
  }
}

{
  const current = service("current-capability")
  const replacement = service("replacement-capability")
  const signal = new AbortController().signal
  const verify = (fixture: typeof current, signal: AbortSignal) =>
    requireManagedEditorPairing(managedEndpoint("launch", fixture.url, fixture.headers), signal)
  const supported = () => Response.json({ editorPairing: 2 })
  const restart = /does not support Neovim pairing\. Restart the daemon with the updated OpenCode package/
  try {
    current.capability = supported
    await verify(current, signal)

    // A replacement may report the same public version but lack the private contract.
    for (const fixture of [current, replacement]) {
      const health = await fetch(fixture.url + "/api/info", { headers: fixture.headers })
      assert.deepEqual(await health.json(), { version: "test" })
    }
    await assert.rejects(verify(replacement, signal), restart)
    for (const body of [{ version: "test" }, { editorPairing: "2" }, { editorPairing: 1 }]) {
      replacement.capability = () => Response.json(body)
      await assert.rejects(verify(replacement, signal), restart)
    }
    replacement.capability = () => new Response("<html></html>")
    await assert.rejects(verify(replacement, signal), restart)

    const currentCount = current.requests.length
    replacement.capability = () => Response.redirect(current.url + capabilityPath)
    await assert.rejects(verify(replacement, signal), restart)
    assert.equal(current.requests.length, currentCount, "capability probe must not follow redirects")

    replacement.capability = supported
    await assert.rejects(
      requireManagedEditorPairing(managedEndpoint("launch", replacement.url, current.headers), signal),
      /rejected Neovim pairing authentication/,
    )
    await assert.rejects(
      requireManagedEditorPairing(managedEndpoint("launch", "http://example.invalid", replacement.headers), signal),
      /requires a loopback OpenCode HTTP server/,
    )

    const cancel = new AbortController()
    const arrived = Promise.withResolvers<void>()
    const held = Promise.withResolvers<Response>()
    replacement.capability = () => {
      arrived.resolve()
      return held.promise
    }
    const forbidden = assert.rejects(verify(replacement, cancel.signal), { name: "AbortError" })
    await Promise.race([
      arrived.promise,
      forbidden.then(() => {
        throw new Error("Capability probe was canceled before reaching the fixture")
      }),
    ])
    cancel.abort()
    held.resolve(supported())
    await forbidden

    replacement.capability = supported
    await verify(replacement, signal)
  } finally {
    current.server.stop(true)
    replacement.server.stop(true)
  }
}

const root = realpathSync(mkdtempSync(join(tmpdir(), "opencode-managed-routing-")))
// Linux exposes all of 127/8 on loopback; Darwin may require an explicit alias.
const first = service("first-fixture", process.platform === "linux" ? "127.42.0.2" : "127.0.0.1")
const second = service("second-fixture")
const unrelated = service("unrelated-fixture")
const supportedPairing = () => Response.json({ editorPairing: 2 })
first.capability = second.capability = supportedPairing
mkdirSync(join(root, "opencode"))
writeFileSync(join(root, "opencode", "service-newest.json"), JSON.stringify({ url: unrelated.url }))
const child = Bun.spawn(["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-l", "neovim-routing.lua"], {
  env: {
    ...process.env,
    HOME: root,
    XDG_STATE_HOME: root,
    CLAUDE_CODE_SSE_PORT: String(second.server.port),
    OPENCODE_EDITOR_SSE_PORT: String(unrelated.server.port),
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
  const project = join(root, "project")
  const outside = join(root, "project-neighbor")
  const note = join(project, "note")
  const oscSubmit = "\x1b]777;opencode-neovim-command;1\x07"
  const oscCycle = "\x1b]777;opencode-neovim-command;2\x07"
  for (const scopeChanged of [false, true]) {
    const firstScope = Promise.withResolvers<{ current: () => boolean }>()
    const secondScope = Promise.withResolvers<{ current: () => boolean }>()
    let current = true
    let checks = 0
    const dispatched: string[] = []
    const rejected: string[] = []
    const input = managedCommandHandler(
      ["prompt.submit", "agent.cycle"],
      () => (checks++ === 0 ? firstScope : secondScope).promise,
      (command) => dispatched.push(command),
      (error) => rejected.push(error),
    )
    assert.equal(input(oscCycle), true)
    assert.equal(input(oscSubmit), true)
    assert.equal(checks, 2, "both scopes must be captured on receipt")
    secondScope.resolve({ current: () => current })
    await secondScope.promise
    current = !scopeChanged
    firstScope.resolve({ current: () => true })
    await until("ordered editor actions", () => dispatched.length + rejected.length === 2)
    assert.deepEqual(dispatched, scopeChanged ? ["agent.cycle"] : ["agent.cycle", "prompt.submit"])
    if (scopeChanged) assert.match(rejected[0] ?? "", /cannot verify the current workspace/)
    else assert.deepEqual(rejected, [])
  }
  const firstEndpoint = managedEndpoint(launch.token, first.url, first.headers)
  assert.deepEqual(
    managedEndpoint(launch.token, "http://0.0.0.0:80/", { ...first.headers, unrelated: "do not forward" }),
    { launch: launch.token, url: "http://127.0.0.1", authorization: first.headers.authorization },
  )
  assert.equal(managedEndpoint(launch.token, "http://localhost").url, "http://localhost")
  assert.equal(managedEndpoint(launch.token, "http://[::]").url, "http://[::1]")
  for (const url of [
    "http://127.0.0.256:43101",
    "http://127.01.0.1:43101",
    "http://127.0.0.1:0",
    "http://127.0.0.1:65536",
    "http://127.0.0.1@invalid.example",
    "http://invalid.example",
    "http://localhost/alternate",
    "http://localhost?alternate",
    "http://localhost\n",
    "https://localhost",
  ]) {
    assert.deepEqual(managedEndpoint(launch.token, url, first.headers), { launch: launch.token })
  }

  first.locations.set("ses_inside", { directory: join(project, "child"), scope: "local" })
  first.locations.set("ses_outside", { directory: outside, scope: "local" })
  first.locations.set("ses_remote", { directory: project, scope: "nonlocal" })
  first.locations.set("ses_rest_shape", { directory: project, scope: "nonlocal" })
  first.locations.set("ses_unmarked", { directory: project })
  first.locations.set("ses_unrecognized", { directory: project, scope: "unknown" })

  let route: Route = { type: "home" }
  let focusedSession: string | undefined
  const home: { directory: string; workspaceID?: string } = { directory: project }
  let destination: WorkspaceSelection | undefined
  first.locations.set("ses_other_inside", { directory: project, scope: "local" })
  for (const [id, location] of first.locations) {
    const resolved = await managedSessionLocation(firstEndpoint, id, new AbortController().signal)
    assert.deepEqual(
      resolved,
      id === "ses_rest_shape" || id === "ses_unmarked" || id === "ses_unrecognized" ? undefined : location,
      id,
    )
  }
  let actionEndpoint = firstEndpoint
  const scope = managedEditorScope(
    project,
    () => route,
     () => managedHomeLocation(destination, () => home),
     () => actionEndpoint,
     new AbortController().signal,
     () => focusedSession,
   )
   const actions: string[] = []
   let result = Promise.withResolvers<string | undefined>()
   let beforeAdmission: Promise<void> | undefined
   let admission: Promise<Response> | undefined
   const send = managedMutationFetch(fetch)
   const input = managedCommandHandler(
     ["prompt.submit"],
     scope.check,
     (command) => {
       actions.push(command)
       if (beforeAdmission) {
         const fixture = beforeAdmission
         admission = (async () => {
           await fixture
           return send(new URL(first.url + "/api/session/ses_inside/prompt"), {
             method: "POST",
             headers: first.headers,
           })
         })()
       }
       result.resolve(undefined)
     },
     (error) => result.resolve(error),
   )
   function action() {
     result = Promise.withResolvers<string | undefined>()
     assert.equal(input(oscSubmit), true)
     return result.promise
   }
   assert.equal(await action(), undefined)
   async function refuses(reason: RegExp) {
     const dispatched = actions.length
     assert.match((await action()) ?? "", reason)
     assert.equal(actions.length, dispatched)
   }

   for (const sessionID of ["ses_outside", "ses_remote"]) {
     route = { type: "session", sessionID }
     await refuses(/outside the managed terminal/)
   }
   for (const sessionID of ["ses_rest_shape", "ses_unmarked", "ses_unrecognized", "ses_unknown"]) {
     route = { type: "session", sessionID }
     await refuses(/cannot verify the current workspace/)
   }

   route = { type: "home" }
   home.directory = join(project, "outside-link")
   await refuses(/outside the managed terminal/)
   destination = { type: "directory", directory: join(project, "child"), subdirectory: true }
   assert.equal(await action(), undefined)

   home.directory = project
   destination = { type: "directory", directory: join(project, "worktree"), subdirectory: false }
   await refuses(/outside the managed terminal/)
   destination = { type: "new", name: "fresh" }
   await refuses(/Use the OpenCode terminal to create the selected worktree/)
   assert.match((await deliverManagedMention({ filePath: note }, scope.check, [])) ?? "", /create the selected worktree/)

   destination = undefined
   home.workspaceID = "remote"
   await refuses(/outside the managed terminal/)
   route = { type: "session", sessionID: "ses_inside" }
   const inside = first.locations.get("ses_inside")!
   const dispatchGate = Promise.withResolvers<void>()
   beforeAdmission = dispatchGate.promise
   assert.equal(await action(), undefined)
   dispatchGate.resolve()
   assert.equal((await admission!).status, 200)
   assert.deepEqual(first.prompts, ["ses_inside"])
   // Commit a move without publishing SSE. Every action must check the daemon again.
   first.locations.set("ses_inside", { directory: outside, scope: "local" })
   await refuses(/outside the managed terminal/)
   assert.deepEqual(actions, ["prompt.submit", "prompt.submit", "prompt.submit"])
   first.locations.set("ses_inside", inside)

   // A move after dispatch must still reject the delayed mutation at admission.
   const admissionGate = Promise.withResolvers<void>()
   beforeAdmission = admissionGate.promise
   assert.equal(await action(), undefined)
   first.locations.set("ses_inside", { directory: outside, scope: "local" })
   admissionGate.resolve()
   assert.equal((await admission!).status, 409)
   assert.deepEqual(first.prompts, ["ses_inside"])
   beforeAdmission = undefined
   first.locations.set("ses_inside", inside)

   // A docked side thread owns the composer while the parent remains the route.
   focusedSession = "ses_outside"
   await refuses(/outside the managed terminal/)
   focusedSession = "ses_other_inside"
   const sideScope = await scope.check()
   assert.ok(typeof sideScope !== "string")
   assert.equal(sideScope.session?.id, focusedSession)
   assert.equal(scope.isActiveComposer("ses_inside"), false)
   assert.equal(scope.isActiveComposer(focusedSession), true)

   function submitTo(path: string) {
     const response = Promise.withResolvers<Response>()
     const handle = managedCommandHandler(
       ["prompt.submit"],
       scope.check,
       () => response.resolve(send(new URL(first.url + path), { method: "POST", headers: first.headers })),
       (message) => response.reject(new Error(message)),
     )
     assert.equal(handle(oscSubmit), true)
     return response.promise
   }
   const sidePath = "/api/experimental/session/ses_inside/side"
   const generatePath = "/api/session/ses_inside/generate"
   // Ordinary input stays with the focused composer; /btw cannot retarget its OSC action.
   assert.equal((await submitTo("/api/session/ses_other_inside/prompt")).status, 200)
   assert.deepEqual(first.prompts, ["ses_inside", "ses_other_inside"])
   async function refusesAside(path: string, sessionID: string, error: RegExp) {
     const requests = first.requests.length
     await assert.rejects(submitTo(path), error)
     assert.deepEqual(first.requests.slice(requests).map((request) => request.path), [scopePath + sessionID])
   }
   const nativeOnly = /Run \/btw directly in OpenCode to create a side thread/
   const focusAside = /Focus the session targeted by \/btw/
   await refusesAside(sidePath, "ses_other_inside", nativeOnly)
   await refusesAside(generatePath, "ses_other_inside", focusAside)

   async function submitAsideDraft(text: string, sideThreads: boolean, viaEditor = true) {
     const initial = { text, extmarks: [{ start: text.length - 2, end: text.length }] }
     let draft = initial
     const questions: string[] = []
     const errors: string[] = []
     const submit = async () => {
       const slash = argumentSlash(draft.text, [
         {
           id: "session.aside",
           slash: { name: "btw", aliases: ["side"], arguments: true },
           run: (input) => {
             questions.push(input?.trim() ?? "")
           },
         },
       ])
       if (!slash) return false
       return submitArgumentSlash(
         slash,
         () => (route.type === "session" ? { sessionID: route.sessionID, sideThreads } : undefined),
         () => {
           draft = { text: "", extmarks: [] }
         },
         (message) => errors.push(message),
       )
     }
     let handled: boolean
     if (viaEditor) {
       const done = Promise.withResolvers<boolean>()
       const handle = managedCommandHandler(
         ["prompt.submit"],
         scope.check,
         () => done.resolve(submit()),
         (message) => done.reject(new Error(message)),
       )
       assert.equal(handle(oscSubmit), true)
       handled = await done.promise
     } else {
       handled = await submit()
     }
     return { initial, draft, questions, errors, handled }
   }

   for (const [text, durable, focus, error] of [
     ["/btw \t@a", true, undefined, nativeOnly],
     ["/side\n@a", true, "ses_other_inside", nativeOnly],
     ["/side\t@a", false, "ses_other_inside", focusAside],
   ] as const) {
     focusedSession = focus
     const outcome = await submitAsideDraft(text, durable)
     assert.equal(outcome.handled, false)
     assert.match(outcome.errors[0] ?? "", error)
     assert.deepEqual(outcome.draft, outcome.initial)
     assert.deepEqual(outcome.questions, [])
   }

   focusedSession = undefined
   await refusesAside(sidePath, "ses_inside", nativeOnly)
   assert.equal((await submitTo(generatePath)).status, 200)
   for (const [text, durable, viaEditor, question] of [
     ["/side\t@a", false, true, "@a"],
     ["/btw \t ", true, true, ""], // Opens the picker; creates no side thread.
     ["/btw @a", true, false, "@a"],
     ["/side\n@a", false, false, "@a"],
   ] as const) {
     const outcome = await submitAsideDraft(text, durable, viaEditor)
     assert.equal(outcome.handled, true)
     assert.deepEqual(outcome.draft, { text: "", extmarks: [] })
     assert.deepEqual(outcome.questions, [question])
     assert.deepEqual(outcome.errors, [])
   }
   for (const text of ["/sidecar @a", " /btw @a"]) {
     const outcome = await submitAsideDraft(text, true)
     assert.equal(outcome.handled, false)
     assert.deepEqual(outcome.draft, outcome.initial)
     assert.deepEqual(outcome.errors, [])
   }

   for (const change of ["route", "endpoint", "focus"] as const) {
     const entered = Promise.withResolvers<void>()
     const held = Promise.withResolvers<Response>()
     first.lookups.set("ses_inside", () => {
       entered.resolve()
       return held.promise
     })
     const dispatched = actions.length
     const obsolete = action()
     await entered.promise
     if (change === "route") route = { type: "home" }
     else if (change === "focus") focusedSession = "ses_other_inside"
     else actionEndpoint = managedEndpoint(launch.token, second.url, second.headers)
     held.resolve(Response.json({ id: "ses_inside", location: inside }))
     assert.match((await obsolete) ?? "", /cannot verify/)
     assert.equal(actions.length, dispatched)
     route = { type: "session", sessionID: "ses_inside" }
     focusedSession = undefined
     actionEndpoint = firstEndpoint
     first.lookups.delete("ses_inside")
   }

   const retryID = "ses_optimistic"
   const lookupCount = (id: string) => first.requests.filter(({ path }) => path === scopePath + id).length
   const recovering = Promise.withResolvers<Response>()
   first.lookups.set(retryID, () => {
     const count = lookupCount(retryID)
     if (count < 3) return new Response(null, { status: count === 1 ? 404 : 503 })
     return recovering.promise
   })
   route = { type: "session", sessionID: retryID }
   const dispatched = actions.length
   const lookup = action()
   await until("optimistic session retry", () => lookupCount(retryID) === 3)
   assert.equal(actions.length, dispatched, "the action must wait for an authoritative lookup")
   const local = { directory: project, scope: "local" } as const
   recovering.resolve(Response.json({ id: retryID, location: local }))
   assert.equal(await lookup, undefined)
   assert.equal(actions.length, dispatched + 1)

   const unavailable = "ses_unavailable"
   first.lookups.set(unavailable, () => new Response(null, { status: 503 }))
   assert.equal(await managedSessionLocation(firstEndpoint, unavailable, new AbortController().signal), undefined)
   assert.equal(lookupCount(unavailable), 3, "transient lookup failures must not retry forever")

   const obsolete = "ses_obsolete"
   const held = Promise.withResolvers<Response>()
   first.lookups.set(obsolete, () => {
     if (lookupCount(obsolete) === 1) return new Response(null, { status: 503 })
     return held.promise
   })
   const cancel = new AbortController()
   const obsoleteLookup = managedSessionLocation(firstEndpoint, obsolete, cancel.signal)
   await until("obsolete lookup retry in flight", () => lookupCount(obsolete) === 2)
   cancel.abort()
   held.resolve(Response.json({ id: obsolete, location: local }))
   assert.equal(await obsoleteLookup, undefined, "a canceled lookup must not publish the old location")
   assert.equal(lookupCount(obsolete), 2)
   route = { type: "session", sessionID: "ses_inside" }

  let composer: string | undefined
  let composerMode: "normal" | "shell" = "normal"
  const drafts = new Map<string, string>()
  function insertMention(mention: { filePath: string }) {
    if (!composer) return false
    const accepted = managedMentionComposer(scope.isActiveComposer(composer), () => composerMode)
    if (accepted !== true) return accepted
    drafts.set(composer, mention.filePath)
    return true
  }
  assert.match((await deliverManagedMention({ filePath: note }, scope.check, [insertMention])) ?? "", /no active composer/)
  composer = "ses_inside"
  route = { type: "session", sessionID: "ses_outside" }
  assert.match((await deliverManagedMention({ filePath: note }, scope.check, [insertMention])) ?? "", /outside/)
  route = { type: "session", sessionID: "ses_other_inside" }
  assert.match((await deliverManagedMention({ filePath: note }, scope.check, [insertMention])) ?? "", /no active composer/)
  assert.equal(drafts.has("ses_inside"), false)
  route = { type: "session", sessionID: "ses_inside" }
  composerMode = "shell"
  drafts.set("ses_inside", "printf 'unchanged'")
  assert.match((await deliverManagedMention({ filePath: note }, scope.check, [insertMention])) ?? "", /shell mode/)
  assert.equal(drafts.get("ses_inside"), "printf 'unchanged'")
  composerMode = "normal"
  assert.equal(await deliverManagedMention({ filePath: note }, scope.check, [insertMention]), undefined)
  assert.equal(drafts.get("ses_inside"), note)
  drafts.clear()
  focusedSession = "ses_other_inside"
  composer = focusedSession
  assert.equal(await deliverManagedMention({ filePath: note }, scope.check, [insertMention]), undefined)
  assert.deepEqual(drafts, new Map([["ses_other_inside", note]]))
  drafts.clear()
  focusedSession = undefined
  composer = undefined

  async function connect() {
    // Match the TUI's real authenticated editor WebSocket transport.
    const socket = new WebSocket(lock.url, {
      headers: { "x-claude-code-ide-authorization": lock.authToken },
    })
    sockets.push(socket)
    const messages: { id?: number; method?: string; params?: { filePath: string } }[] = []
    socket.addEventListener("message", async (event) => {
      const message = JSON.parse(event.data)
      messages.push(message)
      if (message.method !== "neovim/mention") return
      const rejection = await deliverManagedMention(message.params, scope.check, [insertMention])
      socket.send(
        JSON.stringify({
          jsonrpc: "2.0",
          id: message.id,
          ...(rejection ? { error: { code: -32000, message: rejection } } : { result: true }),
        }),
      )
    })
    await until("authenticated WebSocket", () => socket.readyState === WebSocket.OPEN)
    socket.send(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {} }))
    await until("editor initialize response", () => messages.some((message) => message.id === 1 && !message.method))
    let nextID = 1
    return {
      socket,
      async ping() {
        const id = ++nextID
        socket.send(JSON.stringify({ jsonrpc: "2.0", id, method: "ping" }))
        await until("editor acknowledgment", () => messages.some((message) => message.id === id && !message.method))
      },
      mentions: () => messages.filter((message) => message.method === "neovim/mention" || message.method === "at_mentioned"),
      announce(endpoint: Omit<ManagedEndpoint, "launch">) {
        socket.send(
          JSON.stringify({
            jsonrpc: "2.0",
            method: "neovim/endpoint",
            params: { ...endpoint, launch: launch.token },
          }),
        )
      },
    }
  }

  const standalone = await connect()
  writeFileSync(join(root, "standalone"), "")
  await until("standalone routing check", () => existsSync(join(root, "allow-managed")))

  const managed = await connect()
  managed.announce({ url: "http://127.0.0.256:43101", authorization: unrelated.headers.authorization })
  await managed.ping()
  writeFileSync(join(root, "ws-bound"), "")
  await until("rejected mention despite authenticated WS binding", () => existsSync(join(root, "ws-only")))
  assert.deepEqual(managed.mentions().map((message) => message.params?.filePath), [note])
  composer = "ses_inside"
  managed.announce(firstEndpoint)
  await until("managed mention and SSE listener", () => existsSync(join(root, "watching")) && drafts.get("ses_inside") === note)

  first.emit({ type: "session.execution.started" })
  for (const id of [
    "ses_outside",
    "ses_remote",
    "ses_rest_shape",
    "ses_unmarked",
    "ses_unrecognized",
    "ses_missing",
    "ses_inside",
    "ses_inside",
  ]) {
    first.emit({ type: "session.execution.started", data: { sessionID: id }, location: { directory: project } })
  }
  const editorLookups = () => first.requests.filter(({ path, directory }) => path.startsWith(scopePath) && directory !== "")
  await until("scoped SSE and per-session lookups", () => existsSync(join(root, "scoped")) && editorLookups().length === 7)
  const move = (id: string, directory: string, workspaceID?: string) => {
    first.locations.set(id, { directory, scope: workspaceID === undefined ? "local" : "nonlocal" })
    first.emit({
      type: "session.moved",
      location: { directory: outside },
      data: { sessionID: id, location: { directory, workspaceID } },
    })
  }
  const execute = (fixture: typeof first, id: string, type: "started" | "succeeded" | "interrupted" | "failed") =>
    fixture.emit({ type: `session.execution.${type}`, data: { sessionID: id } })
  move("ses_inside", project)
  await until("local move with recorded location", () => existsSync(join(root, "moved-inside")))
  // A nonlocal session can use the same path as a local checkout.
  move("ses_inside", join(project, "child"), "remote")
  execute(first, "ses_inside", "failed")
  first.emit({ type: "fixture.barrier" })
  await until("moved session SSE guard", () => existsSync(join(root, "guarded")))
  assert.equal(editorLookups().length, 7, "moves must not look up the latest session location")

  const moving = "ses_held_move"
  first.locations.set(moving, { directory: outside, scope: "local" })
  first.active.add(moving)
  execute(first, moving, "started")
  await until("pre-move lookup held", () => existsSync(join(root, "held-move")))
  // Both SSE moves are already committed when a GET could run. It would only see the last destination.
  move(moving, project)
  move(moving, join(project, "child"))
  await until("consecutive historical moves and busy snapshot", () => existsSync(join(root, "classified-move")))
  assert.equal(editorLookups().length, 8, "move destinations must not be resolved with a GET")

  move(moving, outside)
  first.emit({ type: "fixture.left" })
  await until("active session left scope", () => existsSync(join(root, "left-active")))
  move(moving, project)
  await until("active session reentered scope", () => existsSync(join(root, "reentered-active")))

  move(moving, outside)
  first.emit({ type: "fixture.left-again" })
  await until("active session ready for held snapshot", () => existsSync(join(root, "ready-for-held-active")))
  move(moving, project)
  await until("stale active move snapshot held", () => existsSync(join(root, "held-active-move")))
  first.active.delete(moving)
  execute(first, moving, "interrupted")
  await until("completion beat the move snapshot", () => existsSync(join(root, "idle-after-move")))

  const older = "ses_older_turn"
  first.locations.set(older, { directory: project, scope: "local" })
  execute(first, older, "succeeded")
  await until("older completion waiting for scope", () => existsSync(join(root, "held-older-turn")))
  execute(first, moving, "succeeded")
  await until("newer quickfix won", () => existsSync(join(root, "newer-quickfix")))

  execute(first, moving, "succeeded")
  await until("diff request started before the move", () => existsSync(join(root, "held-moved-diff")))
  move(moving, outside)
  first.emit({ type: "fixture.diff-moved" })
  await until("moved diff rejected", () => existsSync(join(root, "moved-diff-rejected")))

  const [classified, unknown] = ["ses_delete_classified", "ses_delete_unknown"]
  first.locations.set(classified, { directory: project, scope: "local" })
  first.locations.set(unknown, { directory: project })
  for (const id of [classified, unknown]) execute(first, id, "interrupted")
  await until("pre-delete results held", () =>
    [classified, unknown].every((id) => existsSync(join(root, `held-${id}`))),
  )
  for (const id of [classified, unknown]) {
    first.locations.delete(id)
    first.emit({ type: "session.deleted", data: { sessionID: id } })
  }
  first.emit({ type: "fixture.deleted" })
  await until("pre-delete events checked", () => existsSync(join(root, "deletion-checked")))

  first.settling.add(moving)
  move(moving, project)
  first.emit({ type: "fixture.settling" })
  await until("scope reentry did not restore coordinator cleanup", () => existsSync(join(root, "settling-checked")))
  first.settling.delete(moving)

  first.locations.set("ses_stale", { directory: project, scope: "local" })
  execute(first, "ses_stale", "started")
  await until("old stream lookup held", () => existsSync(join(root, "held-stale")))
  const wildcard = second.url.replace("127.0.0.1", "0.0.0.0")
  managed.announce({ url: wildcard, authorization: second.headers.authorization })
  await until("ready for active SSE reattach snapshot", () => existsSync(join(root, "ready-to-reattach")))
  const [survivor, completed, external, nonlocal] = ["ses_survivor", "ses_completed", "ses_external", "ses_nonlocal"]
  second.locations.set(survivor, { directory: project, scope: "local" })
  second.locations.set(completed, { directory: project, scope: "local" })
  second.locations.set(external, { directory: outside, scope: "local" })
  second.locations.set(nonlocal, { directory: project, scope: "nonlocal" })
  for (const id of [survivor, completed, external, nonlocal]) second.active.add(id)
  writeFileSync(join(root, "reattach"), "")
  await until("reattached active snapshot held", () => existsSync(join(root, "held-reattach-active")))
  second.active.delete(completed)
  execute(second, completed, "interrupted")
  await until("reattached snapshot restored a running session", () => existsSync(join(root, "restored-active")))
  second.active.delete(survivor)
  execute(second, survivor, "interrupted")
  second.active.clear()
  await until("pinned SSE retry", () => existsSync(join(root, "retried")))
  second.emit({ type: "global.disposed" })
  await until("SSE disposal and reconnect", () => existsSync(join(root, "disposed")))
  const replacement = await connect()
  replacement.announce(managedEndpoint(launch.token, wildcard, second.headers))
  // Process the replacement before closing the original socket: a round trip on
  // the replacement socket confirms that Neovim saw the endpoint announcement.
  await replacement.ping()
  managed.announce(managedEndpoint(launch.token, unrelated.url, unrelated.headers))
  await managed.ping()
  managed.socket.close()
  writeFileSync(join(root, "replacement"), "")
  await until("replacement ready for retry exhaustion", () => existsSync(join(root, "ready-to-exhaust")))
  second.infoStatus = 503
  second.emit({ type: "global.disposed" })
  await until("managed retry exhaustion", () => existsSync(join(root, "exhausted")))
  second.infoStatus = 200
  replacement.announce(managedEndpoint(launch.token, wildcard, second.headers))
  await until("reconnect after identical handoff", () => existsSync(join(root, "recovered")))

  // Simulate a replacement at the same address before Neovim gets the TUI's revocation.
  const secondStreams = () => second.requests.filter(({ path }) => path === "/api/event").length
  const streamsBeforeLoss = secondStreams()
  let failedProbes = 0
  second.capability = () => {
    failedProbes += 1
    if (failedProbes % 2 === 1) return Response.json({ editorPairing: 1 })
    return Response.json({ editorPairing: 2 }, { status: 302, headers: { Location: unrelated.url + capabilityPath } })
  }
  second.emit({ type: "global.disposed" })
  await until("SSE capability rejection at the same address", () => existsSync(join(root, "capability-exhausted")))
  assert.ok(failedProbes >= 2, "SSE retries must verify capability on every attempt")
  assert.equal(secondStreams(), streamsBeforeLoss, "Lua must not subscribe to an endpoint without verified capability")
  second.capability = supportedPairing
  replacement.announce(managedEndpoint(launch.token, wildcard, second.headers))
  await until("verified capability recovery", () => existsSync(join(root, "capability-recovered")))

  const reconnectRequests = () => second.requests.filter(({ path }) => path !== editorActivePath).length
  const requestsBeforeRevoke = reconnectRequests()
  replacement.announce({ revoked: true })
  await replacement.ping()
  await until("reconnect handoff revoked", () => existsSync(join(root, "revoked")))
  assert.equal(reconnectRequests(), requestsBeforeRevoke, "revoked endpoint must not retry even when reachable")
  second.locations.set("ses_inside", inside)
  actionEndpoint = managedEndpoint(launch.token, wildcard, second.headers)
  drafts.delete("ses_inside")
  replacement.announce(actionEndpoint)
  await until("replacement mention", () => existsSync(join(root, "finished")) && drafts.get("ses_inside") === note)
  assert.deepEqual(managed.mentions().map((message) => message.params?.filePath), [note, note])
  assert.deepEqual(replacement.mentions().map((message) => message.params?.filePath), [note])
  assert.equal(drafts.get("ses_inside"), note)
  assert.deepEqual(standalone.mentions(), [])

  assert.equal(first.requests.filter(({ path }) => path === "/api/event").length, 1)
  assert.ok(second.requests.filter(({ path }) => path === "/api/event").length >= 2)
  assert.equal(unrelated.requests.length, 0)
  for (const request of [...first.requests, ...second.requests]) {
    assert.ok(request.authorized, "managed request lacked endpoint authentication")
    const mutation = sessionMutation(request.path, request.method)
    assert.ok(!request.path.startsWith("/api/session/") || mutation, "public session reads cannot classify scope")
    if (request.directory === "" && (request.path.startsWith(scopePath) || mutation)) continue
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
