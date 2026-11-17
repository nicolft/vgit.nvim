local dimensions = require('vgit.ui.dimensions')

local eq = assert.are.same

describe('dimensions:', function()
  local columns

  before_each(function()
    columns = vim.o.columns
  end)

  after_each(function()
    vim.o.columns = columns
  end)

  describe('clamp_list_cols', function()
    local split = { list_min = 30, pane_min = 80, panes = 2 }

    it('gives the list its preferred width when the panes have room', function()
      vim.o.columns = 300
      eq(72, dimensions.clamp_list_cols(72, split))
    end)

    it('narrows the list first to keep the panes at their minimum', function()
      vim.o.columns = 200
      eq(40, dimensions.clamp_list_cols(72, split))
      vim.o.columns = 190
      eq(30, dimensions.clamp_list_cols(72, split))
    end)

    it('shrinks everything in proportion below the summed minimums', function()
      vim.o.columns = 95
      eq(15, dimensions.clamp_list_cols(72, split))
    end)

    it('never goes below the list minimum while the minimums fit', function()
      vim.o.columns = 300
      eq(30, dimensions.clamp_list_cols(10, split))
    end)

    it('reserves one pane in the unified layout', function()
      vim.o.columns = 150
      eq(70, dimensions.clamp_list_cols(72, { list_min = 30, pane_min = 80, panes = 1 }))
    end)

    it('defaults to a 20-column list beside 40 columns of diff', function()
      vim.o.columns = 100
      eq(60, dimensions.clamp_list_cols(80))
      vim.o.columns = 300
      eq(20, dimensions.clamp_list_cols(10))
    end)
  end)

  describe('list_limits', function()
    local setting = {
      get = function(_, key)
        return ({ list_min_width = 30, diff_min_width = 80 })[key]
      end,
    }

    it('counts two panes in the split layout and one in unified', function()
      eq({ list_min = 30, pane_min = 80, panes = 2 }, dimensions.list_limits(setting, 'split'))
      eq({ list_min = 30, pane_min = 80, panes = 1 }, dimensions.list_limits(setting, 'unified'))
    end)
  end)

  describe('fixed_split', function()
    it('converts back to the clamped columns', function()
      vim.o.columns = 201
      local list_pct, rest_pct, cols = dimensions.fixed_split(72, { list_min = 30, pane_min = 80, panes = 2 })
      eq(41, cols)
      eq(41, dimensions.convert(list_pct))
      eq(160, dimensions.convert(rest_pct))
    end)
  end)
end)
