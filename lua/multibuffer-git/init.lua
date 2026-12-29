-- Adds a git diff view to quilt.nvim. quilt has no hooks, so this wraps the few functions it needs, once.
local files = require("multibuffer-git.files")
local git = require("multibuffer-git.git")
local render = require("multibuffer-git.render")
local sidebar = require("multibuffer-git.sidebar")

local api = vim.api
local M = {}

M.config = {
  sidebar = true, -- open the file list with the multibuffer, when the screen has `min_columns`
  min_columns = 100,
  sidebar_key = "gl",
}

---@param opts? table
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
end

---@class mbgit.View
---@field ref string
---@field files table<integer, mbgit.File> source buffer -> its diff
---@field headers table<integer, integer> header buffer -> source buffer
---@field sections mbgit.Section[] as last drawn
---@field collapsed table<integer, true> source buffers folded under their header
---@field cwd string
---@field status table<string, string> path -> git status letter
---@field stages table<string, mbgit.Stage> path -> how much of it is staged
---@field asked integer counts status requests, so a slow old answer can't replace a newer one
---@field sidebar { buf: integer, win: integer, items: mbgit.Item[] }?

---@type table<integer, mbgit.View>
local views = {}
local hooked = false
local new_headers -- for the quilt being opened

local function notify(msg)
  vim.notify("multibuffer-git: " .. msg, vim.log.levels.WARN)
end

local function redraw(qbuf)
  local st = require("quilt.buffer").get(qbuf)
  if st then
    require("quilt.decor").render(qbuf, st.model:spans())
  end
end

local function load_status(qbuf)
  local view = views[qbuf]
  if not view then
    return
  end
  view.asked = view.asked + 1
  local asked = view.asked
  git.status(view.cwd, view.ref, function(status)
    git.stages(view.cwd, function(stages)
      if views[qbuf] == view and view.asked == asked then
        view.status, view.stages = status, stages
        redraw(qbuf)
      end
    end)
  end)
end

local function load_bases(qbuf)
  local view = views[qbuf]
  local st = require("quilt.buffer").get(qbuf)
  if not view or not st then
    return
  end
  load_status(qbuf)
  local found = {}
  local seen, left, failed = {}, 0, nil
  for _, s in ipairs(st.model:spans()) do
    if not seen[s.src] and not view.headers[s.src] then
      seen[s.src] = true
      left = left + 1
    end
  end
  for src in pairs(seen) do
    git.base(api.nvim_buf_get_name(src), view.ref, function(lines, err)
      left = left - 1
      failed = failed or err
      if lines then
        if api.nvim_buf_is_valid(src) and vim.bo[src].fileformat == "dos" then
          for i, l in ipairs(lines) do
            lines[i] = l:gsub("\r$", "")
          end
        end
        found[src] = { base = lines }
      end
      if left == 0 and views[qbuf] == view then
        view.files = found
        files.setup_window(qbuf, view)
        redraw(qbuf)
        local win = vim.fn.bufwinid(qbuf)
        if win ~= -1 and api.nvim_win_get_cursor(win)[1] == 1 then
          require("quilt.decor").show_top(win)
        end
        if failed then
          notify(failed)
        end
      end
    end)
  end
end

-- Staged files become unstaged, and anything else becomes fully staged.
local function toggle_stage(qbuf, path, src)
  require("quilt.buffer").flush(qbuf)
  local view = views[qbuf]
  local stage = view.stages[path]
  local name = vim.fs.basename(path)
  if not stage then
    return notify(name .. " has no uncommitted changes to stage")
  elseif stage == "conflict" then
    return notify(name .. " has merge conflicts; resolve them and stage it outside the multibuffer")
  elseif src and vim.bo[src].modified then
    return notify(name .. " has unsaved changes; save with :w first")
  end
  git.set_staged(path, stage ~= "staged", function(err)
    if err then
      notify(err)
    end
    if view.ref == "" then
      load_bases(qbuf) -- compared with the index, which just changed
    else
      load_status(qbuf)
    end
  end)
end

local function hook()
  if hooked then
    return
  end
  hooked = true
  local decor, buffer = require("quilt.decor"), require("quilt.buffer")

  local quilt_render = decor.render
  function decor.render(qbuf, spans)
    quilt_render(qbuf, spans)
    local view = views[qbuf]
    if view and api.nvim_buf_is_valid(qbuf) then
      view.sections = files.sections(view, spans)
      files.sync_folds(qbuf, view)
      render.draw(qbuf, spans, view)
      sidebar.draw(qbuf, view)
    end
  end

  local quilt_open = buffer.open
  function buffer.open(ranges, opts)
    if not (opts and opts.title and opts.title:find("^git ")) then
      return quilt_open(ranges, opts)
    end
    ranges, new_headers = files.add_headers(ranges)
    local qbuf = quilt_open(ranges, opts)
    new_headers = nil
    local view = views[qbuf]
    if view then
      files.set_keys(qbuf, views[qbuf], function()
        redraw(qbuf)
      end, function(path, src)
        toggle_stage(qbuf, path, src)
      end)
      files.fix_refill(buffer.get(qbuf).model)
      local function show(section)
        view.collapsed[section.src] = nil
        files.setup_window(qbuf, view)
        api.nvim_win_set_cursor(0, { section.first + 1, 0 })
        redraw(qbuf)
        vim.cmd("normal! zt")
      end
      local function stage(path, src)
        toggle_stage(qbuf, path, src)
      end
      if M.config.sidebar_key then
        vim.keymap.set("n", M.config.sidebar_key, function()
          sidebar.toggle(qbuf, view, show, stage)
        end, { buffer = qbuf, desc = "multibuffer-git: file list" })
      end
      for _, other in pairs(views) do
        sidebar.close(other)
      end
      if M.config.sidebar and vim.o.columns >= M.config.min_columns then
        sidebar.open(qbuf, view, show, stage)
      end
    end
    return qbuf
  end

  -- Relative numbers count buffer lines, not deleted ones, so `5j` lands where the 5 is.
  local quilt_sc = decor.sc
  function decor.sc(lnum, virtnum)
    local text = quilt_sc(lnum, virtnum)
    local win = vim.g.statusline_winid
    if lnum or not win or not api.nvim_win_is_valid(win) or not views[api.nvim_win_get_buf(win)] then
      return text
    end
    if vim.v.virtnum ~= 0 then
      return text
    end
    local relative = vim.wo[win].relativenumber and vim.v.relnum ~= 0
    for _, s in ipairs(views[api.nvim_win_get_buf(win)].sections) do
      if s.header and s.first == vim.v.lnum - 1 and not relative then
        return (text:gsub("%d+ $", function(number)
          return (" "):rep(#number)
        end))
      end
    end
    if not relative then
      return text
    end
    return (text:gsub("(%s*%d+) $", function(number)
      return ("%" .. #number .. "d "):format(vim.v.relnum)
    end))
  end

  -- `git diff` leaves untracked files out. Add them unless the diff is between two commits.
  local sources = require("quilt.sources")
  local quilt_git = sources.git
  function sources.git(ref, opts, cb)
    quilt_git(ref, opts, function(hits, err)
      if not hits or (ref and ref:find("..", 1, true)) then
        return cb(hits, err)
      end
      git.untracked((opts and opts.cwd) or vim.fn.getcwd(), function(extra, note)
        if note then
          notify(note)
        end
        cb(vim.list_extend(hits, extra))
      end)
    end)
  end

  -- `:Quilt refresh` also rereads the old versions, so the view is right after a commit.
  local quilt_resync = buffer.resync
  function buffer.resync(qbuf)
    quilt_resync(qbuf)
    load_bases(qbuf)
  end
end

---Show git changes in a quilt opened by `:Quilt git [ref]`. Other quilts are left alone.
---@param qbuf integer
function M.attach(qbuf)
  local ref = api.nvim_buf_get_name(qbuf):match("^quilt://%d+/git (.*)$")
  if not ref or views[qbuf] then
    return
  end
  hook()
  render.setup_highlights()
  local headers = new_headers or {}
  views[qbuf] = { ref = ref, files = {}, headers = headers, sections = {}, collapsed = {} }
  views[qbuf].cwd, views[qbuf].status = vim.fn.getcwd(), {}
  views[qbuf].stages, views[qbuf].asked = {}, 0
  -- Saving, or using git elsewhere, changes what is staged.
  local group = api.nvim_create_augroup("multibuffer_git_" .. qbuf, { clear = true })
  api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(ev)
      if views[qbuf] and views[qbuf].files[ev.buf] then
        load_status(qbuf)
      end
    end,
  })
  api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      load_status(qbuf)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = qbuf,
    once = true,
    callback = function()
      local view = views[qbuf]
      views[qbuf] = nil
      pcall(api.nvim_del_augroup_by_id, group)
      vim.schedule(function()
        sidebar.close(view)
      end)
      render.forget(qbuf)
      vim.schedule(function()
        for buf in pairs(headers) do
          pcall(api.nvim_buf_delete, buf, { force = true })
        end
      end)
    end,
  })
  api.nvim_create_autocmd("BufWinEnter", {
    buffer = qbuf,
    callback = function()
      -- After quilt's own BufWinEnter.
      vim.schedule(function()
        if api.nvim_buf_is_valid(qbuf) and views[qbuf] then
          files.setup_window(qbuf, views[qbuf])
        end
      end)
    end,
  })
  api.nvim_create_autocmd("CursorMoved", {
    buffer = qbuf,
    callback = function()
      if files.sync_folds(qbuf, views[qbuf]) then
        redraw(qbuf)
      end
      sidebar.follow(qbuf, views[qbuf])
    end,
  })
  load_bases(qbuf)
end

---Open every change since `ref` in one editable buffer.
---@param ref string? defaults to HEAD
function M.open(ref)
  if vim.fn.exists(":Quilt") ~= 2 then
    return notify("needs quilt.nvim (https://github.com/rashedInt32/quilt.nvim)")
  end
  hook()
  if vim.bo.filetype == "multibuffer-git-files" then
    vim.cmd("wincmd p")
  end
  require("quilt").command({ "git", (ref and ref ~= "") and ref or "HEAD" })
end

return M
