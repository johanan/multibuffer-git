-- nvim --headless -u NONE -i NONE -l tests/run.lua     (QUILT=path/to/quilt.nvim to override)
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local quilt = vim.env.QUILT or vim.fn.stdpath("data") .. "/site/pack/core/opt/quilt.nvim"
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local failed = 0
local function check(name, got, want)
  local ok = vim.deep_equal(got, want)
  failed = failed + (ok and 0 or 1)
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n  got  " .. vim.inspect(got) .. "\n  want " .. vim.inspect(want)))
end
local function sh(...)
  local r = vim.system({ ... }, { cwd = dir }):wait()
  assert(r.code == 0, r.stderr)
end

vim.opt.rtp:prepend(root)
local diff = require("multibuffer-git.diff")
check("words: one changed", { diff.words("a = foo(1)", "a = bar(1)") }, { { { 4, 7 } }, { { 4, 7 } } })
check("words: nothing shared", { diff.words("abc", "xyz") }, { {}, {} })
check("hunks: pure deletion", diff.hunks({ "a", "b", "c" }, { "a", "c" }), { { old_start = 1, old_count = 1, new_start = 1, new_count = 0 } })
check("hunks: new file", diff.hunks({}, { "a" }), { { old_start = 0, old_count = 0, new_start = 0, new_count = 1 } })

local a = { "local one = 1", "local two = 2" }
for i = 3, 20 do a[i] = "-- line " .. i end
local b = { "first", "second", "third", "last" }
vim.fn.writefile(a, dir .. "/a.lua")
vim.fn.writefile(b, dir .. "/b.txt")
vim.fn.writefile({ "gone" }, dir .. "/gone.txt")
sh("git", "init", "-q")
sh("git", "add", ".")
sh("git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "x")
a[1] = "local uno = 1"
table.remove(a, 10)
table.insert(a, 11, "-- added")
vim.fn.writefile(a, dir .. "/a.lua")
b[4] = nil
vim.fn.writefile(b, dir .. "/b.txt")
vim.fn.writefile({ "new" }, dir .. "/c.txt")
sh("git", "add", "c.txt")
vim.fn.delete(dir .. "/gone.txt")
vim.fn.mkdir(dir .. "/sub")
vim.fn.writefile({ "loose", "file" }, dir .. "/sub/d.txt")
vim.fn.writefile({ "x\ny" }, dir .. "/bin.dat", "b")

local ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true, cwd = dir })
vim.rpcrequest(ch, "nvim_ui_attach", 70, 40, { rgb = true })
local function lua(code, ...) return vim.rpcrequest(ch, "nvim_exec_lua", code, { ... }) end
local function keys(k) vim.rpcrequest(ch, "nvim_input", k) vim.wait(250) end
lua([[local q, r = ... vim.o.termguicolors = true vim.o.relativenumber = true vim.o.hidden = true
  vim.opt.rtp:prepend(q) vim.opt.rtp:prepend(r)
  vim.cmd("runtime plugin/quilt.lua | runtime plugin/multibuffer-git.lua | filetype on")
  _G.msgs = {} vim.notify = function(m) table.insert(_G.msgs, m) end]], quilt, root)
local function screen()
  return lua([[vim.cmd("redraw") local out = {}
    for r = 1, vim.o.lines - 2 do local s = {} for c = 1, 40 do s[c] = vim.fn.screenstring(r, c) end
      out[r] = (table.concat(s):gsub("%s+$", "")) end return out]])
end
local function state()
  return lua([[local ns = vim.api.nvim_create_namespace("multibuffer-git") local add, del, word = {}, {}, {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
      local text = vim.api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]
      if m[4].line_hl_group then add[#add + 1] = text end
      if m[4].hl_group then word[#word + 1] = text:sub(m[3] + 1, m[4].end_col) end
    end
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true, type = "virt_lines" })) do
      for _, l in ipairs(m[4].virt_lines or {}) do local s = "" for _, c in ipairs(l) do s = s .. c[1] end
        if vim.inspect(l):find("MultibufferGitDelete", 1, true) then del[#del + 1] = vim.trim(s) end end
    end return { add = add, del = del, word = word, msgs = _G.msgs }]])
end
lua([[vim.cmd("MultibufferGit")]])
vim.wait(1000)
print(table.concat(screen(), "\n"))
local want = { add = { "local uno = 1", "-- added", "new", "loose", "file" }, del = { "local one = 1", "-- line 10", "last" }, word = { "uno" }, msgs = { "multibuffer-git: 1 binary or large untracked files not shown" } }
check("view on open", state(), want)
local s = screen()
local function row_of(text) for i, l in ipairs(s) do if l:find(text, 1, true) then return i end end end
check("header, then deleted, then added", { row_of("▾ a.lua  +2  -2") + 1, row_of("▾ a.lua  +2  -2") + 2 }, { row_of("local one"), row_of("local uno") })
check("deleted last line is below the row before it", row_of("third") + 1, row_of("last"))
check("one header per file, divider between excerpts", { select(2, table.concat(s, "\n"):gsub("a%.lua", "")), s[row_of("-- line 4") + 1]:find("─", 1, true) ~= nil }, { 1, true })
check("header shows the folder", row_of("d.txt  sub/  +2") ~= nil, true)
keys("4G")
s = screen()
check("relative numbers skip deleted lines", { s[row_of("-- line 3")]:match("%d+"), s[row_of("-- line 11")]:match("%d+") }, { "3", "5" })

local function at() return lua([[return { vim.fn.line("."), vim.fn.foldclosed("."), vim.fn.foldclosedend(".") }]]) end
local function text() return lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]) end
local function disk(name) return vim.fn.readfile(dir .. "/" .. name) end
local before = text()

keys("gg]]")
check("]] goes to the next file's header", at(), { 14, -1, -1 })
keys("jj[[")
check("[[ goes to this file's header", at()[1], 14)
keys("[[")
check("[[ again goes to the previous file", at()[1], 1)
keys("jjjza")
s = screen()
check("za collapses the file from inside it", { at(), row_of("▸ a.lua  +2  -2") ~= nil, row_of("local uno"), row_of("local one") }, { { 1, 1, 13 }, true, nil, nil })
keys("ddccxx<Esc>oxx<Esc>JP")
check("editing keys do nothing on a collapsed file", text(), before)
keys("j")
check("j steps over a collapsed file", at()[1], 14)
keys("jAx<Esc>")
check("edits elsewhere keep it collapsed", lua([[return vim.fn.foldclosedend(1)]]), 13)
keys("u")
lua([[vim.cmd("Quilt refresh")]])
vim.wait(500)
check("refresh keeps it collapsed", lua([[return vim.fn.foldclosedend(1)]]), 13)
keys("ggza")
s = screen()
check("za opens it again", { at()[2], row_of("local one") ~= nil }, { -1, true })
keys("ggza/line 9<CR>")
s = screen()
check("a search opens a collapsed file", { lua([[return vim.fn.foldclosed(1)]]), row_of("▾ a.lua") ~= nil, at()[1] }, { -1, true, 8 })
keys("zM")
s = screen()
check("zM leaves one row per file", { row_of("a.lua"), row_of("b.txt"), row_of("c.txt"), row_of("d.txt") }, { 1, 2, 3, 4 })
keys("zR")
check("zR opens all", lua([[return vim.fn.foldclosed(1)]]), -1)
keys("ggdd")
keys("ix<Esc>")
check("editing keys do nothing on an open header", text(), before)

keys("2GAx<Esc>")
check("typing marks the line at once", state().add[1], "local uno = 1x")
keys("u")
check("undo clears it", state(), want)
keys("13Goz<Esc>")
check("o on a file's last row stays in that file", lua([[return vim.fn.getbufline("a.lua", 15)]])[1], "z")
keys("u")
keys("3GdG")
check("dG across files empties them", { #text(), lua([[return vim.fn.getbufline("b.txt", 1, "$")]]) }, { 2, { "" } })
keys("u")
check("undo brings back text and headers", { text(), state() }, { before, want })
keys("13GJ")
s = screen()
check("J into a header adds nothing to the file", { lua([[return vim.fn.getbufline("a.lua", 14)]])[1], row_of("b.txt") ~= nil }, { "-- line 14", true })
keys("u")
keys(":%s/^/x/<CR>gg")
s = screen()
check(":%s edits every file and leaves titles alone", { text()[2], s[1]:find("▾ a.lua", 1, true) ~= nil }, { "xlocal uno = 1", true })
keys("u")
check("one undo restores every file", { disk("b.txt"), text() }, { lua([[return vim.fn.getbufline("b.txt", 1, "$")]]), before })

keys("3GAz<Esc>:w<CR>")
check(":w saves the source", { disk("a.lua")[2], lua([[return vim.bo.modified]]) }, { "local two = 2z", false })
local function bar()
  return lua([[for _, w in ipairs(vim.api.nvim_list_wins()) do local b = vim.api.nvim_win_get_buf(w)
    if vim.bo[b].filetype == "multibuffer-git-files" then
      return { vim.api.nvim_buf_get_lines(b, 0, -1, false), vim.api.nvim_win_get_cursor(w)[1], vim.wo[w].winbar } end end return false]])
end
check("no file list on a narrow screen", bar(), false)
keys("gggl")
check("gl lists every change", bar(), { { " M a.lua", " M b.txt", " A c.txt", " ? d.txt  sub/", " D gone.txt" }, 1, " 5 changed since HEAD" })
keys("15G")
check("the list follows the cursor", bar()[2], 2)
keys("zM<C-w>h3G<CR>")
check("<CR> in the list goes to the file and opens it", { lua([[return vim.bo.filetype]]), at() }, { "quilt", { 18, -1, -1 } })
keys("zR<C-w>h5G<CR>")
check("a deleted file only says so", lua([[return table.remove(_G.msgs)]]), "multibuffer-git: gone.txt was deleted")
keys("q")
check("q closes the list", { bar(), lua([[return vim.bo.filetype]]) }, { false, "quilt" })
keys("14G<CR>")
check("<CR> on a header opens the file", lua([[return vim.fn.expand("%:t")]]), "b.txt")
keys("<C-o>")
check("<C-o> comes back", { lua([[return vim.bo.filetype]]), at()[1] }, { "quilt", 14 })
keys("zd")
s = screen()
check("zd on a header hides the file only", { row_of("b.txt"), disk("b.txt") }, { nil, { "first", "second", "third" } })
check("no stray messages", lua([[return _G.msgs]]), want.msgs)
keys("gl")
lua([[vim.cmd("bwipeout!")]])
vim.wait(200)
check("closing the multibuffer closes the list", bar(), false)
check("closing removes the header buffers", lua([[local n = 0 for _, b in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_get_name(b):find("^multibuffer%-git://") then n = n + 1 end end return n]]), 0)
vim.rpcrequest(ch, "nvim_ui_try_resize", 140, 40)
lua([[vim.cmd("MultibufferGit")]])
vim.wait(1000)
check("a wide screen opens the list by itself", { bar()[3], lua([[return vim.bo.filetype]]) }, { " 5 changed since HEAD", "quilt" })
print(table.concat(lua([[vim.cmd("redraw") local out = {}
  for r = 1, 24 do local t = {} for c = 1, 90 do t[c] = vim.fn.screenstring(r, c) end out[r] = (table.concat(t):gsub("%s+$", "")) end return out]]), "\n"))
lua([[vim.cmd("MultibufferGit")]])
vim.wait(800)
check("opening again keeps one list", lua([[return #vim.api.nvim_list_wins()]]), 2)
pcall(lua, [[vim.schedule(function() vim.cmd("quit") end)]])
check(":q in the last window quits", vim.fn.jobwait({ ch }, 1500)[1], 0)
vim.fn.jobstop(ch)
vim.fn.delete(dir, "rf")
print(failed == 0 and "all passed" or failed .. " failed")
os.exit(failed == 0 and 0 or 1)
