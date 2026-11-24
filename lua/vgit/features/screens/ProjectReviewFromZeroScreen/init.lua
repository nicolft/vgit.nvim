local fs = require('vgit.core.fs')
local event = require('vgit.core.event')
local Window = require('vgit.core.Window')
local console = require('vgit.core.console')
local dimensions = require('vgit.ui.dimensions')
local file_navigation = require('vgit.features.screens.file_navigation')
local ProjectReviewScreen = require('vgit.features.screens.ProjectReviewScreen')
local Model = require('vgit.features.screens.ProjectReviewFromZeroScreen.Model')
local ListView = require('vgit.features.screens.ProjectReviewFromZeroScreen.ListView')
local setting = require('vgit.settings.project_review_from_zero')

--[[
  The from-zero review screen: the by-file screen over the whole trunk (see
  its Model). An unseen entry shows a file whole, its unread lines as added
  ones, so the diff pane is where the file is read:

  - j/k are plain motions there. J/K step between unread stretches, as j/k
    step between hunks in the other reviews.
  - s/u mark and unmark by the line: the cursor's, as many as the count, or
    the visual selection. One key never marks lines the cursor wasn't on,
    but for the blank and bracket-only lines right below them, which nobody
    reads for themselves. The cursor then moves below the lines, so pressing
    the key again carries on down the file.
  - u unmarks where the line is read, in the unseen view too, so a slip of s
    is undone in place.

  The list is a tree of the whole repo (see its ListView), so there j/k move
  by the row, J/K between directories, S/U on a directory's row mark all
  under it once confirmed, and x excludes the row's file or directory from
  the review, or includes it again.

  Unlike the other reviews' jobs (see ProjectReviewScreen), one of these
  waits on git when it shows a file not loaded yet, or marks or includes
  files. Keys typed meanwhile queue behind it, and it checks for a destroyed
  screen once git returns.
]]

local ProjectReviewFromZeroScreen = ProjectReviewScreen:extend()

function ProjectReviewFromZeroScreen:constructor(opts)
  local base = ProjectReviewScreen.constructor(self)
  base.name = 'Project Review From Zero Screen'
  base.model = Model(opts)
  base.setting = setting

  base.list_view = ListView(base.scene, {
    entries = function()
      return base.model:get_entries()
    end,
    file_info = function(entry)
      return base.model:file_info(entry)
    end,
    dir_info = function(path)
      return base.model:dir_info(path)
    end,
  })

  ProjectReviewScreen.init_views(base)
  -- Its diffs are files to read
  base.diff_view.props.reading = function()
    return true
  end

  return base
end

-- List on the left, a fixed `cols` wide (list_width without cols; drag the
-- boundary to change it), diff on the right
function ProjectReviewFromZeroScreen:plot_views(cols)
  local list_pct, diff_pct, list_cols = dimensions.fixed_split(cols or setting:get('list_width'))
  self.list_view.plot = { row = 1, width = list_pct }
  self.diff_view.plot = { row = 1, col = list_pct, width = diff_pct }
  self.list_cols = list_cols
end

-- Labels of its own, as a key's description says more than the bar has room for
function ProjectReviewFromZeroScreen:help_keymaps(keymaps)
  local function key(name)
    local keymap = keymaps[name]
    return type(keymap) == 'table' and keymap.key or keymap
  end
  return {
    { 'Mark lines',      key('mark_hunk') },
    { 'Mark file/dir',   key('mark_file') },
    { 'Unmark lines',    key('unmark_hunk') },
    { 'Unmark file/dir', key('unmark_file') },
    { 'Exclude',         key('exclude') },
    { 'Reset',           key('reset') },
    { 'Next unread',     key('jump_section_next') },
  }
end

-- An entry's file loads when it is first shown
function ProjectReviewFromZeroScreen:show_entry(id, hunk)
  local _, err = self.model:load_entry(id)
  if self._destroyed then return end
  if err then return console.error(err) end

  ProjectReviewScreen.show_entry(self, id, hunk)
end

function ProjectReviewFromZeroScreen:diff_motion_keymaps(keymaps, job)
  return {
    { mode = 'n', mapping = keymaps.jump_section_next, handler = job(function() self:step_hunk('next') end) },
    { mode = 'n', mapping = keymaps.jump_section_prev, handler = job(function() self:step_hunk('prev') end) },
  }
end

-- Re-render entry `id` in place and put the cursor on file line `lnum`,
-- else on `row`, scrolling only if that is out of view
function ProjectReviewFromZeroScreen:reshow_at(id, lnum, row)
  self.list_view:reveal(id)
  self.diff_view:save_viewport()
  self.model:set_entry_id(id)
  self.diff_view:render()

  local target = lnum and self.diff_view:find_diff_line_for_source(lnum) or row
  local last = self.scene:get('current'):get_line_count()
  self.diff_view:set_lnum(math.max(1, math.min(target, last)), 'smart')
end

-- s/u over the diff rows [top, bot], and over the lines right below them
-- that nobody reads for themselves. Marking takes the unread lines among
-- them; unmarking takes the read ones, in either view. The cursor lands
-- below the rows, or where the file went once nothing of this view is left.
function ProjectReviewFromZeroScreen:mark_rows(mark_as_seen, top, bot)
  local entry = self.model:get_entry()
  local diff = self.diff_view:get_diff()
  if not entry or not diff then return end

  local diff_view = self.diff_view
  -- The text of the current pane's rows
  local texts = self.model:get_layout_type() == 'split' and diff.current_lines or diff.lines
  -- A read line of the unseen view has no change; every other line to mark
  -- or unmark is an added one
  local in_place = entry.type == 'unseen' and not mark_as_seen
  local function takes(row)
    local shown = diff_view:get_row(row)
    if not shown then return false end
    if in_place then return shown.type == nil end
    return shown.type == 'add'
  end
  if takes(bot) then
    while takes(bot + 1) and not Model.is_countable(texts[bot + 1]) do
      bot = bot + 1
    end
  end

  -- Where the cursor goes: the first file line below the rows
  local below_lnum
  local below = bot + 1
  while not below_lnum and diff_view:get_row(below) do
    below_lnum = diff_view:get_row(below).lnum
    below = below + 1
  end

  if in_place then
    local lnums = {}
    for row = top, bot do
      local shown = diff_view:get_row(row)
      if shown and shown.type == nil and shown.lnum then lnums[shown.lnum] = true end
    end
    if next(lnums) then
      self.model:unmark_lines(entry, lnums)
      self:render_list()
    end
    return self:reshow_at(entry.id, below_lnum, bot + 1)
  end

  local selections = entry.type == (mark_as_seen and 'unseen' or 'seen') and self:range_selections(top, bot)
  if not selections then return self:reshow_at(entry.id, below_lnum, bot + 1) end

  local next_id = file_navigation.next_of_type(self.list_view:file_nodes(), entry.id, entry.type)
  self:apply_mark(entry, mark_as_seen, selections)

  if self.model:lookup(entry.id) then
    -- A seen view loses the unmarked rows, so the row below moves up to `top`
    if mark_as_seen then return self:reshow_at(entry.id, below_lnum, bot + 1) end
    return self:reshow_at(entry.id, nil, top)
  end
  if self:select(next_id, 1) then return end
  self:select(self.model:sibling_id(entry), 1)
end

-- s/u: the cursor's line, and `count` lines in all
function ProjectReviewFromZeroScreen:mark_hunk(mark_as_seen, _, count)
  local row = self.scene:get('current'):get_lnum()
  self:mark_rows(mark_as_seen, row, row + (count or 1) - 1)
end

-- Visual s/u over diff rows [top, bot]
function ProjectReviewFromZeroScreen:mark_range(mark_as_seen, top, bot)
  self:mark_rows(mark_as_seen, top, bot)
end

-- In the list j/k move by the row, as its closed directories are rows to
-- stop on. From the diff a step past a file's edge goes to the next file.
function ProjectReviewFromZeroScreen:step_file(direction, from_list)
  if not from_list then return ProjectReviewScreen.step_file(self, direction) end

  self.list_view:move(direction == 'next' and 'down' or 'up')
  self:show_list_item()
end

-- Show what the list and the diff hold after a change to many files: the
-- cursor's row keeps its place in the list, and the diff takes its file, or
-- on another row goes on with the entry it shows, if that is still one
function ProjectReviewFromZeroScreen:refresh()
  self:render_list()

  local item = self.list_view:move()
  if item and item.id then return self:show_entry(item.id, 1) end
  self.diff_view:render()
end

local function confirmed(prompt)
  local decision = console.input(prompt):lower()
  return decision == 'y' or decision == 'yes'
end

-- S/U on a directory's row: mark all under it read, or unread, once confirmed
function ProjectReviewFromZeroScreen:mark_directory(dir, mark_as_seen)
  local files, lines = self.model:count_under(dir, mark_as_seen)
  if files == 0 then return end

  local prompt = string.format(
    '%s %s/: %d file%s, %d line%s? (y/N) ',
    mark_as_seen and 'Mark all read under' or 'Unmark all under',
    dir,
    files,
    files == 1 and '' or 's',
    lines,
    lines == 1 and '' or 's'
  )
  if not confirmed(prompt) then return end

  local _, err = self.model:mark_under(dir, mark_as_seen)
  if self._destroyed then return end
  if err then return console.error(err) end
  self:refresh()
end

-- S/U. In the list they act on the cursor's row: a directory's marks all
-- under it, and a row that is no entry (a section's, an excluded file's)
-- marks nothing.
function ProjectReviewFromZeroScreen:mark(mark_as_seen, selections)
  local item = self:focused_pane() == 'list' and self.list_view:get_current_list_item()
  if item and item.node_type == 'folder' then return self:mark_directory(item.entry.path, mark_as_seen) end
  if item and not item.id then return end

  ProjectReviewScreen.mark(self, mark_as_seen, selections)
end

-- x in the list: exclude the row's file or directory from the review, or
-- from the excluded section include it again
function ProjectReviewFromZeroScreen:toggle_excluded()
  local item = self.list_view:get_current_list_item()
  local path = item and (item.entry.path or item.entry.filepath)
  if not path then return end

  local _, err = self.model:set_excluded(path, item.entry.type ~= 'excluded')
  if self._destroyed then return end
  if err then return console.error(err) end
  self:refresh()
end

function ProjectReviewFromZeroScreen:setup_mark_keymaps(keymaps, job)
  ProjectReviewScreen.setup_mark_keymaps(self, keymaps, job)

  self.list_view:set_keymap({
    { mode = 'n', mapping = keymaps.exclude, handler = job(function() self:toggle_excluded() end) },
  })
end

-- Entry to open on, and whether it is the source buffer's file: that file's
-- unseen entry, else its seen one, else the same of the file last viewed,
-- else the first unseen entry
function ProjectReviewFromZeroScreen:initial_entry_id(buffer)
  local name = buffer:get_name()
  local source = name ~= '' and fs.make_relative(self.model:get_reponame(), name) or nil
  local position = self.model:get_review_state():get_position()

  local function entry_of(filepath, entry_type)
    local other = entry_type == 'seen' and 'unseen' or 'seen'
    for _, id in ipairs({ filepath .. '|' .. entry_type, filepath .. '|' .. other }) do
      if self.model:lookup(id) then return id end
    end
  end

  local source_id = source and entry_of(source, 'unseen')
  if source_id then return source_id, true end

  local saved_id = position.filepath and entry_of(position.filepath, position.type or 'unseen')
  return saved_id or self:first_entry_id(), false
end

-- Enter: open the working tree's file at the cursor's line
function ProjectReviewFromZeroScreen:open_file()
  local filepath = self.model:get_abs_filepath()
  if not filepath then return end
  if not fs.exists(filepath) then return console.info('File is not in the working tree') end

  local lnum = self:focused_pane() == 'diff' and self.diff_view:get_file_lnum()
  self:destroy()
  fs.open(filepath)
  if lnum then Window(0):set_lnum(lnum):position_cursor('center') end
  event.emit('VGitSync')
end

return ProjectReviewFromZeroScreen
