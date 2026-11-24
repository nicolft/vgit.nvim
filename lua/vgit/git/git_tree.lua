local gitcli = require('vgit.git.gitcli')

-- Reads of a whole tree, for the from-zero review
local git_tree = {}

local function split_nul(output)
  local records = vim.split(output, '\0', { plain = true })
  if records[#records] == '' then records[#records] = nil end
  return records
end

-- The environment with the C locale, in which a bracket expression matches
-- bytes, whatever the user's collation
local function c_locale_env()
  local env = vim.loop.os_environ()
  env.LC_ALL = 'C'

  local list = {}
  for name, value in pairs(env) do
    list[#list + 1] = name .. '=' .. value
  end
  return list
end

-- The files of commit `rev`: a list of { filepath, blob }, in git's order.
-- Symlinks and submodules aren't files to read, so they are left out.
function git_tree.files(reponame, rev)
  local output, err = gitcli.run({ '-C', reponame, 'ls-tree', '-r', '-z', rev }, { raw = true, by_exit_code = true })
  if err then return nil, err end

  local files = {}
  for _, record in ipairs(split_nul(output)) do
    local mode, object_type, blob, filepath = record:match('^(%d+) (%a+) (%x+)\t(.*)$')
    if object_type == 'blob' and mode ~= '120000' then files[#files + 1] = { filepath = filepath, blob = blob } end
  end
  return files
end

-- The pattern of a countable line (see line_counts), for git and for Lua
git_tree.COUNTABLE = '[A-Za-z0-9]'

-- How many countable lines each text file of commit `rev` has, by path. A
-- line counts if it has a letter or a digit: blank lines and lines of only
-- brackets and punctuation aren't reading matter. Binary files, and files
-- with no countable line, are absent.
function git_tree.line_counts(reponame, rev)
  local output, err = gitcli.run(
    { '-C', reponame, 'grep', '-c', '-I', '-z', '-e', git_tree.COUNTABLE, rev, '--' },
    { raw = true, env = c_locale_env() }
  )
  if err then return nil, err end

  -- Each record is '<rev>:<path>\0<count>\n'
  local counts = {}
  local prefix = #rev + 2
  local pos = 1
  while pos <= #output do
    local nul = output:find('\0', pos, true)
    local newline = nul and output:find('\n', nul, true)
    if not newline then break end
    counts[output:sub(pos + prefix - 1, nul - 1)] = tonumber(output:sub(nul + 1, newline - 1))
    pos = newline + 1
  end
  return counts
end

-- Those of `filepaths` that commit `rev`'s .gitattributes mark as generated
-- (`linguist-generated`), as a set. Returns nil, err from a git that can't
-- read a commit's attributes (before 2.40).
function git_tree.generated(reponame, rev, filepaths)
  if #filepaths == 0 then return {} end

  local output, err = gitcli.run(
    { '-C', reponame, 'check-attr', '--source=' .. rev, '-z', '--stdin', 'linguist-generated' },
    { raw = true, by_exit_code = true, stdin = table.concat(filepaths, '\0') .. '\0' }
  )
  if err then return nil, err end

  -- Each file is '<path>\0<attribute>\0<value>\0'
  local generated = {}
  local records = split_nul(output)
  for i = 1, #records - 2, 3 do
    local value = records[i + 2]
    if value == 'set' or value == 'true' then generated[records[i]] = true end
  end
  return generated
end

-- The files renamed between commits `from` and `to`, new path by old path
function git_tree.renames(reponame, from, to)
  local output, err = gitcli.run(
    { '-C', reponame, 'diff', '--name-status', '-z', '-M', '--diff-filter=R', from, to, '--' },
    { raw = true, by_exit_code = true }
  )
  if err then return nil, err end

  -- Each rename is 'R<score>\0<old>\0<new>\0'
  local renames = {}
  local records = split_nul(output)
  for i = 1, #records - 2, 3 do
    renames[records[i + 1]] = records[i + 2]
  end
  return renames
end

return git_tree
