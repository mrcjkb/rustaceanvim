local ra = require('rustaceanvim.rust_analyzer')
local ui = require('rustaceanvim.ui')

local M = {}

---@param offset_encoding string
---@return lsp.Handler
local function mk_handler(offset_encoding)
  ---@param err lsp.ResponseError | nil
  ---@param result lsp.Location[] | lsp.LocationLink[] | nil
  ---@return nil
  return function(err, result)
    if err then
      local message = 'childModules failed: ' .. (err.message or vim.inspect(err))
      vim.notify(message, vim.log.levels.ERROR)
      return
    end
    if result == nil or #result == 0 then
      vim.notify("Can't find child modules.", vim.log.levels.ERROR)
      return
    end
    ui.show_locations(result, offset_encoding, 'child modules')
  end
end

---@return nil
function M.child_modules()
  local clients = ra.get_active_rustaceanvim_clients(0)
  if #clients == 0 then
    return
  end
  local offset_encoding = clients[1].offset_encoding or 'utf-8'
  local params = vim.lsp.util.make_position_params(0, offset_encoding)
  ra.buf_request(0, 'experimental/childModules', params, mk_handler(offset_encoding))
end

return M.child_modules
