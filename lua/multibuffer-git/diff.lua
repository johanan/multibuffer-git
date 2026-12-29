-- Line and word diffs. Pure functions over lists of lines.
local M = {}

local text_diff = vim.text.diff or vim.diff

local function join(lines)
  return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
end

---@class mbgit.Hunk
---@field old_start integer 0-based
---@field old_count integer
---@field new_start integer 0-based; for a pure deletion, the row the deleted lines sat above
---@field new_count integer

---@param old string[]
---@param new string[]
---@param raw boolean? lines carry their own line endings
---@return mbgit.Hunk[]
function M.hunks(old, new, raw)
  local out = {}
  local text = raw and table.concat or join
  for _, h in ipairs(text_diff(text(old), text(new), { result_type = "indices", algorithm = "histogram" })) do
    -- A side with no lines reports the line before the change, so it is already the 0-based row after it.
    out[#out + 1] = {
      old_start = h[2] > 0 and h[1] - 1 or h[1],
      old_count = h[2],
      new_start = h[4] > 0 and h[3] - 1 or h[3],
      new_count = h[4],
    }
  end
  return out
end

-- Whether two row ranges overlap. An empty range, where lines were deleted, also touches the rows next to it.
local function touches(a, a_count, b, b_count)
  if a_count == 0 or b_count == 0 then
    return a <= b + b_count and b <= a + a_count
  end
  return a < b + b_count and b < a + a_count
end

---How a chunk of the file relates to the index.
---@param start integer 0-based row in the file
---@param count integer
---@param unstaged mbgit.Hunk[] index -> file
---@param staged mbgit.Hunk[] HEAD -> index
---@return "unstaged"|"staged"|nil stage nil when the chunk is already committed
---@return mbgit.Hunk[] hunks the unstaged or staged hunks that make it so
function M.stage_of(start, count, unstaged, staged)
  local hit, shift = {}, 0
  for _, h in ipairs(unstaged) do
    if touches(start, count, h.new_start, h.new_count) then
      hit[#hit + 1] = h
    elseif h.new_start < start then
      shift = shift + h.old_count - h.new_count
    end
  end
  if #hit > 0 then
    return "unstaged", hit
  end
  for _, h in ipairs(staged) do
    if touches(start + shift, count, h.new_start, h.new_count) then
      hit[#hit + 1] = h
    end
  end
  return #hit > 0 and "staged" or nil, hit
end

---Text of the index after staging or unstaging one chunk. Every list holds lines with their line endings.
---@param head string[]
---@param index string[]
---@param file string[]
---@param start integer 0-based row in the file
---@param count integer
---@param stage boolean
---@return string[]? index nil when there is nothing to do
function M.move_chunk(head, index, file, start, count, stage)
  local state, hunks = M.stage_of(start, count, M.hunks(index, file, true), M.hunks(head, index, true))
  if state ~= (stage and "unstaged" or "staged") then
    return nil
  end
  local out = vim.list_slice(index)
  for i = #hunks, 1, -1 do
    local h = hunks[i]
    -- Rows [at, at + n) of the index become rows [from, from + m) of the file or of HEAD.
    local at, n, from, m, source = h.old_start, h.old_count, h.new_start, h.new_count, file
    if not stage then
      at, n, from, m, source = h.new_start, h.new_count, h.old_start, h.old_count, head
    end
    local tail = vim.list_slice(out, at + n + 1)
    out = vim.list_slice(out, 1, at)
    vim.list_extend(out, source, from + 1, from + m)
    vim.list_extend(out, tail)
  end
  return out
end

-- Words, runs of blanks, and single punctuation characters. Bytes >= 128 count as word characters, so a
-- multibyte character is never split.
local function tokens(line)
  local out, starts, pos = {}, {}, 1
  while pos <= #line do
    local _, stop = line:find("^[%w_\128-\255]+", pos)
    if not stop then
      _, stop = line:find("^%s+", pos)
    end
    stop = stop or pos
    out[#out + 1] = line:sub(pos, stop)
    starts[#starts + 1] = pos - 1
    pos = stop + 1
  end
  starts[#starts + 1] = #line
  return out, starts
end

---Changed byte ranges `{ start, stop }` in each line, 0-based and end-exclusive. Both are empty when the lines
---share no word, because marking everything says nothing.
---@param old string
---@param new string
---@return integer[][] old_ranges, integer[][] new_ranges
function M.words(old, new)
  local a, a_pos = tokens(old)
  local b, b_pos = tokens(new)
  local in_a, shared = {}, false
  for _, t in ipairs(a) do
    in_a[t] = true
  end
  for _, t in ipairs(b) do
    shared = shared or (in_a[t] and t:find("[%w\128-\255]") ~= nil)
  end
  local ra, rb = {}, {}
  if not shared then
    return ra, rb
  end
  for _, h in ipairs(M.hunks(a, b)) do
    if h.old_count > 0 then
      ra[#ra + 1] = { a_pos[h.old_start + 1], a_pos[h.old_start + h.old_count + 1] }
    end
    if h.new_count > 0 then
      rb[#rb + 1] = { b_pos[h.new_start + 1], b_pos[h.new_start + h.new_count + 1] }
    end
  end
  return ra, rb
end

return M
