-- Not a module path: plenary runs specs without the repo root on package.path
local review = dofile('tests/helpers/review.lua')
local git_hunks = require('vgit.git.git_hunks')
local hunk_apply = require('vgit.features.screens.hunk_apply')

local eq = assert.are.same

local live = git_hunks.live

-- Full-hunk selections for every hunk of a diff
local function all_hunks(hunks)
  local selections = {}
  for _, hunk in ipairs(hunks) do
    selections[#selections + 1] = { hunk = hunk, rows = nil }
  end
  return selections
end

describe('hunk_apply:', function()
  describe('lines_equal', function()
    it('compares line arrays', function()
      eq(hunk_apply.lines_equal({ 'a', 'b' }, { 'a', 'b' }), true)
      eq(hunk_apply.lines_equal({ 'a', 'b' }, { 'a' }), false)
      eq(hunk_apply.lines_equal({ 'a' }, { 'b' }), false)
      eq(hunk_apply.lines_equal({}, {}), true)
    end)
  end)

  describe('apply/reverse round trips', function()
    local cases = {
      { name = 'whole-file add', a = {}, b = { 'a', 'b', 'c' } },
      { name = 'whole-file delete', a = { 'a', 'b', 'c' }, b = {} },
      { name = 'change middle', a = { 'a', 'b', 'c' }, b = { 'a', 'B', 'c' } },
      { name = 'insert top', a = { 'a', 'b' }, b = { 'x', 'a', 'b' } },
      { name = 'insert bottom', a = { 'a', 'b' }, b = { 'a', 'b', 'x' } },
      { name = 'delete top', a = { 'a', 'b', 'c' }, b = { 'b', 'c' } },
      { name = 'uneven change', a = { 'a', 'b', 'c', 'd' }, b = { 'a', 'X', 'd' } },
      {
        name = 'mixed multi-hunk',
        a = { 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h' },
        b = { 'a', 'B', 'c', 'd', 'x', 'e', 'f', 'h', 'z' },
      },
    }

    for _, case in ipairs(cases) do
      it('applies all hunks to reach the new content (' .. case.name .. ')', function()
        local selections = all_hunks(live(case.a, case.b))
        eq(hunk_apply.apply_selections(case.a, selections, 'apply'), case.b)
      end)

      it('reverses all hunks to reach the old content (' .. case.name .. ')', function()
        local selections = all_hunks(live(case.a, case.b))
        eq(hunk_apply.apply_selections(case.b, selections, 'reverse'), case.a)
      end)
    end

    it('round-trips randomized contents', function()
      -- Deterministic LCG so failures are reproducible
      local rand = review.random(42)

      for _ = 1, 100 do
        local a, b = {}, {}
        for _ = 1, rand(30) do a[#a + 1] = 'line' .. rand(10) end
        for _ = 1, rand(30) do b[#b + 1] = 'line' .. rand(10) end

        local selections = all_hunks(live(a, b))
        eq(hunk_apply.apply_selections(a, selections, 'apply'), b)
        eq(hunk_apply.apply_selections(b, selections, 'reverse'), a)
      end
    end)
  end)

  describe('partial row application', function()
    it('applies selected rows of an add hunk', function()
      local a = { 'ctx1', 'ctx2' }
      local b = { 'ctx1', 'n1', 'n2', 'n3', 'n4', 'ctx2' }
      local hunks = live(a, b)
      eq(#hunks, 1)

      local out = hunk_apply.apply(a, hunks[1], { rows = { [1] = true, [2] = true } })
      eq(out, { 'ctx1', 'n1', 'n2', 'ctx2' })

      -- Marking the remainder converges to b
      local rest = live(out, b)
      eq(hunk_apply.apply(out, rest[1], nil), b)
    end)

    it('applies a selected row of a change hunk (pairs removed/added)', function()
      local a = { 'A', 'B', 'ctx' }
      local b = { 'A2', 'B2', 'ctx' }
      local hunks = live(a, b)

      local out = hunk_apply.apply(a, hunks[1], { rows = { [1] = true } })
      eq(out, { 'A2', 'B', 'ctx' })
    end)

    it('reverses a selected row from the seen side', function()
      local a = { 'A', 'B', 'ctx' }
      local approved = { 'A2', 'B', 'ctx' }
      local seen_hunks = live(a, approved)

      eq(hunk_apply.reverse(approved, seen_hunks[1], { rows = { [1] = true } }), a)
    end)

    it('applies a selected row of a delete hunk', function()
      local a = { 'ctx', 'd1', 'd2', 'd3' }
      local hunks = live(a, { 'ctx' })

      eq(hunk_apply.apply(a, hunks[1], { rows = { [2] = true } }), { 'ctx', 'd1', 'd3' })
    end)

    it('handles uneven change hunks (added rows without removed pair)', function()
      local a = { 'r1', 'r2', 'ctx' }
      local b = { 'a1', 'a2', 'a3', 'ctx' }
      local hunks = live(a, b)

      eq(hunk_apply.apply(a, hunks[1], { rows = { [3] = true } }), { 'r1', 'r2', 'a3', 'ctx' })
      eq(hunk_apply.apply(a, hunks[1], { rows = { [1] = true, [3] = true } }), { 'a1', 'r2', 'a3', 'ctx' })
    end)
  end)

  describe('partial line application', function()
    -- Hunk lines picked by index
    local function pick(removed, added)
      local function set(indices)
        local result = {}
        for _, i in ipairs(indices) do
          result[i] = true
        end
        return result
      end
      return { lines = { removed = set(removed), added = set(added) } }
    end

    it('keeps unselected removed lines ahead of selected added lines', function()
      local a = { 'r1', 'r2', 'r3', 'ctx' }
      local b = { 'a1', 'a2', 'ctx' }
      local hunks = live(a, b)

      eq(hunk_apply.apply(a, hunks[1], pick({ 2 }, { 1 })), { 'r1', 'r3', 'a1', 'ctx' })
      eq(hunk_apply.apply(a, hunks[1], pick({ 1, 2, 3 }, {})), { 'ctx' })
      eq(hunk_apply.apply(a, hunks[1], pick({}, { 2 })), { 'r1', 'r2', 'r3', 'a2', 'ctx' })
    end)

    it('reverts selected lines from the seen side', function()
      local base = { 'r1', 'r2', 'ctx' }
      local approved = { 'a1', 'a2', 'ctx' }
      local seen_hunks = live(base, approved)

      -- Restore r2 and drop a1: the kept added line stays ahead of it
      eq(hunk_apply.reverse(approved, seen_hunks[1], pick({ 2 }, { 1 })), { 'a2', 'r2', 'ctx' })
    end)

    it('leaves selected added lines as context in the remaining diff', function()
      local old = { 'r1', 'r2', 'ctx' }
      local new = { 'a1', 'a2', 'a3', 'ctx' }
      local hunks = live(old, new)
      local selections = { vim.tbl_extend('force', { hunk = hunks[1] }, pick({ 1 }, { 2 })) }

      local applied = hunk_apply.apply_selections(old, selections, 'apply')
      eq(applied, { 'r2', 'a2', 'ctx' })

      local remaining = hunk_apply.remaining(hunks, selections, 'apply')
      eq(vim.tbl_map(function(hunk) return hunk.diff end, remaining), { { '-r2', '+a1' }, { '+a3' } })
      eq(hunk_apply.apply_selections(applied, all_hunks(remaining), 'apply'), new)
    end)
  end)

  describe('incremental marking', function()
    it('converges to current by marking one hunk at a time', function()
      local base = { 'a', 'b', 'c', 'd', 'e' }
      local current = { 'a', 'B', 'c', 'x', 'd', 'E' }
      local approved = base

      for _ = 1, 10 do
        local hunks = live(approved, current)
        if #hunks == 0 then break end
        approved = hunk_apply.apply(approved, hunks[1], nil)
      end

      eq(approved, current)
    end)
  end)

  describe('rebase', function()
    -- Rebase diff(old_base -> approved) onto new_base
    local function rebase(old_base, approved, new_base)
      return hunk_apply.rebase(live(old_base, approved), old_base, new_base)
    end

    it('reproduces approved when the base is unchanged', function()
      local old_base = { 'a', 'b', 'c', 'd' }
      local approved = { 'a', 'B', 'c', 'd', 'x' }

      local out, dropped = rebase(old_base, approved, old_base)
      eq(out, approved)
      eq(dropped, 0)
    end)

    it('carries the approved delta across unrelated insertions above', function()
      local old_base = { 'fn one', 'fn two', 'fn three' }
      local approved = { 'fn one', 'fn TWO', 'fn three' }
      local new_base = { 'header', 'import', 'fn one', 'fn two', 'fn three' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'header', 'import', 'fn one', 'fn TWO', 'fn three' })
      eq(dropped, 0)
    end)

    it('survives rename-style drift on unrelated lines', function()
      -- An ancestor commit renamed get_address; the approved delta elsewhere
      -- must survive without showing the rename as seen/unseen drift.
      local old_base = { 'fn get_address', 'call get_address', 'fn other', 'unrelated' }
      local approved = { 'fn get_address', 'call get_address', 'fn other_v2', 'unrelated' }
      local new_base = { 'fn get_next_unused_address', 'call get_next_unused_address', 'fn other', 'unrelated' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'fn get_next_unused_address', 'call get_next_unused_address', 'fn other_v2', 'unrelated' })
      eq(dropped, 0)
    end)

    it('drops only the conflicted hunk, keeping the rest approved', function()
      local old_base = { 'top', 'x1', 'mid1', 'mid2', 'mid3', 'bottom', 'y1' }
      -- Two approved hunks: change x1 -> X1 and y1 -> Y1
      local approved = { 'top', 'X1', 'mid1', 'mid2', 'mid3', 'bottom', 'Y1' }
      -- New base rewrote y1's region; x1's region is intact
      local new_base = { 'top', 'x1', 'mid1', 'mid2', 'mid3', 'bottom', 'y1-rewritten' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'top', 'X1', 'mid1', 'mid2', 'mid3', 'bottom', 'y1-rewritten' })
      eq(dropped, 1)
    end)

    it('relocates a pure insertion by its context', function()
      local old_base = { 'a', 'b', 'c' }
      local approved = { 'a', 'b', 'inserted', 'c' }
      local new_base = { 'pre1', 'pre2', 'a', 'b', 'c', 'post' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'pre1', 'pre2', 'a', 'b', 'inserted', 'c', 'post' })
      eq(dropped, 0)
    end)

    it('keeps a pure insertion the new base already has', function()
      -- The approved log() was squashed into the parent commit
      local old_base = { 'fn a() {', '}', 'fn b() {', '}' }
      local approved = { 'fn a() {', '  log()', '}', 'fn b() {', '}' }
      local new_base = { 'fn a() {', '  log()', '}', 'fn b() {', '  x()', '}' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, new_base)
      eq(dropped, 0)
    end)

    it('still inserts a line repeating its neighbor', function()
      local old_base = { 'a', '}', 'b', 'c' }
      local approved = { 'a', '}', '}', 'b', 'c' }
      local new_base = { 'z', 'a', '}', 'b', 'c' }

      eq(rebase(old_base, approved, new_base), { 'z', 'a', '}', '}', 'b', 'c' })
    end)

    it('drops a pure insertion whose context vanished', function()
      local old_base = { 'a', 'b', 'c' }
      local approved = { 'a', 'b', 'inserted', 'c' }
      local new_base = { 'x', 'y', 'z' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, new_base)
      eq(dropped, 1)
    end)

    it('disambiguates repeated content by context', function()
      local old_base = { 'ctxA', 'dup', 'ctxB', 'dup', 'ctxC' }
      -- Approve a change to the second dup (between ctxB and ctxC)
      local approved = { 'ctxA', 'dup', 'ctxB', 'DUP', 'ctxC' }
      local new_base = { 'new-top', 'ctxA', 'dup', 'ctxB', 'dup', 'ctxC' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'new-top', 'ctxA', 'dup', 'ctxB', 'DUP', 'ctxC' })
      eq(dropped, 0)
    end)

    it('keeps an approved deletion whose region is intact in the new base', function()
      local old_base = { 'a', 'b' }
      local approved = {}
      local new_base = { 'a', 'b', 'c' }

      -- a,b stay deleted (approved); the appended c reverts to unseen
      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, { 'c' })
      eq(dropped, 0)
    end)

    it('drops an approved deletion whose region changed', function()
      local old_base = { 'a', 'b' }
      local approved = {}
      local new_base = { 'a', 'B-changed', 'c' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, new_base)
      eq(dropped, 1)
    end)

    it('drops an approved whole-file addition onto a diverged base', function()
      local old_base = {}
      local approved = { 'mine1', 'mine2' }
      local new_base = { 'theirs' }

      local out, dropped = rebase(old_base, approved, new_base)
      eq(out, new_base)
      eq(dropped, 1)
    end)

    it('keeps an approved whole-file addition on a still-empty base', function()
      local old_base = {}
      local approved = { 'mine1', 'mine2' }

      local out, dropped = rebase(old_base, approved, {})
      eq(out, approved)
      eq(dropped, 0)
    end)

    it('reproduces approved for randomized diffs on an unchanged base', function()
      local rand = review.random(1337)

      for _ = 1, 100 do
        local a, b = {}, {}
        for _ = 1, rand(30) do a[#a + 1] = 'line' .. rand(10) end
        for _ = 1, rand(30) do b[#b + 1] = 'line' .. rand(10) end

        local out, dropped = rebase(a, b, a)
        eq(out, b)
        eq(dropped, 0)
      end
    end)

    it('reproduces a base that already has the approved delta', function()
      local rand = review.random(2024)

      -- Unique lines, so a dropped hunk can't find its region elsewhere
      for i = 1, 100 do
        local a, b = {}, {}
        for j = 1, rand(30) do a[#a + 1] = 'line' .. j end
        for j = 1, #a do
          local choice = rand(4)
          if choice == 1 then b[#b + 1] = string.format('new%d.%d', i, j) end
          if choice ~= 2 then b[#b + 1] = a[j] end
        end

        eq(rebase(a, b, b), b)
      end
    end)
  end)
  describe('remaining', function()
    local function headers(hunks)
      local out = {}
      for i, hunk in ipairs(hunks) do out[i] = hunk.header end
      return out
    end

    it('keeps marked rows in place where a re-diff would slide them', function()
      -- An inserted block holding two copies of a closing pair; marking the
      -- first copy must leave it as context there, not on the second copy.
      local base = { 'top', 'end' }
      local current = { 'top', 'x1', 'x2', 'close', '}', 'y1', 'y2', 'y3', 'close', '}', 'end' }
      local hunks = live(base, current)
      local selections = { { hunk = hunks[1], rows = { [3] = true, [4] = true } } }

      local approved = hunk_apply.apply_selections(base, selections, 'apply')
      eq(approved, { 'top', 'close', '}', 'end' })

      local remaining = hunk_apply.remaining(hunks, selections, 'apply')
      eq(headers(remaining), { '@@ -1,0 +2,2 @@', '@@ -3,0 +6,5 @@' })
      eq(hunk_apply.apply_selections(approved, all_hunks(remaining), 'apply'), current)
    end)

    it('splits a change hunk around a marked row and shifts later hunks', function()
      local old = { 'a', 'b', 'c', 'd', 'e', 'f' }
      local new = { 'A', 'B', 'C', 'd', 'e', 'F', 'g' }
      local hunks = live(old, new)
      local selections = { { hunk = hunks[1], rows = { [2] = true } } }

      local remaining = hunk_apply.remaining(hunks, selections, 'apply')
      eq(headers(remaining), { '@@ -1,1 +1,1 @@', '@@ -3,1 +3,1 @@', '@@ -6,1 +6,2 @@' })
      eq(remaining[1].diff, { '-a', '+A' })
      eq(remaining[2].diff, { '-c', '+C' })
      eq(remaining[3].diff, { '-f', '+F', '+g' })
    end)

    it('merges runs split only by an applied pure deletion', function()
      -- Row 2 pairs removed 'b' with nothing; applying it leaves no line on
      -- either side, so the rows around it stay one hunk.
      local old = { 'a', 'b', 'c' }
      local new = { 'A' }
      local hunks = live(old, new)
      local selections = { { hunk = hunks[1], rows = { [2] = true } } }

      local remaining = hunk_apply.remaining(hunks, selections, 'apply')
      eq(headers(remaining), { '@@ -1,2 +1,1 @@' })
      eq(remaining[1].diff, { '-a', '-c', '+A' })
    end)

    it('derives the seen diff left after unmarking rows', function()
      local base = { 'a', 'b', 'c' }
      local approved = { 'a', 'x', 'y', 'c' }
      local hunks = live(base, approved)
      local selections = { { hunk = hunks[1], rows = { [1] = true } } }

      local rolled_back = hunk_apply.apply_selections(approved, selections, 'reverse')
      eq(rolled_back, { 'a', 'b', 'y', 'c' })

      local remaining = hunk_apply.remaining(hunks, selections, 'reverse')
      eq(headers(remaining), { '@@ -2,0 +3,1 @@' })
      eq(remaining[1].diff, { '+y' })
      eq(hunk_apply.apply_selections(rolled_back, all_hunks(remaining), 'reverse'), base)
    end)

    it('is a valid diff for randomized selections in both directions', function()
      local rand = review.random(7)

      -- A random subset of 1..n, as a set
      local function subset(n)
        local set = {}
        for i = 1, n do
          if rand(2) == 1 then set[i] = true end
        end
        return set
      end

      for _ = 1, 400 do
        local a, b = {}, {}
        for _ = 1, rand(30) do a[#a + 1] = 'line' .. rand(6) end
        for _ = 1, rand(30) do b[#b + 1] = 'line' .. rand(6) end

        -- Select all, random rows, or random lines of some hunks, leaving
        -- others untouched
        local hunks = live(a, b)
        local selections = {}
        for _, hunk in ipairs(hunks) do
          local removed, added = hunk:parse_diff()
          local choice = rand(4)
          if choice == 1 then
            selections[#selections + 1] = { hunk = hunk }
          elseif choice == 2 then
            selections[#selections + 1] = { hunk = hunk, rows = subset(math.max(#removed, #added)) }
          elseif choice == 3 then
            local lines = { removed = subset(#removed), added = subset(#added) }
            selections[#selections + 1] = { hunk = hunk, lines = lines }
          end
        end

        local applied = hunk_apply.apply_selections(a, selections, 'apply')
        local forward = hunk_apply.remaining(hunks, selections, 'apply')
        eq(hunk_apply.apply_selections(applied, all_hunks(forward), 'apply'), b)
        eq(hunk_apply.apply_selections(b, all_hunks(forward), 'reverse'), applied)

        local reverted = hunk_apply.apply_selections(b, selections, 'reverse')
        local backward = hunk_apply.remaining(hunks, selections, 'reverse')
        eq(hunk_apply.apply_selections(a, all_hunks(backward), 'apply'), reverted)
        eq(hunk_apply.apply_selections(reverted, all_hunks(backward), 'reverse'), a)
      end
    end)
  end)
end)

describe('hunk_apply.drop_context:', function()
  -- What hunks show: each one's header and diff lines
  local function shown(hunks)
    return vim.tbl_map(function(hunk) return { hunk.header, hunk.diff } end, hunks)
  end

  local function as_set(list)
    local set = {}
    for _, n in ipairs(list) do
      set[n] = true
    end
    return set
  end

  -- Drop the new-side lines `list` from old, checking that the hunks left
  -- are a diff of old' -> new. Returns old' and what its hunks show.
  local function drop(old, new, list, hunks)
    local old_out, hunks_out = hunk_apply.drop_context(old, new, hunks or live(old, new), as_set(list))
    local rebuilt = git_hunks.from_ranges(git_hunks.to_ranges(hunks_out), old_out, new)
    assert(rebuilt, "not a diff of old' -> new")
    eq(shown(rebuilt), shown(hunks_out))
    eq(hunk_apply.apply_selections(old_out, all_hunks(hunks_out), 'apply'), new)
    return old_out, shown(hunks_out)
  end

  local new = { '1', '2', '3', '4', '5', '6', '7', '8', '9' }
  -- All but lines 3 and 7 read, so the diff adds those
  local old = { '1', '2', '4', '5', '6', '8', '9' }

  it('joins a dropped line to the hunk below it', function()
    local old_out, hunks = drop(old, new, { 2 })
    eq(old_out, { '1', '4', '5', '6', '8', '9' })
    eq(hunks, { { '@@ -1,0 +2,2 @@', { '+2', '+3' } }, { '@@ -4,0 +7,1 @@', { '+7' } } })
  end)

  it('joins a dropped line to the hunk above it', function()
    local old_out, hunks = drop(old, new, { 4 })
    eq(old_out, { '1', '2', '5', '6', '8', '9' })
    eq(hunks, { { '@@ -2,0 +3,2 @@', { '+3', '+4' } }, { '@@ -4,0 +7,1 @@', { '+7' } } })
  end)

  it('joins the hunks on both sides of the dropped lines', function()
    local old_out, hunks = drop(old, new, { 4, 5, 6 })
    eq(old_out, { '1', '2', '8', '9' })
    eq(hunks, { { '@@ -2,0 +3,5 @@', { '+3', '+4', '+5', '+6', '+7' } } })
  end)

  it('makes a hunk of a dropped line between read ones', function()
    local old_out, hunks = drop(old, new, { 5 })
    eq(old_out, { '1', '2', '4', '6', '8', '9' })
    eq(hunks, {
      { '@@ -2,0 +3,1 @@', { '+3' } },
      { '@@ -3,0 +5,1 @@', { '+5' } },
      { '@@ -4,0 +7,1 @@', { '+7' } },
    })
  end)

  it('drops the first and the last line', function()
    local old_out, hunks = drop(old, new, { 1, 9 })
    eq(old_out, { '2', '4', '5', '6', '8' })
    eq(hunks, {
      { '@@ -0,0 +1,1 @@', { '+1' } },
      { '@@ -1,0 +3,1 @@', { '+3' } },
      { '@@ -4,0 +7,1 @@', { '+7' } },
      { '@@ -5,0 +9,1 @@', { '+9' } },
    })
  end)

  it('ignores lines that are not read', function()
    eq({ drop(old, new, { 3, 7, 42 }) }, { old, shown(live(old, new)) })
    eq({ drop(old, new, {}) }, { old, shown(live(old, new)) })

    local old_out, hunks = drop(old, new, { 3, 5 })
    eq(old_out, { '1', '2', '4', '6', '8', '9' })
    eq(#hunks, 3)
  end)

  it('leaves nothing when every line is dropped', function()
    local old_out, hunks = drop(old, new, { 1, 2, 3, 4, 5, 6, 7, 8, 9 })
    eq(old_out, {})
    eq(hunks, { { '@@ -0,0 +1,9 @@', { '+1', '+2', '+3', '+4', '+5', '+6', '+7', '+8', '+9' } } })
  end)

  it('keeps the lines a change hunk removes', function()
    local stale = { '1', '2', 'X', '4', '5' }
    local current = { '1', '2', '3', '4', '5' }

    local old_out, hunks = drop(stale, current, { 2 })
    eq(old_out, { '1', 'X', '4', '5' })
    eq(hunks, { { '@@ -2,1 +2,2 @@', { '-X', '+2', '+3' } } })

    old_out, hunks = drop(stale, current, { 4 })
    eq(old_out, { '1', '2', 'X', '5' })
    eq(hunks, { { '@@ -3,1 +3,2 @@', { '-X', '+3', '+4' } } })
  end)

  it('joins dropped lines to a pure deletion', function()
    local stale = { '1', 'X', '2', '3' }
    local current = { '1', '2', '3' }

    local old_out, hunks = drop(stale, current, { 1 })
    eq(old_out, { 'X', '2', '3' })
    eq(hunks, { { '@@ -1,1 +1,1 @@', { '-X', '+1' } } })

    old_out, hunks = drop(stale, current, { 2 })
    eq(old_out, { '1', 'X', '3' })
    eq(hunks, { { '@@ -2,1 +2,1 @@', { '-X', '+2' } } })
  end)

  it('follows the hunks it is given, not a fresh diff', function()
    -- The read `}` is the file's second `}` (line 5) in one diff, its first
    -- (line 3) in the other
    local read = { 'top', '}', 'end' }
    local current = { 'top', 'x', '}', 'y', '}', 'end' }
    local on_second = git_hunks.from_ranges({ { 1, 0, 2, 3 } }, read, current)
    local on_first = git_hunks.from_ranges({ { 1, 0, 2, 1 }, { 2, 0, 4, 2 } }, read, current)
    local all_added = { { '@@ -1,0 +2,4 @@', { '+x', '+}', '+y', '+}' } } }

    eq({ drop(read, current, { 5 }, on_second) }, { { 'top', 'end' }, all_added })
    eq({ drop(read, current, { 3 }, on_second) }, { read, shown(on_second) })
    eq({ drop(read, current, { 3 }, on_first) }, { { 'top', 'end' }, all_added })
    eq({ drop(read, current, { 5 }, on_first) }, { read, shown(on_first) })
  end)

  describe('randomized', function()
    -- The new-side line of each old line the hunks leave unchanged
    local function context_lines(hunks, old_count)
      local new_of, o, n = {}, 1, 1
      local function walk(o_end)
        while o < o_end do
          new_of[o] = n
          o, n = o + 1, n + 1
        end
      end
      for _, range in ipairs(git_hunks.to_ranges(hunks)) do
        local start_o, count_o, _, count_n = unpack(range)
        walk(count_o == 0 and start_o + 1 or start_o)
        o, n = o + count_o, n + count_n
      end
      walk(old_count + 1)
      return new_of
    end

    local function total(hunks, side)
      local sum = 0
      for _, hunk in ipairs(hunks) do
        sum = sum + hunk.stat[side]
      end
      return sum
    end

    -- Drop random lines from a random snapshot of `new`, made by `snapshot`,
    -- and check the result against the snapshot without those lines. Returns
    -- old' and its hunks.
    local function check(rand, new, snapshot)
      local old = snapshot(new)
      local hunks = live(old, new)
      local lnums = {}
      for n = 1, #new do
        if rand(3) == 1 then lnums[n] = true end
      end

      local new_of = context_lines(hunks, #old)
      local expected, dropped = {}, 0
      for o, line in ipairs(old) do
        if new_of[o] and lnums[new_of[o]] then
          dropped = dropped + 1
        else
          expected[#expected + 1] = line
        end
      end

      local old_out, hunks_out = hunk_apply.drop_context(old, new, hunks, lnums)
      eq(old_out, expected)
      local rebuilt = git_hunks.from_ranges(git_hunks.to_ranges(hunks_out), old_out, new)
      assert(rebuilt, "not a diff of old' -> new")
      eq(shown(rebuilt), shown(hunks_out))
      eq(total(hunks_out, 'added'), total(hunks, 'added') + dropped)
      eq(total(hunks_out, 'removed'), total(hunks, 'removed'))

      -- Dropped lines join the hunks beside them, so a read line parts any two
      local ranges = git_hunks.to_ranges(hunks_out)
      for i = 2, #ranges do
        local before, after = ranges[i - 1], ranges[i]
        local before_end = before[2] == 0 and before[1] or before[1] + before[2] - 1
        local after_start = after[2] == 0 and after[1] + 1 or after[1]
        assert(after_start > before_end + 1, 'hunks touch: ' .. vim.inspect(ranges))
      end
      return old_out, hunks_out
    end

    it('matches the snapshot without the dropped lines', function()
      local rand = review.random(3)
      -- Some of the lines, in order, among stale ones the file no longer has
      local function snapshot(lines)
        local old = {}
        for _, line in ipairs(lines) do
          if rand(4) == 1 then old[#old + 1] = 'stale' .. rand(2) end
          if rand(2) == 1 then old[#old + 1] = line end
        end
        return old
      end

      for _ = 1, 500 do
        local new = {}
        for _ = 1, rand(30) - 1 do
          new[#new + 1] = 'l' .. rand(4)
        end
        check(rand, new, snapshot)
      end
    end)

    it('matches a fresh diff when no line repeats', function()
      local rand = review.random(9)
      local stale = 0
      local function snapshot(lines)
        local old = {}
        for _, line in ipairs(lines) do
          if rand(4) == 1 then
            stale = stale + 1
            old[#old + 1] = 'stale' .. stale
          end
          if rand(2) == 1 then old[#old + 1] = line end
        end
        return old
      end

      for _ = 1, 300 do
        local new = {}
        for i = 1, rand(30) - 1 do
          new[i] = 'u' .. i
        end
        local old_out, hunks_out = check(rand, new, snapshot)
        eq(shown(hunks_out), shown(live(old_out, new)))
      end
    end)
  end)
end)
