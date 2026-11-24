local fs = require('vgit.core.fs')
local loop = require('vgit.core.loop')
local Diff = require('vgit.core.Diff')
local gitcli = require('vgit.git.gitcli')
local git_repo = require('vgit.git.git_repo')
local git_tree = require('vgit.git.git_tree')
local git_hunks = require('vgit.git.git_hunks')
local git_branch = require('vgit.git.git_branch')
local hunk_apply = require('vgit.features.screens.hunk_apply')
local ReviewModel = require('vgit.features.screens.ReviewModel')
local setting = require('vgit.settings.project_review_from_zero')
local State = require('vgit.features.screens.ProjectReviewFromZeroScreen.State')

--[[
  From-zero review model: the by-file review with nothing as its base and
  the trunk as its head. Every text file of the trunk is an item, whose id
  and record key are its path. Its base is the empty file, so its record is
  the lines read so far, its unseen view is the whole file with the unread
  lines as added ones, and its seen view is what was read.

  An item also has `blob`, the trunk's version of the file (nil once the
  trunk deleted a file with a record), `total`, its countable lines (see
  git_tree.line_counts), and `excluded`: an excluded file is in neither
  section and counts toward nothing, but keeps its record. A file is
  excluded if the trunk marks it as generated or the `exclude` setting names
  it, unless the review's state says otherwise for it or, failing that, for
  the nearest directory above it (see set_excluded).

  Two things keep a review of a whole repo cheap:

  - An item's contents load when it is shown (load_contents), not at fetch,
    and its filetype is detected then too.
  - Its record's memo (see State) answers for the list, and for the diff's
    hunks, while the trunk's blob is the one the memo was made against.
    Every item with a record has a current memo once fetch returns, and
    every mark replaces it.
]]

local Model = ReviewModel:extend()

Model.review_type = 'from_zero'

-- Every item's base
local EMPTY = {}

local function countable(line)
  return line:find(git_tree.COUNTABLE) ~= nil
end

local function count_countable(lines)
  local count = 0
  for _, line in ipairs(lines) do
    if countable(line) then count = count + 1 end
  end
  return count
end

-- Whether `line` is reading matter (see git_tree.line_counts)
Model.is_countable = countable

-- The listing of the trunk commit last fetched, which reopening the review
-- mostly finds where it was: { key, files, counts, generated }
local tree_cache = {}

-- List commit `rev`: its `files` and their countable line `counts` (see
-- git_tree), and the set of files its .gitattributes mark as `generated`.
-- Returns nil, err if git fails.
local function list_tree(reponame, rev)
  local key = reponame .. ':' .. rev
  if tree_cache.key == key then return tree_cache end

  local files, files_err = git_tree.files(reponame, rev)
  if not files then return nil, files_err end
  local counts, counts_err = git_tree.line_counts(reponame, rev)
  if not counts then return nil, counts_err end

  local filepaths = vim.tbl_map(function(file) return file.filepath end, files)
  -- An old git can't read the attributes of a commit: nothing is generated
  local generated = git_tree.generated(reponame, rev, filepaths) or {}

  tree_cache = { key = key, files = files, counts = counts, generated = generated }
  return tree_cache
end

-- The files of `tree` (see list_tree) excluded unless the state says
-- otherwise, as a set: the generated ones, and those the `exclude` setting
-- names. A glob without a slash goes by the file's name, as in a .gitignore.
local function auto_excluded(tree)
  local by_name, by_path = {}, {}
  for _, glob in ipairs(setting:get('exclude') or {}) do
    local globs = glob:find('/', 1, true) and by_path or by_name
    globs[#globs + 1] = vim.glob.to_lpeg(glob)
  end
  local function matches(globs, text)
    for _, glob in ipairs(globs) do
      if glob:match(text) then return true end
    end
    return false
  end

  local excluded = {}
  for _, file in ipairs(tree.files) do
    local filepath = file.filepath
    local named = matches(by_name, filepath:match('[^/]+$')) or matches(by_path, filepath)
    if named or tree.generated[filepath] then excluded[filepath] = true end
  end
  return excluded
end

-- A new item for the trunk's file at `filepath`. ReviewModel.new_item gives
-- an item a GitStatus, which detects the filetype: that is slow, and this
-- lists a whole repo. So `status` has only what the review reads of one: the
-- filepath, and the filetype once the file is shown (see get_filetype).
local function new_item(filepath, blob, total)
  return {
    id = filepath,
    record_key = filepath,
    filepath = filepath,
    status = { filepath = filepath },
    blob = blob,
    total = total,
    cache = {},
  }
end

-- The directory above `path`, or nil at the top
local function parent_of(path)
  return path:match('^(.*)/[^/]+$')
end

local function is_under(dir, filepath)
  return filepath:sub(1, #dir + 1) == dir .. '/'
end

-- Fetch the review of the trunk (`arg`, else detected): list its files,
-- follow the renames since the last fetch, and bring the memos of files that
-- changed under a record up to date. Must run in a coroutine. Returns the
-- entries, or nil, err.
function Model:fetch(arg)
  self.state = { layout_type = self.state.layout_type }

  loop.free_textlock()
  local reponame, repo_err = git_repo.discover()
  if repo_err then return nil, { 'Project has no .git folder' } end
  self.state.reponame = reponame

  local trunk, trunk_err = git_branch.trunk_target(reponame, arg)
  if not trunk then return nil, trunk_err end
  self.state.trunk = trunk
  git_branch.fetch_ref_if_stale(reponame, trunk.ref)

  local review_state = State({ repo_key = git_repo.get_name(reponame) })
  self.review_state = review_state
  review_state:load_from_disk()

  local tree, tree_err = list_tree(reponame, trunk.hash)
  if not tree then return nil, tree_err end

  -- A rewritten trunk may have lost the synced commit: its renames are missed
  local synced = review_state:get_synced()
  if synced and synced ~= trunk.hash then
    for from, to in pairs(git_tree.renames(reponame, synced, trunk.hash) or {}) do
      review_state:move_record(from, to)
    end
  end
  review_state:set_synced(trunk.hash)

  self.state.auto_excluded = auto_excluded(tree)

  local items, listed = {}, {}
  local function add(filepath, blob, total)
    listed[filepath] = true
    local item = new_item(filepath, blob, total)
    item.excluded = self:is_excluded(filepath)
    items[#items + 1] = item
  end
  for _, file in ipairs(tree.files) do
    local total = tree.counts[file.filepath]
    if total then add(file.filepath, file.blob, total) end
  end
  -- Read files the trunk has since deleted, or emptied of anything to read
  local gone = review_state:paths()
  table.sort(gone)
  for _, filepath in ipairs(gone) do
    if not listed[filepath] then add(filepath, nil, 0) end
  end
  if #items == 0 then return nil, { string.format('%s has no text files', trunk.ref) } end

  local _, load_err = self:load_stale(items)
  if load_err then return nil, load_err end

  self:set_items(items)
  return self.state.entries
end

-- Whether the state excludes (true) or includes (false) `path`: what it says
-- for the path, else for the nearest directory above. nil if it says nothing.
local function stated_exclusion(self, path)
  local stated = self.review_state:get_excluded()
  while path do
    if stated[path] ~= nil then return stated[path] end
    path = parent_of(path)
  end
  return nil
end

function Model:is_excluded(filepath)
  local stated = stated_exclusion(self, filepath)
  if stated ~= nil then return stated end
  return self.state.auto_excluded[filepath] == true
end

-- The items at or under `path`, a file or a directory
local function items_at(self, path)
  return vim.tbl_filter(function(item)
    return item.filepath == path or is_under(path, item.filepath)
  end, self.state.items)
end

-- Exclude `path`, a file or a directory with everything under it, from the
-- review, or include it again. The state keeps the fewest words that say so:
-- what it said at or under the path goes, and the path gets a word only if
-- the files wouldn't follow otherwise. Must run in a coroutine, as files
-- that come back may have changed under their records. Returns nil, err if
-- git fails.
function Model:set_excluded(path, excluded)
  local review_state = self.review_state
  for stated in pairs(vim.deepcopy(review_state:get_excluded())) do
    if stated == path or is_under(path, stated) then review_state:set_excluded(stated, nil) end
  end

  local items = items_at(self, path)
  local function follows(item)
    return self:is_excluded(item.filepath) == excluded
  end
  if not vim.iter(items):all(follows) then
    -- Including a directory that a directory above excludes takes a word for
    -- the directory. Otherwise only the files excluded by default hold out,
    -- and each gets its own, so the default still holds for files to come.
    if excluded or stated_exclusion(self, path) then
      review_state:set_excluded(path, excluded)
    else
      for _, item in ipairs(items) do
        if not follows(item) then review_state:set_excluded(item.filepath, false) end
      end
    end
  end

  for _, item in ipairs(items) do
    item.excluded, item.cache = self:is_excluded(item.filepath), {}
  end
  local _, err = self:load_stale(items)
  if err then return nil, err end

  self:rebuild_entries()
end

-- Load the contents of those of `items` whose record's memo isn't current,
-- which making another needs (see memo_of). An excluded file's memo isn't
-- asked for. Must run in a coroutine. Returns nil, err if git fails.
function Model:load_stale(items)
  local review_state = self.review_state
  return self:load_contents(vim.tbl_filter(function(item)
    local memo = review_state:get_memo(item.record_key)
    return not item.excluded and review_state:has_record(item.record_key) and not (memo and memo.blob == item.blob)
  end, items))
end

-- Load the trunk's version of each of `items` not loaded yet, in one
-- `git cat-file --batch`. Must run in a coroutine. Returns nil, err if git
-- fails.
function Model:load_contents(items)
  local missing, blobs = {}, {}
  for _, item in ipairs(items) do
    if not item.contents and item.blob then
      missing[#missing + 1] = item
      blobs[#blobs + 1] = item.blob
    elseif not item.contents then
      item.contents = { base = EMPTY, current = {}, current_deleted = true }
    end
  end
  if #missing == 0 then return end

  local results, err = gitcli.cat_file_batch(self.state.reponame, blobs)
  if err then return nil, err end
  for i, item in ipairs(missing) do
    local lines = results[i].lines or {}
    item.contents = { base = EMPTY, current = lines, current_deleted = false }
    -- git counted these by its own regex engine: Lua's count is the one the
    -- read lines are counted by
    item.total = count_countable(lines)
  end
end

-- Load the contents of the item behind entry `id`, which showing it needs.
-- Must run in a coroutine.
function Model:load_entry(id)
  local item = self.state.entry_items[id]
  if item then return self:load_contents({ item }) end
end

-- The current memo of `item`'s record, or nil if it has no record, or its
-- memo is stale and its contents aren't loaded to make another from
function Model:memo_of(item)
  local review_state = self.review_state
  if not review_state:has_record(item.record_key) then return nil end

  local memo = review_state:get_memo(item.record_key)
  if memo and memo.blob == item.blob then return memo end
  if not item.contents then return nil end

  -- The unseen diff is cached when a mark derived it, else made from the
  -- record, which a lost snapshot removes
  local diff = self:get_diff_for({ id = item.id .. '|unseen', type = 'unseen' })
  if not review_state:has_record(item.record_key) then return nil end

  local unread = 0
  for _, hunk in ipairs(diff.hunks) do
    local _, added = hunk:parse_diff()
    unread = unread + count_countable(added)
  end
  memo = { blob = item.blob, total = item.total, read = item.total - unread, hunks = git_hunks.to_ranges(diff.hunks) }
  review_state:set_memo(item.record_key, memo)
  return memo
end

-- A file with a record is seen, and unseen while its diff has hunks. One
-- without is unseen, unless the trunk has no such file any more. An excluded
-- file is neither.
function Model:flags_of(item)
  if item.cache.flags then return item.cache.flags end
  if item.excluded then
    item.cache.flags = { has_seen = false, has_unseen = false }
    return item.cache.flags
  end

  -- Making the memo can find the snapshot lost, which removes the record
  local memo = self:memo_of(item)
  local has_record = self.review_state:has_record(item.record_key)
  local has_unseen = item.blob ~= nil
  if memo then has_unseen = #memo.hunks > 0 end

  item.cache.flags = { has_seen = has_record, has_unseen = has_unseen }
  return item.cache.flags
end

-- The unseen view's hunks are the memo's while it is current
function Model:diff_hunks(item, entry_type, old_lines, new_lines)
  local memo = entry_type == 'unseen' and self.review_state:get_memo(item.record_key)
  local hunks = memo and memo.blob == item.blob and git_hunks.from_ranges(memo.hunks, old_lines, new_lines)
  return hunks or git_hunks.live(old_lines, new_lines)
end

-- Acknowledging a file the trunk deleted leaves nothing to keep of it
local function drop_acknowledged(self, item)
  local record = self.review_state:get_record(item.record_key)
  if not (record and record.deleted and #record.lines == 0) then return end

  self.review_state:remove_record(item.record_key)
  item.cache = {}
  self:rebuild_entries()
end

function Model:mark_selections(entry, selections)
  ReviewModel.mark_selections(self, entry, selections)
  drop_acknowledged(self, self:item_of(entry))
end

function Model:mark_file(entry)
  ReviewModel.mark_file(self, entry)
  drop_acknowledged(self, self:item_of(entry))
end

-- Unmark lines of an unseen entry's file where they show as read: `lnums`
-- is a set of the file's line numbers. Lines that aren't read stay as they
-- are.
function Model:unmark_lines(entry, lnums)
  if entry.type ~= 'unseen' then return end

  local item = self:item_of(entry)
  local record = self:reconcile_record(item)
  if not record then return end

  local current = item.contents.current
  local diff = self:get_diff_for(entry)
  local lines, hunks = hunk_apply.drop_context(record.lines, current, diff.hunks, lnums)
  if #lines == #record.lines then return end

  if #lines == 0 then
    self.review_state:remove_record(item.record_key)
  else
    self.review_state:set_record(item.record_key, lines, false)
  end

  item.cache = { unseen = Diff():generate(hunks, current, self.state.layout_type) }
  self:rebuild_entries()
end

-- The sections, and after them the excluded files' own, whose entries are
-- { type = 'excluded', filepath, status }: listed, but not entries to show
function Model:rebuild_entries()
  self.state.progress = nil
  ReviewModel.rebuild_entries(self)

  local excluded = {}
  for _, item in ipairs(self.state.items) do
    if item.excluded then
      excluded[#excluded + 1] = { type = 'excluded', filepath = item.filepath, status = item.status }
    end
  end
  if #excluded > 0 then
    table.insert(self.state.entries, { type = 'excluded', title = 'Excluded', entries = excluded })
  end
end

-- How many of `item`'s countable lines are read
local function read_of(self, item)
  local memo = self:memo_of(item)
  return memo and math.min(memo.read, item.total) or 0
end

-- The countable lines read and in all, as { read, total }, of every
-- directory by its path and of the whole review under ''. Excluded files
-- count toward neither.
local function progress(self)
  if self.state.progress then return self.state.progress end

  local by_dir = {}
  for _, item in ipairs(self.state.items) do
    if not item.excluded then
      local read = read_of(self, item)

      local dir = item.filepath
      repeat
        dir = parent_of(dir) or ''
        local sums = by_dir[dir] or { read = 0, total = 0 }
        sums.read, sums.total = sums.read + read, sums.total + item.total
        by_dir[dir] = sums
      until dir == ''
    end
  end

  self.state.progress = by_dir
  return by_dir
end

function Model:get_filetype()
  local entry = self:get_entry()
  if not entry then return nil end

  local status = entry.status
  status.filetype = status.filetype or fs.detect_filetype(status.filepath)
  return status.filetype
end

-- The countable lines read and in all, across the review
function Model:get_progress()
  local sums = progress(self)[''] or { read = 0, total = 0 }
  return sums.read, sums.total
end

-- The { read, total } countable lines of the directory at `path`
function Model:dir_info(path)
  return progress(self)[path] or { read = 0, total = 0 }
end

-- A listed file's { read, total } countable lines, and the `letter` its row
-- starts with: D once the trunk deleted the file, M while its unseen entry
-- holds lines that were read and the trunk has since changed or removed
function Model:file_info(entry)
  local item = self:item_of(entry)
  local memo = self:memo_of(item)

  local letter = not item.blob and 'D' or nil
  if item.blob and entry.type == 'unseen' and memo then
    for _, range in ipairs(memo.hunks) do
      if range[2] > 0 then letter = 'M' end
    end
  end
  return { read = read_of(self, item), total = item.total, letter = letter }
end

-- The files under directory `dir` that marking it (or unmarking it) changes
local function to_mark_under(self, dir, mark_as_seen)
  return vim.tbl_filter(function(item)
    if item.excluded or not is_under(dir, item.filepath) then return false end
    local flags = self:flags_of(item)
    if mark_as_seen then return flags.has_unseen end
    return flags.has_seen
  end, self.state.items)
end

-- How many files marking directory `dir` (or unmarking it) changes, and how
-- many countable lines of them become read (or unread)
function Model:count_under(dir, mark_as_seen)
  local items = to_mark_under(self, dir, mark_as_seen)
  local lines = 0
  for _, item in ipairs(items) do
    local read = read_of(self, item)
    lines = lines + (mark_as_seen and item.total - read or read)
  end
  return #items, lines
end

-- Mark every file under directory `dir` read, or unread. Must run in a
-- coroutine, as marking loads the files. Returns nil, err if git fails.
function Model:mark_under(dir, mark_as_seen)
  local items = to_mark_under(self, dir, mark_as_seen)
  if mark_as_seen then
    local _, err = self:load_contents(items)
    if err then return nil, err end
  end

  local review_state = self.review_state
  for _, item in ipairs(items) do
    local contents = item.contents
    -- A file the trunk deleted is acknowledged, which leaves nothing of it
    if mark_as_seen and not contents.current_deleted then
      review_state:set_record(item.record_key, contents.current, false)
      review_state:set_memo(item.record_key, { blob = item.blob, total = item.total, read = item.total, hunks = {} })
    else
      review_state:remove_record(item.record_key)
    end
    item.cache = {}
  end
  self:rebuild_entries()
end

local function with_separators(number)
  local digits = tostring(number)
  local grouped = digits:reverse():gsub('(%d%d%d)', '%1,'):reverse()
  return (grouped:gsub('^,', ''))
end

-- Header for the review list: the trunk, its commit, and the progress
function Model:get_list_title()
  local trunk = self.state.trunk
  local read, total = self:get_progress()
  return string.format(
    '%s @ %s · read %s of %s lines (%.1f%%)',
    trunk.ref,
    trunk.hash:sub(1, 7),
    with_separators(read),
    with_separators(total),
    total > 0 and 100 * read / total or 0
  )
end

function Model:group_entries(entries)
  return { entries = entries }
end

return Model
