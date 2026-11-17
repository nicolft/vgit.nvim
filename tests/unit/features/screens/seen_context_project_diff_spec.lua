local async = require('plenary.async.tests')
local loop = require('vgit.core.loop')
local seen_context = require('vgit.features.screens.seen_context')
local Model = require('vgit.features.screens.ProjectDiffScreen.Model')

local eq = assert.are.same

local function sh(dir, cmd)
  vim.fn.system(string.format('cd %s && %s', vim.fn.shellescape(dir), cmd))
  assert(vim.v.shell_error == 0, 'command failed: ' .. cmd)
end

local function make_repo()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  sh(dir, 'git init -q -b master')
  sh(dir, 'git config user.email t@t.co && git config user.name t')
  sh(dir, 'printf "a\\nOLD\\nb\\n" > f.txt && git add f.txt && git commit -q -m A')
  return dir
end

-- Fetch the gp model in `dir` and select `filepath`'s entry of `entry_type`
local function open_entry(dir, filepath, entry_type)
  loop.free_textlock()
  vim.cmd.cd(dir)
  local model = Model({ layout_type = 'split' })
  model:fetch()
  for id, entry in pairs(model.state.list_entries) do
    if entry.type == entry_type and entry.status.filepath == filepath then model:set_entry_id(id) end
  end
  return model
end

-- The model reads the worktree with vim.fn, so (like the screen) hop out of
-- the fast event context that its git calls leave behind first
local function get_diff(model)
  loop.free_textlock()
  return model:get_diff()
end

local function keys(set)
  local list = {}
  for key in pairs(set) do list[#list + 1] = key end
  table.sort(list)
  return list
end

-- Reset the (session-global) toggle and cwd, and drop the repo
local function finish(dir, cwd)
  if seen_context.enabled() then seen_context.toggle() end
  loop.free_textlock()
  vim.cmd.cd(cwd)
  vim.fn.delete(dir, 'rf')
end

async.describe('staged context in the project diff model:', function()
  async.it('overlays HEAD lines under staged changes on the unstaged diff', function()
    local dir = make_repo()
    local cwd = vim.fn.getcwd()
    sh(dir, 'printf "a\\nS\\nb\\n" > f.txt && git add f.txt')
    sh(dir, 'printf "a\\nS2\\nb\\n" > f.txt')

    local model = open_entry(dir, 'f.txt', 'unstaged')
    eq(get_diff(model).previous_lines, { 'a', 'S', 'b' })

    seen_context.toggle()
    local overlay = get_diff(model)
    eq(overlay.previous_lines, { 'a', 'OLD', 'S', 'b' })
    eq(keys(overlay.seen_context.removed_rows), { 2 })
    eq(keys(overlay.seen_context.added_rows), { 3 })
    loop.free_textlock()
    eq(model:get_plain_diff().previous_lines, { 'a', 'S', 'b' })

    finish(dir, cwd)
  end)

  async.it('leaves files with no staged changes alone', function()
    local dir = make_repo()
    local cwd = vim.fn.getcwd()
    sh(dir, 'printf "a\\nNEW\\nb\\n" > f.txt')

    local model = open_entry(dir, 'f.txt', 'unstaged')
    seen_context.toggle()
    local diff = get_diff(model)
    eq(diff.seen_context, nil)
    eq(diff.previous_lines, { 'a', 'OLD', 'b' })

    finish(dir, cwd)
  end)

  async.it('bars every index line of a newly added file', function()
    local dir = make_repo()
    local cwd = vim.fn.getcwd()
    sh(dir, 'printf "x\\ny\\n" > g.txt && git add g.txt')
    sh(dir, 'printf "x\\nz\\n" > g.txt')

    local model = open_entry(dir, 'g.txt', 'unstaged')
    seen_context.toggle()
    local overlay = get_diff(model)
    eq(overlay.previous_lines, { 'x', 'y' })
    eq(keys(overlay.seen_context.added_rows), { 1, 2 })
    eq(keys(overlay.seen_context.removed_rows), {})

    finish(dir, cwd)
  end)
end)
