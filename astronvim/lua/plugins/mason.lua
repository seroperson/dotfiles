-- Customize Mason

---@type LazySpec
return {
  -- use mason-tool-installer for automatically installing Mason packages
  {
    "WhoIsSethDaniel/mason-tool-installer.nvim",
    -- overrides `require("mason-tool-installer").setup(...)`
    opts = {
      start_delay = 1000,
      debounce_hours = 24,
      -- Make sure to use the names found in `:Mason`
      ensure_installed = {
        "marksman",
        "prettier",
      },
    },
  },
}
