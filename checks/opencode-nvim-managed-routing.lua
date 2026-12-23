local function run()
  vim.opt.runtimepath:prepend(vim.fn.fnamemodify("opencode-nvim", ":p"))
  vim.g.opencode_neovim_managed = true
  local root = assert(vim.env.OPENCODE_TEST_ROOT)
  local project = root .. "/project"
  local outside = root .. "/project-neighbor"
  local file = project .. "/note"
  local external_file = outside .. "/note"

  local function publish(name, data)
    vim.fn.writefile({ vim.json.encode(data) }, root .. "/" .. name .. ".tmp")
    assert(vim.uv.fs_rename(root .. "/" .. name .. ".tmp", root .. "/" .. name))
  end

  local function until_true(label, predicate)
    assert(vim.wait(5000, predicate, 10), label)
  end

  vim.notify = function() end
  vim.fn.mkdir(project .. "/.git", "p")
  vim.fn.mkdir(project .. "/child", "p")
  vim.fn.mkdir(project .. "/worktree", "p")
  vim.fn.mkdir(outside, "p")
  vim.fn.writefile({ "gitdir: elsewhere" }, project .. "/worktree/.git")
  vim.fn.writefile({ "launch workspace" }, file)
  vim.fn.writefile({ "different workspace" }, external_file)
  assert(vim.uv.fs_symlink(outside, project .. "/outside-link"))

  vim.api.nvim_set_current_dir(project)
  vim.cmd.runtime("plugin/editor.lua")
  local editor = require("opencode.editor")
  local managed = require("opencode.managed")
  local connection = require("opencode.server.connection")
  local mention = require("opencode").mention
  until_true("editor did not write the lock", function()
    return editor.lock_path ~= nil
  end)
  local token = managed.begin(project)
  publish("launch.json", { token = token, lock = editor.lock_path, pid = vim.fn.getpid() })

  local function attached(url)
    local current = connection.current()
    return current and current.url == url
  end

  until_true("standalone client did not initialize", function()
    return vim.uv.fs_stat(root .. "/standalone") ~= nil
  end)
  assert(not mention(file), "a standalone client must not receive managed mentions")
  assert(not connection.info().active, "standalone initialize must not start discovery")
  publish("allow-managed", true)

  local first = assert(vim.env.OPENCODE_TEST_FIRST)
  local second = assert(vim.env.OPENCODE_TEST_SECOND)
  until_true("SSE did not attach to the first managed endpoint", function()
    return attached(first)
  end)
  vim.api.nvim_set_current_dir(project .. "/child")
  assert(managed.allows_command(), "launch checkout child must stay in scope")
  vim.api.nvim_set_current_dir(project .. "/worktree")
  assert(not managed.allows_command(), "nested worktree must be a different workspace")
  vim.api.nvim_set_current_dir(project .. "/outside-link")
  assert(not managed.allows_command(), "symlink must not expand the launch workspace")
  vim.api.nvim_set_current_dir(outside)
  assert(not managed.allows_command(), "nearby workspace must not receive actions")
  assert(not mention(file), "an in-scope file mention must not bypass the cwd guard")
  vim.api.nvim_set_current_dir(project)
  vim.cmd.edit(external_file)
  assert(not managed.allows_command(), "an outside file must not direct an action to the launch workspace")
  assert(not mention(external_file), "an outside path must not enter the managed draft")
  vim.cmd.edit(file)
  assert(managed.allows_command(), "returning to the launch workspace must re-enable actions")
  assert(mention(file), "same terminal must receive mentions after returning")

  vim.api.nvim_set_current_dir(outside)
  until_true("SSE did not switch to the new managed endpoint", function()
    return attached(second)
  end)
  local before_retry = connection.current()
  connection.retry_now()
  until_true("SSE retry did not reuse the new endpoint", function()
    return attached(second) and connection.current() ~= before_retry
  end)
  publish("retried", true)
  until_true("replacement websocket did not bind", function()
    return vim.uv.fs_stat(root .. "/replacement") ~= nil and editor.status().clients == 2
  end)
  assert(attached(second), "stale socket disconnect must not clear the newer binding")
  vim.api.nvim_set_current_dir(project)
  assert(mention(file), "replacement managed client must receive mentions")
  publish("finished", true)
  until_true("driver did not receive the final mention", function()
    return vim.uv.fs_stat(root .. "/accepted") ~= nil
  end)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd.cquit(1)
end
vim.cmd.quitall()
