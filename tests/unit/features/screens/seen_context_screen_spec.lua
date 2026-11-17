-- Not a module path: plenary runs specs without the repo root on package.path
local H = dofile('tests/helpers/review_screen.lua')
local seen_context = require('vgit.features.screens.seen_context')

local eq = assert.are.same

-- The seen-context toggle (c) in the review screens' split layout. The
-- by-file review's a/x.lua changes lines 5, 20, 40 and 55 against main.
describe('seen context in the review screens', function()
  H.use_repo()

  local function off()
    if seen_context.enabled() then seen_context.toggle() end
  end
  before_each(off)
  after_each(off)

  local function left_lines(from, to)
    return vim.list_slice(H.screen().diff_view:get_diff().previous_lines, from, to)
  end

  local function left_signcolumn()
    return vim.wo[H.screen().scene:get('previous').window.win_id].signcolumn
  end

  it('c shows the base lines a seen change replaced, and toggles back', function()
    H.open('file', { layout = 'split' })
    -- Mark line 5's change; the unseen diff stays on x.lua's later hunks
    H.keys('s')
    eq('unseen a/x.lua', H.entry())
    eq({ 'x line 4', 'x line 5 CHANGED', 'x line 6' }, left_lines(4, 6))

    H.keys('c')
    eq({ 'x line 4', 'x line 5', 'x line 5 CHANGED', 'x line 6' }, left_lines(4, 7))
    eq('yes:1', left_signcolumn())

    H.keys('c')
    eq({ 'x line 4', 'x line 5 CHANGED', 'x line 6' }, left_lines(4, 6))
    eq({}, H.errors)
  end)

  it('keeps the cursor on its content line across the toggle', function()
    H.open('file', { layout = 'split' })
    H.keys('s')
    local line = vim.api.nvim_get_current_line()

    H.keys('c')
    eq(line, vim.api.nvim_get_current_line())
    H.keys('c')
    eq(line, vim.api.nvim_get_current_line())
  end)

  it('marks a visual range by the plain diff while the overlay shifts rows', function()
    H.open('file', { layout = 'split' })
    H.keys('s')
    H.keys('c')
    eq({ 'x line 5', 'x line 5 CHANGED' }, left_lines(5, 6))
    -- The cursor is on line 20's change, a row lower for the injected line
    eq({ 21, 'x line 20 C4' }, { vim.fn.line('.'), vim.api.nvim_get_current_line() })
    vim.api.nvim_feedkeys('Vs', 'x', false)
    H.settle()

    eq({
      { { 'x line 5' }, { 'x line 5 CHANGED' } },
      { { 'x line 20' }, { 'x line 20 C4' } },
    }, H.hunks('seen a/x.lua'))
    eq({}, H.errors)
  end)

  it('refuses the toggle in unified layout, which has no left pane', function()
    H.open('file')
    local notes = H.notifications()
    H.keys('c')
    eq({ 'Seen context needs the split layout' }, notes)
    eq(false, seen_context.enabled())
  end)
end)
