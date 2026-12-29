-- Reads the old version of files from git.
local M = {}

local MAX_JOBS = 16
local running, waiting = 0, {}

local function pump()
  while running < MAX_JOBS and #waiting > 0 do
    running = running + 1
    table.remove(waiting, 1)()
  end
end

---Lines of `path` at `ref`, or in the index when `ref` is "". A file git doesn't have there gives {}.
---@param path string absolute
---@param ref string
---@param cb fun(lines: string[]?, err: string?)
function M.base(path, ref, cb)
  local spec = ref .. ":./" .. vim.fs.basename(path)
  waiting[#waiting + 1] = function()
    local done = vim.schedule_wrap(function(res)
      running = running - 1
      pump()
      if res.code == 0 then
        local lines = vim.split(res.stdout, "\n", { plain = true })
        if lines[#lines] == "" then
          lines[#lines] = nil
        end
        return cb(lines)
      end
      local err = vim.trim(res.stderr or "")
      if err:find("exists on disk, but not in", 1, true) or err:find("does not exist", 1, true) then
        return cb({})
      end
      cb(nil, err)
    end)
    -- --filters applies checkout conversions (line endings), so the text compares with the file on disk.
    local ok, err = pcall(vim.system, { "git", "cat-file", "--filters", spec }, {
      cwd = vim.fs.dirname(path),
      env = { LC_ALL = "C" },
    }, done)
    if not ok then
      done({ code = -1, stderr = tostring(err) })
    end
  end
  pump()
end

---Status letter of every tracked file changed since `ref` ("" for the index), by absolute path.
---@param cwd string
---@param ref string
---@param cb fun(status: table<string, string>)
function M.status(cwd, ref, cb)
  vim.system({ "git", "rev-parse", "--show-toplevel" }, { cwd = cwd }, vim.schedule_wrap(function(top)
    if top.code ~= 0 then
      return cb({})
    end
    local root = top.stdout:gsub("\n$", "")
    local cmd = { "git", "diff", "--name-status", "--no-renames", "--no-ext-diff", "-z" }
    if ref ~= "" then
      cmd[#cmd + 1] = ref
    end
    cmd[#cmd + 1] = "--"
    vim.system(cmd, { cwd = root }, vim.schedule_wrap(function(res)
      local out = {}
      local parts = vim.split(res.code == 0 and res.stdout or "", "\0", { plain = true, trimempty = true })
      for i = 1, #parts - 1, 2 do
        out[vim.fs.joinpath(root, parts[i + 1])] = parts[i]
      end
      cb(out)
    end))
  end))
end

local MAX_UNTRACKED = 50
local MAX_BYTES = 512 * 1024

-- Line count of a text file, or nil when it is binary, too big, or not a file.
local function text_lines(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" or stat.size > MAX_BYTES then
    return nil
  end
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  if text:find("\0", 1, true) then
    return nil
  end
  local _, n = text:gsub("\n", "")
  return math.max(n + ((text ~= "" and text:sub(-1) ~= "\n") and 1 or 0), 1)
end

---Untracked, unignored text files of the repo that holds `cwd`, as quilt hits covering each whole file.
---@param cwd string
---@param cb fun(hits: quilt.Hit[], note: string?)
function M.untracked(cwd, cb)
  local function run(args, dir, next_step)
    vim.system(args, { cwd = dir }, vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        return cb({}, "could not list untracked files: " .. vim.trim(res.stderr or ""))
      end
      next_step(res.stdout)
    end))
  end
  run({ "git", "rev-parse", "--show-toplevel" }, cwd, function(top)
    local root = top:gsub("\n$", "")
    run({ "git", "ls-files", "--others", "--exclude-standard", "-z" }, root, function(out)
      local names = vim.split(out, "\0", { plain = true, trimempty = true })
      if #names > MAX_UNTRACKED then
        return cb({}, ("%d untracked files not shown (limit %d)"):format(#names, MAX_UNTRACKED))
      end
      local hits, skipped = {}, 0
      for _, name in ipairs(names) do
        local path = vim.fs.joinpath(root, name)
        local n = text_lines(path)
        if n then
          hits[#hits + 1] = { path = path, row = 0, end_row = n }
        else
          skipped = skipped + 1
        end
      end
      cb(hits, skipped > 0 and ("%d binary or large untracked files not shown"):format(skipped) or nil)
    end)
  end)
end

return M
