local Config = require('vgit.core.Config')

return Config({
  -- Alignment when jumping to a hunk: 'top', 'center', or 'bottom'
  hunk_alignment = 'center',
  -- Width of the file list column in columns
  list_width = 80,
  -- When the editor is too narrow for list_width plus diff_min_width per
  -- diff pane (two in the split layout, one in unified), the list narrows
  -- first, down to list_min_width; only then do the diff panes go below
  -- diff_min_width. Below even the minimums, all three shrink in proportion.
  list_min_width = 30,
  diff_min_width = 80,
  keymaps = {
    commit = {
      key = 'C',
      desc = 'Commit',
    },
    stage_hunk = {
      key = 's',
      desc = 'Stage hunk (visual: stage selected lines)'
    },
    unstage_hunk = {
      key = 'u',
      desc = 'Unstage hunk (visual: unstage selected lines)'
    },
    reset_hunk = {
      key = 'r',
      desc = 'Reset hunk'
    },
    stage_file = {
      key = 'S',
      desc = 'Stage file'
    },
    unstage_file = {
      key = 'U',
      desc = 'Unstage file'
    },
    reset_file = {
      key = 'R',
      desc = 'Reset file'
    },
    toggle_focus = {
      key = '<Tab>',
      desc = 'Switch focus between file list and diff preview'
    },
    next = {
      key = 'j',
      desc = 'Next'
    },
    previous = {
      key = 'k',
      desc = 'Previous'
    },
    jump_section_next = {
      key = 'J',
      desc = 'Next section'
    },
    jump_section_prev = {
      key = 'K',
      desc = 'Previous section'
    },
    toggle_seen_context = {
      key = 'c',
      desc = 'Toggle staged context (show HEAD lines under staged changes)'
    },
  },
})
