-- Not a module path: plenary runs specs without the repo root on package.path
local H = dofile('tests/helpers/review_screen.lua')
local screen_manager = require('vgit.ui.screen_manager')
local project_review_by_file = require('vgit.settings.project_review_by_file')

local eq = assert.are.same

-- The list column yields to the diff panes: with the default minimums (30
-- for the list, 80 per diff pane), it narrows first, and every column
-- shrinks once even the minimums don't fit.
describe('list column width', function()
  H.use_repo()

  local columns, lines = vim.o.columns, vim.o.lines
  local list_width = project_review_by_file:get('list_width')
  after_each(function()
    vim.o.columns, vim.o.lines = columns, lines
    project_review_by_file:set('list_width', list_width)
  end)

  -- Widths of the list and the diff panes
  local function widths()
    local scene = H.screen().scene
    local result = {}
    for _, name in ipairs({ 'list', 'previous', 'current' }) do
      local component = scene:get(name)
      if component then result[#result + 1] = component.window:get_width() end
    end
    return result
  end

  local function resize(cols)
    vim.o.columns = cols
    -- In case setting 'columns' doesn't fire it headless
    vim.api.nvim_exec_autocmds('VimResized', {})
    H.settle(50)
  end

  for _, kind in ipairs({ 'file', 'commit' }) do
    it(string.format('narrows the by-%s list before the split diff panes', kind), function()
      vim.o.columns, vim.o.lines = 200, 50
      H.open(kind, { layout = 'split' })
      eq({ 40, 80, 80 }, widths())

      -- Even diff widths: an odd one's split already rounds one column over
      resize(151)
      eq({ 23, 64, 64 }, widths())
      eq({}, H.errors)
    end)
  end

  it('gives the by-file list its full width when the panes have room', function()
    vim.o.columns, vim.o.lines = 260, 50
    H.open('file', { layout = 'split' })
    eq({ 80, 90, 90 }, widths())
    resize(200)
    eq({ 40, 80, 80 }, widths())
    resize(260)
    eq({ 80, 90, 90 }, widths())
  end)

  it('caps a drag at the panes\' minimum, and keeps list_width for a drag that moved nothing', function()
    vim.o.columns, vim.o.lines = 200, 50
    H.open('file', { layout = 'split' })
    local screen = H.screen()
    screen:apply_list_width(150)
    H.async(function() screen:finish_list_resize() end)
    eq({ 40, 80, 80 }, widths())
    eq(80, project_review_by_file:get('list_width'))

    screen:apply_list_width(34)
    H.async(function() screen:finish_list_resize() end)
    eq({ 34, 83, 83 }, widths())
    eq(34, project_review_by_file:get('list_width'))
  end)

  it('narrows gp\'s list too, and re-fits it on resize', function()
    vim.fn.writefile({ 'readme', 'more', 'edited' }, H.repo .. '/docs/README.md')
    vim.o.columns, vim.o.lines = 200, 50
    require('vgit.settings.scene'):set('diff_preference', 'split')
    H.async(function() screen_manager.create('project_diff_screen') end)
    H.settle()
    eq({ 40, 80, 80 }, widths())

    resize(260)
    eq({ 80, 90, 90 }, widths())
    eq({}, H.errors)
  end)
end)
