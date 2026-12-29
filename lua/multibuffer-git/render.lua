-- Draws one source's hunks into a quilt: added lines, deleted lines as virtual lines, and changed words.
local diff = require("multibuffer-git.diff")

local api = vim.api
local M = {}

M.ns = api.nvim_create_namespace("multibuffer-git")
-- quilt's own header namespace: drawing there replaces its headers and keeps its scrolling to the top right.
local ns_head = api.nvim_create_namespace("quilt.decor.headers")

local function blend(color, bg, amount)
  local out = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    local c = math.floor(color / unit) % 0x100
    local b = math.floor(bg / unit) % 0x100
    out = out + math.floor(b + (c - b) * amount + 0.5) * unit
  end
  return out
end

---Backgrounds only, mixed into the colorscheme's own, so syntax colors stay readable. Themes can override them.
function M.setup_highlights()
  local dark = vim.o.background == "dark"
  local bg = api.nvim_get_hl(0, { name = "Normal", link = false }).bg or (dark and 0x14161b or 0xffffff)
  local green, red = 0x2ea043, 0xf85149
  local groups = {
    MultibufferGitAdd = { bg = blend(green, bg, 0.2), ctermbg = 22 },
    MultibufferGitAddWord = { bg = blend(green, bg, 0.5), ctermbg = 28 },
    MultibufferGitDelete = { bg = blend(red, bg, 0.2), ctermbg = 52 },
    MultibufferGitDeleteWord = { bg = blend(red, bg, 0.5), ctermbg = 88 },
    MultibufferGitAddStaged = { bg = blend(green, bg, 0.07), ctermbg = 22 },
    MultibufferGitAddWordStaged = { bg = blend(green, bg, 0.16), ctermbg = 22 },
    MultibufferGitDeleteStaged = { bg = blend(red, bg, 0.07), ctermbg = 52 },
    MultibufferGitDeleteWordStaged = { bg = blend(red, bg, 0.16), ctermbg = 52 },
    MultibufferGitBar = { fg = green, ctermfg = 28 },
    MultibufferGitBarStaged = { fg = blend(green, bg, 0.5), ctermfg = 22 },
    MultibufferGitHeader = { link = "Folded" },
    MultibufferGitFile = { link = "Title" },
    MultibufferGitDir = { link = "Comment" },
    MultibufferGitDivider = { link = "WinSeparator" },
    MultibufferGitAdded = { link = "Added" },
    MultibufferGitRemoved = { link = "Removed" },
  }
  for name, hl in pairs(groups) do
    hl.default = true
    api.nvim_set_hl(0, name, hl)
  end
end

---Treesitter highlights of the given old lines: row -> { start, stop, group }[].
---@param base string[]
---@param hunks mbgit.Hunk[]
---@param ft string
local function syntax(base, hunks, ft)
  local out = {}
  local lang = ft ~= "" and vim.treesitter.language.get_lang(ft)
  if not lang then
    return out
  end
  local text = table.concat(base, "\n") .. "\n"
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not ok or not pcall(parser.parse, parser, true) then
    return out
  end
  parser:for_each_tree(function(tree, ltree)
    local tree_lang = ltree:lang()
    local qok, query = pcall(vim.treesitter.query.get, tree_lang, "highlights")
    if not qok or not query then
      return
    end
    for _, h in ipairs(hunks) do
      local first, last = h.old_start, h.old_start + h.old_count - 1
      if h.old_count > 0 then
        for id, node, meta in query:iter_captures(tree:root(), text, first, last + 1) do
          local name = query.captures[id]
          if name:sub(1, 1) ~= "_" and name ~= "spell" and name ~= "nospell" then
            local r = vim.treesitter.get_range(node, text, meta[id])
            local sr, sc, er, ec = r[1], r[2], r[4], r[5]
            for row = math.max(sr, first), math.min(er, last) do
              out[row] = out[row] or {}
              table.insert(out[row], {
                row == sr and sc or 0,
                row == er and ec or #base[row + 1],
                "@" .. name .. "." .. tree_lang,
              })
            end
          end
        end
      end
    end
  end)
  return out
end

-- One deleted line as virtual text. Tabs are expanded by hand and the line is padded, so the color spans the window.
---@param suffix string "Staged" or ""
local function virt_line(line, marks, words, tabstop, suffix)
  local cuts = { [0] = true, [#line] = true }
  for _, list in ipairs({ marks, words }) do
    for _, m in ipairs(list) do
      cuts[math.min(m[1], #line)] = true
      cuts[math.min(m[2], #line)] = true
    end
  end
  local at = vim.tbl_keys(cuts)
  table.sort(at)
  local chunks, col = {}, 0
  for i = 1, #at - 1 do
    local from, to = at[i], at[i + 1]
    local hl = { "MultibufferGitDelete" .. suffix }
    for _, m in ipairs(marks) do
      if m[1] <= from and m[2] >= to then
        hl[#hl + 1] = m[3]
      end
    end
    for _, w in ipairs(words) do
      if w[1] <= from and w[2] >= to then
        hl[#hl + 1] = "MultibufferGitDeleteWord" .. suffix
      end
    end
    local text = line:sub(from + 1, to):gsub("[^\t]*\t?", function(part)
      local body = part:gsub("\t", "")
      col = col + api.nvim_strwidth(body)
      if #body < #part then
        local fill = tabstop - col % tabstop
        col = col + fill
        body = body .. (" "):rep(fill)
      end
      return body
    end)
    chunks[#chunks + 1] = { text, hl }
  end
  chunks[#chunks + 1] = { (" "):rep(math.max(vim.o.columns - col, 0) + vim.o.columns), "MultibufferGitDelete" .. suffix }
  return chunks
end

---@class mbgit.File
---@field base string[] the version it is compared with
---@field index string[] the staged version
---@field head string[] the committed version
---@field version string? identifies `index` and `head`
---@field tick integer?
---@field hunks mbgit.Hunk[]
---@field old_words table<integer, integer[][]>
---@field new_words table<integer, integer[][]>
---@field syntax table<integer, table[]>

---Recompute a file's diff if its buffer changed since the last call.
---@param src integer
---@param file mbgit.File
local function update(src, file)
  local tick = api.nvim_buf_get_changedtick(src)
  if file.tick == tick then
    return
  end
  file.tick = tick
  local new = api.nvim_buf_get_lines(src, 0, -1, false)
  if #new == 1 and new[1] == "" and #file.base == 0 then
    new = {}
  end
  file.hunks = diff.hunks(file.base, new)
  local unstaged, staged = diff.hunks(file.index, new), diff.hunks(file.head, file.index)
  for _, h in ipairs(file.hunks) do
    h.stage = diff.stage_of(h.new_start, h.new_count, unstaged, staged)
  end
  file.old_words, file.new_words = {}, {}
  for _, h in ipairs(file.hunks) do
    -- Lines pair up only when the hunk replaces n lines with n lines.
    if h.old_count == h.new_count then
      for k = 0, h.old_count - 1 do
        local o, n = h.old_start + k, h.new_start + k
        file.old_words[o], file.new_words[n] = diff.words(file.base[o + 1], new[n + 1])
      end
    end
  end
  file.syntax = nil
end

---@param qbuf integer
---@param span quilt.Span
---@param file mbgit.File
---@param view mbgit.View
---@return table[]? top deleted lines above the first row, for the header to include: Neovim doesn't promise an
---order between two marks with virtual lines on one row
local function draw_span(qbuf, span, file, view)
  local first, stop = span.src_start, span.src_start + span.count
  local off = span.q_start - first
  local tabstop = vim.bo[qbuf].tabstop
  local top
  for _, h in ipairs(file.hunks) do
    local suffix = h.stage == "staged" and "Staged" or ""
    local shown = math.max(h.new_start, first)
    if shown < math.min(h.new_start + math.max(h.new_count, 1), stop) then
      view.chunks[#view.chunks + 1] = shown + off
    elseif h.new_count == 0 and h.new_start == stop then
      view.chunks[#view.chunks + 1] = stop - 1 + off
    end
    for row = math.max(h.new_start, first), math.min(h.new_start + h.new_count, stop) - 1 do
      api.nvim_buf_set_extmark(qbuf, M.ns, row + off, 0, { line_hl_group = "MultibufferGitAdd" .. suffix, strict = false })
      view.bars[row + off] = suffix
      for _, w in ipairs(file.new_words[row] or {}) do
        api.nvim_buf_set_extmark(qbuf, M.ns, row + off, w[1], {
          end_col = w[2],
          hl_group = "MultibufferGitAddWord" .. suffix,
          priority = 150,
          strict = false,
        })
      end
    end
    -- Deleted lines go above the row that follows them, or below the excerpt when that row isn't in it.
    local at_end = h.new_count == 0 and h.new_start == stop
    if h.old_count > 0 and (at_end or (h.new_start >= first and h.new_start < stop)) then
      file.syntax = file.syntax or syntax(file.base, file.hunks, vim.bo[span.src].filetype)
      local virt = {}
      for row = h.old_start, h.old_start + h.old_count - 1 do
        virt[#virt + 1] =
          virt_line(file.base[row + 1], file.syntax[row] or {}, file.old_words[row] or {}, tabstop, suffix)
      end
      if not at_end and h.new_start == first then
        top = virt
      else
        api.nvim_buf_set_extmark(qbuf, M.ns, (at_end and stop - 1 or h.new_start) + off, 0, {
          virt_lines = virt,
          virt_lines_above = not at_end,
          virt_lines_overflow = "scroll",
        })
      end
    end
  end
  return top
end

local BOXES = { staged = "[x] ", partial = "[~] ", unstaged = "[ ] ", conflict = "[!] " }

---The stage checkbox of a file, or nil when it has nothing to commit.
---@param view mbgit.View
---@param path string
---@param src integer?
---@return string? text, string? hl_group
function M.checkbox(view, path, src)
  local stage = view.stages[path]
  -- Unsaved edits can't be staged yet, so the file isn't fully staged.
  if stage == "staged" and src and vim.bo[src].modified then
    stage = "partial"
  end
  local hl = (stage == "staged" and "MultibufferGitAdded") or (stage == "conflict" and "MultibufferGitRemoved")
  return BOXES[stage], hl or "MultibufferGitDir"
end

-- What a header says: arrow, checkbox, name, folder and line counts.
local function title(view, src, open)
  local file = view.files[src]
  local full = api.nvim_buf_get_name(src)
  local path = vim.fn.fnamemodify(full, ":~:.")
  local folder = vim.fs.dirname(path)
  local line = {
    { open and "▾ " or "▸ ", "MultibufferGitDir" },
    { vim.fs.basename(path), "MultibufferGitFile" },
  }
  local box, box_hl = M.checkbox(view, full, src)
  if box then
    table.insert(line, 2, { box, box_hl })
  end
  if folder ~= "." then
    line[#line + 1] = { "  " .. folder .. "/", "MultibufferGitDir" }
  end
  local added, removed = 0, 0
  for _, h in ipairs(file and file.hunks or {}) do
    added, removed = added + h.new_count, removed + h.old_count
  end
  if added > 0 then
    line[#line + 1] = { "  +" .. added, "MultibufferGitAdded" }
  end
  if removed > 0 then
    line[#line + 1] = { "  -" .. removed, "MultibufferGitRemoved" }
  end
  return line
end

---@type table<integer, table<integer, table[]>> qbuf -> first row of a file -> its collapsed title
local fold_titles = {}

---'foldtext' of a collapsed file.
function M.foldtext()
  local titles = fold_titles[api.nvim_get_current_buf()] or {}
  return titles[vim.v.foldstart - 1] or vim.fn.foldtext()
end

function M.forget(qbuf)
  fold_titles[qbuf] = nil
end

-- Header rows, a divider between excerpts of one file, and deleted lines that sit above an excerpt's first row.
---@param tops table<integer, table[]> span id -> those deleted lines
local function draw_headers(qbuf, spans, view, tops)
  api.nvim_buf_clear_namespace(qbuf, ns_head, 0, -1)
  local titles = {}
  fold_titles[qbuf] = titles
  local prev, prev_header
  for _, span in ipairs(spans) do
    if span.count > 0 then
      local header = view.headers[span.src] ~= nil
      local src = view.headers[span.src] or span.src
      local mark = { virt_lines_above = true, virt_lines_overflow = "scroll" }
      local virt = {}
      if src ~= prev then
        if prev then
          virt[1] = { { "" } }
        end
        titles[span.q_start] = title(view, src, false)
        if header then
          -- Neovim draws this over a closed fold as well, so the arrow has to follow the fold.
          mark.virt_text = title(view, src, not view.collapsed[src])
          mark.virt_text_pos = "overlay"
          mark.hl_mode = "combine"
          mark.line_hl_group = "MultibufferGitHeader"
        else
          -- The header row was deleted along with some text. Undo brings it back.
          virt[#virt + 1] = title(view, src, true)
        end
      elseif not prev_header then
        virt[1] = { { ("─"):rep(vim.o.columns), "MultibufferGitDivider" } }
      end
      vim.list_extend(virt, tops[span.id] or {})
      mark.virt_lines = #virt > 0 and virt or nil
      api.nvim_buf_set_extmark(qbuf, ns_head, span.q_start, 0, mark)
      prev, prev_header = src, header
    end
  end
end

---@param qbuf integer
---@param spans quilt.Span[]
---@param view mbgit.View
function M.draw(qbuf, spans, view)
  api.nvim_buf_clear_namespace(qbuf, M.ns, 0, -1)
  for src, file in pairs(view.files) do
    if api.nvim_buf_is_loaded(src) then
      update(src, file)
    end
  end
  view.chunks, view.bars = {}, {}
  local tops = {}
  for _, span in ipairs(spans) do
    local file = view.files[span.src]
    if file and span.count > 0 and api.nvim_buf_is_loaded(span.src) then
      tops[span.id] = draw_span(qbuf, span, file, view)
    end
  end
  draw_headers(qbuf, spans, view, tops)
end

return M
