-- A list of every changed file beside the multibuffer. It follows the cursor, and <CR> jumps to a file.
local api = vim.api
local M = {}

local ns = api.nvim_create_namespace("multibuffer-git.sidebar")
local render = require("multibuffer-git.render")

local WIDTH = 40
local STATUS_HL = { A = "Added", ["?"] = "Added", D = "Removed" }

local function is_open(view)
  local bar = view.sidebar
  return bar ~= nil and api.nvim_win_is_valid(bar.win) and api.nvim_win_get_buf(bar.win) == bar.buf
end

---@class mbgit.Item
---@field path string
---@field status string git's letter, or "?" for untracked
---@field src integer? its buffer
---@field section mbgit.Section? where it is in the multibuffer, nil when it isn't shown there

-- Files in the multibuffer first, in its order, then what it can't show: deleted, binary and hidden files.
---@return mbgit.Item[]
local function items(view)
  local out, seen = {}, {}
  for _, s in ipairs(view.sections) do
    local path = api.nvim_buf_get_name(s.src)
    seen[path] = true
    out[#out + 1] = { path = path, status = view.status[path] or "?", src = s.src, section = s }
  end
  local rest = {}
  for path, status in pairs(view.status) do
    if not seen[path] then
      rest[#rest + 1] = { path = path, status = status }
    end
  end
  table.sort(rest, function(a, b)
    return a.path < b.path
  end)
  return vim.list_extend(out, rest)
end

---Move the sidebar's cursor to the file under the multibuffer's cursor.
function M.follow(qbuf, view)
  if not is_open(view) or api.nvim_get_current_win() == view.sidebar.win then
    return
  end
  local win = vim.fn.bufwinid(qbuf)
  if win == -1 then
    return
  end
  local row = api.nvim_win_get_cursor(win)[1] - 1
  for i, item in ipairs(view.sidebar.items) do
    local s = item.section
    if s and row >= s.first and row <= s.last then
      api.nvim_win_set_cursor(view.sidebar.win, { i, 0 })
      return
    end
  end
end

function M.draw(qbuf, view)
  if not is_open(view) then
    return
  end
  local bar = view.sidebar
  bar.items = items(view)
  local lines, marks, staged = {}, {}, 0
  for i, item in ipairs(bar.items) do
    local name = vim.fs.basename(item.path)
    local folder = vim.fs.dirname(vim.fn.fnamemodify(item.path, ":~:."))
    local box, box_hl = render.checkbox(view, item.path, item.src)
    box = box or "    "
    staged = staged + (box == "[x] " and 1 or 0)
    lines[i] = (" %s%s %s%s"):format(box, item.status, name, folder ~= "." and "  " .. folder .. "/" or "")
    local added, removed = 0, 0
    for _, h in ipairs(item.src and view.files[item.src] and view.files[item.src].hunks or {}) do
      added, removed = added + h.new_count, removed + h.old_count
    end
    local counts = {}
    if added > 0 then
      counts[#counts + 1] = { " +" .. added, "MultibufferGitAdded" }
    end
    if removed > 0 then
      counts[#counts + 1] = { " -" .. removed, "MultibufferGitRemoved" }
    end
    marks[i] = { status = item.status, box_hl = box_hl, name_end = 7 + #name, counts = counts }
  end
  vim.bo[bar.buf].modifiable = true
  api.nvim_buf_set_lines(bar.buf, 0, -1, false, lines)
  vim.bo[bar.buf].modifiable = false
  api.nvim_buf_clear_namespace(bar.buf, ns, 0, -1)
  for i, m in ipairs(marks) do
    api.nvim_buf_set_extmark(bar.buf, ns, i - 1, 1, { end_col = 4, hl_group = m.box_hl })
    api.nvim_buf_set_extmark(bar.buf, ns, i - 1, 5, { end_col = 6, hl_group = STATUS_HL[m.status] or "Changed" })
    api.nvim_buf_set_extmark(bar.buf, ns, i - 1, m.name_end, { end_col = #lines[i], hl_group = "MultibufferGitDir" })
    if #m.counts > 0 then
      api.nvim_buf_set_extmark(bar.buf, ns, i - 1, 0, { virt_text = m.counts, virt_text_pos = "right_align" })
    end
  end
  local ref = view.ref == "" and "index" or view.ref
  vim.wo[bar.win][0].winbar = (" %d changed since %s, %d staged"):format(#lines, (ref:gsub("%%", "%%%%")), staged)
  M.follow(qbuf, view)
end

-- Turn a window that was the sidebar, or was split from it, back into a normal one.
local function normal_window(win)
  api.nvim_win_call(win, function()
    vim.cmd("setlocal winfixbuf< winfixwidth< winbar< number< relativenumber< cursorline< wrap< signcolumn<")
    vim.cmd("setlocal statuscolumn< foldcolumn< fillchars< list< spell< colorcolumn<")
  end)
end

function M.close(view)
  local bar = view.sidebar
  view.sidebar = nil
  if bar and api.nvim_win_is_valid(bar.win) then
    -- If this is the last window, it outlives its buffer.
    normal_window(bar.win)
  end
  if bar and api.nvim_buf_is_valid(bar.buf) then
    pcall(api.nvim_buf_delete, bar.buf, { force = true })
  end
end

-- The window to show the multibuffer or a file in: where the multibuffer is, else any normal window.
local function main_window(qbuf, view)
  local win = vim.fn.bufwinid(qbuf)
  if win ~= -1 then
    return win
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if w ~= view.sidebar.win and api.nvim_win_get_config(w).relative == "" and not vim.wo[w].winfixbuf then
      return w
    end
  end
  vim.cmd("rightbelow vertical new")
  api.nvim_win_set_width(view.sidebar.win, WIDTH)
  normal_window(0)
  return api.nvim_get_current_win()
end

local function jump(qbuf, view, show)
  local item = view.sidebar.items[api.nvim_win_get_cursor(view.sidebar.win)[1]]
  if not item then
    return
  end
  if not item.section and item.status == "D" then
    return vim.notify("multibuffer-git: " .. vim.fs.basename(item.path) .. " was deleted", vim.log.levels.INFO)
  end
  local win = main_window(qbuf, view)
  api.nvim_set_current_win(win)
  if item.section then
    if api.nvim_win_get_buf(win) ~= qbuf then
      api.nvim_win_set_buf(win, qbuf)
    end
    show(item.section)
  else
    vim.cmd.edit(vim.fn.fnameescape(item.path))
  end
end

---Open the sidebar and leave the cursor where it is.
---@param qbuf integer
---@param view mbgit.View
---@param show fun(section: mbgit.Section) puts the cursor on a file in the current window
---@param toggle_stage fun(path: string, src: integer?)
function M.open(qbuf, view, show, toggle_stage)
  if is_open(view) then
    return
  end
  M.close(view)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "multibuffer-git-files"
  local win = api.nvim_open_win(buf, false, { split = "left", win = -1, width = WIDTH, style = "minimal" })
  local wo = vim.wo[win][0]
  wo.cursorline = true
  wo.wrap = false
  wo.winfixwidth = true
  wo.winfixbuf = true
  view.sidebar = { buf = buf, win = win, items = {} }

  local function map(lhs, desc, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "multibuffer-git: " .. desc })
  end
  local function go()
    jump(qbuf, view, show)
  end
  map("<CR>", "go to this file", go)
  map("<2-LeftMouse>", "go to this file", go)
  local function stage()
    local item = view.sidebar.items[api.nvim_win_get_cursor(0)[1]]
    if item then
      toggle_stage(item.path, item.src)
    end
  end
  map("s", "stage or unstage this file", stage)
  map("gs", "stage or unstage this file", stage)
  map("q", "close the file list", function()
    M.close(view)
  end)
  -- `:q` in the last real window should quit, not leave the list alone on screen.
  api.nvim_create_autocmd("QuitPre", {
    group = api.nvim_create_augroup("multibuffer_git_sidebar_" .. qbuf, { clear = true }),
    callback = function()
      if not is_open(view) or api.nvim_get_current_win() == view.sidebar.win then
        return
      end
      for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(view.sidebar.win))) do
        local other = w ~= view.sidebar.win and w ~= api.nvim_get_current_win()
        if other and api.nvim_win_get_config(w).relative == "" then
          return
        end
      end
      M.close(view)
    end,
  })
  M.draw(qbuf, view)
end

function M.toggle(qbuf, view, show, toggle_stage)
  if is_open(view) then
    M.close(view)
  else
    M.open(qbuf, view, show, toggle_stage)
  end
end

return M
