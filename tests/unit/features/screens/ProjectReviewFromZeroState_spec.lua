-- Not a module path: plenary runs specs without the repo root on package.path
local review = dofile('tests/helpers/review.lua')
local console = require('vgit.core.console')
local persistence = require('vgit.features.screens.review_persistence')

local eq = assert.are.same
local run = review.run

local MODULE = 'vgit.features.screens.ProjectReviewFromZeroScreen.State'

describe('ProjectReviewFromZeroScreen State', function()
  local homes = review.use_temp_homes()
  local warnings, warn, read_object
  -- Every state made, so write-behind saves still queued can be stopped
  local made = {}

  before_each(function()
    warnings, warn, read_object = {}, console.warn, persistence.read_object
    console.warn = function(msg) warnings[#warnings + 1] = msg end
  end)
  after_each(function()
    console.warn, persistence.read_object = warn, read_object
    for _, state in ipairs(made) do
      if state._save_timer then
        state._save_timer:stop()
        state._save_timer:close()
        state._save_timer = nil
      end
    end
    made = {}
  end)

  -- The repo's state in a new session, with a session store of its own,
  -- loaded from disk
  local function session()
    package.loaded[MODULE] = nil
    local state = require(MODULE)({ repo_key = 'repo' })
    made[#made + 1] = state
    run(function() state:load_from_disk() end)
    return state
  end

  local function save(...)
    for _, state in ipairs({ ... }) do
      run(function() state:save() end)
    end
  end

  local function lines_of(state, path)
    local record = state:get_record(path)
    return record and record.lines
  end

  local function sorted(list)
    table.sort(list)
    return list
  end

  local function dir()
    return homes.state .. '/vgit/repo/.from_zero'
  end

  local function object_path(lines)
    return dir() .. '/objects/' .. persistence.hash_lines(lines)
  end

  local function read_json(name)
    return vim.json.decode(table.concat(vim.fn.readfile(dir() .. '/' .. name), '\n'))
  end

  -- The first line of each path's saved snapshot
  local function saved_lines()
    local lines = {}
    for path, entry in pairs(read_json('state').entries) do
      lines[path] = persistence.read_object('repo', '.from_zero', entry.approved)[1]
    end
    return lines
  end

  local memo = { blob = 'b10b', total = 4, read = 3, hunks = { { 2, 0, 3, 1 } } }

  describe('records:', function()
    it('sets, gets and removes a record', function()
      local state = session()
      eq(state:paths(), {})
      state:set_record('a.lua', { 'one', 'two' })

      local record = state:get_record('a.lua')
      eq({ record.lines, record.deleted, record.base_lines }, { { 'one', 'two' }, false, {} })
      eq(state:has_record('a.lua'), true)
      eq(state:paths(), { 'a.lua' })

      state:remove_record('a.lua')
      eq(state:get_record('a.lua'), nil)
      eq(state:has_record('a.lua'), false)
      eq(state:paths(), {})
      save(state)
    end)

    it('keeps whether the file is deleted from the trunk', function()
      local state = session()
      state:set_record('gone.lua', { 'x' }, true)
      eq(state:get_record('gone.lua').deleted, true)
      save(state)

      eq(session():get_record('gone.lua').deleted, true)
    end)

    it('moves a record to its new path, unless that has one', function()
      local state = session()
      state:set_record('a.lua', { 'a' })
      state:set_record('b.lua', { 'b' })

      state:move_record('a.lua', 'c.lua')
      eq({ state:has_record('a.lua'), lines_of(state, 'c.lua') }, { false, { 'a' } })
      state:move_record('c.lua', 'b.lua')
      eq({ lines_of(state, 'b.lua'), lines_of(state, 'c.lua') }, { { 'b' }, { 'a' } })
      state:move_record('none.lua', 'd.lua')
      eq(state:has_record('d.lua'), false)
      save(state)

      local reopened = session()
      eq(sorted(reopened:paths()), { 'b.lua', 'c.lua' })
      eq(lines_of(reopened, 'c.lua'), { 'a' })
    end)

    it('moves a record not loaded yet', function()
      local first = session()
      first:set_record('a.lua', { 'a' })
      save(first)

      local state = session()
      state:move_record('a.lua', 'b.lua')
      save(state)
      eq(lines_of(session(), 'b.lua'), { 'a' })
    end)

    it('keeps a memo per record, until its snapshot changes', function()
      local state = session()
      state:set_record('a.lua', { 'a' })
      state:set_memo('a.lua', memo)
      eq(state:get_memo('a.lua'), memo)

      state:set_memo('none.lua', memo)
      eq(state:get_memo('none.lua'), nil)
      eq(state:has_record('none.lua'), false)

      state:set_record('a.lua', { 'a', 'b' })
      eq(state:get_memo('a.lua'), nil)
      save(state)
    end)
  end)

  describe('on disk:', function()
    it("saves under .from_zero in the repo's state dir", function()
      local state = session()
      state:set_record('dir/ünï code.lua', { 'a', 'b' })
      state:set_record('x.lua', { 'x' }, true)
      state:set_memo('x.lua', memo)
      save(state)

      local data = read_json('state')
      eq(data.version, 1)
      eq(data.entries, {
        ['dir/ünï code.lua'] = { approved = persistence.hash_lines({ 'a', 'b' }) },
        ['x.lua'] = { approved = persistence.hash_lines({ 'x' }), deleted = true, memo = memo },
      })
      eq(vim.fn.readfile(object_path({ 'a', 'b' })), { 'a', 'b' })
      eq(vim.fn.readfile(object_path({ 'x' })), { 'x' })
      -- No .json, so nothing counts the dir as a branch's
      eq(vim.fn.glob(dir() .. '/*.json'), '')

      persistence.evict_lru('repo')
      eq(vim.fn.filereadable(dir() .. '/state'), 1)
    end)

    it('loads records in a new session only when asked for', function()
      local first = session()
      first:set_record('a.lua', { 'a' })
      first:set_record('b.lua', { 'b' })
      save(first)

      local reads = 0
      persistence.read_object = function(...)
        reads = reads + 1
        return read_object(...)
      end
      local state = session()
      eq({ state:has_record('a.lua'), sorted(state:paths()), reads }, { true, { 'a.lua', 'b.lua' }, 0 })
      eq(lines_of(state, 'a.lua'), { 'a' })
      eq(lines_of(state, 'a.lua'), { 'a' })
      eq(reads, 1)
    end)

    it('keeps the memo, synced commit, exclusions and position', function()
      local state = session()
      eq({ state:get_synced(), state:get_excluded(), state:get_position() }, { nil, {}, { type = 'unseen' } })

      local read_whole = { blob = 'f00d', total = 2, read = 2, hunks = {} }
      local position = { type = 'seen', filepath = 'a.lua', focus = 3 }
      state:set_record('a.lua', { 'a' })
      state:set_memo('a.lua', memo)
      state:set_record('b.lua', { 'b' })
      state:set_memo('b.lua', read_whole)
      state:set_synced('5ca1ab1e')
      state:set_excluded('vendor', true)
      state:set_excluded('docs/a.md', true)
      state:set_position(position)
      save(state)

      local reopened = session()
      eq(reopened:get_memo('a.lua'), memo)
      eq(reopened:get_memo('b.lua'), read_whole)
      eq(reopened:get_synced(), '5ca1ab1e')
      eq(reopened:get_excluded(), { vendor = true, ['docs/a.md'] = true })
      eq(reopened:get_position(), position)

      reopened:set_excluded('vendor', nil)
      eq(reopened:get_excluded(), { ['docs/a.md'] = true })
      save(reopened)
      eq(session():get_excluded(), { ['docs/a.md'] = true })
    end)

    it('makes a file unread again when its snapshot is lost', function()
      local first = session()
      first:set_record('a.lua', { 'a' })
      first:set_record('b.lua', { 'b' })
      save(first)
      vim.fn.delete(object_path({ 'a' }))

      local state = session()
      eq(state:has_record('a.lua'), true)
      eq(state:get_record('a.lua'), nil)
      eq(#warnings, 1)
      eq(state:has_record('a.lua'), false)
      eq(lines_of(state, 'b.lua'), { 'b' })

      save(state)
      eq(saved_lines(), { ['b.lua'] = 'b' })
    end)

    it('writes behind from its timer', function()
      local state = session()
      state:set_record('a.lua', { 'a' })
      local path = dir() .. '/state'
      assert(vim.wait(3000, function() return vim.loop.fs_stat(path) ~= nil end, 20), 'no write-behind save')
      eq(saved_lines(), { ['a.lua'] = 'a' })
    end)
  end)

  describe('concurrent sessions:', function()
    it("takes another session's changes to paths this one didn't change", function()
      local first = session()
      first:set_record('a.lua', { 'a' })
      first:set_record('b.lua', { 'b' })
      save(first)

      local this, other = session(), session()
      other:remove_record('a.lua')
      other:set_record('b.lua', { 'b2' })
      other:set_record('d.lua', { 'd' })
      save(other)
      this:set_record('c.lua', { 'c' })
      save(this)

      eq(saved_lines(), { ['b.lua'] = 'b2', ['c.lua'] = 'c', ['d.lua'] = 'd' })
      eq({ this:has_record('a.lua'), lines_of(this, 'b.lua') }, { false, { 'b2' } })
    end)

    it('keeps its own changes over the other session', function()
      local first = session()
      first:set_record('x.lua', { 'x' })
      save(first)

      local this, other = session(), session()
      other:set_record('a.lua', { 'theirs' })
      other:set_record('x.lua', { 'x2' })
      this:set_record('a.lua', { 'mine' })
      this:remove_record('x.lua')
      save(other, this)

      eq(saved_lines(), { ['a.lua'] = 'mine' })
    end)

    it("takes another session's memo for lines this one holds", function()
      local first = session()
      first:set_record('a.lua', { 'a' })
      save(first)

      local this, other = session(), session()
      eq(lines_of(this, 'a.lua'), { 'a' })
      other:set_memo('a.lua', memo)
      save(other)
      this:set_record('c.lua', { 'c' })
      save(this)

      eq(this:get_memo('a.lua'), memo)
      eq(read_json('state').entries['a.lua'].memo, memo)
    end)

    it("takes another session's synced commit, exclusions and position", function()
      local position = { type = 'seen', filepath = 'a.lua', focus = 1 }
      local this, other = session(), session()
      other:set_synced('5ca1ab1e')
      other:set_excluded('vendor', true)
      other:set_position(position)
      save(other)
      this:set_record('c.lua', { 'c' })
      save(this)

      eq({ this:get_synced(), this:get_excluded(), this:get_position() }, { '5ca1ab1e', { vendor = true }, position })
      local data = read_json('state')
      eq({ data.synced, data.excluded, data.position }, { '5ca1ab1e', { vendor = true }, position })
    end)

    it('merges exclusions by the path', function()
      local first = session()
      first:set_excluded('vendor', true)
      first:set_excluded('docs', true)
      save(first)

      local this, other = session(), session()
      other:set_excluded('vendor', nil)
      other:set_excluded('gen/a.lua', false)
      other:set_excluded('docs', false)
      save(other)
      this:set_excluded('docs', nil)
      this:set_excluded('src', true)
      save(this)

      local merged = { ['gen/a.lua'] = false, src = true }
      eq(read_json('state').excluded, merged)
      eq(this:get_excluded(), merged)
    end)

    it("keeps another session's exclusion when this one only moved", function()
      local this, other = session(), session()
      other:set_excluded('vendor', true)
      save(other)
      this:set_position({ type = 'seen', filepath = 'a.lua', focus = 1 })
      save(this)

      eq(read_json('state').excluded, { vendor = true })
      eq(this:get_excluded(), { vendor = true })
    end)
  end)

  describe('reset:', function()
    -- A session that read a.lua and b.lua, then c.lua without saving yet
    local function reset_session()
      local state = session()
      state:set_record('a.lua', { 'a' })
      state:set_record('b.lua', { 'b' })
      save(state)
      state:set_record('c.lua', { 'c' })
      run(function() state:reset() end)
      return state
    end

    it("backs up the state file, with this session's marks", function()
      local state = reset_session()
      eq(sorted(vim.tbl_keys(read_json('state.bak').entries)), { 'a.lua', 'b.lua', 'c.lua' })
      eq(state:paths(), {})

      save(state)
      eq(read_json('state').entries, {})
      eq(session():paths(), {})
    end)

    it('keeps the backup through a reset with nothing to lose', function()
      local state = reset_session()
      save(state)
      local backup = vim.fn.readfile(dir() .. '/state.bak')

      run(function() state:reset() end)
      save(state)
      eq(vim.fn.readfile(dir() .. '/state.bak'), backup)

      -- A reset with marks replaces it
      state:set_record('d.lua', { 'd' })
      run(function() state:reset() end)
      eq(vim.tbl_keys(read_json('state.bak').entries), { 'd.lua' })
      save(state)
    end)

    it("sweeps old objects but the backup's on the final save", function()
      local state = reset_session()
      state:set_record('d.lua', { 'd' })
      save(state)
      state:remove_record('d.lua')

      local objects = dir() .. '/objects'
      vim.fn.writefile({ 'young' }, objects .. '/young-stray')
      local old = os.time() - 7200
      for name in vim.fs.dir(objects) do
        if name ~= 'young-stray' then vim.loop.fs_utime(objects .. '/' .. name, old, old) end
      end

      -- A write-behind save doesn't sweep
      local stamp = persistence.file_stamp(dir() .. '/state')
      assert(
        vim.wait(3000, function() return persistence.file_stamp(dir() .. '/state') ~= stamp end, 20),
        'no write-behind save'
      )
      eq(vim.fn.filereadable(object_path({ 'd' })), 1)

      save(state)
      eq(vim.fn.filereadable(object_path({ 'd' })), 0)
      for _, lines in ipairs({ { 'a' }, { 'b' }, { 'c' } }) do
        eq(vim.fn.filereadable(object_path(lines)), 1)
      end
      eq(vim.fn.filereadable(objects .. '/young-stray'), 1)
    end)
  end)

  it('keeps an old object that is read again from a sweep', function()
    local state = session()
    state:set_record('a.lua', { 'a' })
    save(state)
    state:remove_record('a.lua')
    assert(vim.wait(3000, function() return next(read_json('state').entries) == nil end, 20), 'no write-behind save')

    local old = os.time() - 7200
    vim.loop.fs_utime(object_path({ 'a' }), old, old)
    state:set_record('a.lua', { 'a' })
    assert(vim.wait(3000, function() return next(read_json('state').entries) ~= nil end, 20), 'no write-behind save')
    assert(os.time() - vim.loop.fs_stat(object_path({ 'a' })).mtime.sec < 60, 'the object kept its old age')
  end)

  describe('unusable state files:', function()
    local function write_state(content)
      vim.fn.mkdir(dir(), 'p')
      vim.fn.writefile({ content }, dir() .. '/state')
    end

    it('leaves a file from a newer vgit untouched and stops saving', function()
      local newer = '{"version":2,"entries":{"a.lua":{"approved":"h"}}}'
      write_state(newer)

      local state = session()
      state:set_record('b.lua', { 'b' })
      save(state)
      state:set_record('c.lua', { 'c' })
      save(state)
      eq(vim.fn.readfile(dir() .. '/state'), { newer })
      eq(#warnings, 1)

      -- Nor does another screen of this session write it
      local again = getmetatable(state)({ repo_key = 'repo' })
      made[#made + 1] = again
      run(function() again:load_from_disk() end)
      again:set_record('d.lua', { 'd' })
      save(again)
      eq(vim.fn.readfile(dir() .. '/state'), { newer })
    end)

    it('leaves a newer file untouched whatever its shape', function()
      local newer = '{"version":2,"files":{"a.lua":"h"}}'
      write_state(newer)

      local state = session()
      state:set_record('b.lua', { 'b' })
      save(state)
      eq(vim.fn.readfile(dir() .. '/state'), { newer })
    end)

    it('stops saving once a newer vgit writes the file', function()
      local state = session()
      state:set_record('a.lua', { 'a' })
      save(state)

      local newer = '{"version":2,"entries":{}}'
      write_state(newer)
      state:set_record('b.lua', { 'b' })
      save(state)
      eq(vim.fn.readfile(dir() .. '/state'), { newer })
      eq(#warnings, 1)
    end)

    it('keeps the backup when a reset finds a newer file', function()
      local state = session()
      state:set_record('a.lua', { 'a' })
      run(function() state:reset() end)
      local backup = vim.fn.readfile(dir() .. '/state.bak')

      local newer = '{"version":2,"entries":{}}'
      write_state(newer)
      state:set_record('b.lua', { 'b' })
      run(function() state:reset() end)
      eq(vim.fn.readfile(dir() .. '/state.bak'), backup)
      eq(vim.fn.readfile(dir() .. '/state'), { newer })
    end)

    it('starts fresh from a corrupt file and replaces it on save', function()
      write_state('{"version":1,"entr')

      local state = session()
      eq(#warnings, 1)
      state:set_record('b.lua', { 'b' })
      save(state)
      eq(saved_lines(), { ['b.lua'] = 'b' })
    end)
  end)
end)
