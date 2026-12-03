local fold_tree = require('vgit.ui.fold_tree')

local eq = assert.are.same

local function file(id)
  return { id = id, value = id }
end

local function fold(value, items, open)
  return { value = value, items = items, open = open ~= false }
end

local function ids(nodes)
  return vim.tbl_map(function(node) return node.id end, nodes)
end

local function values(nodes)
  return vim.tbl_map(function(node) return node.value end, nodes)
end

describe('fold_tree:', function()
  -- Seen > a > a.lua; Unseen > (collapsed) commit > b > b.lua, c.lua
  local folds

  before_each(function()
    folds = {
      fold('Seen', { fold('a', { file('a.lua') }) }),
      fold('Unseen', {
        fold('commit', { fold('b', { file('b.lua') }), file('c.lua') }, false),
      }),
    }
  end)

  describe('file_nodes', function()
    it('lists file nodes in display order, collapsed folds included', function()
      eq({ 'a.lua', 'b.lua', 'c.lua' }, ids(fold_tree.file_nodes(folds)))
    end)

    it('is empty without folds', function()
      eq({}, fold_tree.file_nodes(nil))
    end)
  end)

  describe('first_file', function()
    it('is the node itself for a file', function()
      local node = folds[1].items[1].items[1]
      eq(node, fold_tree.first_file(node))
    end)

    it('is the first file under a fold, collapsed or not', function()
      eq('a.lua', fold_tree.first_file(folds[1]).id)
      eq('b.lua', fold_tree.first_file(folds[2]).id)
    end)

    it('is nil for a fold without files', function()
      eq(nil, fold_tree.first_file(fold('empty', {})))
    end)
  end)

  describe('path_to', function()
    it('returns the nodes from the root down to the file', function()
      eq({ 'Unseen', 'commit', 'b', 'b.lua' }, values(fold_tree.path_to(folds, 'b.lua')))
    end)

    it('matches file nodes only', function()
      -- A fold carrying the id must not end the path early
      local folder = fold('lua', { file('lua/x.lua') })
      folder.id = 'lua/x.lua'
      eq({ 'lua', 'lua/x.lua' }, values(fold_tree.path_to({ folder }, 'lua/x.lua')))
    end)

    it('is nil for an unknown id', function()
      eq(nil, fold_tree.path_to(folds, 'nope'))
    end)
  end)

  -- A review list: each section's files carry its entry type
  describe('rows across sections:', function()
    local function entry_file(name, type)
      return { id = name .. '|' .. type, value = name, entry = { type = type } }
    end

    local function commit(hash, text, items)
      return { value = text, commit_hash = hash, items = items, open = false }
    end

    -- Seen   > c1 > lua > a.lua
    -- Unseen > c1 > lua > a.lua, b.lua
    --        > c2 > c.lua
    local seen, unseen

    before_each(function()
      seen = fold('Seen', { commit('c1', '1 - first', { fold('lua', { entry_file('a.lua', 'seen') }) }) })
      unseen = fold('Unseen', {
        commit('c1', '01 - first', { fold('lua', { entry_file('a.lua', 'unseen'), entry_file('b.lua', 'unseen') }) }),
        commit('c2', '02 - second', { entry_file('c.lua', 'unseen') }),
      })
      folds = { seen, unseen }
    end)

    it('section_of is the entry type of the files under a row', function()
      eq({ 'seen', 'unseen', 'unseen' }, {
        fold_tree.section_of(seen),
        fold_tree.section_of(unseen.items[2]),
        fold_tree.section_of(unseen.items[1].items[1].items[2]),
      })
    end)

    it('address_of names a row by its section and the keys down to it', function()
      local lua = unseen.items[1].items[1]
      eq({ 'unseen', {} }, { fold_tree.address_of(folds, unseen) })
      eq({ 'unseen', { 'c2' } }, { fold_tree.address_of(folds, unseen.items[2]) })
      eq({ 'unseen', { 'c1', 'lua' } }, { fold_tree.address_of(folds, lua) })
      eq({ 'unseen', { 'c1', 'lua', 'b.lua' } }, { fold_tree.address_of(folds, lua.items[2]) })
      eq({ 'seen', { 'c1', 'lua', 'a.lua' } }, { fold_tree.address_of(folds, seen.items[1].items[1].items[1]) })
    end)

    it('address_of is nil for a row of another tree', function()
      eq(nil, fold_tree.address_of(folds, fold('lua', {})))
    end)

    it('path_at finds the same row in the other section', function()
      eq({ 'Seen' }, values(fold_tree.path_at(folds, 'seen', {})))
      -- By hash: the two sections' rows for a commit may differ in text
      eq({ 'Seen', '1 - first' }, values(fold_tree.path_at(folds, 'seen', { 'c1' })))
      eq({ 'Seen', '1 - first', 'lua', 'a.lua' }, values(fold_tree.path_at(folds, 'seen', { 'c1', 'lua', 'a.lua' })))
    end)

    it('path_at is nil where the section has no such row, or is absent', function()
      eq(nil, fold_tree.path_at(folds, 'seen', { 'c2' }))
      eq(nil, fold_tree.path_at(folds, 'seen', { 'c1', 'lua', 'b.lua' }))
      eq(nil, fold_tree.path_at({ unseen }, 'seen', {}))
    end)
  end)
end)
