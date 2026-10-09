-- Overriding it to disable some keymaps
return {
  "lewis6991/gitsigns.nvim",
  opts = function(_, opts)
    local upstream_on_attach = opts.on_attach
    opts.on_attach = function(bufnr)
      upstream_on_attach(bufnr)
      for _, lhs in ipairs { "<Leader>gl", "<Leader>gR", "<Leader>gS", "<Leader>gd" } do
        -- upstream may drop one of these in a later release
        pcall(vim.keymap.del, "n", lhs, { buffer = bufnr })
      end
      vim.keymap.set(
        "n",
        "<Leader>gL",
        function() require("gitsigns").blame_line { full = true } end,
        { buffer = bufnr, desc = "View Git Blame window" }
      )
    end
  end,
}
