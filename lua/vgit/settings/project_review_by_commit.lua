local Config = require('vgit.core.Config')

return Config({
  list_position = 'left',
  -- Width of the file list column in left/right layouts. 0 = auto: size to
  -- the widest commit row, clamped to [72, 45% of the editor]. A positive
  -- number is a fixed width. In left layout the boundary is mouse-draggable,
  -- and a drag pins the dragged width for the rest of the session.
  list_width = 0,
  -- When the editor is too narrow for list_width plus diff_min_width per
  -- diff pane (two in the split layout, one in unified), the list narrows
  -- first, down to list_min_width; only then do the diff panes go below
  -- diff_min_width. Below even the minimums, all three shrink in proportion.
  list_min_width = 30,
  diff_min_width = 80,
  keymaps = {
    toggle_focus = {
      key = '<Tab>',
      desc = 'Switch focus between file list and diff preview',
    },
    previous = {
      key = 'k',
      desc = 'Previous',
    },
    next = {
      key = 'j',
      desc = 'Next',
    },
    mark_hunk = {
      key = 's',
      desc = 'Mark hunk seen (visual: mark selected lines)',
    },
    mark_file = {
      key = 'S',
      desc = 'Mark file seen',
    },
    unmark_hunk = {
      key = 'u',
      desc = 'Unmark hunk (visual: unmark selected lines)',
    },
    unmark_file = {
      key = 'U',
      desc = 'Unmark file',
    },
    reset = {
      key = 'R',
      desc = 'Reset all marks',
    },
    undo = {
      key = '<',
      desc = 'Undo last mark',
    },
    redo = {
      key = '>',
      desc = 'Redo last undone mark',
    },
    toggle_seen_context = {
      key = 'c',
      desc = 'Toggle seen context (show base lines under seen changes)',
    },
    other_section = {
      key = 'o',
      desc = 'Jump to the other section (Seen / Unseen)',
    },
    jump_section_next = {
      key = 'J',
      desc = 'Jump to next commit',
    },
    jump_section_prev = {
      key = 'K',
      desc = 'Jump to previous commit',
    },
  },
})
