local config = require('rustaceanvim.config.internal')
local ra = require('rustaceanvim.rust_analyzer')
local ui = require('rustaceanvim.ui')

local M = {}

---@type integer | nil
local latest_win_id

---@param lines string[]
local function render_float(lines)
  ui.close_win(latest_win_id)
  local bufnr, winnr = vim.lsp.util.open_floating_preview(
    lines,
    'plaintext',
    vim.tbl_extend('keep', config.tools.float_win_config, {
      focus_id = 'rust-analyzer-interpret',
    })
  )

  local function close_float()
    ui.close_win(winnr)
    latest_win_id = nil
  end

  vim.keymap.set('n', 'q', close_float, { buffer = bufnr, noremap = true, silent = true })
  vim.keymap.set('n', '<Esc>', close_float, { buffer = bufnr, noremap = true, silent = true })

  if config.tools.float_win_config.auto_focus then
    vim.api.nvim_set_current_win(winnr)
  end
  latest_win_id = winnr
end

---@return lsp.Handler
local function mk_handler()
  ---@param err lsp.ResponseError | nil
  ---@param result string | nil
  return function(err, result)
    if err then
      local message = 'interpret failed: ' .. (err.message or vim.inspect(err))
      vim.notify(message, vim.log.levels.ERROR)
      return
    end
    if result == 'Not inside a function, const or static' then
      vim.notify('rust-analyzer: not inside a function, const or static', vim.log.levels.WARN)
      return
    end
    if type(result) ~= 'string' then
      local message = 'interpret failed: ' .. vim.inspect(result)
      vim.notify(message, vim.log.levels.ERROR)
      return
    end

    render_float(vim.split(result, '\n'))
  end
end

function M.interpret()
  local bufnr = vim.api.nvim_get_current_buf()
  local clients = ra.get_active_rustaceanvim_clients(bufnr)
  if #clients == 0 then
    return
  end

  local offset_encoding = clients[1].offset_encoding or 'utf-8'
  local params = vim.lsp.util.make_position_params(0, offset_encoding)
  ra.buf_request(bufnr, 'rust-analyzer/interpretFunction', params, mk_handler())
end

return M.interpret
