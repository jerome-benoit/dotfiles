local function run()
  vim.opt.runtimepath:prepend(vim.fn.fnamemodify("opencode-nvim", ":p"))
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

  local notices, events = {}, {}
  vim.notify = function(message)
    notices[#notices + 1] = message
  end
  vim.api.nvim_create_autocmd("User", {
    pattern = "OpencodeEvent:*",
    callback = function(args)
      events[#events + 1] = args.data.event
    end,
  })
  vim.fn.mkdir(project .. "/.git", "p")
  vim.fn.mkdir(project .. "/child", "p")
  vim.fn.mkdir(project .. "/worktree", "p")
  vim.fn.mkdir(outside, "p")
  vim.fn.writefile({ "gitdir: elsewhere" }, project .. "/worktree/.git")
  vim.fn.writefile({ "launch workspace" }, file)
  vim.fn.writefile({ "different workspace" }, external_file)
  assert(vim.uv.fs_symlink(outside, project .. "/outside-link"))

  vim.api.nvim_set_current_dir(project)
  local editor = require("opencode.editor")
  local claude_port = assert(vim.env.CLAUDE_CODE_SSE_PORT)
  local opencode_port = assert(vim.env.OPENCODE_EDITOR_SSE_PORT)
  assert(not editor.start(), "unmanaged editor must honor the occupied port hint")
  assert(editor.status().port_source == "CLAUDE_CODE_SSE_PORT", "unmanaged hint precedence changed")
  assert(editor.status().error:find(claude_port, 1, true), "unmanaged editor must report the fixed port conflict")
  editor.stop()
  vim.g.opencode_neovim_managed = true
  local retry = require("opencode.server.retry")
  retry.INTERVAL_MS, retry.MAX_ATTEMPTS = 10, 2
  vim.cmd.runtime("plugin/editor.lua")
  vim.cmd.runtime("plugin/status.lua")
  local managed = require("opencode.managed")
  local connection = require("opencode.server.connection")
  local status = require("opencode.status")
  local mention = require("opencode").mention

  -- Hold real lookup results until their stream or scope has changed.
  local Server = require("opencode.server")
  local Promise = require("opencode.promise")
  local request = Server.request
  local request_diff = Server.get_diff
  local holds = {
    ["/api/__opencode-neovim/session/ses_stale"] = "held-stale",
    ["/api/__opencode-neovim/session/ses_held_move"] = "held-move",
    ["/api/__opencode-neovim/session/ses_older_turn"] = "held-older-turn",
    ["/api/__opencode-neovim/session/ses_delete_classified"] = "held-ses_delete_classified",
    ["/api/__opencode-neovim/session/ses_delete_unknown"] = "held-ses_delete_unknown",
  }
  local release = {}
  function Server:request(path, ...)
    local response = request(self, path, ...)
    local hold = holds[path]
    if not hold then
      return response
    end
    holds[path] = nil
    return response:next(function(result)
      return Promise.new(function(resolve)
        release[hold] = function()
          resolve(result)
        end
        publish(hold, true)
      end)
    end)
  end
  until_true("editor did not write the lock", function()
    return editor.lock_path ~= nil
  end)
  assert(editor.status().port_source == "random", "managed editor must bind an ephemeral port")
  assert(editor.status().port ~= tonumber(claude_port) and editor.status().port ~= tonumber(opencode_port))
  assert(vim.env.CLAUDE_CODE_SSE_PORT == claude_port and vim.env.OPENCODE_EDITOR_SSE_PORT == opencode_port)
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

  until_true("driver did not bind the WS-only managed client", function()
    return vim.uv.fs_stat(root .. "/ws-bound") ~= nil
  end)
  assert(not connection.info().active, "invalid HTTP endpoint must not start SSE")
  assert(vim.tbl_contains(notices, "Managed OpenCode requires a supported local HTTP endpoint."))
  assert(mention(file), "invalid HTTP endpoint must not block sending a mention to the paired TUI")
  until_true("missing composer rejection did not reach Neovim", function()
    return vim.tbl_contains(notices, "OpenCode mention was not inserted: no active composer is available.")
  end)
  publish("ws-only", true)

  local first = assert(vim.env.OPENCODE_TEST_FIRST)
  local second = assert(vim.env.OPENCODE_TEST_SECOND)
  until_true("SSE did not attach to the first managed endpoint", function()
    return attached(first)
  end)
  local idle_status = status.statusline()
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
  publish("watching", true)
  until_true("launch workspace SSE did not dispatch", function()
    return #vim.tbl_filter(function(event)
      return event.type == "session.execution.started" and event.data.sessionID == "ses_inside"
    end, events) == 2
  end)
  publish("scoped", true)
  until_true("in-workspace move did not reach listeners", function()
    return events[#events].type == "session.moved"
  end)
  assert(events[#events].location.directory == project, "in-workspace move must use the new session directory")
  assert(status.statusline() == "󱜙", "an in-workspace move must keep the session busy")
  publish("moved-inside", true)
  until_true("move out of the workspace did not clear the session status", function()
    return status.statusline() == idle_status
  end)
  until_true("driver did not send move barrier", function()
    return vim.tbl_contains(vim.tbl_map(function(event) return event.type end, events), "fixture.barrier")
  end)
  local types = {}
  for _, event in ipairs(events) do
    types[#types + 1] = event.type
    if event.type == "session.execution.started" then
      assert(event.data.sessionID == "ses_inside", "other workspace's locationless session event leaked")
      assert(event.location.directory == project .. "/child", "session directory must reach downstream consumers")
    end
  end
  assert(
    vim.deep_equal(types, {
      "server.connected",
      "session.execution.started",
      "session.execution.started",
      "session.moved",
      "fixture.barrier",
    }),
    vim.inspect(types)
  )
  local function saw(kind, id)
    for _, event in ipairs(events) do
      if event.type == kind and (not id or event.data.sessionID == id) then
        return true
      end
    end
  end

  local first_move = #events + 1
  publish("guarded", true)
  until_true("consecutive moves did not restore active status", function()
    return #events > first_move and status.statusline() == "󱜙"
  end)
  local moving = "ses_held_move"
  for i, directory in ipairs({ project, project .. "/child" }) do
    local event = events[first_move + i - 1]
    assert(event.type == "session.moved" and event.data.sessionID == moving)
    assert(event.location.directory == directory, "each move must publish its historical destination")
  end
  local before_move_release = #events
  assert(release["held-move"])()
  assert(#events == before_move_release, "the old location lookup must not publish the held start")
  publish("classified-move", true)

  until_true("active session remained busy outside scope", function()
    return saw("fixture.left") and status.statusline() == idle_status
  end)
  publish("left-active", true)
  until_true("scope reentry did not restore the already active session", function()
    return status.statusline() == "󱜙"
  end)
  publish("reentered-active", true)

  until_true("second exit did not clear the active state", function()
    return saw("fixture.left-again") and status.statusline() == idle_status
  end)
  holds["/api/__opencode-neovim/active"] = "held-active-move"
  publish("ready-for-held-active", true)
  until_true("interruption did not arrive before the move snapshot", function()
    return saw("session.execution.interrupted", moving)
  end)
  assert(release["held-active-move"])()
  assert(status.statusline() == idle_status, "a held move snapshot must not resurrect a completed session")

  local quickfix = require("opencode.quickfix")
  local resolve_diff
  local diff = { { file = "note", patch = "@@ -1 +1 @@\n-before\n+after" } }
  local newer_diff
  local stale_diff = false
  function Server:get_diff(id)
    assert(id == moving or id == "ses_older_turn")
    if id == "ses_older_turn" then
      stale_diff = true
    end
    return Promise.new(function(resolve)
      newer_diff = resolve
    end)
  end
  vim.cmd.runtime("plugin/quickfix.lua")
  publish("idle-after-move", true)
  until_true("the newer completion did not request quickfix", function()
    return newer_diff ~= nil
  end)
  local previous_list = vim.fn.getqflist({ id = 0 }).id
  newer_diff(diff)
  local newer_list = vim.fn.getqflist({ id = 0 }).id
  assert(newer_list ~= previous_list, "the newer completion must populate quickfix")
  assert(release["held-older-turn"])()
  assert(saw("session.execution.succeeded", "ses_older_turn"), "other listeners must still get the older completion")
  assert(not stale_diff and vim.fn.getqflist({ id = 0 }).id == newer_list, "older completion must not eclipse quickfix")
  newer_diff = nil
  publish("newer-quickfix", true)
  until_true("the next completion did not request quickfix", function()
    return newer_diff ~= nil
  end)
  publish("held-moved-diff", true)
  until_true("driver did not send the move before diff release", function()
    return saw("fixture.diff-moved")
  end)
  newer_diff(diff)
  assert(vim.fn.getqflist({ id = 0 }).id == newer_list, "a diff from the previous location must not populate quickfix")
  vim.api.nvim_clear_autocmds({ group = "OpencodeQuickfix" })
  Server.get_diff = request_diff
  publish("moved-diff-rejected", true)

  until_true("driver did not deliver deletion before the lookups resumed", function()
    return saw("fixture.deleted")
  end)
  local classified, unknown = "ses_delete_classified", "ses_delete_unknown"
  local before_delete_release = #events
  assert(release["held-" .. unknown])()
  assert(#events == before_delete_release, "classification failure must discard both events")
  assert(release["held-" .. classified])()
  local interrupted, deleted = events[before_delete_release + 1], events[before_delete_release + 2]
  assert(interrupted and interrupted.type == "session.execution.interrupted" and interrupted.data.sessionID == classified)
  assert(deleted and deleted.type == "session.deleted" and deleted.data.sessionID == classified)
  assert(deleted.location.directory == project and interrupted.location.directory == project)
  assert(status.statusline() == idle_status, "delete must clear the restored status")
  holds["/api/__opencode-neovim/active"] = "held-settling"
  publish("deletion-checked", true)

  until_true("the move did not fetch its execution snapshot", function()
    return saw("fixture.settling") and release["held-settling"]
  end)
  assert(release["held-settling"])()
  assert(status.statusline() == idle_status, "coordinator cleanup must not make a completed session busy again")
  publish("settling-checked", true)

  vim.api.nvim_set_current_dir(outside)
  until_true("SSE did not switch to the new managed endpoint", function()
    return attached(second)
  end)
  local before_stale = #events
  assert(release["held-stale"])()
  assert(#events == before_stale, "a session lookup from an old stream must not dispatch")
  assert(status.statusline() == idle_status, "a session lookup from an old stream must not set status")
  local before_retry = connection.current()
  publish("ready-to-reattach", true)
  until_true("driver did not set the reattach snapshot", function()
    return vim.uv.fs_stat(root .. "/reattach") ~= nil
  end)
  holds["/api/__opencode-neovim/active"] = "held-reattach-active"
  connection.retry_now()
  until_true("SSE retry did not receive the completion on the new stream", function()
    return attached(second) and connection.current() ~= before_retry and saw("session.execution.interrupted", "ses_completed")
  end)
  assert(release["held-reattach-active"])()
  assert(status.statusline() == "󱜙", "reattach must restore active status without another execution start")
  publish("restored-active", true)
  until_true("snapshot restored a completed or out-of-scope session", function()
    return saw("session.execution.interrupted", "ses_survivor") and status.statusline() == idle_status
  end)
  local before_disposal = connection.current()
  publish("retried", true)
  until_true("global disposal did not reach listeners", function()
    return vim.tbl_contains(vim.tbl_map(function(event) return event.type end, events), "global.disposed")
  end)
  until_true("disposal did not reconnect to the managed endpoint", function()
    return attached(second) and connection.current() ~= before_disposal
  end)
  local after_disposal = connection.current()
  publish("disposed", true)
  until_true("replacement websocket did not bind", function()
    return vim.uv.fs_stat(root .. "/replacement") ~= nil and editor.status().clients == 2
  end)
  assert(connection.current() == after_disposal, "the same endpoint must keep a healthy stream")
  publish("ready-to-exhaust", true)
  until_true("SSE retry budget did not exhaust", function()
    return connection.info().retry_exhausted
  end)
  assert(not connection.current(), "the endpoint must be disconnected after exhausting retries")
  publish("exhausted", true)
  until_true("same endpoint announcement did not recover exhausted SSE", function()
    return attached(second)
  end)
  publish("recovered", true)
  until_true("unverified replacement did not exhaust retries", function()
    return connection.info().retry_exhausted
  end)
  assert(not connection.current(), "unverified replacement must not open SSE")
  publish("capability-exhausted", true)
  until_true("same address did not recover after capability verification", function()
    return attached(second)
  end)
  publish("capability-recovered", true)
  local notices_before_revoke = #notices
  until_true("revoked handoff did not disconnect", function()
    return not connection.info().active
  end)
  assert(not connection.current(), "revocation must close a healthy SSE stream")
  connection.retry_now()
  assert(not connection.info().attempting, "manual retry must not use a revoked endpoint")
  assert(#notices == notices_before_revoke, "reconnect revocation is not an endpoint error")
  publish("revoked", true)
  until_true("verified handoff did not restore the same endpoint", function()
    return attached(second)
  end)
  vim.api.nvim_set_current_dir(project)
  assert(mention(file), "replacement managed client must receive mentions")
  publish("finished", true)
  until_true("driver did not receive the final mention", function()
    return vim.uv.fs_stat(root .. "/accepted") ~= nil
  end)

  function Server:get_diff()
    return Promise.new(function(resolve)
      resolve_diff = resolve
    end)
  end
  local finished = { type = "session.execution.succeeded", data = { sessionID = "ses_turn" } }

  local old_server = assert(connection.current())
  local old_list = vim.fn.getqflist({ id = 0 }).id
  quickfix.on_event(finished)
  local release_old_diff = assert(resolve_diff)

  -- Pair in a different workspace through the same daemon.
  vim.api.nvim_set_current_dir(outside)
  managed.bind({}, {
    launch = managed.begin(outside),
    url = old_server.url,
    authorization = old_server.private_endpoint.authorization,
  })
  until_true("SSE did not attach for the new workspace", function()
    return attached(old_server.url) and connection.current() ~= old_server
  end)

  -- No newer turn has requested a diff; only the pairing change can discard this result.
  release_old_diff(diff)
  assert(vim.fn.getqflist({ id = 0 }).id == old_list, "a turn diff from the old workspace must not populate quickfix")

  resolve_diff = nil
  quickfix.on_event(finished)
  assert(resolve_diff)(diff)
  local list = vim.fn.getqflist({ id = 0, items = 0 })
  assert(list.id ~= old_list and #list.items == 1, "the current workspace turn must populate quickfix")
  assert(vim.api.nvim_buf_get_name(list.items[1].bufnr) == external_file, "the quickfix hunk must use the current workspace")
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd.cquit(1)
end
vim.cmd.quitall()
