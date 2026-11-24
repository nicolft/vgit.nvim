local icons = require('vgit.core.icons')
local BaseListView = require('vgit.ui.views.BaseListView')

--[[
  The from-zero review's list: its model's sections (Seen, Unseen, Excluded),
  each a tree of the trunk's directories.

  - A directory starts closed, as the tree is a whole repo's, and what was
    opened stays open across renders. Directories that hold nothing but one
    another share a row ('src/main/java').
  - A directory's row ends with how much of the directory is read, as does
    the row of a partly read file.
  - A file's row starts with M once the trunk changed lines that were read,
    and with D once the trunk deleted the file.

  props.entries() is the model's sections. props.file_info(entry) is a
  listed file's { read, total, letter } and props.dir_info(path) a
  directory's { read, total }, in countable lines.
]]

local ListView = BaseListView:extend()

local LETTER_HLS = { M = 'GitSignsChange', D = 'GitSignsDelete' }

-- How much is read, as a row's ending. Only nothing is 0% and only
-- everything is 100%.
local function percentage(read, total)
  local percent = math.floor(100 * read / total)
  if read < total then percent = math.min(percent, 99) end
  if read > 0 then percent = math.max(percent, 1) end
  return { text = string.format('%d%%', percent), hl = 'GitComment' }
end

-- The key a fold's open state is kept under: a section's type, and below it
-- a directory's path
local function fold_key(section_type, path)
  return path and section_type .. '/' .. path or section_type
end

local function folder_icon(item)
  return { icon = item.open and '' or '' }
end

local function file_node(self, entry, name)
  local icon, icon_hl = icons.get(entry.filepath, entry.filepath:match('%.([^./]+)$'))
  local info = entry.id and self.props.file_info(entry) or {}
  local partly_read = info.read and info.read > 0 and info.read < info.total

  return {
    id = entry.id,
    entry = entry,
    value = name,
    node_type = 'file',
    icon_before = icon and { icon = icon, hl = icon_hl } or nil,
    virtual_text = {
      -- Always there, so every file's name starts in the same column
      before = { text = info.letter or ' ', hl = LETTER_HLS[info.letter] },
      after = partly_read and percentage(info.read, info.total) or nil,
    },
  }
end

-- Folders first, then files, each by name
local function sort_items(items)
  table.sort(items, function(a, b)
    if (a.items ~= nil) ~= (b.items ~= nil) then return a.items ~= nil end
    return a.value < b.value
  end)
  for _, item in ipairs(items) do
    if item.items then sort_items(item.items) end
  end
end

-- Give a folder holding only another folder that one's row
local function join_chains(items)
  for _, item in ipairs(items) do
    if item.items then
      while #item.items == 1 and item.items[1].items do
        local child = item.items[1]
        item.value = item.value .. '/' .. child.value
        item.entry, item.items = child.entry, child.items
        vim.list_extend(item.paths, child.paths)
      end
      join_chains(item.items)
    end
  end
end

-- The tree of `section`'s entries: folder nodes down to file nodes
local function section_tree(self, section)
  local root, folder_items = {}, {}

  -- The items of the folder at `dir` (nil: the root), made on first use
  local function items_of(dir)
    if not dir then return root end
    if folder_items[dir] then return folder_items[dir] end

    local parent, name = dir:match('^(.*)/([^/]+)$')
    local siblings = items_of(parent)
    local node = {
      items = {},
      value = name or dir,
      node_type = 'folder',
      entry = { type = section.type, path = dir },
      -- The directories this row stands for (see join_chains)
      paths = { dir },
      icon_before = folder_icon,
    }
    siblings[#siblings + 1] = node
    folder_items[dir] = node.items
    return node.items
  end

  for _, entry in ipairs(section.entries) do
    local dir, name = entry.filepath:match('^(.*)/([^/]+)$')
    local items = items_of(dir)
    items[#items + 1] = file_node(self, entry, name or entry.filepath)
  end

  sort_items(root)
  join_chains(root)
  return root
end

-- Set each folder's open state and its percentage
local function finish_folders(self, section_type, items)
  for _, item in ipairs(items) do
    if item.items then
      local path = item.entry.path
      item.open = self.open[fold_key(section_type, path)] == true

      local info = section_type ~= 'excluded' and self.props.dir_info(path)
      if info and info.total > 0 then item.virtual_text = { after = percentage(info.read, info.total) } end
      finish_folders(self, section_type, item.items)
    end
  end
end

-- Note which folds of the tree on screen are open, by fold_key
local function keep_open_states(self)
  self.open = self.open or {}
  for _, section in ipairs(self.state.folds or {}) do
    local section_type = section.entry.type
    self.open[section_type] = section.open

    local function walk(items)
      for _, item in ipairs(items) do
        if item.items then
          for _, path in ipairs(item.paths) do
            self.open[fold_key(section_type, path)] = item.open
          end
          walk(item.items)
        end
      end
    end
    walk(section.items)
  end
end

function ListView:render()
  keep_open_states(self)

  local folds = {}
  for _, section in ipairs(self.props.entries()) do
    local items = section_tree(self, section)
    finish_folders(self, section.type, items)

    local open = self.open[section.type]
    -- The excluded files are out of the way until asked for
    if open == nil then open = section.type ~= 'excluded' end
    folds[#folds + 1] = {
      open = open,
      items = items,
      value = section.title,
      node_type = 'section',
      entry = { type = section.type },
    }
  end

  self:sync_folds(folds)
end

-- Move the cursor to the next/prev directory row on screen, wrapping.
-- Returns its item.
function ListView:jump_to_heading(direction)
  local component = self.scene:get('list')
  local from, count = component:get_lnum(), component:get_line_count()
  local delta = direction == 'next' and 1 or -1

  for offset = 1, count do
    local lnum = (from - 1 + offset * delta) % count + 1
    local item = self:get_list_item(lnum)
    if item and item.node_type == 'folder' then
      self:set_lnum(lnum)
      return item
    end
  end
end

return ListView
