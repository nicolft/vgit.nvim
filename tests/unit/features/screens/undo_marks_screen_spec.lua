-- Not a module path: plenary runs specs without the repo root on package.path
local H = dofile('tests/helpers/review_screen.lua')

local eq = assert.are.same

-- Undo (<) and redo (>) of mark actions in the review screens. The by-file
-- review's a/x.lua changes lines 5, 20, 40 and 55 against main.
describe('undo and redo of marks', function()
  H.use_repo()

  local X_HUNKS = {
    { { 'x line 5' }, { 'x line 5 CHANGED' } },
    { { 'x line 20' }, { 'x line 20 C4' } },
    { { 'x line 40' }, { 'x line 40 CHANGED' } },
    { { 'x line 55' }, { 'x line 55 C4' } },
  }

  it('undoes a hunk mark back onto that hunk, and redoes it', function()
    H.open('file')
    H.keys('j')
    H.keys('s')
    eq({ X_HUNKS[2] }, H.hunks('seen a/x.lua'))

    H.keys('<')
    eq(nil, H.hunks('seen a/x.lua'))
    eq(X_HUNKS, H.hunks('unseen a/x.lua'))
    eq({ 'unseen a/x.lua', '2/4 inside' }, { H.entry(), H.hunk() })

    H.keys('>')
    eq({ X_HUNKS[2] }, H.hunks('seen a/x.lua'))
    eq({}, H.errors)
  end)

  it('undoes a whole-file mark and an unmark', function()
    H.open('file')
    H.keys('S')
    eq(X_HUNKS, H.hunks('seen a/x.lua'))
    H.select('seen a/x.lua', 1)
    H.keys('U')
    eq(nil, H.hunks('seen a/x.lua'))

    H.keys('<')
    eq(X_HUNKS, H.hunks('seen a/x.lua'))
    eq('seen a/x.lua', H.entry())
    H.keys('<')
    eq(nil, H.hunks('seen a/x.lua'))
    eq({ 'unseen a/x.lua', '1/4 inside' }, { H.entry(), H.hunk() })
    H.assert_consistent()
  end)

  it('undoes a reset in one step', function()
    H.open('file')
    H.keys('S')
    H.keys('s')
    local seen = { H.hunks('seen a/x.lua'), H.hunks('seen docs/README.md') }
    H.keys('R')
    eq({ nil, nil }, { H.hunks('seen a/x.lua'), H.hunks('seen docs/README.md') })

    H.keys('<')
    eq(seen, { H.hunks('seen a/x.lua'), H.hunks('seen docs/README.md') })
    H.assert_consistent()
  end)

  it('says when there is nothing to undo or redo, and a new mark drops redo', function()
    H.open('file')
    local notes = H.notifications()
    H.keys('<')
    H.keys('s')
    H.keys('<')
    H.keys('s')
    H.keys('>')
    -- Among the hunk position notes
    eq({ 'Nothing to undo', 'Nothing to redo' }, vim.tbl_filter(function(note)
      return vim.startswith(note, 'Nothing')
    end, notes))
  end)

  it('keeps the history across reopening, and saves what it restores', function()
    H.open('file')
    H.keys('s')
    H.close()

    H.open('file')
    eq({ X_HUNKS[1] }, H.hunks('seen a/x.lua'))
    H.keys('<')
    H.close()

    H.open('file')
    eq(nil, H.hunks('seen a/x.lua'))
    eq({}, H.errors)
  end)
end)
