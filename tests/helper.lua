-- Shared by every test file: checks, a throwaway repo, and a child nvim driven with real keys.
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
function _G.finish()
  vim.fn.delete(dir, "rf")
  print(failed == 0 and "all passed" or failed .. " failed")
  os.exit(failed == 0 and 0 or 1)
end
_G.check = check

---Start a child nvim on a fresh repo with changes, open the multibuffer, and publish the helpers below.
function _G.open_view()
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
      if (m[4].line_hl_group or ""):find("MultibufferGitAdd", 1, true) then add[#add + 1] = text end
      if m[4].hl_group then word[#word + 1] = text:sub(m[3] + 1, m[4].end_col) end
    end
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true, type = "virt_lines" })) do
      for _, l in ipairs(m[4].virt_lines or {}) do local s = "" for _, c in ipairs(l) do s = s .. c[1] end
        if vim.inspect(l):find("MultibufferGitDelete", 1, true) then del[#del + 1] = vim.trim(s) end end
    end return { add = add, del = del, word = word, msgs = _G.msgs }]])
end
lua([[vim.cmd("MultibufferGit")]])
vim.wait(1000)
local want = { add = { "local uno = 1", "-- added", "new", "loose", "file" }, del = { "local one = 1", "-- line 10", "last" }, word = { "uno" }, msgs = { "multibuffer-git: 1 binary or large untracked files not shown" } }
local function row_of(text) for i, l in ipairs(_G.s) do if l:find(text, 1, true) then return i end end end
local function at() return lua([[return { vim.fn.line("."), vim.fn.foldclosed("."), vim.fn.foldclosedend(".") }]]) end
local function text() return lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]]) end
local function disk(name) return vim.fn.readfile(dir .. "/" .. name) end


_G.ch, _G.dir, _G.lua, _G.keys, _G.screen, _G.state, _G.row_of = ch, dir, lua, keys, screen, state, row_of
_G.at, _G.text, _G.disk, _G.want = at, text, disk, want
_G.s, _G.before = screen(), text()
end
