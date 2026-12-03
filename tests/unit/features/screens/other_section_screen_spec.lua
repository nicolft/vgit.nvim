-- Not a module path: plenary runs specs without the repo root on package.path
local H = dofile('tests/helpers/review_screen.lua')

local eq = assert.are.same

-- o in the review screens: the jump to the other section, Seen <-> Unseen.
-- The by-file review's a/x.lua changes lines 5, 20, 40 and 55 against main;
-- the by-commit review's first commit changes lines 5 and 40 of it.
describe('the jump to the other section', function()
  H.use_repo()

  -- 'section text' of the list cursor's row, a commit row's text being its
  -- subject
  local function row()
    local view = H.screen().list_view
    local item = view:get_current_list_item()
    local text = item.node_type == 'commit' and item.value:match('.* %- (.*)$') or item.value
    return view:cursor_section() .. ' ' .. text
  end

  -- Put the list cursor on the row reading `text` in section `section`
  local function to_row(section, text)
    H.focus('list')
    local view = H.screen().list_view
    assert(view:move_to_item(function(item)
      local is_row = item.value == text or item.node_type == 'commit' and vim.endswith(item.value, text)
      return is_row and require('vgit.ui.fold_tree').section_of(item) == section
    end), text)
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })
    H.settle()
  end

  local function nothing_notes(notes)
    return vim.tbl_filter(function(note) return vim.startswith(note, 'Nothing') end, notes)
  end

  it('goes from the diff to the same file, at the hunk nearest the cursor line', function()
    H.open('file')
    -- Lines 5 and 40 seen, 20 and 55 unseen
    H.keys('s')
    H.keys('j')
    H.keys('s')
    eq({ 'unseen a/x.lua', '2/2 inside' }, { H.entry(), H.hunk() })

    -- From line 55 to line 40, and back to line 55
    H.keys('o')
    eq({ 'seen a/x.lua', '2/2 inside' }, { H.entry(), H.hunk() })
    H.assert_consistent()
    H.keys('o')
    eq({ 'unseen a/x.lua', '2/2 inside' }, { H.entry(), H.hunk() })

    -- From line 20 to line 5
    H.keys('k')
    H.keys('o')
    eq({ 'seen a/x.lua', '1/2 inside' }, { H.entry(), H.hunk() })
    H.assert_consistent()
    eq({}, H.errors)
  end)

  it('says so and stays put when the file has nothing in the other section', function()
    H.open('file')
    local notes = H.notifications()
    H.keys('o')
    eq('unseen a/x.lua', H.entry())

    H.keys('S')
    H.select('seen a/x.lua', 1)
    H.keys('o')
    eq('seen a/x.lua', H.entry())
    eq({ 'Nothing seen here yet', 'Nothing left unseen here' }, nothing_notes(notes))
    eq({}, H.errors)
  end)

  it('goes from a file row in the list to the same file', function()
    H.open('file')
    H.keys('s')
    to_row('unseen', 'x.lua')
    H.keys('o')
    eq({ 'seen a/x.lua', 'seen x.lua' }, { H.entry(), row() })
    H.keys('o')
    eq({ 'unseen a/x.lua', 'unseen x.lua' }, { H.entry(), row() })
    eq({}, H.errors)
  end)

  it('goes from a section or folder row to the same row, leaving the diff alone', function()
    H.open('file')
    H.keys('s')
    local entry = H.entry()
    local notes = H.notifications()

    to_row('unseen', 'Unseen')
    H.keys('o')
    eq('seen Seen', row())
    H.keys('o')
    eq('unseen Unseen', row())

    to_row('unseen', 'a')
    H.keys('o')
    eq('seen a', row())

    -- Nothing under docs is seen
    to_row('unseen', 'docs')
    H.keys('o')
    eq('unseen docs', row())
    eq({ 'Nothing seen here yet' }, nothing_notes(notes))
    eq(entry, H.entry())
    eq({}, H.errors)
  end)

  it('goes between a commit\'s two rows, and its files', function()
    H.open('commit')
    H.keys('s')
    eq('unseen a/x.lua @feat: add core', H.entry())

    -- From the diff: the file, whose commit expands in the other section
    H.keys('o')
    eq({ 'seen a/x.lua @feat: add core', '1/1 inside' }, { H.entry(), H.hunk() })
    eq('seen', H.screen().list_view:get_active_commit().section)
    H.assert_consistent()
    H.keys('o')
    eq('unseen a/x.lua @feat: add core', H.entry())
    H.assert_consistent()

    -- From a commit row: the commit's other row, which stays collapsed
    local notes = H.notifications()
    to_row('unseen', 'feat: add core')
    H.keys('o')
    eq('seen feat: add core', row())
    H.keys('o')
    eq('unseen feat: add core', row())
    eq({ 'unseen a/x.lua @feat: add core', 'unseen' }, { H.entry(), H.screen().list_view:get_active_commit().section })

    -- A commit with nothing seen
    to_row('unseen', 'feat: binary')
    H.keys('o')
    eq('unseen feat: binary', row())
    eq({ 'Nothing seen here yet' }, nothing_notes(notes))
    eq({}, H.errors)
  end)

  it('goes from a folder inside a commit to the same folder, expanding its commit', function()
    H.open('commit')
    H.keys('s')
    local notes = H.notifications()

    to_row('unseen', 'a')
    H.keys('o')
    eq({ 'seen a', 'seen' }, { row(), H.screen().list_view:get_active_commit().section })

    -- Nothing under src is seen
    H.select('unseen a/x.lua @feat: add core', 1)
    to_row('unseen', 'src')
    H.keys('o')
    eq({ 'unseen src', 'unseen' }, { row(), H.screen().list_view:get_active_commit().section })
    eq({ 'Nothing seen here yet' }, nothing_notes(notes))
    eq({}, H.errors)
  end)
end)
