--[[
  Seen context: show what the already-seen changes did, inside the unseen
  split diff of the review screens.

  The unseen view diffs approved -> current, so its left pane is the approved
  snapshot: base plus every change already marked seen, rendered as plain
  text. With seen context on, the left pane also carries diff(base, approved):

    - base lines the seen changes deleted are inserted as extra rows on the
      left (blue background), padded with void rows on the right so the panes
      stay aligned;
    - approved lines the seen changes added get a blue bar in the sign column.

  The bar is a separate channel from the existing red/green backgrounds, so a
  line that was added by a seen change and is now being removed again shows
  both (red background, blue bar).

  The project diff screen (gp) reuses this with staging standing in for
  seen: its Changes view diffs index -> worktree, so the left pane is the
  index, and the overlay shows diff(HEAD, index) — what the staged changes did.

  Everything lives in this module so the feature stays a thin layer over the
  upstream screens. The integration points are:

    - ReviewModel caches every unseen diff (get_diff_for's, and those
      marking derives) with a loader for base/approved (attach_loader);
      get_diff swaps in the overlay while enabled (resolve). get_diff_for
      itself keeps returning the plain diff, so marking logic never sees
      injected rows.
    - DiffView:render calls diff.decorate(view) after rendering, which the
      overlay sets to paint the left pane (decorate).
    - ProjectReviewScreen maps visual selections back onto the plain diff
      (unwrap_range) and binds the toggle (toggle_in_view), which runs as a
      job and so must not yield (see ProjectReviewScreen).
    - ProjectDiffScreen does the same; its model attaches a loader for
      HEAD/index to unstaged entries that also have staged changes.

  Split layout only; unified diffs are left untouched.
]]

local loop = require('vgit.core.loop')

local seen_context = {}

local state = { enabled = false }

local hl_names = {
  removed = 'VGitSeenContextDelete',
  sign = 'VGitSeenContextSign',
  lnum = 'VGitSeenContextLineNr',
}

local SIGN_TEXT = '▎'
local SIGN_PRIORITY = 20

function seen_context.enabled()
  return state.enabled
end

function seen_context.toggle()
  state.enabled = not state.enabled
  return state.enabled
end

-- Remember the inputs needed to build the overlay. Cheap: the overlay itself
-- is only built on first resolve while enabled.
function seen_context.attach(diff, base_lines, approved_lines, layout_type)
  return seen_context.attach_loader(diff, function()
    return base_lines, approved_lines
  end, layout_type)
end

-- Like attach, but defers loading base/approved (load() -> base, approved, or
-- nil) until the overlay is first built, for callers where that costs git
-- calls.
function seen_context.attach_loader(diff, load, layout_type)
  if not diff or layout_type ~= 'split' then return diff end
  diff.seen_context_source = load
  return diff
end

local function join(lines)
  if #lines == 0 then return '' end
  return table.concat(lines, '\n') .. '\n'
end

-- Rows of the previous (left) pane holding approved lines, in order. Every
-- other row is a void pad, which generate_split always records as a
-- previous-side 'void' lnum_change.
local function approved_rows(diff)
  local void = {}
  for _, change in ipairs(diff.lnum_changes or {}) do
    if change.buftype == 'previous' and change.type == 'void' then void[change.lnum] = true end
  end

  local rows = {}
  for row = 1, #diff.previous_lines do
    if not void[row] then rows[#rows + 1] = row end
  end
  return rows
end

-- Build the overlay diff, or nil when there is nothing to add or the diff's
-- row layout doesn't match the approved content (never guess).
function seen_context.build(diff, base_lines, approved_lines)
  local rows = approved_rows(diff)
  if #rows ~= #approved_lines then return nil end

  local num_rows = #diff.previous_lines
  local hunks = vim.diff(join(base_lines), join(approved_lines), { result_type = 'indices' })
  if not hunks or #hunks == 0 then return nil end

  -- insertions[pos] = base lines to insert before original row pos
  -- (pos == num_rows + 1 appends)
  local insertions = {}
  local added_approved = {}

  for _, hunk in ipairs(hunks) do
    local start_base, count_base, start_approved, count_approved = unpack(hunk)

    for lnum = start_approved, start_approved + count_approved - 1 do
      added_approved[lnum] = true
    end

    if count_base > 0 then
      -- A replacement sits directly above the lines that replaced it; a pure
      -- deletion sits right after the approved line it followed (vim.diff
      -- reports start_approved as that line, 0 at the top of the file).
      local pos
      if count_approved > 0 then
        pos = rows[start_approved]
      elseif start_approved == 0 then
        pos = 1
      else
        pos = rows[start_approved] + 1
      end
      pos = pos or num_rows + 1

      local bucket = insertions[pos] or {}
      for lnum = start_base, start_base + count_base - 1 do
        bucket[#bucket + 1] = base_lines[lnum] or ''
      end
      insertions[pos] = bucket
    end
  end

  local previous_lines, current_lines = {}, {}
  local new_row, orig_row = {}, {}
  local removed_rows, added_rows = {}, {}
  local lnum_changes = {}

  local function emit_insertions(pos)
    local bucket = insertions[pos]
    if not bucket then return end
    for _, line in ipairs(bucket) do
      previous_lines[#previous_lines + 1] = line
      current_lines[#current_lines + 1] = ''
      local row = #previous_lines
      removed_rows[row] = true
      lnum_changes[#lnum_changes + 1] = { lnum = row, buftype = 'current', type = 'void' }
    end
  end

  for row = 1, num_rows do
    emit_insertions(row)
    previous_lines[#previous_lines + 1] = diff.previous_lines[row]
    current_lines[#current_lines + 1] = diff.current_lines[row]
    new_row[row] = #previous_lines
    orig_row[#previous_lines] = row
  end
  emit_insertions(num_rows + 1)

  for lnum, row in ipairs(rows) do
    if added_approved[lnum] then added_rows[new_row[row]] = true end
  end

  local total_inserted = #previous_lines - num_rows
  local function remap(row)
    if not row then return row end
    if row < 1 then return row end
    if row > num_rows then return row + total_inserted end
    return new_row[row]
  end

  for _, change in ipairs(diff.lnum_changes or {}) do
    lnum_changes[#lnum_changes + 1] = vim.tbl_extend('force', change, { lnum = remap(change.lnum) })
  end

  local marks = {}
  for i, mark in ipairs(diff.marks or {}) do
    marks[i] = vim.tbl_extend('force', mark, { top = remap(mark.top), bot = remap(mark.bot) })
  end

  local overlay = setmetatable({}, getmetatable(diff))
  for key, value in pairs(diff) do
    overlay[key] = value
  end
  overlay.previous_lines = previous_lines
  overlay.current_lines = current_lines
  overlay.lnum_changes = lnum_changes
  overlay.marks = marks
  overlay.seen_context = {
    original = diff,
    new_row = new_row,
    orig_row = orig_row,
    removed_rows = removed_rows,
    added_rows = added_rows,
  }
  overlay.decorate = function(view) seen_context.decorate(view, overlay) end

  return overlay
end

-- Pin the left pane's sign column open while enabled, so the mode is visible
-- even on files with nothing to overlay (the column is otherwise 'auto' and
-- only appears once a bar is drawn). Disabling restores the window's own
-- setting.
local function sync_signcolumn(view)
  local previous = view.scene:get('previous')
  local win_id = previous and previous.window and previous.window.win_id
  if not win_id or not vim.api.nvim_win_is_valid(win_id) then return end

  local opts = { scope = 'local', win = win_id }
  local saved = vim.w[win_id].vgit_seen_context_signcolumn
  if state.enabled then
    if saved == nil then
      vim.w[win_id].vgit_seen_context_signcolumn = vim.api.nvim_get_option_value('signcolumn', opts)
    end
    vim.api.nvim_set_option_value('signcolumn', 'yes:1', opts)
  elseif saved ~= nil then
    vim.api.nvim_set_option_value('signcolumn', saved, opts)
    vim.w[win_id].vgit_seen_context_signcolumn = nil
  end
end

-- The diff to display: the overlay while enabled (built once per diff), the
-- plain diff otherwise. Passes errors through untouched. Every diff resolved
-- here gets a decorate hook, so the sign column tracks the mode on each render.
function seen_context.resolve(diff, ...)
  if not diff then return diff, ... end
  diff.decorate = diff.decorate or sync_signcolumn
  if not state.enabled or not diff.seen_context_source then return diff, ... end

  if diff.seen_context_overlay == nil then
    local ok, overlay = pcall(function()
      local base, approved = diff.seen_context_source()
      if not base or not approved then return nil end
      return seen_context.build(diff, base, approved)
    end)
    diff.seen_context_overlay = ok and overlay or false
  end

  return diff.seen_context_overlay or diff, ...
end

-- Flip the toggle and re-render a screen's split diff in place, keeping the
-- cursor on the same content line. get_diff returns the screen's resolved
-- diff; label names the mode in the notification.
function seen_context.toggle_in_view(diff_view, scene, get_diff, layout_type, label)
  label = label or 'Seen context'
  if layout_type ~= 'split' then
    diff_view:notify(label .. ' needs the split layout')
    return
  end

  local focused = scene:get('previous')
  if not focused:is_focused() then focused = scene:get('current') end
  local lnum = focused:get_lnum()

  local before = get_diff()
  local enabled = seen_context.toggle()
  local after = get_diff()
  loop.leave_fast_event()

  diff_view:save_viewport()
  diff_view:render()
  diff_view:set_lnum(seen_context.translate_row(before, after, lnum), 'smart')
  diff_view:notify(string.format('%s: %s', label, enabled and 'on' or 'off'))
end

-- Map a buffer row of one resolved diff to the corresponding row of another
-- (e.g. across a toggle). Injected rows map to the next real row.
function seen_context.translate_row(from_diff, to_diff, row)
  local orig = row
  local from = from_diff and from_diff.seen_context
  if from then
    local num_rows = #from.original.previous_lines
    orig = nil
    for r = row, #from_diff.previous_lines do
      if from.orig_row[r] then
        orig = from.orig_row[r]
        break
      end
    end
    orig = orig or num_rows
  end

  local to = to_diff and to_diff.seen_context
  if to then return to.new_row[orig] or orig end
  return orig
end

-- Map a visual row range on a resolved diff back onto the plain diff, whose
-- marks/rows the selection logic understands. Returns (diff, top, bot), or
-- nil when the range covers only injected rows.
function seen_context.unwrap_range(diff, top, bot)
  local ctx = diff and diff.seen_context
  if not ctx then return diff, top, bot end

  local lo, hi
  for row = top, bot do
    local orig = ctx.orig_row[row]
    if orig then
      lo = lo or orig
      hi = orig
    end
  end
  if not lo then return nil end
  return ctx.original, lo, hi
end

local function ensure_highlights()
  -- Re-run per render: a colorscheme change clears these
  if not vim.tbl_isempty(vim.api.nvim_get_hl(0, { name = hl_names.removed })) then return end
  local dark = vim.o.background == 'dark'
  vim.api.nvim_set_hl(0, hl_names.removed, { default = true, bg = dark and '#1c3350' or '#d6e6f7' })
  vim.api.nvim_set_hl(0, hl_names.sign, { default = true, fg = '#7AA6DA' })
  vim.api.nvim_set_hl(0, hl_names.lnum, { default = true, link = hl_names.sign })
end

-- Paint the left pane after DiffView has rendered it: renumber (injected base
-- rows have no approved line number), shade injected rows, and bar every row
-- a seen change touched. Extmarks go in the buffer's highlight namespace,
-- which DiffView clears on every render.
function seen_context.decorate(view, diff)
  sync_signcolumn(view)

  local ctx = diff.seen_context
  local previous = view.scene:get('previous')
  if not ctx or not previous or not previous.buffer then return end

  ensure_highlights()

  local symbols_setting = require('vgit.settings.symbols')
  local lines_changes = view.state.previous_lines_changes or {}
  local num_rows = #diff.previous_lines
  local width = string.len(tostring(num_rows))
  local numbers = {}
  local count = 1

  for row = 1, num_rows do
    local change = lines_changes[row] and lines_changes[row].lnum_change
    local change_type = change and change.type

    if ctx.removed_rows[row] then
      numbers[row] = { string.rep(' ', width + 1), hl_names.lnum }
    elseif change_type == 'void' then
      numbers[row] = { string.rep(symbols_setting:get('void'), width), 'GitLineNr' }
    else
      local hl = 'GitLineNr'
      if change_type == 'add' then
        hl = 'GitSignsAdd'
      elseif change_type == 'remove' then
        hl = 'GitSignsDelete'
      elseif ctx.added_rows[row] then
        hl = hl_names.lnum
      end
      numbers[row] = { string.format('%s ', count), hl }
      count = count + 1
    end
  end

  previous:render_line_numbers(numbers)

  local buffer = previous.buffer
  local ns_id = buffer.highlight_extmark.ns_id

  for row = 1, num_rows do
    local removed = ctx.removed_rows[row]
    if removed or ctx.added_rows[row] then
      pcall(vim.api.nvim_buf_set_extmark, buffer.bufnr, ns_id, row - 1, 0, {
        sign_text = SIGN_TEXT,
        sign_hl_group = hl_names.sign,
        line_hl_group = removed and hl_names.removed or nil,
        priority = SIGN_PRIORITY,
      })
    end
  end
end

return seen_context
