local utils = require('vgit.core.utils')
local gitcli = require('vgit.git.gitcli')
local GitHunk = require('vgit.git.GitHunk')
local git_setting = require('vgit.settings.git')

local git_hunks = {}

local function parse(lines)
  local result = {}
  for i = 1, #lines do
    local line = lines[i]
    if vim.startswith(line, '@@') then
      result[#result + 1] = GitHunk(line)
    elseif #result > 0 then
      result[#result]:push(line)
    end
  end
  return result
end

-- The hunk replacing `count_o` lines from `start_o` of `original_lines` with
-- `count_c` lines from `start_c` of `current_lines`. A side with no lines
-- starts at the line the hunk follows, as in a diff's header.
local function new_hunk(original_lines, current_lines, start_o, count_o, start_c, count_c)
  local hunk = GitHunk({ { start_o, count_o }, { start_c, count_c } })

  if count_o > 0 then
    for i = start_o, start_o + count_o - 1 do
      hunk.diff[#hunk.diff + 1] = '-' .. (original_lines[i] or '')
      hunk.stat.removed = hunk.stat.removed + 1
    end
  end

  if count_c > 0 then
    for i = start_c, start_c + count_c - 1 do
      hunk.diff[#hunk.diff + 1] = '+' .. (current_lines[i] or '')
      hunk.stat.added = hunk.stat.added + 1
    end
  end

  return hunk
end

-- Hunks between two line arrays, diffed in process by xdiff. Unlike
-- `git diff --no-index`, this takes under a millisecond at thousands of lines
-- and handles NULs.
function git_hunks.live(original_lines, current_lines)
  local function join(lines)
    return #lines == 0 and '' or table.concat(lines, '\n') .. '\n'
  end

  local live_hunks = {}

  vim.diff(join(original_lines), join(current_lines), {
    on_hunk = function(...)
      live_hunks[#live_hunks + 1] = new_hunk(original_lines, current_lines, ...)
    end,
    algorithm = git_setting:get('algorithm'),
  })

  return live_hunks
end

-- The ranges of `hunks`, each { old start, old count, new start, new count },
-- which with the two line arrays are all of a diff (see from_ranges)
function git_hunks.to_ranges(hunks)
  return vim.tbl_map(function(hunk)
    local previous, current = hunk:parse_header()
    return { tonumber(previous[1]), tonumber(previous[2]), tonumber(current[1]), tonumber(current[2]) }
  end, hunks)
end

-- The hunks with `ranges` (see to_ranges) between two line arrays, or nil if
-- the ranges aren't a diff of them: out of order or bounds, or leaving lines
-- that differ. A diff kept this way, rather than made again, aligns repeated
-- lines as it did before.
function git_hunks.from_ranges(ranges, original_lines, current_lines)
  local hunks = {}
  -- The next line of each side not yet covered
  local o, c = 1, 1

  -- Lines outside the hunks are the same on both sides
  local function same_until(o_end)
    while o < o_end do
      if original_lines[o] == nil or original_lines[o] ~= current_lines[c] then return false end
      o, c = o + 1, c + 1
    end
    return true
  end

  for _, range in ipairs(ranges) do
    local start_o, count_o, start_c, count_c = unpack(range)
    local from_o = count_o == 0 and start_o + 1 or start_o
    local from_c = count_c == 0 and start_c + 1 or start_c
    if from_o < o or not same_until(from_o) or c ~= from_c then return nil end
    if from_o + count_o - 1 > #original_lines or from_c + count_c - 1 > #current_lines then return nil end

    hunks[#hunks + 1] = new_hunk(original_lines, current_lines, start_o, count_o, start_c, count_c)
    o, c = from_o + count_o, from_c + count_c
  end

  if not same_until(#original_lines + 1) or c ~= #current_lines + 1 then return nil end
  return hunks
end

function git_hunks.custom(lines, opts)
  local diff = {}
  for i = 1, #lines do
    diff[#diff + 1] = string.format('+%s', lines[i])
  end

  local deleted = opts.deleted
  local untracked = opts.untracked

  local hunk = GitHunk()

  if untracked then
    hunk.type = 'add'
    hunk.stat = { added = #lines, removed = 0 }
    hunk.header = hunk:generate_header({ 0, 0 }, { 1, #lines })
  elseif deleted then
    hunk.type = 'remove'
    hunk.stat = { added = 0, removed = #lines }
    hunk.header = hunk:generate_header({ 1, #lines }, { 0, 0 })
  end

  hunk.top = 1
  hunk.bot = #lines
  hunk.diff = diff

  return { hunk }
end

function git_hunks.list(reponame, opts)
  opts = opts or {}
  if not reponame then return nil, { 'reponame is required' } end

  local staged = opts.staged
  local unmerged = opts.unmerged
  local current = opts.current
  local parent = opts.parent
  local filepath = opts.filepath
  local empty_hash = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'

  local filenames = opts.filenames
  if filenames and #filenames ~= 2 then error('incorrect number of files provided') end

  local args = {
    '-C',
    reponame,
    '--no-pager',
    '-c',
    'core.safecrlf=false',
    'diff',
    '--color=never',
    string.format('--diff-algorithm=%s', git_setting:get('algorithm')),
    '--patch-with-raw',
    '--unified=0',
  }

  if staged == true then utils.list.concat(args, { '--cached' }) end
  if filenames then
    utils.list.concat(args, { '--no-index' }, filenames)
  elseif unmerged == true then
    if not parent then return nil, { 'parent is required' } end
    if not current then return nil, { 'current is required' } end

    utils.list.concat(args, {
      string.format('%s:%s', current, filepath),
      string.format('%s:%s', parent, filepath),
    })
  elseif parent and current then
    utils.list.concat(args, {
      #parent > 0 and parent or empty_hash,
      current,
    })
  elseif parent and not current then
    utils.list.concat(args, { parent })
  end

  utils.list.concat(args, {
    '--',
    filepath,
  })

  local lines, err = gitcli.run(args)
  return parse(lines), err
end

return git_hunks
