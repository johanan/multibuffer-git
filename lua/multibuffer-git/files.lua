-- File headers as real rows, folding a file under its header, and the keys that work on them.
-- A header row is an excerpt of its own one-line scratch buffer. The line is empty and the title is drawn over
-- it, so joining or yanking across a header never puts the title into code.
local api = vim.api
local M = {}

local counter = 0

local function notify(msg)
  vim.notify("multibuffer-git: " .. msg, vim.log.levels.WARN)
end

local function make_header(src)
  counter = counter + 1
  local buf = api.nvim_create_buf(false, false)
  api.nvim_buf_set_name(buf, ("multibuffer-git://%d/%s"):format(counter, vim.fs.basename(api.nvim_buf_get_name(src))))
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  -- quilt writes every buffer it changed, and that includes headers.
  api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if api.nvim_buf_line_count(buf) > 1 then
        notify("text next to a file header belongs to no file and was not saved; move it into an excerpt")
      else
        vim.bo[buf].modified = false
      end
    end,
  })
  return buf
end

---Put a header range before each file's ranges.
---@param ranges quilt.Range[]
---@return quilt.Range[] ranges, table<integer, integer> headers header buffer -> source buffer
function M.add_headers(ranges)
  local out, headers, seen = {}, {}, {}
  for _, r in ipairs(ranges) do
    if not seen[r.src] then
      seen[r.src] = true
      local buf = make_header(r.src)
      headers[buf] = r.src
      out[#out + 1] = { src = buf, start = 0, count = 1 }
    end
    out[#out + 1] = r
  end
  return out, headers
end

---@class mbgit.Section rows of one file in the quilt, 0-based and inclusive
---@field src integer
---@field first integer
---@field last integer
---@field header boolean whether `first` is a header row

---@param view mbgit.View
---@param spans quilt.Span[]
---@return mbgit.Section[]
function M.sections(view, spans)
  local out, cur = {}, nil
  for _, s in ipairs(spans) do
    if s.count > 0 then
      local src = view.headers[s.src] or s.src
      if not cur or cur.src ~= src then
        cur = { src = src, first = s.q_start, header = view.headers[s.src] ~= nil }
        out[#out + 1] = cur
      end
      cur.last = s.q_start + s.count - 1
    end
  end
  return out
end

local function section_at(view, row)
  for i, s in ipairs(view.sections) do
    if row >= s.first and row <= s.last then
      return s, i
    end
  end
end

---Work around a quilt bug: deleting every line of a file leaves Neovim's one empty line, and quilt's undo then
---puts the text back above it, so the file gains a blank last line. Replace that line instead.
---@param model quilt.Model
function M.fix_refill(model)
  local emptied = {}
  local replace = model.replace
  function model.replace(self, id, first, last, lines)
    local e = replace(self, id, first, last, lines)
    if not e then
      return e
    end
    local n = api.nvim_buf_line_count(e.src)
    if emptied[e.src] and e.first == 0 and e.last == 0 and n == 1 and #e.lines > 0 then
      if api.nvim_buf_get_lines(e.src, 0, 1, false)[1] == "" then
        e.last = 1
      end
    end
    emptied[e.src] = #e.lines == 0 and e.first == 0 and e.last == n or nil
    return e
  end
end

-- Rebuild one window's folds: exactly one closed fold per collapsed file.
local function set_folds(win, view)
  api.nvim_win_call(win, function()
    local pos = vim.fn.winsaveview()
    vim.cmd("normal! zE")
    for _, s in ipairs(view.sections) do
      if view.collapsed[s.src] and s.last > s.first then
        vim.cmd(("%d,%dfold"):format(s.first + 1, s.last + 1))
      end
    end
    vim.fn.winrestview(pos)
  end)
end

---Keep folds in step with the text. quilt redraws can drop them, and Neovim opens them itself for a search or undo.
---@param qbuf integer
---@param view mbgit.View
---@return boolean opened whether Neovim had opened a collapsed file
function M.sync_folds(qbuf, view)
  local opened = false
  if not next(view.collapsed) then
    return opened
  end
  for _, win in ipairs(vim.fn.win_findbuf(qbuf)) do
    local stale = false
    api.nvim_win_call(win, function()
      for _, s in ipairs(view.sections) do
        if view.collapsed[s.src] and s.last > s.first then
          local lnum = s.first + 1
          if vim.fn.foldlevel(lnum) > 0 and vim.fn.foldclosed(lnum) == -1 then
            view.collapsed[s.src] = nil
            stale, opened = true, true
          elseif vim.fn.foldclosed(lnum) ~= lnum or vim.fn.foldclosedend(lnum) ~= s.last + 1 then
            stale = true
          end
        end
      end
    end)
    if stale then
      set_folds(win, view)
    end
  end
  return opened
end

---@param qbuf integer
---@param view mbgit.View
function M.setup_window(qbuf, view)
  for _, win in ipairs(vim.fn.win_findbuf(qbuf)) do
    local wo = vim.wo[win][0]
    wo.relativenumber = vim.go.relativenumber
    wo.foldmethod = "manual"
    wo.foldenable = true
    wo.foldtext = "v:lua.require'multibuffer-git.render'.foldtext()"
    wo.fillchars = "fold: "
    set_folds(win, view)
  end
end

---@param qbuf integer
---@param view mbgit.View
---@param redraw fun()
---@param toggle_stage fun(path: string, src: integer?)
---@param toggle_chunk fun(src: integer, row: integer)
function M.set_keys(qbuf, view, redraw, toggle_stage, toggle_chunk)
  local buffer = require("quilt.buffer")

  -- The file under the cursor, and whether the cursor is on its header or on the closed fold that stands for it.
  local function here()
    buffer.flush(qbuf)
    local st = buffer.get(qbuf)
    if st then
      view.sections = M.sections(view, st.model:spans())
    end
    local lnum = vim.fn.line(".")
    local closed = vim.fn.foldclosed(lnum) ~= -1
    local s, i = section_at(view, lnum - 1)
    return s, s ~= nil and (closed or (s.header and s.first == lnum - 1)), closed, i
  end

  local function map(lhs, desc, fn)
    vim.keymap.set("n", lhs, fn, { buffer = qbuf, nowait = true, desc = "multibuffer-git: " .. desc })
  end

  local function apply()
    for _, win in ipairs(vim.fn.win_findbuf(qbuf)) do
      set_folds(win, view)
    end
    redraw()
  end
  local function fold(want)
    return function()
      local s, _, closed = here()
      if not s then
        return
      end
      local close = want
      if close == nil then
        close = not closed
      end
      view.collapsed[s.src] = close or nil
      if close then
        api.nvim_win_set_cursor(0, { s.first + 1, 0 })
      end
      apply()
    end
  end
  map("za", "collapse or open this file", fold(nil))
  map("zc", "collapse this file", fold(true))
  map("zo", "open this file", fold(false))
  map("zM", "collapse every file", function()
    local s = here()
    for _, x in ipairs(view.sections) do
      view.collapsed[x.src] = true
    end
    if s then
      api.nvim_win_set_cursor(0, { s.first + 1, 0 })
    end
    apply()
  end)
  map("zR", "open every file", function()
    view.collapsed = {}
    apply()
  end)

  map("gs", "stage or unstage this chunk, or the file on its name", function()
    local s, on_name = here()
    if s and on_name then
      toggle_stage(api.nvim_buf_get_name(s.src), s.src)
    elseif s then
      local span, row = buffer.get(qbuf).model:locate(vim.fn.line(".") - 1)
      if span then
        toggle_chunk(span.src, row)
      end
    end
  end)

  local function go(row)
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(0, { row + 1, 0 })
  end
  local function to_chunk(dir)
    return function()
      local lnum = vim.fn.line(".")
      local from, to = 1, #view.chunks
      if dir < 0 then
        from, to = to, from
      end
      for i = from, to, dir do
        local row = view.chunks[i]
        if (row + 1 - lnum) * dir > 0 and vim.fn.foldclosed(row + 1) == -1 then
          return go(row)
        end
      end
    end
  end
  map("]c", "next chunk", to_chunk(1))
  map("[c", "previous chunk", to_chunk(-1))
  map("]]", "next file", function()
    local _, _, _, i = here()
    local s = i and view.sections[i + 1]
    if s then
      go(s.first)
    end
  end)
  map("[[", "this file's header, then the previous file", function()
    local s, on_header, _, i = here()
    s = on_header and view.sections[i - 1] or s
    if s then
      go(s.first)
    end
  end)

  -- Wrap a key quilt or Neovim already has, so it does something else on a header.
  local function on_header(lhs, desc, fn)
    local old = vim.fn.maparg(lhs, "n", false, true)
    if old.buffer ~= 1 or not old.callback then
      return
    end
    map(lhs, desc, function()
      local s, header = here()
      if header then
        fn(s)
      else
        old.callback()
      end
    end)
  end
  local keys = require("quilt").config.keys
  if keys.open then
    on_header(keys.open, "open the file", function(s)
      local file = view.files[s.src]
      local hunk = file and file.hunks and file.hunks[1]
      vim.cmd("normal! m'")
      api.nvim_win_set_buf(0, s.src)
      vim.bo[s.src].buflisted = true
      local lnum = math.min((hunk and hunk.new_start or 0) + 1, api.nvim_buf_line_count(s.src))
      api.nvim_win_set_cursor(0, { lnum, 0 })
    end)
  end
  if keys.drop then
    on_header(keys.drop, "hide this file or excerpt", function(s)
      view.collapsed[s.src] = nil
      buffer.view(qbuf, function(model)
        local edits = {}
        for _, span in ipairs(model:spans()) do
          if (view.headers[span.src] or span.src) == s.src then
            vim.list_extend(edits, model:remove(span.id))
          end
        end
        return edits
      end)
    end)
  end
  for _, name in ipairs({ "expand", "shrink" }) do
    if keys[name] then
      on_header(keys[name], name .. " this excerpt", function() end)
    end
  end

  -- Editing commands do nothing on a header. On a closed fold they would hit every hidden row of the file.
  local guarded = {
    "i", "a", "I", "A", "o", "O", "s", "S", "C", "R", "cc", "dd", "J", "gJ", ">>", "<<", "==",
    "p", "P", "]p", "[p", "gp", "gP",
  }
  for _, lhs in ipairs(guarded) do
    local old = vim.fn.maparg(lhs, "n", false, true)
    local ours = old.buffer == 1 and old.callback
    -- A put the user mapped globally (yanky and friends) stays theirs.
    if ours or next(old) == nil then
      vim.keymap.set("n", lhs, function()
        -- No flush here: this runs under textlock, so go by the rows as last drawn.
        local lnum = vim.fn.line(".")
        local st = buffer.get(qbuf)
        local s = st and not st.dirty and section_at(view, lnum - 1)
        if vim.fn.foldclosed(lnum) ~= -1 or (s and s.header and s.first == lnum - 1) then
          return "<Ignore>"
        end
        return ours and ours() or lhs
      end, { buffer = qbuf, expr = true, desc = "multibuffer-git: not on a file header" })
    end
  end
end

return M
