-- Draws git changes in quilt.nvim's `:Quilt git [ref]` buffers.
if vim.g.loaded_multibuffer_git then
  return
end
vim.g.loaded_multibuffer_git = true

vim.api.nvim_create_user_command("MultibufferGit", function(o)
  require("multibuffer-git").open(o.args)
end, { nargs = "?", desc = "Edit all changes since a git ref (default HEAD) in one buffer" })

local group = vim.api.nvim_create_augroup("multibuffer_git", { clear = true })
vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = "quilt",
  callback = function(ev)
    require("multibuffer-git").attach(ev.buf)
  end,
})
vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function()
    require("multibuffer-git.render").setup_highlights()
  end,
})
