-- AstroCore provides a central place to modify mappings, vim options, autocommands, and more!
-- Configuration documentation can be found with `:h astrocore`
-- NOTE: We highly recommend setting up the Lua Language Server (`:LspInstall lua_ls`)
--       as this provides autocomplete and documentation while editing

local function clipboard_provider()
  if vim.fn.has "wsl" ~= 1 or vim.env.SSH_CONNECTION then return "osc52" end
  if vim.fn.executable "win32yank.exe" == 1 then return "win32yank" end

  local powershell = "/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
  if vim.fn.executable(powershell) == 0 then return false end

  local copy = require("vim.ui.clipboard.osc52").copy "+"
  local function paste()
    local result = vim.system({
      powershell,
      "-NoLogo",
      "-NoProfile",
      "-NonInteractive",
      "-Command",
      "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); [Console]::Write([string](Get-Clipboard -Raw -ErrorAction Stop))",
    }, { text = true, timeout = 1500 }):wait()
    if result.code ~= 0 then
      vim.notify("Windows clipboard read failed", vim.log.levels.WARN)
      return 0
    end
    return vim.split(result.stdout, "\n", { plain = true })
  end

  return { name = "WSL clipboard", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
end

---@type LazySpec
return {
  "AstroNvim/astrocore",
  ---@type AstroCoreOpts
  opts = {
    -- Configure core features of AstroNvim
    features = {
      large_buf = { size = 1024 * 256, lines = 10000 }, -- set global limits for large files for disabling features like treesitter
      autopairs = true, -- enable autopairs at start
      cmp = true, -- enable completion at start
      diagnostics = { virtual_text = true, virtual_lines = false }, -- diagnostic settings on startup
      highlighturl = true, -- highlight URLs at start
      notifications = true, -- enable notifications at start
    },
    -- Diagnostics configuration (for vim.diagnostics.config({...})) when diagnostics are on
    diagnostics = {
      virtual_text = true,
      underline = true,
    },
    -- vim options can be configured here
    options = {
      opt = { -- vim.opt.<key>
        relativenumber = true, -- sets vim.opt.relativenumber
        number = true, -- sets vim.opt.number
        signcolumn = "yes", -- sets vim.opt.signcolumn
        spell = false, -- sets vim.opt.spell
        wrap = true, -- sets vim.opt.wrap
        showbreak = "↪ ",
        -- set Treesitter based folding
        foldexpr = "v:lua.vim.treesitter.foldexpr()",
        foldmethod = "expr",
        -- linebreak soft wrap at words
        linebreak = true,
        -- show whitespace characters
        list = true,
        -- enable mouse, sometimes it's just more comfortable
        mouse = "a",
        -- some additional metals config
        completeopt = { "menuone", "noinsert", "noselect" },
        shortmess = vim.opt.shortmess:append "W",
        cmdheight = 1,
        -- AstroNvim sets this; it hijacks the terminal title and herdr never
        -- restores it, so agent panes end up labelled with a stale nvim buffer
        title = false,
        messagesopt = "wait:0,history:1",
      },
      g = {
        clipboard = clipboard_provider(),
        loaded_node_provider = 0,
        loaded_perl_provider = 0,
        loaded_python3_provider = 0,
        loaded_ruby_provider = 0,
      },
    },
    autocmds = {
      autosave_format = {
        {
          event = "User",
          pattern = { "AutoSaveWritePre", "AutoSaveWritePost" },
          callback = function(args)
            vim.b[args.data.saved_buffer].auto_save_writing = args.match == "AutoSaveWritePre" or nil
          end,
        },
      },
      markdown_spell = {
        {
          event = { "FileType" },
          desc = "Enable spell checking for markdown files",
          pattern = { "markdown", "md" },
          callback = function()
            vim.opt_local.spell = true
            vim.opt_local.spelllang = "en_us,ru"
          end,
        },
      },
    },
    -- Mappings can be configured through AstroCore as well.
    -- NOTE: keycodes follow the casing in the vimdocs. For example, `<Leader>` must be capitalized
    mappings = {
      -- first key is the mode
      n = {
        -- second key is the lefthand side of the map

        -- tables with just a `desc` key will be registered with which-key if it's installed
        -- this is useful for naming menus
        -- ["<Leader>b"] = { desc = "Buffers" },

        -- setting a mapping to false will disable it
        -- ["<C-S>"] = false,
        ["<C-N>"] = {
          function() require("astrocore.buffer").nav(vim.v.count1) end,
          desc = "Next buffer",
        },
        ["<C-P>"] = {
          function() require("astrocore.buffer").nav(-vim.v.count1) end,
          desc = "Previous buffer",
        },
        ["<C-I>"] = {
          function() vim.lsp.buf.format { async = true } end,
          desc = "Format",
        },
        ["<Leader>lo"] = {
          function() require("snacks.picker").lsp_implementations() end,
          desc = "Show implementations",
        },
        ["<C-O>"] = {
          function() require("snacks.picker").lsp_implementations() end,
          desc = "Show implementations",
        },
        ["<Leader>lq"] = {
          function() vim.lsp.buf.hover() end,
          desc = "Hover information",
        },
        ["<C-Q>"] = {
          function() vim.lsp.buf.hover() end,
          desc = "Hover information",
        },
        ["<Leader>s"] = {
          function() vim.lsp.buf.signature_help() end,
          desc = "Signature help",
        },
        ["<C-S>"] = {
          function() vim.lsp.buf.definition() end,
          desc = "Jump to definition",
        },
        ["<Leader>lj"] = {
          function() vim.lsp.buf.definition() end,
          desc = "Jump to definition",
        },
        ["<Leader>lG"] = false,
        ["<Leader>ls"] = {
          function() require("snacks.picker").lsp_workspace_symbols() end,
          desc = "Search workspace symbols",
        },
        ["<Leader>ff"] = {
          function() require("snacks.picker").git_files() end,
          desc = "Find all git files",
        },
        -- Disable 'Find all files'
        ["<Leader>fF"] = false,
        -- Disable 'Find words in all files'
        ["<Leader>fW"] = false,
        ["<Leader>go"] = { function() require("gitblame").copy_commit_url_to_clipboard() end, desc = "Copy blame URL" },
        -- Disabling terminal completely
        ["<Leader>tf"] = false,
        ["<Leader>tn"] = false,
        ["<Leader>tv"] = false,
        ["<Leader>tp"] = false,
        ["<Leader>th"] = false,
        ["<Leader>fw"] = {
          function() require("snacks.picker").grep() end,
          desc = "Find words in all git files",
        },
        Q = {
          "<cmd>q<cr>",
          desc = ":q",
        },
      },
      -- stackoverflow.com/a/10757148
      i = {
        ["<C-C>"] = "<ESC>",
      },
    },
  },
}
