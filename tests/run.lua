-- Run every test file at the same time:  nvim --headless -u NONE -i NONE -l tests/run.lua
-- One file: nvim --headless -u NONE -i NONE -l tests/test_edit.lua   (QUILT=path/to/quilt.nvim to override)
local here = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2)))
local jobs = {}
for _, file in ipairs(vim.fn.glob(here .. "/test_*.lua", true, true)) do
  local cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-l", file }
  jobs[#jobs + 1] = { name = vim.fs.basename(file), job = vim.system(cmd, { text = true }) }
end
local bad = 0
for _, j in ipairs(jobs) do
  local res = j.job:wait(60000)
  bad = bad + (res.code == 0 and 0 or 1)
  print("== " .. j.name .. "\n" .. vim.trim((res.stdout or "") .. (res.stderr or "")))
end
print(bad == 0 and "\nALL PASSED" or ("\n%d test file(s) FAILED"):format(bad))
os.exit(bad == 0 and 0 or 1)
