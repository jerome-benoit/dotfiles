import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const cli = process.argv[2]!;
const plugin = process.argv[3]!;
const root = realpathSync(mkdtempSync(join(tmpdir(), "opencode-package-")));
const state = join(root, "state");
const project = join(root, "project");
const commandTemplate =
  "!`touch .command-ready; i=0; while [ ! -e .command-go ] && [ \"$i\" -lt 400 ]; do i=$((i + 1)); sleep 0.025; done; printf check`";
const env = {
  PATH: process.env.PATH,
  HOME: root,
  TMPDIR: root,
  TERM: "xterm-256color",
  XDG_CONFIG_HOME: join(root, "config"),
  XDG_CACHE_HOME: join(root, "cache"),
  XDG_DATA_HOME: join(root, "data"),
  XDG_STATE_HOME: state,
  OPENCODE_TEST_HOME: root,
  OPENCODE_DISABLE_AUTOUPDATE: "1",
  OPENCODE_DISABLE_MODELS_FETCH: "1",
  OPENCODE_DISABLE_FFF: "1",
  OPENCODE_CONFIG_CONTENT: JSON.stringify({
    command: {
      "select-agent": { agent: "plan", template: commandTemplate },
      "select-model": { model: "openai/scope-test", template: commandTemplate },
    },
  }),
  CHECK_CLI: cli,
  CHECK_PLUGIN: plugin,
  CHECK_ROOT: root,
};
const options = { cwd: project, env };
let editor: ReturnType<typeof Bun.spawn> | undefined;
let output: Promise<string> | undefined;
mkdirSync(project);

try {
  const listener = Bun.listen({
    hostname: "127.0.0.1",
    port: 0,
    socket: { data() {} },
  });
  const port = listener.port;
  listener.stop(true);
  const configured = Bun.spawnSync(
    [cli, "service", "set", "port", String(port)],
    options,
  );
  assert.equal(configured.exitCode, 0, configured.stderr.toString());

  const script = join(root, "editor.lua");
  writeFileSync(
    script,
    `
vim.opt.runtimepath:prepend(vim.env.CHECK_PLUGIN)
vim.g.opencode_neovim_managed = true
vim.o.columns, vim.o.lines = 120, 40
local editor = require('opencode.editor')
local managed = require('opencode.managed')
local connection = require('opencode.server.connection')
assert(editor.start())
local ready = false
vim.api.nvim_create_autocmd('TermRequest', {
  callback = function(args)
    if args.data.sequence:find('opencode-neovim-ready', 1, true) then ready = true end
  end,
})
local job = vim.fn.jobstart({vim.env.CHECK_CLI}, {term = true, env = {
  NVIM_OPENCODE_COMMANDS = '["session.list"]',
  NVIM_OPENCODE_MANAGED_LAUNCH = managed.begin(vim.fn.getcwd()),
  OPENCODE_EDITOR_LOCK_PATH = editor.lock_path,
  OPENCODE_EDITOR_LOCK_PID = tostring(vim.fn.getpid()),
}})
assert(job > 0)
local function screen() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n') end
assert(vim.wait(30000, function() return ready or screen():find('OpenCode crashed', 1, true) end, 25), screen())
assert(ready, screen())
local function marker(name) return vim.env.CHECK_ROOT .. '/' .. name end
local function check_action()
  assert(vim.fn.chansend(job, string.char(27) .. ']777;opencode-neovim-command;1' .. string.char(7)) > 0)
  assert(vim.wait(30000, function() return screen():find('Search sessions in project', 1, true) end, 25), screen())
end
assert(vim.wait(30000, function() return connection.current() ~= nil end, 25), screen())
local initial = connection.current()
check_action()
assert(vim.fn.chansend(job, string.char(27)) > 0)
assert(vim.wait(30000, function() return not screen():find('Search sessions in project', 1, true) end, 25), screen())
vim.fn.writefile({'ready'}, marker('ready'))
assert(vim.wait(60000, function()
  local current = connection.current()
  return current ~= nil and current ~= initial
end, 25), screen())
check_action()
vim.fn.writefile({'reattached'}, marker('reattached'))
assert(vim.wait(30000, function() return vim.uv.fs_stat(marker('done')) ~= nil end, 25))
vim.fn.jobstop(job)
vim.cmd('qa!')
`,
  );
  const child = Bun.spawn(
    ["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-l", script],
    {
      ...options,
      stderr: "pipe",
      stdout: "ignore",
    },
  );
  editor = child;
  output = new Response(child.stderr).text();
  const ready = join(root, "ready");
  async function waitForMarker(file: string) {
    while (!existsSync(file) && child.exitCode === null) await Bun.sleep(25);
    if (!existsSync(file))
      throw new Error(`Packaged TUI failed before ${file}: ${await output}`);
  }
  await waitForMarker(ready);

  const directory = join(state, "opencode");
  const registrations = readdirSync(directory).filter((name) =>
    /^service-neovim-.*\.json$/.test(name),
  );
  assert.equal(registrations.length, 1);
  const registration = JSON.parse(
    readFileSync(join(directory, registrations[0]!), "utf8"),
  );
  const url = `http://127.0.0.1:${port}`;
  assert.equal(registration.url, url);
  const authorization = `Basic ${btoa(`opencode:${registration.password}`)}`;
  const headers = { authorization, "content-type": "application/json" };
  const configPath = join(env.XDG_CONFIG_HOME, "opencode", registrations[0]!);
  const savedConfig = readFileSync(configPath, "utf8");
  for (const args of [
    ["set", "disabled", "true"],
    ["set", "hostname", "localhost"],
    ["unset", "hostname"],
  ]) {
    const refused = Bun.spawnSync([cli, "service", ...args], options);
    assert.notEqual(refused.exitCode, 0);
    assert.match(
      refused.stderr.toString(),
      /only supports setting port and password/,
    );
    assert.equal(readFileSync(configPath, "utf8"), savedConfig);
    const info = await fetch(`${url}/api/info`, { headers });
    assert.equal(info.status, 200);
    assert.equal((await info.json()).pid, registration.pid);
  }
  const capability = await fetch(`${url}/api/__opencode-neovim/capability`, {
    headers: { authorization, "x-opencode-neovim": "1" },
  });
  assert.equal(capability.status, 200);
  assert.deepEqual(await capability.json(), { editorPairing: 2 });
  const created = await fetch(`${url}/api/session`, {
    method: "POST",
    headers,
    body: JSON.stringify({ location: { directory: project } }),
  });
  assert.equal(created.status, 200);
  const {
    data: { id },
  } = await created.json();
  const scopeUrl = `${url}/api/__opencode-neovim/session/${encodeURIComponent(id)}`;
  const scope = await fetch(scopeUrl, {
    headers: { authorization, "x-opencode-neovim": "1" },
  });
  assert.equal(scope.status, 200);
  assert.deepEqual(await scope.json(), {
    id,
    location: { directory: project, scope: "local" },
  });
  assert.equal((await fetch(scopeUrl, { headers })).status, 404);
  const sessionUrl = `${url}/api/session/${encodeURIComponent(id)}`;
  const destination = join(project, "moved");
  mkdirSync(destination);
  const mutation = (suffix: string, method: string, body: object) =>
    fetch(sessionUrl + suffix, {
      method,
      headers: {
        ...headers,
        "x-opencode-neovim": "1",
        "x-opencode-neovim-directory": encodeURIComponent(project),
      },
      body: JSON.stringify(body),
    });
  const renamed = await mutation("", "PATCH", { title: "Scoped rename" });
  assert.equal(renamed.status, 204, await renamed.text());
  const moved = await mutation("/move", "POST", { directory: destination });
  assert.equal(moved.status, 204, await moved.text());
  const staleRename = await mutation("", "PATCH", { title: "Old location" });
  assert.equal(staleRename.status, 409, await staleRename.text());
  const staleMove = await mutation("/move", "POST", { directory: project });
  assert.equal(staleMove.status, 409, await staleMove.text());
  const updated = await fetch(sessionUrl, { headers });
  assert.equal(updated.status, 200);
  const { data: session } = await updated.json();
  assert.equal(session.title, "Scoped rename");
  assert.equal(session.location.directory, destination);
  for (const name of ["select-agent", "select-model"]) {
    const ready = join(project, ".command-ready");
    const go = join(project, ".command-go");
    const fresh = await fetch(`${url}/api/session`, {
      method: "POST",
      headers,
      body: JSON.stringify({ location: { directory: project } }),
    });
    assert.equal(fresh.status, 200);
    const { data: original } = await fresh.json();
    const target = `${url}/api/session/${encodeURIComponent(original.id)}`;
    const command = fetch(`${target}/command`, {
      method: "POST",
      headers: {
        ...headers,
        "x-opencode-neovim": "1",
        "x-opencode-neovim-directory": encodeURIComponent(project),
      },
      body: JSON.stringify({ name, text: "" }),
    });
    try {
      const deadline = Date.now() + 8_000;
      while (!existsSync(ready) && Date.now() < deadline) await Bun.sleep(20);
      assert.ok(existsSync(ready), `${name} did not reach template evaluation`);
      const movedDuringCommand = await fetch(`${target}/move`, {
        method: "POST",
        headers,
        body: JSON.stringify({ directory: destination }),
      });
      assert.equal(movedDuringCommand.status, 204, await movedDuringCommand.text());
    } finally {
      writeFileSync(go, "");
    }
    const result = await command;
    assert.equal((await result.json())._tag, "CommandExecutionError");
    const after = await fetch(target, { headers });
    assert.equal(after.status, 200);
    const { data } = await after.json();
    assert.equal(data.location.directory, destination);
    assert.equal(data.agent, original.agent);
    assert.deepEqual(data.model, original.model);
    rmSync(ready);
    rmSync(go);
  }
  const active = await fetch(`${url}/api/__opencode-neovim/active`, {
    headers: { authorization, "x-opencode-neovim": "1" },
  });
  assert.equal(active.status, 200);
  assert.deepEqual(await active.json(), {});
  const stopped = Bun.spawnSync([cli, "service", "stop"], options);
  assert.equal(stopped.exitCode, 0, stopped.stderr.toString());
  await waitForMarker(join(root, "reattached"));
  const replacement = JSON.parse(
    readFileSync(join(directory, registrations[0]!), "utf8"),
  );
  assert.equal(replacement.url, url);
  assert.notEqual(replacement.pid, registration.pid);
  writeFileSync(join(root, "done"), "done");
  assert.equal(await child.exited, 0, await output);
  console.log(
    "Packaged TUI paired, opened the session picker, and restored the action after daemon restart",
  );
} finally {
  if (editor?.exitCode === null) {
    editor.kill();
    await editor.exited;
  }
  Bun.spawnSync([cli, "service", "stop"], options);
  rmSync(root, { recursive: true, force: true });
}
