-- Not a module path: plenary runs specs without the repo root on package.path
local H = dofile('tests/helpers/review_screen.lua')
local console = require('vgit.core.console')
local screen_manager = require('vgit.ui.screen_manager')
local scene_setting = require('vgit.settings.scene')

local eq = assert.are.same

local MODULES = {
  'vgit.features.screens.ProjectReviewFromZeroScreen',
  'vgit.features.screens.ProjectReviewFromZeroScreen.Model',
  'vgit.features.screens.ProjectReviewFromZeroScreen.State',
}

-- The fixture's `feature` has 102 countable lines: a/x.lua 60,
-- docs/README.md 2, new.txt 30, src/b/y.lua 5, src/c/z.lua 5 (and img.bin,
-- which is binary).
describe('ProjectReviewFromZeroScreen', function()
  H.use_repo()

  local loaded, registered

  before_each(function()
    loaded, registered = {}, screen_manager.screens.project_review_from_zero_screen
    for _, name in ipairs(MODULES) do
      loaded[name] = package.loaded[name]
    end
  end)
  after_each(function()
    screen_manager.screens.project_review_from_zero_screen = registered
    for _, name in ipairs(MODULES) do
      package.loaded[name] = loaded[name]
    end
  end)

  local function open(opts)
    return H.open_from_zero(vim.tbl_extend('keep', opts or {}, { trunk = 'feature' }))
  end

  -- Close the review and forget all of it but what is on disk, as a new nvim
  -- session would have
  local function restart()
    H.close()
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    local Screen = require(MODULES[1])
    screen_manager.screens.project_review_from_zero_screen = function(...)
      local screen = Screen({ layout_type = scene_setting:get('diff_preference') })
      return screen:create({ ... }), screen
    end
  end

  -- Feed keys through the mappings and wait for what they started
  local function keys(typed)
    H.keys(typed)
    H.idle()
  end

  local function title()
    return H.screen().list_view.state.title
  end

  -- 'N of M': the countable lines read, and in all
  local function read()
    return title():match('read (%d+ of %d+) lines')
  end

  -- The file line the diff cursor is on
  local function lnum()
    return H.screen().diff_view:get_file_lnum()
  end

  -- The list's rows on screen: each one's name, after its letter if it has
  -- one, and before its percentage if it has one
  local function rows()
    local view = H.screen().list_view
    local texts = {}
    for row = 1, H.screen().scene:get('list'):get_line_count() do
      local item = view:get_list_item(row)
      local virtual_text = item.virtual_text or {}
      local text = item.value
      if virtual_text.before and virtual_text.before.text ~= ' ' then text = virtual_text.before.text .. ' ' .. text end
      if virtual_text.after then text = text .. ' ' .. virtual_text.after.text end
      texts[row] = text
    end
    return texts
  end

  -- Put the list cursor on the row reading `text`, the first one below the
  -- row of `section` if given
  local function to_row(text, section)
    local texts, from = rows(), 1
    if section then from = assert(vim.fn.index(texts, section) + 1) end
    for row = from, #texts do
      if texts[row] == text then
        H.screen().list_view:set_lnum(row)
        return
      end
    end
    error(string.format('no row %s in %s', text, vim.inspect(texts)))
  end

  local function has_row(text)
    return vim.tbl_contains(rows(), text)
  end

  -- The text painted beside the list's row `row`
  local function painted(row)
    local bufnr = H.screen().scene:get('list').buffer.bufnr
    local texts = {}
    for _, namespace in pairs(vim.api.nvim_get_namespaces()) do
      local marks = vim.api.nvim_buf_get_extmarks(bufnr, namespace, { row - 1, 0 }, { row - 1, -1 }, { details = true })
      for _, mark in ipairs(marks) do
        for _, chunk in ipairs(mark[4].virt_text or {}) do
          local text = vim.trim(chunk[1])
          if text ~= '' then texts[#texts + 1] = text end
        end
      end
    end
    return texts
  end

  -- The hunks of entry `label` (see H.hunks), whose file loads as it would
  -- when shown
  local function hunks(label)
    local entry = assert(H.find(label), label)
    H.async(function() H.screen().model:load_entry(entry.id) end)
    return H.hunks(label)
  end

  -- The added lines of each hunk of entry `label`
  local function unread(label)
    return vim.tbl_map(function(hunk) return hunk[2] end, hunks(label))
  end

  -- The review's state file, decoded
  local function saved_state(name)
    local path = vim.fn.glob(vim.env.XDG_STATE_HOME .. '/vgit/*/.from_zero/' .. (name or 'state'))
    return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
  end

  describe('opening:', function()
    it('lists the trunk as closed directories, open to the first file', function()
      open()
      local commit = vim.trim(H.git('rev-parse', '--short=7', 'feature'))
      eq(title(), 'feature @ ' .. commit .. ' · read 0 of 102 lines (0.0%)')
      eq(rows(), { 'Unseen', 'a 0%', 'x.lua', 'docs 0%', 'src 0%', 'new.txt' })
      eq({ H.entry(), lnum() }, { 'unseen a/x.lua', 1 })
      H.assert_consistent()
      eq(H.errors, {})
    end)

    it('reviews the trunk it detects when given none', function()
      H.open_from_zero()
      -- main: a/x.lua 60, docs/README.md 1, gone.txt 10, old.txt 30
      eq(title():match('^(%S+) @ %x+ · read (.*)$'), 'main')
      eq(read(), '0 of 101')
    end)

    it("opens on the source buffer's file, at its cursor's line", function()
      vim.cmd.edit('src/b/y.lua')
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      open()
      eq({ H.entry(), lnum() }, { 'unseen src/b/y.lua', 3 })
      eq(rows(), { 'Unseen', 'a 0%', 'docs 0%', 'src 0%', 'b 0%', 'y.lua', 'c 0%', 'new.txt' })
    end)

    it('opens on the file it was closed on', function()
      open()
      H.select('unseen new.txt', 1)
      H.close()
      open()
      eq(H.entry(), 'unseen new.txt')
      H.assert_consistent()
    end)

    it("Enter opens the work tree's file at the cursor's line", function()
      open()
      keys('jj')
      keys('<CR>')
      eq(H.screen(), nil)
      eq(vim.api.nvim_buf_get_name(0), H.repo .. '/a/x.lua')
      eq(vim.api.nvim_win_get_cursor(0)[1], 3)
    end)
  end)

  describe('marking lines:', function()
    it("s marks the cursor's line, or as many as the count, and moves below them", function()
      open()
      keys('s')
      eq({ read(), lnum() }, { '1 of 102', 2 })
      keys('3s')
      eq({ read(), lnum() }, { '4 of 102', 5 })

      local stretches = unread('unseen a/x.lua')
      eq({ #stretches, #stretches[1], stretches[1][1] }, { 1, 56, 'x line 5 CHANGED' })
      eq(H.entry(), 'unseen a/x.lua')
      H.assert_consistent()
    end)

    it('visual s marks the selected lines', function()
      open()
      keys('jVjjs')
      eq({ read(), lnum() }, { '3 of 102', 5 })
      local stretches = unread('unseen a/x.lua')
      eq({ #stretches, stretches[1], #stretches[2] }, { 2, { 'x line 1' }, 56 })
    end)

    it('takes the blank and bracket-only lines below a line with it, counting none', function()
      H.commit({ ['b.lua'] = { 'local t = {', '  a = 1,', '}', '', 'return t' } })
      open()
      H.select('unseen b.lua', 1)
      eq(read(), '0 of 105')

      keys('j')
      keys('s')
      eq({ read(), lnum() }, { '1 of 105', 5 })
      eq(unread('unseen b.lua'), { { 'local t = {' }, { 'return t' } })

      -- The line below is one to read, so it stays
      keys('gg')
      keys('s')
      eq({ read(), lnum() }, { '2 of 105', 2 })

      -- u takes them back the same way
      keys('u')
      eq({ read(), lnum() }, { '1 of 105', 5 })
      eq(unread('unseen b.lua'), { { '  a = 1,', '}', '', 'return t' } })
    end)

    it('u unmarks read lines where they are: a line, a count, a selection', function()
      open()
      keys('6s')
      eq({ read(), lnum() }, { '6 of 102', 7 })

      keys('ggj')
      keys('u')
      eq({ read(), lnum() }, { '5 of 102', 3 })
      keys('2u')
      eq({ read(), lnum() }, { '3 of 102', 5 })
      keys('Vju')
      eq({ read(), lnum() }, { '1 of 102', 7 })

      -- An unread line has nothing to unmark
      keys('u')
      eq(read(), '1 of 102')
      local stretches = unread('unseen a/x.lua')
      eq({ #stretches, #stretches[1], stretches[1][1] }, { 1, 59, 'x line 2' })
    end)

    it("u in the seen view unmarks the cursor's line", function()
      open()
      keys('3s')
      H.select('seen a/x.lua', 1)
      keys('j')
      keys('u')
      eq({ read(), H.entry() }, { '2 of 102', 'seen a/x.lua' })
      eq(unread('seen a/x.lua'), { { 'x line 1', 'x line 3' } })

      keys('gg')
      keys('2u')
      eq({ read(), H.entry() }, { '0 of 102', 'unseen a/x.lua' })
      eq(H.find('seen a/x.lua'), nil)
    end)

    it('moves a file read to its end to Seen, and shows the next unseen one', function()
      open()
      H.select('unseen docs/README.md', 1)
      keys('2s')
      eq(title():match('read .*'), 'read 2 of 102 lines (2.0%)')
      eq(H.entry(), 'unseen src/b/y.lua')
      eq(H.find('unseen docs/README.md'), nil)
      assert(H.find('seen docs/README.md'))
      H.assert_consistent()
    end)

    it('S and U mark and unmark the whole file', function()
      open()
      keys('S')
      eq({ read(), H.entry() }, { '60 of 102', 'unseen docs/README.md' })

      H.select('seen a/x.lua', 1)
      keys('U')
      eq({ read(), H.entry() }, { '0 of 102', 'unseen a/x.lua' })
    end)

    it('marks by the line in the split layout too', function()
      open({ layout = 'split' })
      keys('3s')
      eq({ read(), lnum() }, { '3 of 102', 4 })
      keys('kk')
      keys('u')
      eq({ read(), lnum() }, { '2 of 102', 3 })
      eq(unread('unseen a/x.lua')[1], { 'x line 2' })
    end)
  end)

  describe('moving in the diff:', function()
    it('J and K step between unread stretches, and to the next file at the edges', function()
      open()
      keys('jj')
      eq({ H.entry(), lnum() }, { 'unseen a/x.lua', 3 })
      keys('2s')
      eq(lnum(), 5)

      keys('K')
      eq(lnum(), 1)
      keys('J')
      eq(lnum(), 5)
      keys('J')
      eq({ H.entry(), lnum() }, { 'unseen docs/README.md', 1 })
      keys('K')
      eq({ H.entry(), lnum() }, { 'unseen a/x.lua', 5 })
      H.assert_consistent()
    end)
  end)

  describe('the list:', function()
    it('j and k move by the row, and Enter opens a directory', function()
      open()
      H.focus('list')
      keys('j')
      eq({ H.row(), H.entry() }, { 'docs', 'unseen a/x.lua' })

      keys('<CR>')
      eq(rows(), { 'Unseen', 'a 0%', 'x.lua', 'docs 0%', 'README.md', 'src 0%', 'new.txt' })
      keys('j')
      eq({ H.row(), H.entry() }, { 'unseen docs/README.md', 'unseen docs/README.md' })

      keys('k')
      keys('<CR>')
      eq(rows(), { 'Unseen', 'a 0%', 'x.lua', 'docs 0%', 'src 0%', 'new.txt' })
      keys('k')
      eq(H.row(), 'unseen a/x.lua')
    end)

    it('J and K jump between directories', function()
      open()
      H.focus('list')
      local seen = {}
      for _, key in ipairs({ 'J', 'J', 'J', 'K' }) do
        keys(key)
        seen[#seen + 1] = H.row()
      end
      eq(seen, { 'docs', 'src', 'a', 'src' })
    end)

    it('ends the row of a directory, and of a partly read file, with how much is read', function()
      open()
      keys('6s')
      eq(rows(), { 'Seen', 'a 10%', 'Unseen', 'a 10%', 'x.lua 10%', 'docs 0%', 'src 0%', 'new.txt' })
      eq(painted(5), { '10%' })
      eq(painted(8), {})
    end)

    it('rounds no percentage to 0% or to 100%', function()
      local lines = {}
      for i = 1, 200 do
        lines[i] = 'line ' .. i
      end
      H.commit({ ['big.txt'] = lines })
      open()
      H.select('unseen big.txt', 1)
      keys('s')
      eq(has_row('big.txt 1%'), true)
      keys('198s')
      eq({ read(), has_row('big.txt 99%') }, { '199 of 302', true })
    end)

    it('keeps the directories opened open through a mark', function()
      open()
      H.focus('list')
      to_row('src 0%')
      keys('<CR>')
      H.focus('diff')
      keys('s')
      eq(rows(), { 'Seen', 'a 1%', 'Unseen', 'a 1%', 'x.lua 1%', 'docs 0%', 'src 0%', 'b 0%', 'c 0%', 'new.txt' })
    end)

    it("S and U on a directory's row mark all under it, once confirmed", function()
      local prompts, answer = {}, 'n'
      console.input = function(prompt)
        prompts[#prompts + 1] = prompt
        return answer
      end

      open()
      H.focus('list')
      to_row('src 0%')
      keys('S')
      eq(prompts, { 'Mark all read under src/: 2 files, 10 lines? (y/N) ' })
      eq(read(), '0 of 102')

      answer = 'y'
      keys('S')
      eq(read(), '10 of 102')
      eq({ H.find('unseen src/b/y.lua'), H.find('unseen src/c/z.lua') }, {})
      eq(has_row('src 100%'), true)

      to_row('src 100%', 'Seen')
      keys('U')
      eq(prompts[3], 'Unmark all under src/: 2 files, 10 lines? (y/N) ')
      eq({ read(), H.find('seen src/b/y.lua') }, { '0 of 102' })
      eq(H.errors, {})
    end)

    it("S on a file's row marks the file", function()
      open()
      H.focus('list')
      keys('S')
      eq(read(), '60 of 102')
      assert(H.find('seen a/x.lua'))
    end)
  end)

  describe('excluding:', function()
    it('x takes a directory out of the review, and brings it back with its marks', function()
      open()
      H.select('unseen src/b/y.lua', 1)
      keys('2s')
      eq(read(), '2 of 102')

      H.focus('list')
      to_row('src 20%', 'Unseen')
      keys('x')
      eq(read(), '0 of 92')
      eq({ H.find('unseen src/b/y.lua'), H.find('seen src/b/y.lua'), H.find('unseen src/c/z.lua') }, {})
      -- Out of the way until asked for
      eq(rows()[#rows()], 'Excluded')

      to_row('Excluded')
      keys('<CR>')
      eq(rows()[#rows()], 'src')
      to_row('src', 'Excluded')
      keys('x')
      eq({ read(), has_row('Excluded') }, { '2 of 102', false })
      eq(unread('unseen src/b/y.lua'), { { 'y 3 C4', 'y 4', 'y 5' } })
      eq(H.errors, {})
    end)

    it('x takes a file out of the review', function()
      open()
      H.focus('list')
      eq(H.row(), 'unseen a/x.lua')
      keys('x')
      eq({ read(), H.find('unseen a/x.lua') }, { '0 of 42' })

      H.close()
      eq(saved_state().excluded, { ['a/x.lua'] = true })
      open()
      eq(read(), '0 of 42')
    end)

    it('leaves out lock files and generated files, until x brings one back', function()
      H.commit({
        ['Cargo.lock'] = { 'one', 'two', 'three', 'four', 'five' },
        ['sub/yarn.lock'] = { 'one', 'two', 'three' },
        ['.gitattributes'] = { 'gen.lua linguist-generated' },
        ['gen.lua'] = { 'one', 'two', 'three', 'four' },
      })
      open()
      -- The fixture's lines, and .gitattributes' one
      eq(read(), '0 of 103')

      H.focus('list')
      to_row('Excluded')
      keys('<CR>')
      eq(vim.list_slice(rows(), vim.fn.index(rows(), 'Excluded') + 1), { 'Excluded', 'sub', 'Cargo.lock', 'gen.lua' })

      to_row('Cargo.lock')
      keys('x')
      eq(read(), '0 of 108')
      assert(H.find('unseen Cargo.lock'))

      -- The state says so only of the file, and nothing once it is out again
      H.close()
      eq(saved_state().excluded, { ['Cargo.lock'] = false })
      open()
      eq(read(), '0 of 108')
      H.focus('list')
      to_row('Cargo.lock', 'Unseen')
      keys('x')
      eq(read(), '0 of 103')
      H.close()
      eq(saved_state().excluded, nil)
    end)
  end)

  describe('the diff:', function()
    -- Whether row `row` of the diff has an extmark `matching(details)`
    local function has_mark(row, matching)
      local bufnr = H.screen().scene:get('current').buffer.bufnr
      for _, namespace in pairs(vim.api.nvim_get_namespaces()) do
        local marks = vim.api.nvim_buf_get_extmarks(bufnr, namespace, { row - 1, 0 }, { row - 1, -1 }, { details = true })
        for _, mark in ipairs(marks) do
          if matching(mark[4]) then return true end
        end
      end
      return false
    end

    local function dimmed(row)
      return has_mark(row, function(details) return details.hl_group == 'GitComment' end)
    end

    local function colored(row)
      return has_mark(row, function(details) return details.line_hl_group ~= nil end)
    end

    for _, layout in ipairs({ 'unified', 'split' }) do
      it('shows unread lines plain and read lines dimmed, in ' .. layout, function()
        open({ layout = layout })
        keys('2s')
        eq({ dimmed(1), dimmed(2), dimmed(3), dimmed(4) }, { true, true, false, false })
        eq({ colored(1), colored(2), colored(3), colored(4) }, { false, false, false, false })
      end)
    end
  end)

  describe('a trunk that moved on:', function()
    -- Read all of src/b/y.lua, then have the trunk change its second line
    local function change_read_line(layout)
      open()
      H.select('unseen src/b/y.lua', 1)
      keys('S')
      H.close()
      H.commit({ ['src/b/y.lua'] = { 'y 1', 'y 2 NEW', 'y 3 C4', 'y 4', 'y 5' } })
      open({ layout = layout })
    end

    it('shows a read line the trunk changed as old against new, under M', function()
      change_read_line()
      eq(read(), '4 of 102')
      eq(hunks('unseen src/b/y.lua'), { { { 'y 2' }, { 'y 2 NEW' } } })
      assert(H.find('seen src/b/y.lua'))

      H.select('unseen src/b/y.lua', 1)
      eq(has_row('M y.lua 80%'), true)

      -- A row at a time: the old line, then the new one
      keys('s')
      eq(unread('unseen src/b/y.lua'), { { 'y 2 NEW' } })
      keys('s')
      eq({ read(), H.find('unseen src/b/y.lua') }, { '5 of 102' })
      eq(H.errors, {})
    end)

    it('marks the old and the new line of a row at once in the split layout', function()
      change_read_line('split')
      H.select('unseen src/b/y.lua', 1)
      keys('s')
      eq({ read(), H.find('unseen src/b/y.lua') }, { '5 of 102' })
    end)

    it('lists a read file the trunk deleted under D, until S acknowledges it', function()
      open()
      H.select('unseen docs/README.md', 1)
      keys('S')
      H.close()
      H.git('rm', '-q', 'docs/README.md')
      H.commit()

      open()
      eq(read(), '0 of 100')
      eq(hunks('unseen docs/README.md'), { { { 'readme', 'more' }, {} } })
      H.select('unseen docs/README.md', 1)
      eq(has_row('D README.md'), true)

      keys('S')
      eq({ H.find('unseen docs/README.md'), H.find('seen docs/README.md') }, {})
      H.close()
      eq(saved_state().entries, {})
    end)

    it("keeps a renamed file's marks", function()
      open()
      H.select('unseen new.txt', 1)
      keys('10s')
      H.close()
      H.git('mv', 'new.txt', 'renamed.txt')
      H.commit()

      open()
      eq({ read(), H.find('unseen new.txt') }, { '10 of 102' })
      local stretches = unread('unseen renamed.txt')
      eq({ #stretches, #stretches[1], stretches[1][1] }, { 1, 20, 'old 11' })
    end)
  end)

  describe('across sessions:', function()
    it('R resets the review, keeping a backup of it', function()
      open()
      keys('3s')
      keys('R')
      eq({ read(), H.find('seen a/x.lua') }, { '0 of 102' })

      H.close()
      eq(saved_state().entries, {})
      eq(vim.tbl_keys(saved_state('state.bak').entries), { 'a/x.lua' })
    end)

    it('keeps the marks for the next session', function()
      open()
      keys('3s')
      restart()
      open()
      eq(read(), '3 of 102')
      eq(unread('unseen a/x.lua')[1][1], 'x line 4')
    end)

    it('shows a read line that has a twin where it was marked', function()
      H.commit({ ['dup.lua'] = { 'a', 'end', 'b', 'end', 'c' } })
      open()
      H.select('unseen dup.lua', 1)
      keys('jjj')
      keys('s')
      -- A diff made afresh would take the read `end` for the first one
      local stretches = { { 'a', 'end', 'b' }, { 'c' } }
      eq(unread('unseen dup.lua'), stretches)

      restart()
      open()
      eq(unread('unseen dup.lua'), stretches)
    end)
  end)
end)
