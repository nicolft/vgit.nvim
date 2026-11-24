local Config = require('vgit.core.Config')

return Config({
  -- Width of the file list column in columns. The boundary is also
  -- mouse-draggable, and a drag sets this for the rest of the session.
  list_width = 80,
  -- Files left out of the review, as globs: one without a slash goes by the
  -- file's name, wherever it is. Files marked `linguist-generated` in
  -- .gitattributes are left out too, and `exclude` in the list leaves out, or
  -- brings back, a file or a directory.
  exclude = { '*.lock', 'package-lock.json', 'pnpm-lock.yaml', 'go.sum' },
  keymaps = {
    toggle_focus = {
      key = '<Tab>',
      desc = 'Switch focus between file list and diff preview',
    },
    previous = {
      key = 'k',
      desc = 'Previous row (list only)',
    },
    next = {
      key = 'j',
      desc = 'Next row (list only)',
    },
    mark_hunk = {
      key = 's',
      desc = 'Mark line read (count: that many; visual: the selected lines)',
    },
    mark_file = {
      key = 'S',
      desc = 'Mark file read (on a directory row: everything under it)',
    },
    unmark_hunk = {
      key = 'u',
      desc = 'Unmark line (count: that many; visual: the selected lines)',
    },
    unmark_file = {
      key = 'U',
      desc = 'Unmark file (on a directory row: everything under it)',
    },
    exclude = {
      key = 'x',
      desc = 'Exclude the file or directory from the review, or include it again (list only)',
    },
    reset = {
      key = 'R',
      desc = 'Reset all marks',
    },
    jump_section_next = {
      key = 'J',
      desc = 'Next unread stretch (list: next directory)',
    },
    jump_section_prev = {
      key = 'K',
      desc = 'Previous unread stretch (list: previous directory)',
    },
  },
})
