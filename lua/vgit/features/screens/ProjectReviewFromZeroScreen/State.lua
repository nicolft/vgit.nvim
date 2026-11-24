local fs = require('vgit.core.fs')
local loop = require('vgit.core.loop')
local Object = require('vgit.core.Object')
local console = require('vgit.core.console')
local persistence = require('vgit.features.screens.review_persistence')

--[[
  State holds the from-zero review of a repo: per path, the approved snapshot
  (the lines read so far, in order), as ReviewState holds a branch review's.
  It answers to the same calls, so ReviewModel marks through either.

  It differs where a review of the whole trunk does:

  - One state per repo, whatever the branch, in a directory of its own:

      $XDG_STATE_HOME/vgit/<repo>/.from_zero/state
      $XDG_STATE_HOME/vgit/<repo>/.from_zero/objects/<sha256>

    No branch is named `.from_zero` (git forbids the leading dot), and the
    state file isn't a .json, so neither this vgit nor an older session
    counts the directory as a branch's: it is never evicted, and no branch's
    sweep deletes its objects.
  - Snapshots load when asked for. Fully read, the state holds every file of
    the repo, and a session shows few of them.
  - A record carries a memo: { blob, total, read, hunks }, the trunk blob its
    snapshot was last diffed against, that file's countable lines and how
    many of them are read, and the diff's hunks as { old start, old count,
    new start, new count }. While the trunk's blob is the memo's, the list
    needs neither the snapshot nor the file, and the diff shows the marks
    where they were made rather than where a fresh diff would place them.
  - The state also holds the trunk commit it was last synced to, the paths
    excluded or included by hand, and the last viewed spot.

  The state file is { version, synced, position, excluded = { [path] = true
  | false }, entries = { [path] = { approved, deleted, memo } } }.
]]

local State = Object:extend()

local BRANCH_KEY = '.from_zero'
local CURRENT_VERSION = 1
-- As ReviewState's
local SAVE_DELAY_MS = 1000
-- Unreferenced objects younger than this (seconds) survive a sweep: another
-- session may have written one a moment before the state file naming it
local SWEEP_AGE_SECS = 3600

-- Every record's base
local EMPTY = {}

-- State by repo, shared by every screen instance in this session
local state_store = {}

function State:constructor(opts)
  return {
    repo_key = opts.repo_key,
    persist = opts.repo_key ~= nil and opts.persist ~= false,
  }
end

local function get_state(self)
  local key = self.repo_key or ''
  if not state_store[key] then
    state_store[key] = {
      -- { hash, lines, deleted, base_lines, memo } by path, `lines` nil until
      -- asked for
      records = {},
      excluded = {},
      synced = nil,
      position = { type = 'unseen' },
      -- What changed since the last write, which wins over the file's
      -- version in sync_from_disk: record paths, excluded paths, and of the
      -- rest the fields ('synced', 'position')
      dirty = {},
      dirty_excluded = {},
      dirty_fields = {},
    }
  end
  return state_store[key]
end

local function get_dir(self)
  return persistence.get_branch_dir(self.repo_key, BRANCH_KEY)
end

local function get_path(self, name)
  return get_dir(self) .. '/' .. (name or 'state')
end

local function get_objects_dir(self)
  return get_dir(self) .. '/objects'
end

-- The decoded state file at `path`, or nil if there is none. Returns nil, err
-- when it can't be used, `err.keep` if it must not be overwritten either.
local function read_state_file(path)
  local fd = io.open(path, 'rb')
  if not fd then
    if not vim.loop.fs_stat(path) then return nil end
    return nil, { string.format('Failed to open %s', path), keep = true }
  end
  local content = fd:read('*a')
  fd:close()
  if not content then return nil, { string.format('Failed to read %s', path), keep = true } end

  local ok, data = pcall(vim.json.decode, content, { luanil = { object = true, array = true } })
  if not ok or type(data) ~= 'table' then return nil, { string.format('Failed to parse %s', path) } end
  -- Before its shape is looked at: a newer file may have another
  if type(data.version) == 'number' and data.version > CURRENT_VERSION then
    return nil, { string.format('%s is from a newer vgit (schema version %d)', path, data.version), keep = true }
  end
  if type(data.entries) ~= 'table' then return nil, { string.format('Failed to parse %s', path) } end
  return data
end

-- Merge the state file into the store if another session wrote (or deleted)
-- it since this one last read or wrote it. Everything this session hasn't
-- changed since takes the file's version. Returns nil, err if the file must
-- not be overwritten, and this session then stops saving.
local function sync_from_disk(self, state)
  local path = get_path(self)
  local disk_stamp = persistence.file_stamp(path)
  if disk_stamp == state.disk_stamp then return end

  local data, err = read_state_file(path)
  if err and err.keep then
    console.warn(string.format('%s; reading progress will not be saved this session', err[1]))
    self.persist = false
    return nil, err
  end
  state.disk_stamp = disk_stamp
  if err then
    console.warn(string.format('Ignoring from-zero review state: %s', err[1]))
    return
  end

  local entries = data and data.entries or {}
  local paths = {}
  for _, map in ipairs({ entries, state.records }) do
    for path_key in pairs(map) do
      if not state.dirty[path_key] then paths[path_key] = true end
    end
  end

  for path_key in pairs(paths) do
    local entry, record = entries[path_key], state.records[path_key]
    if type(entry) ~= 'table' or type(entry.approved) ~= 'string' then
      state.records[path_key] = nil
    elseif record and record.hash == entry.approved and record.deleted == (entry.deleted == true) then
      -- This session's lines stay loaded, under the file's memo
      record.memo = entry.memo
    else
      state.records[path_key] = {
        hash = entry.approved,
        deleted = entry.deleted == true,
        base_lines = EMPTY,
        memo = entry.memo,
      }
    end
  end

  data = data or {}
  if not state.dirty_fields.synced then state.synced = data.synced end
  if not state.dirty_fields.position then state.position = data.position or state.position end

  local excluded = type(data.excluded) == 'table' and data.excluded or {}
  for path_key in pairs(state.dirty_excluded) do
    excluded[path_key] = state.excluded[path_key]
  end
  state.excluded = excluded
end

-- Load state from disk. Must run in a coroutine. As ReviewState's, the
-- in-session store is the source of truth within a session.
function State:load_from_disk()
  if not self.persist then return end

  local state = get_state(self)
  if state.disk_stamp == persistence.file_stamp(get_path(self)) then return end

  loop.leave_fast_event()
  sync_from_disk(self, state)
end

-- The record for `path`: { lines, deleted, base_lines, memo }, or nil
-- (nothing of it is read). Reads the snapshot on first use; a snapshot lost
-- from disk makes the file unread again.
function State:get_record(path)
  local state = get_state(self)
  local record = state.records[path]
  if not record or record.lines then return record end

  record.lines = persistence.read_object(self.repo_key, BRANCH_KEY, record.hash)
  if record.lines then return record end

  console.warn(string.format('From-zero review: the lines read of %s are missing, so it is unread again', path))
  self:remove_record(path)
  return nil
end

-- Whether `path` has a record, without loading it
function State:has_record(path)
  return get_state(self).records[path] ~= nil
end

-- The paths with a record
function State:paths()
  return vim.tbl_keys(get_state(self).records)
end

-- Records are never modified once set, which lets saves cache their hashes.
-- `base_lines` is ReviewState's parameter: here the base is always empty.
function State:set_record(path, lines, deleted)
  local state = get_state(self)
  state.records[path] = { lines = lines, deleted = deleted == true, base_lines = EMPTY }
  state.dirty[path] = true
  self:schedule_save()
end

function State:remove_record(path)
  local state = get_state(self)
  state.records[path], state.dirty[path] = nil, true
  self:schedule_save()
end

-- Move the record of `from`, if any, to `to` (a rename), unless `to` has one
function State:move_record(from, to)
  local state = get_state(self)
  local record = state.records[from]
  if not record or state.records[to] then return end

  state.records[to], state.records[from] = record, nil
  state.dirty[from], state.dirty[to] = true, true
  self:schedule_save()
end

-- The memo of `path`'s record (see the header), or nil
function State:get_memo(path)
  local record = get_state(self).records[path]
  return record and record.memo
end

function State:set_memo(path, memo)
  local state = get_state(self)
  local record = state.records[path]
  if not record then return end

  record.memo, state.dirty[path] = memo, true
  self:schedule_save()
end

-- The trunk commit the records were last synced to, or nil
function State:get_synced()
  return get_state(self).synced
end

function State:set_synced(commit_hash)
  local state = get_state(self)
  if state.synced == commit_hash then return end
  state.synced, state.dirty_fields.synced = commit_hash, true
  self:schedule_save()
end

-- What was said by hand of files and directories, by path: true excludes
-- one from the review and false includes it. It must not be modified.
function State:get_excluded()
  return get_state(self).excluded
end

-- Say `excluded` (true or false) of `path`, or with nil nothing any more
function State:set_excluded(path, excluded)
  local state = get_state(self)
  if state.excluded[path] == excluded then return end
  state.excluded[path], state.dirty_excluded[path] = excluded, true
  self:schedule_save()
end

-- The last viewed spot: { type = 'seen'|'unseen', filepath, focus }
function State:set_position(position)
  local state = get_state(self)
  if vim.deep_equal(state.position, position) then return end
  state.position, state.dirty_fields.position = position, true
  self:schedule_save()
end

function State:get_position()
  return get_state(self).position
end

-- The object hashes the state file at `path` references
local function referenced_hashes(path, referenced)
  local data = read_state_file(path)
  for _, entry in pairs(data and data.entries or {}) do
    if type(entry) == 'table' and entry.approved then referenced[entry.approved] = true end
  end
end

-- Delete the objects that neither the state file nor the reset backup
-- references, once they are old enough (see SWEEP_AGE_SECS)
local function sweep_objects(self)
  local dir = get_objects_dir(self)
  local handle = vim.loop.fs_scandir(dir)
  if not handle then return end

  local referenced = {}
  referenced_hashes(get_path(self), referenced)
  referenced_hashes(get_path(self, 'state.bak'), referenced)

  local now = os.time()
  for name in function() return vim.loop.fs_scandir_next(handle) end do
    if not referenced[name] then
      local stat = vim.loop.fs_stat(dir .. '/' .. name)
      if stat and now - stat.mtime.sec > SWEEP_AGE_SECS then fs.remove_file(dir .. '/' .. name) end
    end
  end
end

-- Write the changed snapshots, then the state file referencing them, merging
-- in another session's writes first (see ReviewState's write_to_disk for the
-- interleavings). The final save also sweeps unreferenced objects.
local function write_to_disk(self, final)
  if not self.persist then return end

  loop.leave_fast_event()
  local state = get_state(self)

  local changed = {}
  for path in pairs(state.dirty) do
    local record = state.records[path]
    if record and record.lines then changed[path] = record end
  end
  local _, err = persistence.write_records(self.repo_key, BRANCH_KEY, changed)
  if not err then
    -- An object that was there already may be old enough for another
    -- session's sweep, which would delete it before the state file names it
    local objects_dir, now = get_objects_dir(self), os.time()
    for _, record in pairs(changed) do
      vim.loop.fs_utime(objects_dir .. '/' .. record.hash, now, now)
    end
    _, err = sync_from_disk(self, state)
  end
  if err then
    if not err.keep then console.warn(string.format('Failed to save from-zero review state: %s', err[1])) end
    return
  end

  local entries = {}
  for path, record in pairs(state.records) do
    entries[path] = { approved = record.hash, deleted = record.deleted or nil, memo = record.memo }
  end
  local data = {
    version = CURRENT_VERSION,
    synced = state.synced,
    position = state.position,
    excluded = next(state.excluded) and state.excluded or nil,
    -- An empty table would encode as a list
    entries = next(entries) and entries or vim.empty_dict(),
  }

  local stat
  stat, err = fs.write_file_atomic(get_path(self), { vim.json.encode(data) })
  if err then
    console.warn(string.format('Failed to save from-zero review state: %s', err[1]))
    return
  end
  state.dirty, state.dirty_excluded, state.dirty_fields = {}, {}, {}
  state.disk_stamp = persistence.stamp(stat)

  if final then sweep_objects(self) end
end

-- Reset the review: everything is unread again. The state file as it was is
-- kept as `state.bak`, with its snapshots, until the next reset that has
-- marks to lose.
function State:reset()
  local state = get_state(self)
  if self.persist and next(state.records) then
    -- The file must hold this session's marks before it is copied
    write_to_disk(self, false)
    -- Unless the save found a file that isn't this vgit's to back up
    local fd = self.persist and io.open(get_path(self), 'rb')
    local content = fd and fd:read('*a')
    if fd then fd:close() end
    if content then fs.write_file_atomic(get_path(self, 'state.bak'), { (content:gsub('\n$', '')) }) end
  end

  for path in pairs(state.records) do
    state.dirty[path] = true
  end
  state.records = {}
  self:schedule_save()
end

-- Queue a write-behind save, so marks reach disk without waiting for the
-- screen to close
function State:schedule_save()
  if self._save_timer or not self.persist then return end
  self._save_timer = vim.defer_fn(loop.coroutine(function()
    self._save_timer = nil
    write_to_disk(self, false)
  end), SAVE_DELAY_MS)
end

-- Save state to disk now, with the sweep, superseding any queued save
function State:save()
  if self._save_timer then
    self._save_timer:stop()
    self._save_timer:close()
    self._save_timer = nil
  end
  write_to_disk(self, true)
end

return State
