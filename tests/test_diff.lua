dofile(vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)), "helper.lua"))

local diff = require("multibuffer-git.diff")
check("words: one changed", { diff.words("a = foo(1)", "a = bar(1)") }, { { { 4, 7 } }, { { 4, 7 } } })
check("words: nothing shared", { diff.words("abc", "xyz") }, { {}, {} })
check("hunks: pure deletion", diff.hunks({ "a", "b", "c" }, { "a", "c" }), { { old_start = 1, old_count = 1, new_start = 1, new_count = 0 } })
check("hunks: new file", diff.hunks({}, { "a" }), { { old_start = 0, old_count = 0, new_start = 0, new_count = 1 } })

finish()
