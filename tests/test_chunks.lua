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
keys("gg]c")
check("]c goes to the first chunk", at()[1], 2)
press("gs")
s = screen()
check("gs stages only that chunk", staged(), { "-local one = 1", "+local uno = 1" })
check("the file is partly staged", s[1]:find("[~] a.lua", 1, true) ~= nil, true)
check("a staged chunk is dimmed", looks(), { "AddStaged", "Add", "AddStaged", "Add", "Add" })
check("the bar shows it too", { s[3]:find("┆", 1, true) ~= nil, row_of("┃-- added") ~= nil }, { true, true })
keys("]c")
check("]c finds the deletion", text()[at()[1]], "-- line 11")
press("gs")
check("gs stages a deletion", staged(), { "-local one = 1", "+local uno = 1", "--- line 10" })
keys("]c")
press("gs")
s = screen()
check("staging the last chunk completes the file", { git("status", "--porcelain", "a.lua"), row_of("[x] a.lua") ~= nil }, { "M  a.lua\n", true })
press("gs")
keys("[c")
press("gs")
check("gs unstages chunk by chunk", staged(), { "-local one = 1", "+local uno = 1" })
keys("G[c[c[c")
check("[c walks back to a deletion at the end of a file", text()[at()[1]], "third")
press("gs")
check("gs stages it", git("diff", "--cached", "--stat", "b.txt"):find("1 deletion") ~= nil, true)
press("gs")
check("and unstages it", git("diff", "--cached", "b.txt"), "")
check("no stray messages", lua([[return _G.msgs]]), want.msgs)

vim.fn.jobstop(ch)
finish()
