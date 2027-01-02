---@diagnostic disable: undefined-field

local stub = require('luassert.stub')
local compat = require('rustaceanvim.compat')

local timeout_ms = 30000

local main_rs = {
  'fn main() {',
  '    println!("hello world");',
  '    second();',
  '}',
  '',
  'fn second() {',
  '    let unused = 42;',
  '    println!("second");',
  '}',
  '',
  'fn add(a: i32, b: i32) -> i32 {',
  '    a + b',
  '}',
  '',
  '#[cfg(test)]',
  'mod tests {',
  '    #[test]',
  '    fn test_main() {',
  '        assert_eq!(1 + 1, 2);',
  '    }',
  '',
  '    #[test]',
  '    fn test_add() {',
  '        assert_eq!(super::add(1, 2), 3);',
  '    }',
  '}',
  '',
  'struct Point {',
  '    x: i32,',
  '    y: i32,',
  '}',
  '',
  'fn make_point() {',
  '    let p = Point { x: 1, y: 2 };',
  '    let _ = p;',
  '}',
  '',
  'fn join_lines_fixture() {',
  '    let sum = 1',
  '        + 2;',
  '}',
  '',
  'fn call_second() {',
  '    second();',
  '}',
  '',
  'mod foo;',
  '',
  'mod mac {',
  '    macro_rules! hi {',
  '        ($name:literal) => {',
  '            println!("Hello {}", $name)',
  '        };',
  '    }',
  '}',
  '',
  'mod single;',
  '',
  'const ANSWER: i32 = 42;',
}

local foo_rs = {
  'pub fn foo() -> i32 {',
  '    42',
  '}',
}

local single_rs = {
  'fn placeholder() {}',
  'mod only {}',
}

local mod_mac_line = vim.fn.index(main_rs, 'mod mac {')

local initialized = false

local function setup_project()
  local root_dir = vim.fn.tempname()
  vim.fn.mkdir(vim.fs.joinpath(root_dir, 'src'), 'p')
  root_dir = vim.uv.fs_realpath(root_dir) or root_dir
  vim.fn.writefile({
    '[package]',
    'name = "rustaceanvim-test"',
    'version = "0.1.0"',
    'edition = "2021"',
  }, vim.fs.joinpath(root_dir, 'Cargo.toml'))
  vim.fn.writefile(main_rs, vim.fs.joinpath(root_dir, 'src', 'main.rs'))
  vim.fn.writefile(foo_rs, vim.fs.joinpath(root_dir, 'src', 'foo.rs'))
  vim.fn.writefile(single_rs, vim.fs.joinpath(root_dir, 'src', 'single.rs'))
  return root_dir
end

local function configure(root_dir, config)
  initialized = false
  vim.g.rustaceanvim = vim.tbl_deep_extend('force', {
    server = { root_dir = root_dir },
    tools = {
      on_initialized = function()
        initialized = true
      end,
    },
  }, config or {})
end

local function start_client(root_dir)
  initialized = false
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(bufnr, vim.fs.joinpath(root_dir, 'src', 'main.rs'))
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  vim.bo[bufnr].filetype = 'rust'
  vim.api.nvim_set_current_buf(bufnr)
  vim.cmd.source('ftplugin/rust.lua')

  local lsp = require('rustaceanvim.lsp')
  local ra = require('rustaceanvim.rust_analyzer')
  lsp.start(bufnr)
  local started = vim.wait(timeout_ms, function()
    return #ra.get_active_rustaceanvim_clients(bufnr) > 0
  end)
  local ready = started and vim.wait(timeout_ms, function()
    return initialized
  end)
  if not ready then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
  assert(started, 'failed to start the rust-analyzer LSP client')
  assert(ready, 'rust-analyzer did not finish initializing the workspace')
  return bufnr
end

local function stop_client(bufnr)
  if not bufnr then
    return
  end
  local ra = require('rustaceanvim.rust_analyzer')
  for _, client in ipairs(ra.get_active_rustaceanvim_clients(bufnr)) do
    client:stop()
    vim.wait(timeout_ms, function()
      return vim.lsp.get_client_by_id(client.id) == nil
    end)
  end
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

local function sync_buf(bufnr)
  local clients = vim.lsp.get_clients { bufnr = bufnr }
  if #clients == 0 then
    return
  end
  local done = false
  clients[1]:request('textDocument/documentSymbol', { textDocument = { uri = compat.uri_from_buf(bufnr) } }, function()
    done = true
  end, bufnr)
  vim.wait(timeout_ms, function()
    return done
  end)
end

local function has_label(labels, pattern)
  for _, label in ipairs(labels or {}) do
    if label:lower():find(pattern) then
      return true
    end
  end
  return false
end

local function reference_location(uri, line)
  return {
    uri = uri,
    range = {
      start = { line = line, character = 0 },
      ['end'] = { line = line, character = 1 },
    },
  }
end

local function request_code_actions(client, bufnr, line)
  local params = {
    textDocument = { uri = compat.uri_from_buf(bufnr) },
    range = {
      start = { line = line, character = 0 },
      ['end'] = { line = line, character = 3 },
    },
    context = { diagnostics = {} },
  }
  local actions
  client:request('textDocument/codeAction', params, function(err, result)
    if not err then
      actions = result
    end
  end, bufnr)
  vim.wait(timeout_ms, function()
    return actions ~= nil
  end)
  return actions
end

local function find_code_action(actions, pattern)
  return vim.iter(actions or {}):find(function(action)
    return action.title:lower():find(pattern, 1, true) ~= nil
  end)
end

local function resolve_code_action(client, bufnr, action)
  if action.edit then
    return action
  end
  local resolved
  client:request('codeAction/resolve', action, function(_, result)
    resolved = result
  end, bufnr)
  vim.wait(timeout_ms, function()
    return resolved ~= nil
  end)
  return resolved or action
end

local root_dir = setup_project()

local captured = nil
local captured_test
---@type string | nil
local captured_url

local notify_once = stub(vim, 'notify_once')
local notify = stub(vim, 'notify')
local deprecate = stub(vim, 'deprecate')

configure(root_dir, {
  dap = { autoload_configurations = false },
  tools = {
    enable_nextest = false,
    open_url = function(url)
      captured_url = url
    end,
    code_actions = { ui_select_fallback = true },
    executor = {
      execute_command = function(command, args, cwd, opts)
        captured = { command = command, args = args, cwd = cwd, opts = opts }
      end,
    },
    test_executor = {
      execute_command = function(command, args, cwd, opts)
        captured_test = { command = command, args = args, cwd = cwd, opts = opts }
      end,
    },
  },
})

local lsp = require('rustaceanvim.lsp')
local ra = require('rustaceanvim.rust_analyzer')
local RustaceanConfig = require('rustaceanvim.config.internal')
local Types = require('rustaceanvim.types.internal')
local ra_bin = Types.evaluate(RustaceanConfig.server.cmd)[1]

notify_once:revert()
notify:revert()
deprecate:revert()

describe('LSP client API', function()
  it("doesn't trigger notifications", function()
    if not pcall(assert.stub(notify_once).called, 0) then
      assert.stub(notify_once).called_with(nil)
    end
    if not pcall(assert.stub(notify).called, 0) then
      assert.stub(notify).called_with(nil)
    end
  end)
  it("doesn't trigger deprecation warnings", function()
    if not pcall(assert.stub(deprecate).called, 0) then
      assert.stub(deprecate).called_with(nil)
    end
  end)
  it('can spin up rust-analyzer.', function()
    assert(vim.fn.executable(ra_bin) == 1, ra_bin .. ' is not executable')
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(bufnr, 'test.rs')
    vim.bo[bufnr].filetype = 'rust'
    vim.api.nvim_set_current_buf(bufnr)
    vim.lsp.log.set_level(vim.lsp.log.levels.DEBUG)
    lsp.start(bufnr)
    local success = vim.wait(30000, function()
      return #ra.get_active_rustaceanvim_clients(bufnr) > 0
    end)
    if not success then
      local log_file = vim.lsp.log.get_filename()
      local log = vim.uv.fs_stat(log_file) and table.concat(vim.fn.readfile(log_file), '\n') or ''
      error('failed to start the rust-analyzer LSP client\n\n' .. log)
    end
    local done = false
    ra.get_active_rustaceanvim_clients(bufnr)[1]:request('textDocument/documentSymbol', {
      textDocument = { uri = compat.uri_from_buf(bufnr) },
    }, function()
      done = true
    end, bufnr)
    vim.wait(30000, function()
      return done
    end)
    for _, client in ipairs(ra.get_active_rustaceanvim_clients(bufnr)) do
      client:stop(true)
      vim.wait(30000, function()
        return vim.lsp.get_client_by_id(client.id) == nil
      end)
    end
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)

describe('RustLsp commands', function()
  local bufnr

  setup(function()
    bufnr = start_client(root_dir)
  end)

  teardown(function()
    stop_client(bufnr)
  end)

  it('runnables opens a prompt with the available targets', function()
    vim.api.nvim_set_current_buf(bufnr)
    local select = stub(vim.ui, 'select')
    vim.cmd.RustLsp('runnables')
    local options
    local called = vim.wait(timeout_ms, function()
      if #select.calls > 0 then
        options = select.calls[1].vals[1]
        return true
      end
      return false
    end)
    select:revert()
    assert.is_true(called)
    assert.is_true(has_label(options, 'run'))
    assert.is_true(has_label(options, 'test'))
  end)

  it('selecting a runnable runs the target', function()
    vim.api.nvim_set_current_buf(bufnr)
    captured = nil
    local select = stub(vim.ui, 'select')
    vim.cmd.RustLsp('runnables')
    local options, on_choice
    local called = vim.wait(timeout_ms, function()
      if #select.calls > 0 then
        options = select.calls[1].vals[1]
        on_choice = select.calls[1].vals[3]
        return true
      end
      return false
    end)
    select:revert()
    assert.is_true(called)
    local run_index
    for i, label in ipairs(options) do
      if label:lower():find('run') then
        run_index = i
        break
      end
    end
    assert.is_not_nil(run_index)
    on_choice(nil, run_index)
    assert.is_not_nil(captured)
    ---@diagnostic disable-next-line: need-check-nil
    assert.are.same('cargo', captured.command)
    ---@diagnostic disable-next-line: need-check-nil
    assert.are.same('run', captured.args[1])
  end)

  it('run executes the target at the cursor position', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    captured = nil
    vim.cmd.RustLsp('run')
    assert(
      vim.wait(timeout_ms, function()
        return captured ~= nil
      end),
      'executor was not called'
    )
    assert(captured)
    assert.are.same('cargo', captured.command)
    assert.are.same('run', captured.args[1])
  end)

  it('testables lists and runs test targets', function()
    vim.api.nvim_set_current_buf(bufnr)
    captured_test = {}
    local select = stub(vim.ui, 'select')
    vim.cmd.RustLsp('testables')
    local options, on_choice
    local called = vim.wait(timeout_ms, function()
      if #select.calls > 0 then
        options = select.calls[1].vals[1]
        on_choice = select.calls[1].vals[3]
        return true
      end
      return false
    end)
    select:revert()
    assert.is_true(called)
    assert.is_true(has_label(options, 'test'))
    assert.is_false(has_label(options, 'run'))
    on_choice(nil, 1)
    assert.is_not_nil(captured_test)
    assert.are.same('cargo', captured_test.command)
    assert.are.same('test', captured_test.args[1])
  end)

  it('expandMacro expands the macro at the cursor position', function()
    if require('rustaceanvim.shell').is_macos() then
      ---@diagnostic disable-next-line: missing-parameter
      pending('rust-analyzer does not respond to rust-analyzer/expandMacro on macOS')
    end
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 2, 4 })
    local ui = require('rustaceanvim.ui')
    local split = stub(ui, 'split')
    local resize = stub(ui, 'resize')
    vim.cmd.RustLsp('expandMacro')
    local expansion
    local rendered = vim.wait(timeout_ms, function()
      if #split.calls > 0 then
        expansion = table.concat(vim.api.nvim_buf_get_lines(split.calls[1].vals[2], 0, -1, false), '\n')
        return true
      end
      return false
    end)
    split:revert()
    resize:revert()
    assert.is_true(rendered)
    assert.matches('hello world', expansion, 1, true)
  end)

  it('moveItem moves the item up', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 6, 0 })
    vim.cmd.RustLsp { 'moveItem', 'up' }
    local moved = vim.wait(timeout_ms, function()
      local first_line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
      return first_line:find('fn second', 1, true) ~= nil
    end)
    assert.is_true(moved)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)

  it('codeAction applies the selected code action', function()
    vim.api.nvim_set_current_buf(bufnr)
    local target
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      local col = line:find('unused', 1, true)
      if col then
        target = { i, col - 1 }
        break
      end
    end
    assert(target, 'expected to find "unused" in the buffer')
    vim.api.nvim_win_set_cursor(0, target)
    local select = stub(vim.ui, 'select')
    vim.cmd.RustLsp('codeAction')
    local options, on_choice
    local called = vim.wait(timeout_ms, function()
      if #select.calls > 0 then
        options = select.calls[1].vals[1]
        on_choice = select.calls[1].vals[3]
        return true
      end
      return false
    end)
    select:revert()
    assert.is_true(called)
    assert.is_true(#options > 0)
    local type_index
    for i, item in ipairs(options) do
      if item.action.title:lower():find('explicit type') then
        type_index = i
        break
      end
    end
    assert.is_not_nil(type_index)
    on_choice(options[type_index], type_index)
    local applied = vim.wait(timeout_ms, function()
      local content = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
      return content:find(': i32', 1, true) ~= nil
    end)
    assert.is_true(applied)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)

  it('hover actions executes a hover action', function()
    vim.api.nvim_set_current_buf(bufnr)
    local goto_location = stub(vim.lsp.commands, 'rust-analyzer.gotoLocation')
    local target
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      local let_pos = line:find('let p =', 1, true)
      if let_pos then
        target = { i, let_pos + 3 }
        break
      end
    end
    assert(target, 'expected to find "let p =" in the buffer')
    vim.api.nvim_win_set_cursor(0, target)
    local before_wins = vim.api.nvim_list_wins()
    vim.cmd.RustLsp { 'hover', 'actions' }
    local preview_winnr
    local opened = vim.wait(timeout_ms, function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if not vim.tbl_contains(before_wins, w) then
          preview_winnr = w
          return true
        end
      end
      return false
    end)
    assert.is_true(opened)
    local preview_buf = vim.api.nvim_win_get_buf(preview_winnr)
    local goto_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(preview_buf, 0, -1, false)) do
      if line:find('Go to', 1, true) then
        goto_line = i
        break
      end
    end
    assert.is_not_nil(goto_line)
    vim.api.nvim_set_current_win(preview_winnr)
    vim.api.nvim_win_set_cursor(preview_winnr, { goto_line, 0 })
    local enter_mapped = vim.wait(timeout_ms, function()
      return not vim.tbl_isempty(vim.fn.maparg('<CR>', 'n', false, true))
    end)
    assert.is_true(enter_mapped)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
    local action
    local triggered = vim.wait(timeout_ms, function()
      if #goto_location.calls > 0 then
        action = goto_location.calls[1].vals[1]
        return true
      end
      return false
    end)
    goto_location:revert()
    assert.is_true(triggered)
    assert.matches('Point', action.title, 1, true)
  end)

  it('showReferences opens quickfix with the supplied locations', function()
    vim.api.nvim_set_current_buf(bufnr)
    local second_line, point_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('fn second', 1, true) then
        second_line = i - 1
      elseif line:find('struct Point', 1, true) then
        point_line = i - 1
      end
    end
    assert(second_line, 'expected to find "fn second" in the buffer')
    assert(point_line, 'expected to find "struct Point" in the buffer')
    local client = ra.get_active_rustaceanvim_clients(bufnr)[1]
    local uri = compat.uri_from_buf(bufnr)
    local command = {
      title = 'Go to references',
      arguments = {
        uri,
        { line = 0, character = 0 },
        { reference_location(uri, second_line), reference_location(uri, point_line) },
      },
    }
    local ctx = { client_id = client.id, bufnr = bufnr }
    vim.lsp.commands['rust-analyzer.showReferences'](command, ctx)
    assert.are.same('Go to references', vim.fn.getqflist({ title = 1 }).title)
    local entries = vim.fn.getqflist()
    assert.are.same(2, #entries)
    assert.are.same(second_line + 1, entries[1].lnum)
    assert.are.same(point_line + 1, entries[2].lnum)
    local qf_winid = vim.fn.getqflist({ winid = 1 }).winid
    if qf_winid ~= 0 then
      vim.api.nvim_win_close(qf_winid, true)
    end
    vim.fn.setqflist({}, 'r')
  end)

  it('showReferences jumps to a single supplied location', function()
    vim.api.nvim_set_current_buf(bufnr)
    local second_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('fn second', 1, true) then
        second_line = i - 1
        break
      end
    end
    assert(second_line, 'expected to find "fn second" in the buffer')
    local client = ra.get_active_rustaceanvim_clients(bufnr)[1]
    local uri = compat.uri_from_buf(bufnr)
    local command = {
      title = 'Go to references',
      arguments = {
        uri,
        { line = 0, character = 0 },
        { reference_location(uri, second_line) },
      },
    }
    local ctx = { client_id = client.id, bufnr = bufnr }
    vim.lsp.commands['rust-analyzer.showReferences'](command, ctx)
    assert.are.same({ second_line + 1, 0 }, vim.api.nvim_win_get_cursor(0))
  end)

  it('hover range evaluates the selected expression', function()
    vim.api.nvim_set_current_buf(bufnr)
    local expr_line, expr_col
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      local pos = line:find('Point { x: 1', 1, true)
      if pos then
        expr_line = i
        expr_col = pos
        break
      end
    end
    assert(expr_line, 'expected to find "Point { x: 1" in the buffer')
    vim.fn.setpos("'v", { 0, expr_line, expr_col - 1, 0 })
    vim.api.nvim_win_set_cursor(0, { expr_line, expr_col + 18 })
    local before_wins = vim.api.nvim_list_wins()
    vim.cmd.RustLsp { 'hover', 'range' }
    local preview_winnr
    local opened = vim.wait(timeout_ms, function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if not vim.tbl_contains(before_wins, w) then
          preview_winnr = w
          return true
        end
      end
      return false
    end)
    assert.is_true(opened)
    local content =
      table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(preview_winnr), 0, -1, false), '\n')
    assert.matches('Point', content, 1, true)
  end)

  it('explainError explains the error at the cursor', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.diagnostic.set(vim.api.nvim_create_namespace('rustaceanvim-test'), bufnr, {
      {
        lnum = 0,
        col = 0,
        severity = vim.diagnostic.severity.ERROR,
        source = 'rustc',
        code = 'E0308',
        message = 'mismatched types',
      },
    })
    local before_wins = vim.api.nvim_list_wins()
    vim.cmd.RustLsp { 'explainError', 'current' }
    local preview_winnr
    local opened = vim.wait(timeout_ms, function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if not vim.tbl_contains(before_wins, w) then
          preview_winnr = w
          return true
        end
      end
      return false
    end)
    assert.is_true(opened)
    local content =
      table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(preview_winnr), 0, -1, false), '\n')
    assert.matches('did not match', content, 1, true)
  end)

  it('renderDiagnostic renders the diagnostic at the cursor', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.diagnostic.set(vim.api.nvim_create_namespace('rustaceanvim-test'), bufnr, {
      {
        lnum = 0,
        col = 0,
        severity = vim.diagnostic.severity.WARN,
        source = 'rustc',
        code = 'unused_variables',
        message = 'unused variable',
        user_data = {
          lsp = {
            data = {
              rendered = 'warning: unused variable: `x`',
            },
          },
        },
      },
    })
    local contents
    local preview_buf = vim.api.nvim_create_buf(false, true)
    local preview = stub(vim.lsp.util, 'open_floating_preview')
    preview.invokes(function(lines)
      contents = lines
      return preview_buf, 0
    end)
    vim.cmd.RustLsp { 'renderDiagnostic', 'current' }
    local called = vim.wait(timeout_ms, function()
      return contents ~= nil
    end)
    preview:revert()
    vim.api.nvim_buf_delete(preview_buf, { force = true })
    assert.is_true(called)
    assert.matches('unused variable', table.concat(contents, '\n'), 1, true)
  end)

  it('relatedDiagnostics jumps to the related diagnostic', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.diagnostic.set(vim.api.nvim_create_namespace('rustaceanvim-test'), bufnr, {
      {
        lnum = 0,
        col = 0,
        severity = vim.diagnostic.severity.WARN,
        source = 'rustc',
        code = 'unused_variables',
        message = 'unused variable',
        user_data = {
          lsp = {
            relatedInformation = {
              {
                location = {
                  uri = compat.uri_from_buf(bufnr),
                  range = {
                    start = { line = 5, character = 0 },
                    ['end'] = { line = 5, character = 0 },
                  },
                },
                message = 'related location',
              },
            },
          },
        },
      },
      {
        lnum = 0,
        col = 4,
        end_col = 7,
        severity = vim.diagnostic.severity.WARN,
        source = 'rustc',
        code = 'dead_code',
        message = 'dead code',
        user_data = {
          lsp = {
            relatedInformation = {
              {
                location = {
                  uri = compat.uri_from_buf(bufnr),
                  range = {
                    start = { line = 20, character = 0 },
                    ['end'] = { line = 20, character = 0 },
                  },
                },
                message = 'other related location',
              },
            },
          },
        },
      },
    })
    vim.cmd.RustLsp('relatedDiagnostics')
    local jumped = vim.wait(timeout_ms, function()
      local cur = vim.api.nvim_win_get_cursor(0)
      local line = vim.api.nvim_buf_get_lines(bufnr, cur[1] - 1, cur[1], false)[1]
      return line ~= nil and line:find('fn second', 1, true) ~= nil
    end)
    assert.is_true(jumped)
  end)

  it('relatedTests jumps to the related test', function()
    vim.api.nvim_set_current_buf(bufnr)
    local add_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('fn add', 1, true) then
        add_line = i
        break
      end
    end
    assert(add_line, 'expected to find "fn add" in the buffer')
    vim.api.nvim_win_set_cursor(0, { add_line, 3 })
    vim.cmd.RustLsp('relatedTests')
    local jumped = vim.wait(timeout_ms, function()
      local cur = vim.api.nvim_win_get_cursor(0)
      local line = vim.api.nvim_buf_get_lines(bufnr, cur[1] - 1, cur[1], false)[1]
      return line ~= nil and line:find('fn test_add', 1, true) ~= nil
    end)
    assert.is_true(jumped)
  end)

  it('openCargo opens the Cargo.toml', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.cmd.RustLsp('openCargo')
    local opened = vim.wait(timeout_ms, function()
      return vim.api.nvim_buf_get_name(0):find('Cargo.toml', 1, true) ~= nil
    end)
    assert.is_true(opened)
  end)

  it('openDocs opens the docs.rs documentation', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 2, 4 })
    captured_url = nil
    vim.cmd.RustLsp('openDocs')
    local opened = vim.wait(timeout_ms, function()
      return captured_url ~= nil
    end)
    assert.is_true(opened)
    ---@cast captured_url string
    assert.matches('https://', captured_url, 1, true)
  end)

  it('parentModule jumps to the parent module', function()
    local foo_buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(foo_buf, vim.fs.joinpath(root_dir, 'src', 'foo.rs'))
    vim.api.nvim_buf_set_lines(foo_buf, 0, -1, false, foo_rs)
    vim.bo[foo_buf].filetype = 'rust'
    vim.api.nvim_set_current_buf(foo_buf)
    lsp.start(foo_buf)
    local attached = vim.wait(timeout_ms, function()
      return #ra.get_active_rustaceanvim_clients(foo_buf) > 0
    end)
    assert.is_true(attached)
    vim.cmd.RustLsp('parentModule')
    local jumped = vim.wait(timeout_ms, function()
      return vim.api.nvim_buf_get_name(0):find('main.rs', 1, true) ~= nil
    end)
    assert.is_true(jumped)
    vim.api.nvim_buf_delete(foo_buf, { force = true })
  end)

  it('childModules opens quickfix with the child modules', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.fn.setqflist({}, 'r')
    vim.cmd.RustLsp('childModules')
    local listed = vim.wait(timeout_ms, function()
      return vim.fn.getqflist({ title = 1 }).title == 'child modules'
    end)
    assert.is_true(listed)
    local expected_lines = {}
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:match('^mod ') then
        expected_lines[i] = true
      end
    end
    local entries = vim.fn.getqflist()
    assert.are.same(4, #entries)
    for _, entry in ipairs(entries) do
      assert(expected_lines[entry.lnum] == true, vim.inspect(entry))
    end
    local qf_winid = vim.fn.getqflist({ winid = 1 }).winid
    if qf_winid ~= 0 then
      vim.api.nvim_win_close(qf_winid, true)
    end
    vim.fn.setqflist({}, 'r')
  end)

  it('childModules jumps to a single child module', function()
    local single_buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(single_buf, vim.fs.joinpath(root_dir, 'src', 'single.rs'))
    vim.api.nvim_buf_set_lines(single_buf, 0, -1, false, single_rs)
    vim.bo[single_buf].filetype = 'rust'
    vim.api.nvim_set_current_buf(single_buf)
    lsp.start(single_buf)
    local attached = vim.wait(timeout_ms, function()
      return #ra.get_active_rustaceanvim_clients(single_buf) > 0
    end)
    assert.is_true(attached)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd.RustLsp('childModules')
    local jumped = vim.wait(timeout_ms, function()
      local cur = vim.api.nvim_win_get_cursor(0)
      local line = vim.api.nvim_buf_get_lines(single_buf, cur[1] - 1, cur[1], false)[1]
      return line ~= nil and line:find('mod only', 1, true) ~= nil
    end)
    assert.is_true(jumped)
    vim.api.nvim_buf_delete(single_buf, { force = true })
  end)

  it('childModules notifies when there are no child modules', function()
    local foo_buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(foo_buf, vim.fs.joinpath(root_dir, 'src', 'foo.rs'))
    vim.api.nvim_buf_set_lines(foo_buf, 0, -1, false, foo_rs)
    vim.bo[foo_buf].filetype = 'rust'
    vim.api.nvim_set_current_buf(foo_buf)
    lsp.start(foo_buf)
    local attached = vim.wait(timeout_ms, function()
      return #ra.get_active_rustaceanvim_clients(foo_buf) > 0
    end)
    assert.is_true(attached)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.fn.setqflist({}, 'r')
    local notify_stub = stub(vim, 'notify')
    vim.cmd.RustLsp('childModules')
    local notified = vim.wait(timeout_ms, function()
      return #notify_stub.calls > 0
    end)
    notify_stub:revert()
    assert.is_true(notified)
    assert.stub(notify_stub).called_with("Can't find child modules.", vim.log.levels.ERROR)
    assert.are.same(0, #vim.fn.getqflist())
    vim.api.nvim_buf_delete(foo_buf, { force = true })
  end)

  it('matchingBrace jumps from an opening brace to the closing brace', function()
    vim.api.nvim_set_current_buf(bufnr)
    local add_line
    local add_text
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('fn add(', 1, true) then
        add_line = i
        add_text = line
        break
      end
    end
    assert(add_line, 'expected to find "fn add" in the buffer')
    local brace = add_text:find('{[^}]*$')
    assert(brace, 'expected an opening brace on the "fn add" line')
    vim.api.nvim_win_set_cursor(0, { add_line, brace - 1 })
    vim.cmd.RustLsp('matchingBrace')
    local jumped = vim.wait(timeout_ms, function()
      return vim.deep_equal({ add_line + 2, 0 }, vim.api.nvim_win_get_cursor(0))
    end)
    assert.is_true(jumped)
  end)

  it('matchingBrace jumps from a closing paren to the opening paren', function()
    vim.api.nvim_set_current_buf(bufnr)
    local add_line
    local add_text
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('fn add(', 1, true) then
        add_line = i
        add_text = line
        break
      end
    end
    assert(add_line, 'expected to find "fn add" in the buffer')
    local open_paren = add_text:find('(', 1, true)
    local close_paren = add_text:find(') ->', 1, true)
    assert(open_paren and close_paren, 'expected matching parens on the "fn add" line')
    vim.api.nvim_win_set_cursor(0, { add_line, close_paren - 1 })
    vim.cmd.RustLsp('matchingBrace')
    local jumped = vim.wait(timeout_ms, function()
      return vim.deep_equal({ add_line, open_paren - 1 }, vim.api.nvim_win_get_cursor(0))
    end)
    assert.is_true(jumped)
  end)

  it('matchingBrace falls back to native % when rust-analyzer is unavailable', function()
    local no_client_buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(no_client_buf, 0, -1, false, { 'fn f() {', '    x', '}' })
    vim.api.nvim_set_current_buf(no_client_buf)
    require('rustaceanvim.commands').create_rust_lsp_command(no_client_buf)
    assert.are.same(0, #ra.get_active_rustaceanvim_clients(no_client_buf))
    vim.api.nvim_win_set_cursor(0, { 1, 7 })
    vim.cmd.RustLsp('matchingBrace')
    assert.are.same({ 3, 0 }, vim.api.nvim_win_get_cursor(0))
    vim.api.nvim_buf_delete(no_client_buf, { force = true })
  end)

  it('interpret opens a floating preview with the result', function()
    vim.api.nvim_set_current_buf(bufnr)
    local answer_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('const ANSWER', 1, true) then
        answer_line = i
        break
      end
    end
    assert(answer_line, 'expected to find "const ANSWER" in the buffer')
    vim.api.nvim_win_set_cursor(0, { answer_line, 6 })
    local main_win = vim.api.nvim_get_current_win()
    vim.cmd.RustLsp('interpret')
    local function find_result_win()
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).relative ~= '' then
          local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
          local content = table.concat(lines, '\n')
          if content:find('42', 1, true) and content:find('Finished in', 1, true) then
            return win
          end
        end
      end
    end
    local result_win
    local opened = vim.wait(timeout_ms, function()
      result_win = find_result_win()
      return result_win ~= nil
    end)
    assert.is_true(opened)
    assert(result_win, 'expected a floating preview with the interpret result')
    assert.are.same(main_win, vim.api.nvim_get_current_win())
    local result_buf = vim.api.nvim_win_get_buf(result_win)
    assert.is_false(vim.bo[result_buf].modifiable)
    assert.are.same('wipe', vim.bo[result_buf].bufhidden)
    vim.api.nvim_win_close(result_win, true)
  end)

  it('interpret does not open a preview at top level', function()
    vim.api.nvim_set_current_buf(bufnr)
    local top_line = vim.fn.index(main_rs, '') + 1
    assert.is_true(top_line > 0)
    local main_win = vim.api.nvim_get_current_win()
    local wins_before = #vim.api.nvim_tabpage_list_wins(0)
    vim.api.nvim_win_set_cursor(0, { top_line, 0 })
    local notify_stub = stub(vim, 'notify')
    vim.cmd.RustLsp('interpret')
    local notified = vim.wait(timeout_ms, function()
      return #notify_stub.calls > 0
    end)
    notify_stub:revert()
    assert.is_true(notified)
    assert.are.same(main_win, vim.api.nvim_get_current_win())
    assert.are.same(wins_before, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it('workspaceSymbol searches for symbols', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.cmd.RustLsp { 'workspaceSymbol', 'add' }
    local searched = vim.wait(timeout_ms, function()
      for _, item in ipairs(vim.fn.getqflist()) do
        if type(item.text) == 'string' and item.text:find('add', 1, true) then
          return true
        end
      end
      return false
    end)
    assert.is_true(searched)
  end)

  it('joinLines joins the lines', function()
    vim.api.nvim_set_current_buf(bufnr)
    local join_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('let sum', 1, true) then
        join_line = i
        break
      end
    end
    assert(join_line, 'expected to find "let sum" in the buffer')
    vim.api.nvim_win_set_cursor(0, { join_line, 0 })
    vim.cmd.RustLsp('joinLines')
    local joined = vim.wait(timeout_ms, function()
      local content = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
      return content:find('let sum = 1 + 2', 1, true) ~= nil
    end)
    assert.is_true(joined)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)

  it('ssr performs a structural search replace', function()
    vim.api.nvim_set_current_buf(bufnr)
    sync_buf(bufnr)
    vim.cmd.RustLsp { 'ssr', 'second() ==>> add(1, 2)' }
    local replaced = vim.wait(timeout_ms, function()
      local content = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
      return content:find('add(1, 2);', 1, true) ~= nil
    end)
    assert.is_true(replaced)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)

  it('ssr replaces within the visual selection', function()
    vim.api.nvim_set_current_buf(bufnr)
    local selected_line, unselected_line
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find('second();', 1, true) then
        if selected_line == nil then
          selected_line = i
        else
          unselected_line = i
          break
        end
      end
    end
    assert(selected_line, 'expected to find "second();" in the buffer')
    assert(unselected_line, 'expected a second "second();" in the buffer')
    vim.api.nvim_buf_set_mark(bufnr, '<', selected_line, 4, {})
    vim.api.nvim_buf_set_mark(bufnr, '>', selected_line, 12, {})
    sync_buf(bufnr)
    vim.cmd("'<,'>RustLsp ssr second() ==>> add(1, 2)")
    local replaced = vim.wait(timeout_ms, function()
      local selected = vim.api.nvim_buf_get_lines(bufnr, selected_line - 1, selected_line, false)[1]
      local unselected = vim.api.nvim_buf_get_lines(bufnr, unselected_line - 1, unselected_line, false)[1]
      return selected:find('add(1, 2)', 1, true) ~= nil and unselected:find('second();', 1, true) ~= nil
    end)
    assert.is_true(replaced)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)

  it('syntaxTree shows the syntax tree', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    sync_buf(bufnr)
    local ui = require('rustaceanvim.ui')
    local split = stub(ui, 'split')
    local resize = stub(ui, 'resize')
    vim.cmd.RustLsp('syntaxTree')
    local syntax_buf
    local opened = vim.wait(timeout_ms, function()
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(b):find('syntax.rust', 1, true) then
          syntax_buf = b
          return true
        end
      end
      return false
    end)
    split:revert()
    resize:revert()
    assert.is_true(opened)
    local content = table.concat(vim.api.nvim_buf_get_lines(syntax_buf, 0, -1, false), '\n')
    assert.matches('SOURCE_FILE', content, 1, true)
  end)

  it('view mir shows the MIR', function()
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 2, 4 })
    local ui = require('rustaceanvim.ui')
    local split = stub(ui, 'split')
    local resize = stub(ui, 'resize')
    vim.cmd.RustLsp { 'view', 'mir' }
    local mir
    local rendered = vim.wait(timeout_ms, function()
      if #split.calls > 0 then
        mir = table.concat(vim.api.nvim_buf_get_lines(split.calls[1].vals[2], 0, -1, false), '\n')
        return true
      end
      return false
    end)
    split:revert()
    resize:revert()
    assert.is_true(rendered)
    assert.matches('fn main', mir, 1, true)
  end)

  it('logFile opens the rust-analyzer log file', function()
    vim.api.nvim_set_current_buf(bufnr)
    local config = require('rustaceanvim.config.internal')
    local logfile = config.server.logfile
    vim.cmd.RustLsp('logFile')
    assert.equals(vim.fn.resolve(vim.api.nvim_buf_get_name(0)), vim.fn.resolve(logfile))
  end)

  it('debuggables selects a target and runs nvim-dap', function()
    vim.api.nvim_set_current_buf(bufnr)
    local select = stub(vim.ui, 'select')
    local dap = require('dap')
    local dap_run = stub(dap, 'run')
    vim.cmd.RustLsp('debuggables')
    local options
    local on_choice
    local prompted = vim.wait(timeout_ms, function()
      if #select.calls > 0 then
        options = select.calls[1].vals[1]
        on_choice = select.calls[1].vals[3]
        return true
      end
      return false
    end)
    assert.is_true(prompted)
    assert.is_not_nil(options)
    local choice
    for i, opt in ipairs(options) do
      if opt:find('build', 1, true) then
        choice = i
        break
      end
    end
    assert(choice, 'expected a "build" debuggable target')
    on_choice(nil, choice)
    local configured = vim.wait(timeout_ms, function()
      return #dap_run.calls > 0
    end)
    select:revert()
    dap_run:revert()
    assert.is_true(configured)
    local configuration = dap_run.calls[1].vals[1]
    assert.equals('codelldb', configuration.type)
    assert.matches('rustaceanvim-test', configuration.program, 1, true)
  end)
end)

describe('RustAnalyzer commands', function()
  local bufnr

  setup(function()
    bufnr = start_client(root_dir)
  end)

  teardown(function()
    stop_client(bufnr)
  end)

  it('switches the target and changes the resolved type', function()
    vim.api.nvim_set_current_buf(bufnr)
    local target_rs = {
      '#[cfg(any(target_os = "linux", target_os = "macos"))]',
      'fn target_dependent() -> i32 {',
      '    42',
      '}',
      '',
      '#[cfg(target_os = "windows")]',
      'fn target_dependent() -> u64 {',
      '    42',
      '}',
      '',
      'fn main() {',
      '    let x = target_dependent();',
      '    let _ = x;',
      '}',
    }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, target_rs)
    sync_buf(bufnr)

    local row, col
    for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      local pos = line:find('let x =', 1, true)
      if pos then
        row = i - 1
        col = pos + 3
        break
      end
    end
    assert(row, 'expected to find "let x =" in the buffer')

    local function hover(wait_ms)
      local clients = vim.lsp.get_clients { bufnr = bufnr }
      if #clients == 0 then
        return nil
      end
      local result
      clients[1]:request('textDocument/hover', {
        textDocument = { uri = compat.uri_from_buf(bufnr) },
        position = { line = row, character = col },
      }, function(_, res)
        result = res
      end)
      vim.wait(wait_ms or timeout_ms, function()
        return result ~= nil
      end)
      if not result or not result.contents then
        return nil
      end
      return table.concat(vim.lsp.util.convert_input_to_markdown_lines(result.contents, {}), '\n')
    end

    local before = hover()
    assert.is_not_nil(before)
    ---@cast before string
    assert.matches('i32', before, 1, true)

    vim.cmd.RustAnalyzer { 'target', 'x86_64-pc-windows-gnu' }

    local after
    local changed = vim.wait(timeout_ms, function()
      after = hover(1000)
      return after ~= nil and after:find('u64', 1, true) ~= nil
    end)
    assert.is_true(changed)
    ---@cast after string
    assert.matches('u64', after, 1, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, main_rs)
  end)
end)

describe('code actions', function()
  local bufnr

  setup(function()
    bufnr = start_client(root_dir)
  end)

  teardown(function()
    stop_client(bufnr)
  end)

  it('extracts a module with macro_rules without expanding snippet syntax', function()
    vim.api.nvim_set_current_buf(bufnr)
    sync_buf(bufnr)

    local client = ra.get_active_rustaceanvim_clients(bufnr)[1]
    local actions = request_code_actions(client, bufnr, mod_mac_line)
    local action = find_code_action(actions, 'extract module to file')
    assert(action, 'rust-analyzer did not offer the extract module action')
    action = resolve_code_action(client, bufnr, action)
    assert.is_not_nil(action.edit)

    vim.lsp.util.apply_workspace_edit(action.edit, client.offset_encoding)

    local mac_file = vim.fs.joinpath(root_dir, 'src', 'mac.rs')
    local mac_bufnr = vim.fn.bufnr(mac_file)
    assert.is_true(mac_bufnr > 0)
    vim.api.nvim_buf_call(mac_bufnr, function()
      vim.cmd.write()
    end)

    local extracted = table.concat(vim.fn.readfile(mac_file), '\n')
    assert.is_truthy(extracted:find('($name:literal)', 1, true))
  end)
end)
