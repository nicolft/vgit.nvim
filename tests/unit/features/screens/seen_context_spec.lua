local Diff = require('vgit.core.Diff')
local git_hunks = require('vgit.git.git_hunks')
local seen_context = require('vgit.features.screens.seen_context')

local eq = assert.are.same

-- The unseen split diff (approved -> current) as the model renders it
local function unseen_diff(approved, current)
  return Diff():generate(git_hunks.live(approved, current), current, 'split')
end

local function current_voids(diff)
  local rows = {}
  for _, change in ipairs(diff.lnum_changes) do
    if change.buftype == 'current' and change.type == 'void' then rows[#rows + 1] = change.lnum end
  end
  table.sort(rows)
  return rows
end

local function keys(set)
  local list = {}
  for key in pairs(set) do list[#list + 1] = key end
  table.sort(list)
  return list
end

describe('seen_context.build:', function()
  it('shows a replaced base line directly above the seen line that replaced it', function()
    local base = { 'a', 'OLD', 'b' }
    local approved = { 'a', 'S', 'b' }
    local diff = unseen_diff(approved, { 'a', 'S2', 'b' })
    local overlay = seen_context.build(diff, base, approved)

    eq(overlay.previous_lines, { 'a', 'OLD', 'S', 'b' })
    eq(overlay.current_lines, { 'a', '', 'S2', 'b' })
    eq(keys(overlay.seen_context.removed_rows), { 2 })
    eq(keys(overlay.seen_context.added_rows), { 3 })
    eq(current_voids(overlay), { 2 })

    -- The unseen hunk (S -> S2) moves down past the injected row
    eq(overlay.marks[1].top, 3)
    eq(overlay.marks[1].bot, 3)
    eq(overlay.marks[1].top_relative, diff.marks[1].top_relative)
  end)

  it('places a pure seen deletion after the approved line it followed', function()
    local base = { 'a', 'OLD', 'b' }
    local approved = { 'a', 'b' }
    local diff = unseen_diff(approved, { 'a', 'X', 'b' })
    local overlay = seen_context.build(diff, base, approved)

    eq(overlay.previous_lines, { 'a', 'OLD', '', 'b' })
    eq(overlay.current_lines, { 'a', '', 'X', 'b' })
    eq(keys(overlay.seen_context.removed_rows), { 2 })
    eq(keys(overlay.seen_context.added_rows), {})
    eq(overlay.marks[1].top, 3)
  end)

  it('handles a seen deletion at the top of the file', function()
    local base = { 'OLD', 'a' }
    local approved = { 'a' }
    local diff = unseen_diff(approved, { 'a', 'b' })
    local overlay = seen_context.build(diff, base, approved)

    eq(overlay.previous_lines, { 'OLD', 'a', '' })
    eq(overlay.current_lines, { '', 'a', 'b' })
    eq(keys(overlay.seen_context.removed_rows), { 1 })
  end)

  it('marks a seen addition that the new diff removes again', function()
    local base = { 'a', 'b' }
    local approved = { 'a', 'X', 'b' }
    local diff = unseen_diff(approved, { 'a', 'b' })
    local overlay = seen_context.build(diff, base, approved)

    -- No base lines to inject; X keeps its red row and gains the seen bar
    eq(overlay.previous_lines, diff.previous_lines)
    eq(keys(overlay.seen_context.added_rows), { 2 })
  end)

  it('returns nil when approved equals base', function()
    local lines = { 'a', 'b' }
    local diff = unseen_diff(lines, { 'a', 'c' })
    eq(seen_context.build(diff, lines, lines), nil)
  end)
end)

describe('seen_context row mapping:', function()
  local base = { 'a', 'OLD', 'b' }
  local approved = { 'a', 'S', 'b' }
  local diff = unseen_diff(approved, { 'a', 'S2', 'b' })
  local overlay = seen_context.build(diff, base, approved)

  it('unwraps visual ranges onto the plain diff', function()
    local plain, top, bot = seen_context.unwrap_range(overlay, 2, 3)
    eq(plain, diff)
    eq({ top, bot }, { 2, 2 })
  end)

  it('rejects ranges covering only injected rows', function()
    eq(seen_context.unwrap_range(overlay, 2, 2), nil)
  end)

  it('passes plain diffs through', function()
    local plain, top, bot = seen_context.unwrap_range(diff, 1, 3)
    eq(plain, diff)
    eq({ top, bot }, { 1, 3 })
  end)

  it('translates rows across a toggle', function()
    eq(seen_context.translate_row(diff, overlay, 2), 3)
    eq(seen_context.translate_row(overlay, diff, 3), 2)
    -- An injected row lands on the next real row
    eq(seen_context.translate_row(overlay, diff, 2), 2)
  end)
end)

describe('seen_context sign column:', function()
  local win

  before_each(function()
    if seen_context.enabled() then seen_context.toggle() end
    vim.cmd('vsplit')
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_option_value('signcolumn', 'auto', { scope = 'local', win = win })
  end)

  after_each(function()
    if seen_context.enabled() then seen_context.toggle() end
    vim.api.nvim_win_close(win, true)
  end)

  local function signcolumn()
    return vim.api.nvim_get_option_value('signcolumn', { scope = 'local', win = win })
  end

  local view = {
    scene = {
      get = function(_, name)
        if name == 'previous' then return { window = { win_id = win } } end
      end,
    },
  }

  it('pins the left sign column while enabled, even with nothing to overlay', function()
    local lines = { 'a', 'b' }
    local diff = unseen_diff(lines, { 'a', 'c' })

    seen_context.resolve(diff).decorate(view)
    eq(signcolumn(), 'auto')

    seen_context.toggle()
    seen_context.resolve(diff).decorate(view)
    eq(signcolumn(), 'yes:1')

    seen_context.toggle()
    seen_context.resolve(diff).decorate(view)
    eq(signcolumn(), 'auto')
  end)
end)
