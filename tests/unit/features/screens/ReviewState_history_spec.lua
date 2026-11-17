-- Not a module path: plenary runs specs without the repo root on package.path
local review = dofile('tests/helpers/review.lua')
local persistence = require('vgit.features.screens.review_persistence')

local eq = assert.are.same

describe('ReviewState undo history', function()
  review.use_temp_homes()

  local ReviewState
  before_each(function()
    ReviewState = review.fresh_review_state()
  end)

  local function review_state()
    local state = ReviewState({ repo_key = 'repo', branch_key = 'main', review_type = 'by_file' })
    -- A change id, so the state file keeps a.lua's tombstone
    state:reconcile_change_ids({ { key = 'a.lua', filepath = 'a.lua', change_id = 'zzzz' } })
    return state
  end

  -- a.lua as saved: its approved lines, 'removed' for a tombstone, or nil
  local function saved(state)
    state:save()
    local file = persistence.load('repo', 'main', 'by_file')
    if file and file.removed['a.lua'] then return 'removed' end
    local ref = file and file.records['a.lua']
    return ref and persistence.read_record('repo', 'main', ref).lines
  end

  it('swaps records and tombstones back and forth, and saves each', function()
    review.run(function()
      local state = review_state()
      state:push_undo({ 'a.lua' })
      state:set_record('a.lua', { 'approved' }, false, { 'base' })
      state:push_undo({ 'a.lua' })
      state:remove_record('a.lua')
      eq('removed', saved(state))

      assert(state:undo())
      eq({ 'approved' }, saved(state))
      assert(state:undo())
      eq(nil, saved(state))
      eq(nil, state:undo())

      assert(state:redo())
      eq({ 'approved' }, saved(state))
      assert(state:redo())
      eq('removed', saved(state))
      eq(nil, state:redo())
    end)
  end)

  it('drops the redo stack on a new action', function()
    local state = review_state()
    state:push_undo({ 'a.lua' }, { line = 1 })
    state:set_record('a.lua', { 'one' }, false, { 'base' })
    eq({ line = 1 }, state:undo().focus)

    state:push_undo({ 'a.lua' })
    state:set_record('a.lua', { 'two' }, false, { 'base' })
    eq(nil, state:redo())
  end)

  it('keeps the last 200 steps', function()
    local state = review_state()
    for i = 1, 205 do
      state:push_undo({ 'a.lua' })
      state:set_record('a.lua', { tostring(i) }, false, { 'base' })
    end
    local steps = 0
    while state:undo() do
      steps = steps + 1
    end
    eq(200, steps)
    eq({ '5' }, state:get_record('a.lua').lines)
  end)
end)
