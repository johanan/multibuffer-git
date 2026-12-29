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

---@alias mbgit.Stage "staged"|"partial"|"unstaged"|"conflict"

---How much of each uncommitted file is staged, by absolute path.
---@param cwd string
---@param cb fun(stages: table<string, mbgit.Stage>, versions: table<string, string>) versions change whenever HEAD's
---or the index's copy of the file does
function M.stages(cwd, cb)
  vim.system({ "git", "rev-parse", "--show-toplevel" }, { cwd = cwd }, vim.schedule_wrap(function(top)
    if top.code ~= 0 then
      return cb({}, {})
    end
    local root = top.stdout:gsub("\n$", "")
    local cmd = { "git", "--no-optional-locks", "status", "--porcelain=v2", "-z", "--no-renames", "-uall" }
    vim.system(cmd, { cwd = root }, vim.schedule_wrap(function(res)
      local out, versions = {}, {}
      for _, entry in ipairs(vim.split(res.code == 0 and res.stdout or "", "\0", { plain = true, trimempty = true })) do
        local kind = entry:sub(1, 1)
        if kind == "?" then
          out[vim.fs.joinpath(root, entry:sub(3))] = "unstaged"
        elseif kind == "u" then
          -- u XY sub m1 m2 m3 mW h1 h2 h3 path
          out[vim.fs.joinpath(root, entry:match("^" .. ("%S+ "):rep(10) .. "(.*)$"))] = "conflict"
        elseif kind == "1" then
          -- 1 XY sub mH mI mW hH hI path
          local x, y = entry:sub(3, 3), entry:sub(4, 4)
          local hashes, name = entry:match("^" .. ("%S+ "):rep(6) .. "(%S+ %S+) (.*)$")
          versions[vim.fs.joinpath(root, name)] = hashes
          out[vim.fs.joinpath(root, name)] = x == "." and "unstaged"
            or y == "." and "staged"
            or "partial"
        end
      end
      cb(out, versions)
    end))
  end))
end

local index_busy, index_jobs = false, {}

local function next_index_job()
  if not index_busy and #index_jobs > 0 then
    index_busy = true
    table.remove(index_jobs, 1)()
  end
end

---Stage or unstage a whole file. One at a time, because git locks the index.
---@param path string absolute
---@param stage boolean
---@param cb fun(err: string?)
function M.set_staged(path, stage, cb)
  index_jobs[#index_jobs + 1] = function()
    local cmd = { "git", "--literal-pathspecs" }
    vim.list_extend(cmd, stage and { "add", "-A", "--", path } or { "reset", "-q", "--", path })
    -- The folder of a deleted file may be gone too.
    local dir = vim.fs.dirname(path)
    while not vim.uv.fs_stat(dir) do
      dir = vim.fs.dirname(dir)
    end
    vim.system(cmd, { cwd = dir }, vim.schedule_wrap(function(res)
      index_busy = false
      next_index_job()
      cb(res.code ~= 0 and vim.trim(res.stderr or "git failed") or nil)
    end))
  end
  next_index_job()
end

-- Text as a list of lines that keep their line endings, so mixed endings and a missing last newline survive.
local function raw_lines(text)
  local out = {}
  for line in text:gmatch("[^\n]*\n?") do
    if line ~= "" then
      out[#out + 1] = line
    end
  end
  return out
end

---Stage or unstage one chunk of a tracked, saved file. Only the index changes.
---@param path string absolute
---@param start integer 0-based first row of the chunk in the file
---@param count integer
---@param stage boolean
---@param cb fun(err: string?)
function M.set_chunk_staged(path, start, count, stage, cb)
  index_jobs[#index_jobs + 1] = function()
    local co
    local function run(cmd, cwd, stdin)
      vim.system(cmd, { cwd = cwd, stdin = stdin }, vim.schedule_wrap(function(res)
        coroutine.resume(co, res)
      end))
      local res = coroutine.yield()
      if res.code ~= 0 then
        error(vim.trim(res.stderr or "git failed"), 0)
      end
      return res.stdout
    end
    local function work()
      local dir = vim.fs.dirname(path)
      local root = run({ "git", "rev-parse", "--show-toplevel" }, dir):gsub("\n$", "")
      local entry = run({ "git", "--literal-pathspecs", "ls-files", "-s", "-z", "--full-name", "--", path }, dir)
      local mode, sha, conflict, name = entry:match("^(%d+) (%x+) (%d)\t([^%z]+)")
      if not mode or conflict ~= "0" or mode:sub(1, 3) ~= "100" then
        error("this file can only be staged whole, from its file name", 0)
      end
      local index = run({ "git", "cat-file", "--filters", ":" .. name }, root)
      local function store(text)
        return (run({ "git", "hash-object", "-w", "--stdin", "--path", name }, root, text):gsub("%s+$", ""))
      end
      -- Filters such as line-ending conversion must give back the same file, or lines outside the chunk change too.
      if store(index) ~= sha then
        error("git converts this file in a way that doesn't round-trip; stage it whole, from its file name", 0)
      end
      local head = run({ "git", "cat-file", "--filters", "HEAD:" .. name }, root)
      local f = assert(io.open(path, "rb"))
      local file = f:read("*a")
      f:close()
      local new = require("multibuffer-git.diff").move_chunk(
        raw_lines(head), raw_lines(index), raw_lines(file), start, count, stage
      )
      if new then
        local blob = store(table.concat(new))
        run({ "git", "update-index", "--cacheinfo", mode .. "," .. blob .. "," .. name }, root)
      end
    end
    co = coroutine.create(function()
      local ok, err = pcall(work)
      index_busy = false
      next_index_job()
      cb(not ok and tostring(err) or nil)
    end)
    coroutine.resume(co)
  end
  next_index_job()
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
