local M = {}

---@param bufnr integer | nil
function M.delete_buf(bufnr)
  if bufnr ~= nil and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

---@param winnr integer | nil
function M.close_win(winnr)
  if winnr ~= nil and vim.api.nvim_win_is_valid(winnr) then
    vim.api.nvim_win_close(winnr, true)
  end
end

---@param vertical boolean
---@param bufnr integer
function M.split(vertical, bufnr)
  local cmd = vertical and 'vsplit' or 'split'

  vim.cmd(cmd)
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, bufnr)
end

---@param vertical boolean
---@param amount string
function M.resize(vertical, amount)
  local cmd = vertical and 'vertical resize ' or 'resize'
  cmd = cmd .. amount

  vim.cmd(cmd)
end

---@param locations lsp.Location[] | lsp.LocationLink[]
---@param offset_encoding string
---@param title string
function M.show_locations(locations, offset_encoding, title)
  if #locations == 1 then
    vim.lsp.util.show_document(locations[1], offset_encoding, { reuse_win = true, focus = true })
  else
    local quickfix_entries = vim.lsp.util.locations_to_items(locations, offset_encoding)
    vim.fn.setqflist({}, ' ', { title = title, items = quickfix_entries })
    vim.cmd([[ botright copen ]])
  end
end

return M
