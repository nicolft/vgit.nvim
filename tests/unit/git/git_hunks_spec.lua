-- Not a module path: plenary runs specs without the repo root on package.path
local review = dofile('tests/helpers/review.lua')
local git_hunks = require('vgit.git.git_hunks')

local eq = assert.are.same

local function numbered(n)
  local lines = {}
  for i = 1, n do
    lines[i] = 'line ' .. i
  end
  return lines
end

describe('git_hunks.live:', function()
  it('diffs files of thousands of lines, NULs included', function()
    local old = numbered(6000)
    local new = vim.list_slice(old)
    new[5500] = 'changed\0with a NUL'

    local hunks = git_hunks.live(old, new)
    eq(#hunks, 1)
    eq(hunks[1].diff, { '-line 5500', '+changed\0with a NUL' })
  end)

  it('diffs a large deletion from the old side', function()
    local hunks = git_hunks.live(numbered(20000), {})
    eq(#hunks, 1)
    eq(hunks[1].stat, { added = 0, removed = 20000 })
  end)

  it('returns no hunks for two empty sides', function()
    eq(git_hunks.live({}, {}), {})
  end)
end)

describe('git_hunks.to_ranges and from_ranges:', function()
  local live = git_hunks.live

  -- What a hunk shows: its header and diff lines
  local function shown(hunks)
    return vim.tbl_map(function(hunk) return { hunk.header, hunk.diff } end, hunks)
  end

  local function round_trip(old, new)
    local hunks = live(old, new)
    eq(shown(git_hunks.from_ranges(git_hunks.to_ranges(hunks), old, new)), shown(hunks))
  end

  it('round-trips fixed diffs', function()
    round_trip({}, {})
    round_trip({}, { 'a', 'b' })
    round_trip({ 'a', 'b' }, {})
    round_trip({ 'a', 'b', 'c' }, { 'a', 'b', 'c' })
    round_trip({ 'a', 'b' }, { 'x', 'a', 'b' })
    round_trip({ 'a', 'b' }, { 'a', 'b', 'x' })
    round_trip({ 'a', 'b', 'c' }, { 'b' })
    round_trip({ 'a', 'b', 'c', 'd' }, { 'a', 'X', 'd', 'e' })
  end)

  it('round-trips randomized diffs', function()
    local rand = review.random(5)
    for _ = 1, 300 do
      local old, new = {}, {}
      for _ = 1, rand(25) - 1 do old[#old + 1] = 'l' .. rand(6) end
      for _ = 1, rand(25) - 1 do new[#new + 1] = 'l' .. rand(6) end
      round_trip(old, new)
    end
  end)

  it('gives each range as old start, old count, new start, new count', function()
    local hunks = live({ 'a', 'b', 'c', 'd' }, { 'x', 'a', 'c', 'D' })
    eq(git_hunks.to_ranges(hunks), { { 0, 0, 1, 1 }, { 2, 1, 2, 0 }, { 4, 1, 4, 1 } })
  end)

  it('keeps a diff that aligns repeated lines differently than a fresh one', function()
    -- The read `}` could be either `}` of the file: both are diffs of it
    local old = { 'top', '}', 'end' }
    local new = { 'top', 'x', '}', 'y', '}', 'end' }

    local first = git_hunks.from_ranges({ { 1, 0, 2, 1 }, { 2, 0, 4, 2 } }, old, new)
    eq(shown(first), { { '@@ -1,0 +2,1 @@', { '+x' } }, { '@@ -2,0 +4,2 @@', { '+y', '+}' } } })

    local second = git_hunks.from_ranges({ { 1, 0, 2, 3 } }, old, new)
    eq(shown(second), { { '@@ -1,0 +2,3 @@', { '+x', '+}', '+y' } } })
  end)

  it('rejects ranges that are not a diff of the arrays', function()
    local old = { 'a', 'b', 'c', 'd' }
    local new = { 'a', 'B', 'c', 'd', 'e' }
    -- The diff: b -> B, and e added at the end
    local ranges = { { 2, 1, 2, 1 }, { 4, 0, 5, 1 } }
    eq(#git_hunks.from_ranges(ranges, old, new), 2)

    local function rejects(bad)
      eq(git_hunks.from_ranges(bad, old, new), nil)
    end
    -- Out of order, and overlapping
    rejects({ ranges[2], ranges[1] })
    rejects({ { 2, 2, 2, 1 }, { 3, 1, 2, 1 }, { 4, 0, 5, 1 } })
    -- Out of bounds on either side
    rejects({ { 2, 1, 2, 1 }, { 4, 0, 5, 2 } })
    rejects({ { 2, 1, 2, 1 }, { 5, 1, 5, 1 } })
    -- Lines left as context that differ
    rejects({ { 4, 0, 5, 1 } })
    rejects({ { 1, 1, 1, 1 }, { 4, 0, 5, 1 } })
    -- Sides that disagree on where a range starts
    rejects({ { 2, 1, 3, 1 }, { 4, 0, 5, 1 } })
    rejects({ { 3, 1, 2, 1 }, { 4, 0, 5, 1 } })
    -- Lines left over at the end of either side
    rejects({ ranges[1] })
    eq(git_hunks.from_ranges({ { 1, 1, 1, 1 } }, { 'a', 'b' }, { 'A' }), nil)
  end)

  it('rejects the ranges of another diff', function()
    -- A memo's ranges, once the file they were made for has changed
    local old = { 'a', 'b', 'c' }
    local ranges = git_hunks.to_ranges(live(old, { 'a', 'x', 'b', 'c' }))
    eq(git_hunks.from_ranges(ranges, old, { 'a', 'x', 'b', 'c', 'd' }), nil)
    eq(git_hunks.from_ranges(ranges, old, { 'z', 'x', 'b', 'c' }), nil)
    eq(git_hunks.from_ranges(ranges, old, { 'a', 'b', 'c' }), nil)
  end)

  it('takes no ranges as no diff', function()
    eq(git_hunks.from_ranges({}, {}, {}), {})
    eq(git_hunks.from_ranges({}, { 'a', 'b' }, { 'a', 'b' }), {})
    eq(git_hunks.from_ranges({}, { 'a', 'b' }, { 'a', 'c' }), nil)
    eq(git_hunks.from_ranges({}, { 'a' }, { 'a', 'b' }), nil)
    eq(git_hunks.from_ranges({}, { 'a', 'b' }, { 'a' }), nil)
    eq(git_hunks.from_ranges({}, {}, { 'a' }), nil)
  end)
end)
