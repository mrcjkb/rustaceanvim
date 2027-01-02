local ra = require('rustaceanvim.rust_analyzer')

local M = {}

local function fallback()
  vim.cmd([[normal! %]])
end

---@param offset_encoding string
---@param bufnr integer
---@param position lsp_position
---@return lsp.Handler
local function mk_handler(offset_encoding, bufnr, position)
  ---@param err lsp.ResponseError | nil
  ---@param result lsp.Position[] | nil
  ---@return nil
  return function(err, result)
    if err ~= nil or type(result) ~= 'table' or #result == 0 then
      return fallback()
    end

    local target = result[1]
    if target == nil then
      return fallback()
    end
    if target.line == position.line and target.character == position.character then
      return fallback()
    end

    local line = vim.api.nvim_buf_get_lines(bufnr, target.line, target.line + 1, false)[1]
    if line == nil then
      return fallback()
    end
    local byte_col = vim.str_byteindex(line, offset_encoding, target.character, false)
    vim.api.nvim_win_set_cursor(0, { target.line + 1, byte_col })
  end
end

function M.matching_brace()
  local bufnr = vim.api.nvim_get_current_buf()
  local clients = ra.get_active_rustaceanvim_clients(bufnr)
  if #clients == 0 then
    return fallback()
  end

  local offset_encoding = clients[1].offset_encoding or 'utf-8'
  local position_params = vim.lsp.util.make_position_params(0, offset_encoding)
  ---@type lsp_position
  local position = position_params.position
  ---@type { textDocument: lsp_text_document, positions: lsp_position[] }
  local params = {
    textDocument = position_params.textDocument,
    positions = { position },
  }
  local handler = mk_handler(offset_encoding, bufnr, position)
  ra.buf_request(bufnr, 'experimental/matchingBrace', params, handler)
end

return M.matching_brace
