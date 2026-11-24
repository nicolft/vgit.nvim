-- Not a module path: plenary runs specs without the repo root on package.path
local review = dofile('tests/helpers/review.lua')
local git_tree = require('vgit.git.git_tree')

local eq = assert.are.same

-- Run git in `dir`, failing the test on a non-zero exit. Takes arguments
-- rather than a shell line, so paths need no quoting.
local function git(dir, ...)
  local output = vim.fn.system({ 'git', '-C', dir, ... })
  assert(vim.v.shell_error == 0, table.concat({ ... }, ' ') .. ': ' .. output)
  return output
end

local function write(dir, path, content)
  local full = dir .. '/' .. path
  vim.fn.mkdir(vim.fn.fnamemodify(full, ':h'), 'p')
  local fd = assert(io.open(full, 'wb'))
  fd:write(content)
  fd:close()
end

-- Write `files` (content by path) and commit everything. Returns the commit.
local function commit(dir, files)
  for path, content in pairs(files or {}) do
    write(dir, path, content)
  end
  git(dir, 'add', '-A')
  git(dir, 'commit', '-q', '--allow-empty', '-m', 'commit')
  return vim.trim(git(dir, 'rev-parse', 'HEAD'))
end

-- A repo whose one commit holds `files`
local function make_repo(files)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  git(dir, 'init', '-q', '-b', 'main')
  git(dir, 'config', 'user.email', 't@t.co')
  git(dir, 'config', 'user.name', 't')
  commit(dir, files)
  return dir
end

-- Call `fn` in a coroutine, as git calls must run, and return its results
local function call(fn, ...)
  local args, results = vim.F.pack_len(...), nil
  review.run(function() results = vim.F.pack_len(fn(vim.F.unpack_len(args))) end)
  return vim.F.unpack_len(results)
end

-- A symlink and a submodule, committed alongside the files in the repo
local function add_link_and_submodule(dir)
  vim.loop.fs_symlink('a.txt', dir .. '/link')
  git(dir, 'add', 'link')
  local any_commit = vim.trim(git(dir, 'rev-parse', 'HEAD'))
  git(dir, 'update-index', '--add', '--cacheinfo', '160000,' .. any_commit .. ',sub')
  git(dir, 'commit', '-q', '-m', 'link and submodule')
end

-- Lines of `content` as git counts them: a last line needs no newline
local function split_lines(content)
  if content == '' then return {} end
  local lines = vim.split(content, '\n', { plain = true })
  if lines[#lines] == '' then lines[#lines] = nil end
  return lines
end

describe('git_tree.files:', function()
  it('lists each file with its blob, without symlinks or submodules', function()
    local dir = make_repo({
      ['a.txt'] = 'a\n',
      ['bin.dat'] = '\0\1\2',
      ['dir/b.txt'] = 'b\n',
      ['new\nline.txt'] = 'n\n',
      ['tab\there.txt'] = 't\n',
      ['with space.txt'] = 's\n',
      ['ünï cödé.txt'] = 'u\n',
    })
    add_link_and_submodule(dir)

    local expected = {}
    for _, path in ipairs({
      'a.txt',
      'bin.dat',
      'dir/b.txt',
      'new\nline.txt',
      'tab\there.txt',
      'with space.txt',
      'ünï cödé.txt',
    }) do
      expected[#expected + 1] = { filepath = path, blob = vim.trim(git(dir, 'rev-parse', 'HEAD:' .. path)) }
    end
    eq(call(git_tree.files, dir, 'HEAD'), expected)
    vim.fn.delete(dir, 'rf')
  end)

  it('lists nothing for a commit without files', function()
    local dir = make_repo()
    eq(call(git_tree.files, dir, 'HEAD'), {})
    vim.fn.delete(dir, 'rf')
  end)

  it('fails for an unknown rev', function()
    local dir = make_repo({ ['a.txt'] = 'a\n' })
    local files, err = call(git_tree.files, dir, 'nope')
    eq(files, nil)
    eq(type(err), 'table')
    vim.fn.delete(dir, 'rf')
  end)
end)

describe('git_tree.line_counts:', function()
  it('counts the lines with a letter or digit', function()
    local dir = make_repo({
      ['code.lua'] = 'local a = 1\n\n}\n  end\n-- x\n',
      ['c:d.txt'] = '{\nk\n',
      ['with space.txt'] = 'one\n(\ntwo\n',
      ['dir/no newline.txt'] = '}\nx',
      ['crlf.txt'] = 'a\r\n\r\n}\r\n',
    })
    eq(call(git_tree.line_counts, dir, 'HEAD'), {
      ['code.lua'] = 3,
      ['c:d.txt'] = 1,
      ['with space.txt'] = 2,
      ['dir/no newline.txt'] = 1,
      ['crlf.txt'] = 1,
    })
    vim.fn.delete(dir, 'rf')
  end)

  it('leaves out binary files and files with nothing countable', function()
    local dir = make_repo({
      ['a.txt'] = 'a\n',
      ['bin.dat'] = 'abc\0def\n',
      ['punct.txt'] = '{\n}\n\n  ;\n',
      ['empty.txt'] = '',
      -- Letters, but not ASCII ones, which a UTF-8 locale's [A-Za-z] may match
      ['accents.txt'] = 'é\nü ß\nÅ\n',
    })

    local saved = vim.env.LC_ALL
    vim.env.LC_ALL = 'en_US.UTF-8'
    local ok, counts = pcall(call, git_tree.line_counts, dir, 'HEAD')
    vim.env.LC_ALL = saved
    assert(ok, counts)

    eq(counts, { ['a.txt'] = 1 })
    vim.fn.delete(dir, 'rf')
  end)

  it('counts nothing in a commit with nothing countable', function()
    -- git grep exits 1 when nothing matches
    local dir = make_repo({ ['punct.txt'] = '{\n}\n' })
    eq(call(git_tree.line_counts, dir, 'HEAD'), {})
    vim.fn.delete(dir, 'rf')
  end)

  it('counts only files that files() lists', function()
    local dir = make_repo({ ['a.txt'] = 'a\n' })
    add_link_and_submodule(dir)

    local listed = {}
    for _, file in ipairs(call(git_tree.files, dir, 'HEAD')) do
      listed[file.filepath] = true
    end
    for path in pairs(call(git_tree.line_counts, dir, 'HEAD')) do
      assert(listed[path], 'counted an unlisted path: ' .. path)
    end
    vim.fn.delete(dir, 'rf')
  end)

  it('reads the rev by name or by hash', function()
    local dir = make_repo({ ['a.txt'] = 'a\nb\n', ['dir/c.txt'] = 'c\n' })
    local hash = vim.trim(git(dir, 'rev-parse', 'HEAD'))
    local expected = { ['a.txt'] = 2, ['dir/c.txt'] = 1 }
    eq(call(git_tree.line_counts, dir, 'main'), expected)
    eq(call(git_tree.line_counts, dir, 'HEAD~0'), expected)
    eq(call(git_tree.line_counts, dir, hash), expected)
    vim.fn.delete(dir, 'rf')
  end)

  it('reads a rev that also names a path', function()
    -- A work tree path named as the rev makes git's argument ambiguous
    local dir = make_repo({ ['main'] = 'a\n' })
    eq(call(git_tree.line_counts, dir, 'main'), { main = 1 })
    vim.fn.delete(dir, 'rf')
  end)

  it('agrees with a Lua count of lines matching COUNTABLE', function()
    local rand = review.random(11)
    local fragments = { '', ' ', '\t', '\r', '{', '}', '();', '_', '-', '#', 'a', 'Z', '0', '9', 'foo bar', 'é', 'ü' }

    local files = {}
    for i = 1, 30 do
      local lines = {}
      for l = 1, rand(12) - 1 do
        local line = {}
        for _ = 1, rand(4) - 1 do
          line[#line + 1] = fragments[rand(#fragments)]
        end
        lines[l] = table.concat(line)
      end
      local content = table.concat(lines, '\n')
      if #lines > 0 and rand(2) == 1 then content = content .. '\n' end
      files[string.format('f%02d.txt', i)] = content
    end
    local dir = make_repo(files)

    local expected = {}
    for path, content in pairs(files) do
      local count = 0
      for _, line in ipairs(split_lines(content)) do
        if line:find(git_tree.COUNTABLE) then count = count + 1 end
      end
      if count > 0 then expected[path] = count end
    end
    eq(call(git_tree.line_counts, dir, 'HEAD'), expected)
    vim.fn.delete(dir, 'rf')
  end)

  it('fails for an unknown rev', function()
    local dir = make_repo({ ['a.txt'] = 'a\n' })
    local counts, err = call(git_tree.line_counts, dir, 'nope')
    eq(counts, nil)
    eq(type(err), 'table')
    vim.fn.delete(dir, 'rf')
  end)
end)

describe('git_tree.generated:', function()
  it("picks the paths the commit's .gitattributes mark as generated", function()
    local dir = make_repo({
      ['.gitattributes'] = '*.pb.go linguist-generated\ngen/** linguist-generated=true\ngen/kept.txt -linguist-generated\n',
      ['api/a.pb.go'] = 'a\n',
      ['api/a.go'] = 'a\n',
      ['gen/deep/with space.txt'] = 'g\n',
      ['gen/kept.txt'] = 'k\n',
    })
    local rev = vim.trim(git(dir, 'rev-parse', 'HEAD'))
    -- The work tree's attributes aren't the commit's
    write(dir, '.gitattributes', '* linguist-generated\n')

    local paths = { 'api/a.pb.go', 'api/a.go', 'gen/deep/with space.txt', 'gen/kept.txt' }
    eq(call(git_tree.generated, dir, rev, paths), { ['api/a.pb.go'] = true, ['gen/deep/with space.txt'] = true })
    eq(call(git_tree.generated, dir, rev, {}), {})
    vim.fn.delete(dir, 'rf')
  end)

  it('picks none in a commit without attributes', function()
    local dir = make_repo({ ['a.txt'] = 'a\n' })
    eq(call(git_tree.generated, dir, 'HEAD', { 'a.txt' }), {})
    vim.fn.delete(dir, 'rf')
  end)
end)

describe('git_tree.renames:', function()
  local body = 'one\ntwo\nthree\nfour\nfive\nsix\n'

  it('maps each renamed path to its new path', function()
    local dir = make_repo({ ['old.txt'] = body, ['dir/x.lua'] = 'x' .. body, ['keep.txt'] = 'keep\n' })
    local from = vim.trim(git(dir, 'rev-parse', 'HEAD'))
    git(dir, 'mv', 'old.txt', 'new name.txt')
    vim.fn.mkdir(dir .. '/moved', 'p')
    git(dir, 'mv', 'dir/x.lua', 'moved/tab\tx.lua')
    local to = commit(dir, { ['keep.txt'] = 'kept\n' })

    eq(call(git_tree.renames, dir, from, to), { ['old.txt'] = 'new name.txt', ['dir/x.lua'] = 'moved/tab\tx.lua' })
    eq(call(git_tree.renames, dir, to, from), { ['new name.txt'] = 'old.txt', ['moved/tab\tx.lua'] = 'dir/x.lua' })
    vim.fn.delete(dir, 'rf')
  end)

  it('finds none when nothing was renamed', function()
    local dir = make_repo({ ['a.txt'] = body, ['b.txt'] = 'b\n' })
    local from = vim.trim(git(dir, 'rev-parse', 'HEAD'))
    git(dir, 'rm', '-q', 'b.txt')
    local to = commit(dir, { ['a.txt'] = body .. 'seven\n', ['c.txt'] = 'unrelated\n' })

    eq(call(git_tree.renames, dir, from, to), {})
    eq(call(git_tree.renames, dir, from, from), {})
    vim.fn.delete(dir, 'rf')
  end)

  it('reads revs that also name paths', function()
    local dir = make_repo({ ['old.txt'] = body })
    git(dir, 'branch', 'from')
    git(dir, 'mv', 'old.txt', 'from')
    commit(dir)

    eq(call(git_tree.renames, dir, 'from', 'main'), { ['old.txt'] = 'from' })
    vim.fn.delete(dir, 'rf')
  end)

  it('fails for an unknown rev', function()
    local dir = make_repo({ ['a.txt'] = 'a\n' })
    local renames, err = call(git_tree.renames, dir, 'nope', 'HEAD')
    eq(renames, nil)
    eq(type(err), 'table')
    vim.fn.delete(dir, 'rf')
  end)
end)
