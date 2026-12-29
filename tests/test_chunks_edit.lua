dofile(vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)), "helper.lua"))
open_view()

local function git(...)
  return vim.system({ "git", ... }, { cwd = dir, text = true }):wait().stdout
end
local function staged() -- changed lines in the index
  local out = {}
  for l in git("diff", "--cached", "-U0", "a.lua", "b.txt"):gmatch("[^\n]+") do
    if l:find("^[+-][^+-]") or l:find("^%-%-%- line") or l:find("^%+%-%- ") then out[#out + 1] = l end
  end
  return out
end
local function press(k) keys(k) vim.wait(700) end
local function looks() -- staged look of each added row
  return lua([[local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace("multibuffer-git"), 0, -1, { details = true })) do
      if m[4].line_hl_group then out[#out + 1] = m[4].line_hl_group:gsub("MultibufferGit", "") end end return out]])
end
local original = disk("a.lua")
keys("2G")
press("gs")

keys("4G")
press("gs")
check("a line without a change says so", lua([[return table.remove(_G.msgs)]]), "multibuffer-git: no change on this line; ]c goes to the next one")
keys("2GAx<Esc>")
check("editing a staged chunk makes it unstaged", looks()[1], "Add")
press("gs")
check("unsaved text isn't staged", lua([[return table.remove(_G.msgs)]]), "multibuffer-git: a.lua has unsaved changes; save with :w first")
press(":w<CR>")
press("gs")
check("after :w, gs stages the new text", staged(), { "-local one = 1", "+local uno = 1x" })
original[1] = "local uno = 1x"
check("staging never touched the file", disk("a.lua"), original)
keys("Gk")
press("gs")
check("a new file is staged whole", git("status", "--porcelain", "sub/d.txt"), "A  sub/d.txt\n")
git("-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "y")
lua([[vim.cmd("doautocmd FocusGained")]])
vim.wait(1000)
check("after a commit elsewhere, committed chunks lose their color", state().add, { "-- added" })
check("no stray messages", lua([[return _G.msgs]]), want.msgs)

vim.fn.jobstop(ch)
finish()
