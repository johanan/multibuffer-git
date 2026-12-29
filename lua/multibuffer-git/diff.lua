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
---@return mbgit.Hunk[]
function M.hunks(old, new)
  local out = {}
  for _, h in ipairs(text_diff(join(old), join(new), { result_type = "indices", algorithm = "histogram" })) do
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
