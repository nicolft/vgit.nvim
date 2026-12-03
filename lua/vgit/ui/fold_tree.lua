--[[
  Walks over FoldableListComponent fold trees. A node with `items` is a fold
  (a section, commit or folder row); a file node carries its entry's `id`.
  Collapsed folds are walked too, so these follow display order whatever is
  open.
]]

local fold_tree = {}

-- File nodes in display order
function fold_tree.file_nodes(folds)
  local files = {}
  local function walk(items)
    for _, node in ipairs(items) do
      if node.items then
        walk(node.items)
      elseif node.id then
        files[#files + 1] = node
      end
    end
  end
  walk(folds or {})
  return files
end

-- The first file node at or under `node`, or nil
function fold_tree.first_file(node)
  if not node.items then return node.id and node or nil end
  for _, child in ipairs(node.items) do
    local file = fold_tree.first_file(child)
    if file then return file end
  end
  return nil
end

-- Nodes from a root of `folds` down to the file node `id`, or nil
function fold_tree.path_to(folds, id)
  local path = {}
  local function walk(items)
    for _, node in ipairs(items) do
      path[#path + 1] = node
      if node.items then
        if walk(node.items) then return true end
      elseif node.id == id then
        return true
      end
      path[#path] = nil
    end
    return false
  end
  return walk(folds or {}) and path or nil
end

-- What tells a row from the rows beside it, the same in both sections: a
-- commit row's hash, else its text (a folder's or file's name)
local function key_of(node)
  return node.commit_hash or node.value
end

-- The section a row is in: the type ('seen' or 'unseen') of the entries
-- under it
function fold_tree.section_of(node)
  local file = fold_tree.first_file(node)
  return file and file.entry.type
end

-- Where the row `target` is: the section it is in, and the keys (see key_of)
-- of the rows from below the section's row down to it, none for the section
-- row itself. nil if `target` isn't in `folds`.
function fold_tree.address_of(folds, target)
  local keys = {}
  local function walk(items, depth)
    for _, node in ipairs(items) do
      keys[depth] = key_of(node)
      if node == target or node.items and walk(node.items, depth + 1) then return true end
      keys[depth] = nil
    end
    return false
  end

  for _, root in ipairs(folds or {}) do
    if root == target or walk(root.items or {}, 1) then return fold_tree.section_of(root), keys end
  end
  return nil
end

-- Nodes from section `section`'s row down to the row at `keys` (see
-- address_of), or nil if the section has no such row
function fold_tree.path_at(folds, section, keys)
  local node
  for _, root in ipairs(folds or {}) do
    if fold_tree.section_of(root) == section then node = root end
  end
  if not node then return nil end

  local path = { node }
  for _, key in ipairs(keys) do
    local match
    for _, child in ipairs(node.items or {}) do
      if key_of(child) == key then match = child end
    end
    if not match then return nil end
    path[#path + 1] = match
    node = match
  end
  return path
end

return fold_tree
