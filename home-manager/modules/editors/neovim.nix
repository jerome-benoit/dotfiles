{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.modules.editors.neovim;

  opencode = config.modules.development.opencode;
  opencodeBridgeDirectory = "${config.home.profileDirectory}/share/opencode-neovim";
  opencodeBridgePackage = pkgs.writeTextDir "share/opencode-neovim/tui.js" (
    builtins.readFile ./opencode-neovim/tui.js
  );

  theme = config.modules.themes.current;
  nvimAiPluginOpencode = pkgs.vimUtils.buildVimPlugin {
    pname = "opencode-nvim";
    version = config.modules.core.lib.mkUnstableVersion inputs.opencode-nvim;
    src = inputs.opencode-nvim;
    patches = [ ../../../patches/opencode-nvim-managed-routing.patch ];
    meta = with lib; {
      homepage = "https://github.com/NickvanDyke/opencode.nvim";
      description = "OpenCode integration for Neovim";
      license = licenses.mit;
      maintainers = [ ];
    };
  };

  nvimThemePlugins = {
    tokyonight = pkgs.vimPlugins.tokyonight-nvim;
    catppuccin = pkgs.vimPlugins.catppuccin-nvim;
  };

  nvimBasePlugins = [
    # UI & Theme
    pkgs.vimPlugins.snacks-nvim
    nvimThemePlugins.${theme.family}
    pkgs.vimPlugins.lualine-nvim
    pkgs.vimPlugins.nvim-web-devicons

    # File Management
    pkgs.vimPlugins.neo-tree-nvim
    pkgs.vimPlugins.nui-nvim
    pkgs.vimPlugins.oil-nvim

    # Editor Essentials
    pkgs.vimPlugins.nvim-surround
    pkgs.vimPlugins.nvim-autopairs
    pkgs.vimPlugins.comment-nvim
    pkgs.vimPlugins.nvim-ts-context-commentstring
    pkgs.vimPlugins.which-key-nvim
    pkgs.vimPlugins.gitsigns-nvim

    # Treesitter
    pkgs.vimPlugins.nvim-treesitter.withAllGrammars
    pkgs.vimPlugins.nvim-treesitter-textobjects

    # Fuzzy Finder
    pkgs.vimPlugins.telescope-nvim
    pkgs.vimPlugins.telescope-fzf-native-nvim
    pkgs.vimPlugins.plenary-nvim

    # Formatting
    pkgs.vimPlugins.conform-nvim

    # LSP & Completion
    pkgs.vimPlugins.nvim-lspconfig
    pkgs.vimPlugins.blink-cmp
    pkgs.vimPlugins.friendly-snippets
    pkgs.vimPlugins.lazydev-nvim
  ];

  nvimAiPlugins = [ nvimAiPluginOpencode ];

  nvimThemeSetup = {
    tokyonight = ''
      require("tokyonight").setup({
        style = "${theme.style}", transparent = true, terminal_colors = true,
        styles = { comments = { italic = true }, keywords = { italic = true }, functions = {}, variables = {}, sidebars = "dark", floats = "dark" },
        cache = true,
      })
    '';
    catppuccin = ''
      require("catppuccin").setup({
        flavour = "${theme.style}", transparent_background = true, term_colors = true,
        styles = { comments = { "italic" }, keywords = { "italic" }, functions = {}, variables = {} },
        integrations = {
          gitsigns = true, neotree = true, treesitter = true, which_key = true,
          telescope = { enabled = true }, snacks = true, blink_cmp = true,
        },
      })
    '';
  };

  nvimPlugins = nvimBasePlugins ++ lib.optionals cfg.plugins.opencode.enable nvimAiPlugins;

  nvimSnacksPickerOpencodeConfig = lib.optionalString cfg.plugins.opencode.enable (
    lib.concatStringsSep "\n" [
      "    actions = {"
      "      ---@param picker snacks.Picker"
      "      opencode_mention = function(picker)"
      "        local mention = require(\"opencode\").mention"
      "        local item_path = require(\"snacks.picker.util\").path"
      "        for _, item in ipairs(picker:selected({ fallback = true })) do"
      "          local path = item_path(item)"
      "          if path then"
      "            local first = item.pos and item.pos[1]"
      "            if first and first > 0 then"
      "              local last = item.end_pos and item.end_pos[1]"
      "              mention(path, first, last and last > 0 and last or first)"
      "            else"
      "              mention(path)"
      "            end"
      "          end"
      "        end"
      "      end,"
      "    },"
      "    win = {"
      "      input = {"
      "        keys = {"
      "          [\"<a-a>\"] = { \"opencode_mention\", mode = { \"n\", \"i\" } },"
      "        },"
      "      },"
      "    },"
    ]
    + "\n"
  );

  nvimBaseLuaConfig = ''
    -- Global Options
    vim.o.termguicolors = true
    vim.o.number, vim.o.relativenumber = true, true
    vim.o.cursorline, vim.o.scrolloff = true, 5
    vim.o.expandtab, vim.o.shiftwidth, vim.o.tabstop = true, 2, 2
    vim.o.smartindent, vim.o.ignorecase, vim.o.smartcase = true, true, true
    vim.o.clipboard, vim.o.updatetime, vim.o.timeoutlen = 'unnamedplus', 250, 300
    vim.o.signcolumn, vim.o.autoread, vim.o.undofile = 'yes', true, true
    vim.o.mouse, vim.o.splitright, vim.o.splitbelow = 'a', true, true

    -- UI & Theme
    require('nvim-web-devicons').setup({ default = true })
    require("snacks").setup({
      bigfile = { enabled = true }, dashboard = { enabled = true }, indent = { enabled = true },
      input = { enabled = true }, notifier = { enabled = true }, picker = {
        enabled = true,
  ''
  + nvimSnacksPickerOpencodeConfig
  + ''
      },
      quickfile = { enabled = true }, scroll = { enabled = true }, statuscolumn = { enabled = true },
      terminal = { enabled = true }, words = { enabled = true },
    })
    ${nvimThemeSetup.${theme.family}}
    vim.cmd.colorscheme "${theme.neovimName}"

    -- File Management
    require("neo-tree").setup({
      close_if_last_window = true, window = { position = "left", width = 30 },
      filesystem = { follow_current_file = { enabled = true }, hijack_netrw_behavior = "open_default", use_libuv_file_watcher = true },
    })
    vim.api.nvim_create_autocmd("VimEnter", {
      group = vim.api.nvim_create_augroup("NeotreeAuto", { clear = true }),
      callback = function() if vim.fn.argc() == 0 then vim.cmd("Neotree toggle filesystem reveal left") end end,
    })
    vim.keymap.set("n", "<leader>e", "<CMD>Neotree toggle<CR>", { desc = "File explorer: Toggle", silent = true })
    require("oil").setup({ default_file_explorer = false, watch_for_changes = true, view_options = { show_hidden = true } })
    vim.keymap.set("n", "<leader>-", "<CMD>Oil<CR>", { desc = "File explorer: Parent directory", silent = true })

    -- Editor Essentials
    require('gitsigns').setup({ watch_gitdir = { interval = 1000, follow_files = true } })
    require('ts_context_commentstring').setup({ enable_autocmd = false })
    require('Comment').setup({ pre_hook = require('ts_context_commentstring.integrations.comment_nvim').create_pre_hook() })
    require("which-key").setup({ preset = "modern" })
    require("nvim-surround").setup()
    require("nvim-autopairs").setup()

    -- Treesitter
    require('nvim-treesitter').setup({})
    vim.api.nvim_create_autocmd("FileType", {
      group = vim.api.nvim_create_augroup("TreesitterFeatures", { clear = true }),
      callback = function(args)
        if pcall(vim.treesitter.start, args.buf) then
          vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
        end
      end,
    })
    dofile(${builtins.toJSON ./treesitter-selection.lua}).setup()

    -- Treesitter Textobjects
    require('nvim-treesitter-textobjects').setup({
      select = {
        lookahead = true,
        selection_modes = {
          ['@parameter.outer'] = 'v',
          ['@function.outer'] = 'V',
          ['@class.outer'] = '<c-v>',
        },
        include_surrounding_whitespace = true,
      },
      move = { set_jumps = true },
    })

    for key, capture in pairs({
      ["af"] = "@function.outer",
      ["if"] = "@function.inner",
      ["ac"] = "@class.outer",
      ["ic"] = "@class.inner",
      ["aa"] = "@parameter.outer",
      ["ia"] = "@parameter.inner",
      ["ab"] = "@block.outer",
      ["ib"] = "@block.inner",
      ["ai"] = "@conditional.outer",
      ["ii"] = "@conditional.inner",
      ["al"] = "@loop.outer",
      ["il"] = "@loop.inner",
      ["a/"] = "@comment.outer",
      ["i/"] = "@comment.inner",
      ["ak"] = "@call.outer",
      ["ik"] = "@call.inner",
    }) do
      vim.keymap.set({ "x", "o" }, key, function()
        require("nvim-treesitter-textobjects.select").select_textobject(capture, "textobjects")
      end)
    end

    for method, mappings in pairs({
      goto_next_start = {
        ["]f"] = "@function.outer",
        ["]c"] = "@class.outer",
        ["]a"] = "@parameter.inner",
        ["]i"] = "@conditional.outer",
        ["]l"] = "@loop.outer",
        ["]/"] = "@comment.outer",
      },
      goto_next_end = {
        ["]F"] = "@function.outer",
        ["]C"] = "@class.outer",
        ["]A"] = "@parameter.inner",
        ["]I"] = "@conditional.outer",
        ["]L"] = "@loop.outer",
      },
      goto_previous_start = {
        ["[f"] = "@function.outer",
        ["[c"] = "@class.outer",
        ["[a"] = "@parameter.inner",
        ["[i"] = "@conditional.outer",
        ["[l"] = "@loop.outer",
        ["[/"] = "@comment.outer",
      },
      goto_previous_end = {
        ["[F"] = "@function.outer",
        ["[C"] = "@class.outer",
        ["[A"] = "@parameter.inner",
        ["[I"] = "@conditional.outer",
        ["[L"] = "@loop.outer",
      },
    }) do
      for key, capture in pairs(mappings) do
        vim.keymap.set({ "n", "x", "o" }, key, function()
          require("nvim-treesitter-textobjects.move")[method](capture, "textobjects")
        end)
      end
    end

    for key, method in pairs({
      ["<leader>sn"] = "swap_next",
      ["<leader>sp"] = "swap_previous",
    }) do
      vim.keymap.set("n", key, function()
        require("nvim-treesitter-textobjects.swap")[method]("@parameter.inner")
      end)
    end

    -- Telescope
    require('telescope').setup({})
    require('telescope').load_extension('fzf')
    local tb = require('telescope.builtin')
    vim.keymap.set('n', '<leader>ff', tb.find_files, { desc = "Find: Files", silent = true })
    vim.keymap.set('n', '<leader>fg', tb.live_grep, { desc = "Find: Text (grep)", silent = true })
    vim.keymap.set('n', '<leader>fb', tb.buffers, { desc = "Find: Buffers", silent = true })
    vim.keymap.set('n', '<leader>fh', tb.help_tags, { desc = "Find: Help tags", silent = true })
    vim.keymap.set('n', '<leader>fr', tb.oldfiles, { desc = "Find: Recent files", silent = true })
    vim.keymap.set('n', '<leader>/', tb.current_buffer_fuzzy_find, { desc = "Find: In buffer", silent = true })

    -- Formatting
    require("conform").setup({
      formatters_by_ft = {
        lua = { "stylua" },
        python = { "ruff_format", "ruff_fix" },
        javascript = { "prettier" },
        typescript = { "prettier" },
        javascriptreact = { "prettier" },
        typescriptreact = { "prettier" },
        nix = { "nixfmt" },
        markdown = { "prettier" },
        json = { "prettier" },
        yaml = { "prettier" },
      },
      format_on_save = {
        lsp_format = "fallback",
        timeout_ms = 500,
      },
    })

    -- LSP & Completion
    require("lazydev").setup()
    require('blink.cmp').setup({
      completion = {
        menu = {
          border = 'rounded',
          scrollbar = true,
        },
        documentation = {
          window = {
            border = 'rounded',
          },
          auto_show_delay_ms = 200,
        },
      },
      sources = {
        default = { 'lsp', 'path', 'snippets', 'buffer', 'lazydev' },
        providers = {
          lazydev = {
            name = "LazyDev",
            module = "lazydev.integrations.blink",
            score_offset = 100,
          },
        },
      },
    })
    local lsp_capabilities = require('blink.cmp').get_lsp_capabilities()

    -- LSP keymaps
    local lsp_on_attach = function(client, bufnr)
      local function lsp_opts(desc)
        return { desc = desc, buffer = bufnr, silent = true }
      end
      vim.keymap.set('n', 'gd', vim.lsp.buf.definition, lsp_opts("LSP: Definition"))
      vim.keymap.set('n', 'gD', vim.lsp.buf.declaration, lsp_opts("LSP: Declaration"))
      vim.keymap.set('n', 'gi', vim.lsp.buf.implementation, lsp_opts("LSP: Implementation"))
      vim.keymap.set('n', 'gt', vim.lsp.buf.type_definition, lsp_opts("LSP: Type definition"))
      vim.keymap.set('n', 'gr', vim.lsp.buf.references, lsp_opts("LSP: References"))
      vim.keymap.set('n', 'K', vim.lsp.buf.hover, lsp_opts("LSP: Hover"))
      vim.keymap.set('n', '<leader>rn', vim.lsp.buf.rename, lsp_opts("LSP: Rename"))
      vim.keymap.set({ 'n', 'v' }, '<leader>ca', vim.lsp.buf.code_action, lsp_opts("LSP: Code action"))
      vim.keymap.set('n', '<leader>d', vim.diagnostic.open_float, lsp_opts("LSP: Show diagnostic"))
      vim.keymap.set('n', '[d', vim.diagnostic.goto_prev, lsp_opts("LSP: Previous diagnostic"))
      vim.keymap.set('n', ']d', vim.diagnostic.goto_next, lsp_opts("LSP: Next diagnostic"))
    end

    -- LSP diagnostics
    vim.diagnostic.config({
      signs = {
        text = {
          [vim.diagnostic.severity.ERROR] = " ",
          [vim.diagnostic.severity.WARN]  = " ",
          [vim.diagnostic.severity.HINT]  = "󰠠 ",
          [vim.diagnostic.severity.INFO]  = " ",
        },
      },
      virtual_text = {
        prefix = "●",
        spacing = 4,
      },
      float = {
        border = "rounded",
        source = "always",
        header = "",
        prefix = "",
      },
    })

    -- LSP servers (Neovim 0.11+ API)
    vim.lsp.config('*', {
      capabilities = lsp_capabilities,
      on_attach = lsp_on_attach,
    })

    vim.lsp.enable({ 'bashls', 'pyright', 'ts_ls', 'gopls', 'rust_analyzer', 'nixd', 'lua_ls' })
  '';

  nvimOpencodeConfig = lib.optionalString cfg.plugins.opencode.enable ''
    -- OpenCode AI Integration
    vim.g.opencode_neovim_managed = true
    local managed = require("opencode.managed")

    -- Use the pinned CLI for this terminal even if the ordinary CLI is overridden.
    local opencode_cmd = { ${
      if opencode.neovimPackage == null then
        "nil"
      else
        builtins.toJSON (lib.getExe opencode.neovimPackage)
    } }
    local function opencode_prepare_plugin()
      local root = vim.env.OPENCODE_CONFIG_DIR
      if not root or root == "" then
        local xdg = vim.env.XDG_CONFIG_HOME
        root = (xdg and xdg ~= "" and xdg or vim.uv.os_homedir() .. "/.config") .. "/opencode"
      end
      local directory = root .. "/plugins"
      local target = ${builtins.toJSON opencodeBridgeDirectory}
      local link = directory .. "/neovim-terminal-managed"
      vim.fn.mkdir(directory, "p")
      local ok, err = vim.uv.fs_symlink(target, link)
      if not ok and vim.uv.fs_readlink(link) ~= target then
        error("Cannot register OpenCode Neovim plugin at " .. link .. ": " .. tostring(err))
      end
    end

    local opencode_actions = {
      { "osl", "session.list", "Session: List" },
      { "osn", "session.new", "Session: New" },
      { "osi", "session.interrupt", "Session: Interrupt" },
      { "osc", "session.compact", "Session: Compact" },
      { "osu", "session.undo", "Session: Undo" },
      { "osr", "session.redo", "Session: Redo" },
      { "onj", "session.half.page.down", "Nav: Scroll down" },
      { "onk", "session.half.page.up", "Nav: Scroll up" },
      { "onJ", "session.page.down", "Nav: Page down" },
      { "onK", "session.page.up", "Nav: Page up" },
      { "ong", "session.first", "Nav: First message" },
      { "onG", "session.last", "Nav: Last message" },
      { "ops", "prompt.submit", "Prompt: Submit" },
      { "opc", "prompt.clear", "Prompt: Clear" },
      { "oc", "agent.cycle", "Cycle agent" },
    }
    local opencode_commands = vim.json.encode(vim.tbl_map(function(action) return action[2] end, opencode_actions))
    -- Keep one terminal per editor. Snacks keys terminals by cwd, count and env.
    local opencode_terminal
    local function opencode_get_terminal()
      if opencode_terminal and opencode_terminal:buf_valid() then
        local channel = vim.bo[opencode_terminal.buf].channel
        if channel > 0 and vim.fn.jobwait({ channel }, 0)[1] == -1 then
          return opencode_terminal, channel
        end
      end
    end

    local opencode_toggle = function()
      local terminal = opencode_get_terminal()
      if terminal then
        if not managed.owns(vim.fn.getcwd()) then
          vim.notify("Managed OpenCode is still open in its launch workspace. Return there to use it.", vim.log.levels.ERROR)
          return
        end
        terminal:toggle()
        return
      end
      if opencode_terminal and opencode_terminal:buf_valid() then
        opencode_terminal:close()
      end
      opencode_terminal = nil

      local editor = require("opencode.editor")
      local ok, started = pcall(editor.start)
      if not ok or not started or not editor.lock_path then
        local reason = ok and (editor.last_error or "editor lock unavailable") or tostring(started)
        vim.notify("Cannot start managed OpenCode: " .. reason, vim.log.levels.ERROR)
        return
      end

      opencode_prepare_plugin()
      local cwd = vim.fn.getcwd()
      local launch = managed.begin(cwd)
      local opened, window = pcall(require("snacks.terminal").open, opencode_cmd, {
        cwd = cwd,
        env = {
          NVIM_OPENCODE_COMMANDS = opencode_commands,
          NVIM_OPENCODE_MANAGED_LAUNCH = launch,
          OPENCODE_EDITOR_LOCK_PATH = editor.lock_path,
          OPENCODE_EDITOR_LOCK_PID = tostring(vim.fn.getpid()),
        },
        win = {
          position = "right",
          enter = false,
        },
      })
      if not opened then
        managed.reset()
        vim.notify("Cannot open the managed OpenCode terminal", vim.log.levels.ERROR)
        return
      end
      opencode_terminal = window
    end

    vim.keymap.set("n", "<leader>ot", opencode_toggle, { desc = "OpenCode: Toggle terminal", silent = true })
    vim.keymap.set("t", "<C-.>", opencode_toggle, { desc = "OpenCode: Toggle terminal", silent = true })
    vim.keymap.set({ "n", "x" }, "go", function() return require("opencode").operator() end, { expr = true, desc = "OpenCode: Add range to prompt" })
    vim.keymap.set("n", "goo", function() return require("opencode").operator() .. "_" end, { expr = true, desc = "OpenCode: Add line to prompt" })

    -- Route actions to this terminal's selected session and draft.
    for index, action in ipairs(opencode_actions) do
      vim.keymap.set("n", "<leader>" .. action[1], function()
        local terminal, channel = opencode_get_terminal()
        if not terminal then
          vim.notify("Open OpenCode with <leader>ot first", vim.log.levels.ERROR)
          return
        end
        if not managed.allows_command() then
          vim.notify("OpenCode action is outside the managed terminal's launch workspace", vim.log.levels.ERROR)
          return
        end
        if not vim.b[terminal.buf].opencode_ready then
          vim.notify("OpenCode terminal is not ready", vim.log.levels.ERROR)
          return
        end
        terminal:show()
        local ok, sent = pcall(vim.fn.chansend, channel, string.format("\027]777;opencode-neovim-command;%d\007", index))
        if not ok or sent == 0 then
          vim.notify("OpenCode action failed: " .. tostring(sent), vim.log.levels.ERROR)
        elseif action[2] == "session.list" then
          terminal:focus()
          vim.cmd.startinsert()
        end
      end, { desc = "OpenCode " .. action[3], silent = true })
    end

    local wk = require("which-key")
    wk.add({
      { "<leader>o", group = "OpenCode" },
      { "<leader>os", group = "Session" },
      { "<leader>on", group = "Navigation" },
      { "<leader>op", group = "Prompt" },
    })

    local opencode_events_group = vim.api.nvim_create_augroup("OpencodeEvents", { clear = true })
    vim.api.nvim_create_autocmd("TermClose", {
      group = opencode_events_group,
      callback = function(args)
        if opencode_terminal and args.buf == opencode_terminal.buf then
          managed.reset()
        end
      end,
    })
    vim.api.nvim_create_autocmd("TermRequest", {
      group = opencode_events_group,
      callback = function(args)
        local state = args.data.sequence:match("^\027%]777;opencode%-neovim%-(%a+)")
        if state then
          vim.b[args.buf].opencode_ready = state == "ready"
        end
      end,
    })
    vim.api.nvim_create_autocmd("User", {
      group = opencode_events_group,
      pattern = "OpencodeEvent:*",
      callback = function(args)
        local opencode_event = args.data.event
        local data = opencode_event.data or {}
        if opencode_event.type == "session.execution.succeeded" or opencode_event.type == "session.execution.interrupted" then
          vim.notify("OpenCode ready", vim.log.levels.INFO)
        elseif opencode_event.type == "session.execution.failed" then
          vim.notify("OpenCode error: " .. vim.inspect(data.error), vim.log.levels.ERROR)
        end
      end,
    })
  '';

  nvimLualineConfig = ''
    require('lualine').setup({
      options = {
        theme = '${theme.family}',
        icons_enabled = true,
        component_separators = { left = "", right = ""},
        section_separators = { left = "", right = ""},
      },
      sections = {
        lualine_a = { 'mode' },
        lualine_b = { 'branch', 'diff', 'diagnostics' },
        lualine_c = {
          {
            'filename',
            path = 1,
            symbols = {
              modified = '[+]',
              readonly = '[-]',
              unnamed = '[No Name]',
            }
          }
        },
        lualine_x = { 'encoding', 'fileformat', 'filetype' },
        lualine_y = { 'progress' },
        lualine_z = { 'location'${lib.optionalString cfg.plugins.opencode.enable ", { require('opencode').statusline }"} }
      },
      inactive_sections = {
        lualine_c = { 'filename' },
        lualine_x = { 'location' },
      },
    })
  '';

  nvimLuaConfig = nvimBaseLuaConfig + nvimOpencodeConfig + nvimLualineConfig;
in
{
  options.modules.editors.neovim = {
    enable = lib.mkEnableOption "Neovim configuration";
    plugins = {
      opencode.enable = lib.mkEnableOption "opencode.nvim integration";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = nvimThemePlugins ? ${theme.family};
        message = "neovim: theme family '${theme.family}' not found. Available: ${builtins.concatStringsSep ", " (builtins.attrNames nvimThemePlugins)}";
      }
      {
        assertion = cfg.plugins.opencode.enable -> opencode.enable;
        message = "neovim: opencode module must be enabled (set modules.development.opencode.enable = true)";
      }
      {
        assertion = cfg.plugins.opencode.enable -> opencode.neovimPackage != null;
        message = "neovim: the pinned OpenCode package required for managed editor pairing is unavailable";
      }
    ];

    home.packages = lib.optional cfg.plugins.opencode.enable opencodeBridgePackage;

    programs.neovim = {
      enable = true;
      viAlias = false;
      vimAlias = false;
      withNodeJs = true;
      withPython3 = true;

      plugins = nvimPlugins;

      extraPackages = [
        # LSP Servers
        pkgs.bash-language-server
        pkgs.pyright
        pkgs.typescript-language-server
        pkgs.gopls
        pkgs.rust-analyzer
        pkgs.nixd
        pkgs.lua-language-server

        # Formatters
        pkgs.stylua
        pkgs.prettier
        pkgs.nixfmt
        pkgs.ruff

        # Tools
        pkgs.tree-sitter
      ]
      ++ lib.optionals cfg.plugins.opencode.enable (
        # The plugin uses curl for HTTP requests and SSE events.
        [ pkgs.curl ] ++ lib.optional (opencode.opencodePackage != null) opencode.opencodePackage
      );

      initLua = nvimLuaConfig;
    };
  };
}
