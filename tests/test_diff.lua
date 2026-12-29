dofile(vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)), "helper.lua"))

local diff = require("multibuffer-git.diff")
check("words: one changed", { diff.words("a = foo(1)", "a = bar(1)") }, { { { 4, 7 } }, { { 4, 7 } } })
check("words: nothing shared", { diff.words("abc", "xyz") }, { {}, {} })
check("hunks: pure deletion", diff.hunks({ "a", "b", "c" }, { "a", "c" }), { { old_start = 1, old_count = 1, new_start = 1, new_count = 0 } })
check("hunks: new file", diff.hunks({}, { "a" }), { { old_start = 0, old_count = 0, new_start = 0, new_count = 1 } })

-- move_chunk: every line keeps its own ending
local function L(...) local t = { ... } for i, l in ipairs(t) do t[i] = l .. "\n" end return t end
local head = L("a", "b", "c", "d", "e", "f")
local file = L("A", "b", "c", "e", "f", "g")
local one = diff.move_chunk(head, head, file, 0, 1, true)
check("chunk: stage a changed line", one, L("A", "b", "c", "d", "e", "f"))
local two = diff.move_chunk(head, one, file, 3, 0, true)
check("chunk: stage a deletion", two, L("A", "b", "c", "e", "f"))
check("chunk: unstage it", diff.move_chunk(head, two, file, 3, 0, false), one)
check("chunk: stage an append", diff.move_chunk(head, head, file, 5, 1, true), L("a", "b", "c", "d", "e", "f", "g"))
check("chunk: staging twice does nothing", diff.move_chunk(head, one, file, 0, 1, true), nil)
check("chunk: missing last newline", diff.move_chunk({ "a\n", "b" }, { "a\n", "b" }, { "X\n", "b\n" }, 0, 1, true), { "X\n", "b\n" })

-- Staging every chunk in any order gives the file, and unstaging them all gives HEAD.
math.randomseed(7)
local bad = 0
for _ = 1, 400 do
  local h, f = {}, {}
  for i = 1, 14 do h[i] = "l" .. i .. "\n" end
  for _, l in ipairs(h) do
    local r = math.random(6)
    if r == 1 then f[#f + 1] = "new" .. math.random(9) .. "\n" elseif r == 2 then f[#f + 1] = l f[#f + 1] = "add\n" elseif r > 3 then f[#f + 1] = l end
  end
  local chunks = diff.hunks(h, f, true)
  local index = h
  for _, stage in ipairs({ true, false }) do
    local order = vim.list_slice(chunks)
    for i = #order, 2, -1 do local j = math.random(i) order[i], order[j] = order[j], order[i] end
    for _, c in ipairs(order) do index = diff.move_chunk(h, index, f, c.new_start, c.new_count, stage) or index end
    if not vim.deep_equal(index, stage and f or h) then bad = bad + 1 end
  end
end
check("chunk: 400 random files stage and unstage fully", bad, 0)

finish()
