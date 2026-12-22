import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { readEditorLock } from "./packages/tui/src/editor-lock"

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
