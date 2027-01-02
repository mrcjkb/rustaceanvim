---@mod rustaceanvim.health Health checks

local health = {}

local h = vim.health

---@class rustaceanvim.LuaDependency
---@field name string The name of the dependency
---@field module string The name of a module to check for
---@field is_optional fun():boolean Function that returns whether the dependency is optional
---@field is_configured fun():boolean Function that returns whether the dependency is configured
---@field url string URL (markdown)
---@field info string Additional information

---@type rustaceanvim.LuaDependency[]
local lua_dependencies = {
  {
    name = 'nvim-dap',
    module = 'dap',
    is_optional = function()
      return true
    end,
    is_configured = function()
      local rustaceanvim_opts = type(vim.g.rustaceanvim) == 'function' and vim.g.rustaceanvim()
        or vim.g.rustaceanvim
        or {}
      local dap_opts = vim.tbl_get(rustaceanvim_opts, 'dap')
      return type(dap_opts) == 'table'
    end,
    url = '[mfussenegger/nvim-dap](https://github.com/mfussenegger/nvim-dap)',
    info = 'Needed for debugging features',
  },
}

---@class rustaceanvim.ExternalDependency
---@field name string Name of the dependency
---@field required_version_spec? string Version range spec. See `vim.version.range()`
---@field get_binaries fun():string[] Function that returns the binaries to check for
---@field is_installed? fun(bin: string):boolean Default: `vim.fn.executable(bin) == 1`
---@field is_optional fun():boolean Function that returns whether the dependency is optional
---@field url string URL (markdown)
---@field info string Additional information
---@field extra_checks_if_installed? fun(bin: string) Optional extra checks to perform if the dependency is installed
---@field extra_checks_if_not_installed? fun() Optional extra checks to perform if the dependency is not installed

---@param dep rustaceanvim.LuaDependency
local function check_lua_dependency(dep)
  if pcall(require, dep.module) then
    h.ok(dep.url .. ' installed.')
    return
  end
  if dep.is_optional() then
    if dep.is_configured() then
      h.warn(('optional dependency %s is configured, but not installed. %s %s'):format(dep.name, dep.info, dep.url))
    else
      h.ok(('optional dependency %s not installed. %s %s'):format(dep.name, dep.info, dep.url))
    end
  else
    error(('Lua dependency %s not found: %s'):format(dep.name, dep.url))
  end
end

---@param dep rustaceanvim.ExternalDependency
---@return boolean is_installed
---@return string binary
---@return string version
local check_installed = function(dep)
  local binaries = dep.get_binaries()
  for _, binary in ipairs(binaries) do
    local is_executable = dep.is_installed or function(bin)
      return vim.fn.executable(bin) == 1
    end
    if is_executable(binary) then
      local success, result = pcall(vim.system, { binary, '--version' }, { text = true })
      if not success then
        return false, binary, binary .. ' --version could not be run: ' .. result
      end
      local obj = result:wait(1000)
      if obj.code == 124 then
        return false, binary, binary .. ' --version timed out.'
      elseif obj.code ~= 0 then
        return false, binary, obj.stderr ~= '' and obj.stderr or binary .. ' --version had non-zero exit code.'
      end
      local binary_version = obj.stdout
      ---@cast binary_version string (We do not disable stdout in the `vim.system` call)
      if dep.required_version_spec then
        local version_range = vim.version.range(dep.required_version_spec)
        if version_range and not version_range:has(binary_version) then
          local msg = 'Unsuported version. Required ' .. dep.required_version_spec .. ', but found ' .. binary_version
          return false, binary, msg
        end
      end
      return true, binary, binary_version
    end
  end
  return false, binaries[1], 'Could not find an executable binary.'
end

---@param dep rustaceanvim.ExternalDependency
local function check_external_dependency(dep)
  local is_installed, binary, version_or_err = check_installed(dep)
  if is_installed then
    ---@cast binary string
    local mb_version_newline_idx = version_or_err and version_or_err:find('\n')
    local mb_version_len = version_or_err
      and (mb_version_newline_idx and mb_version_newline_idx - 1 or version_or_err:len())
    version_or_err = version_or_err and version_or_err:sub(0, mb_version_len) or '(unknown version)'
    h.ok(('%s: found %s'):format(dep.name, version_or_err))
    if dep.extra_checks_if_installed then
      dep.extra_checks_if_installed(binary)
    end
    return
  end
  if not dep.is_optional() then
    h.error(([[
      %s: not found: %s
      rustaceanvim requires %s.
      %s
      ]]):format(dep.name, version_or_err, dep.url, dep.info))
  end
  if dep.extra_checks_if_not_installed then
    dep.extra_checks_if_not_installed()
  end
end

---@param config rustaceanvim.Config
local function check_config(config)
  h.start('Checking config')
  if vim.g.rustaceanvim and not config.was_g_rustaceanvim_sourced then
    error('vim.g.rustaceanvim is set, but it was sourced after rustaceanvim was initialized.')
  end
  local valid, err = require('rustaceanvim.config.check').validate(config)
  if valid then
    h.ok('No errors found in config.')
  else
    error(err or '' .. vim.g.rustaceanvim and '' or ' This looks like a plugin bug!')
  end
end

local function is_dap_enabled()
  if not pcall(require, 'dap') then
    return false
  end
  local rustaceanvim = vim.g.rustaceanvim or {}
  local opts = type(rustaceanvim) == 'function' and rustaceanvim() or rustaceanvim
  return vim.tbl_get(opts, 'dap', 'adapter') ~= false
end

local function check_for_conflicts()
  h.start('Checking for conflicting plugins')
  require('rustaceanvim.config.check').check_for_lspconfig_conflict(error)
  if package.loaded['rustaceanvim.neotest'] ~= nil and package.loaded['neotest-rust'] ~= nil then
    error('rustaceanvim.neotest and neotest-rust are both loaded. This is likely a conflict.')
    return
  end
  h.ok('No conflicting plugins detected.')
end

local function check_tree_sitter()
  h.start('Checking for tree-sitter parser')
  local has_tree_sitter_rust_parser = #vim.api.nvim_get_runtime_file('parser/rust.so', true) > 0
    or #vim.api.nvim_get_runtime_file('parser/rust.dll', true) > 0
  if has_tree_sitter_rust_parser then
    h.ok('tree-sitter parser for Rust detected.')
  else
    h.warn("No tree-sitter parser for Rust detected. Required by 'Rustc unpretty' command.")
  end
end

---@class rustaceanvim.AnalyzerStatusSection
---@field title string
---@field lines string[]

---@class rustaceanvim.AnalyzerStatus
---@field client_id integer
---@field sections rustaceanvim.AnalyzerStatusSection[]

---@param output string
---@return rustaceanvim.AnalyzerStatusSection[]
local function parse_analyzer_status(output)
  local sections = {}
  ---@type rustaceanvim.AnalyzerStatusSection | nil
  local current
  for _, line in ipairs(vim.split(output, '\n')) do
    local title = line:match('^([%u][%w ]+):%s*$')
    if title then
      current = { title = title, lines = {} }
      sections[#sections + 1] = current
    elseif current then
      current.lines[#current.lines + 1] = line
    end
  end
  return sections
end

---@param client vim.lsp.Client
---@return integer | nil
local function find_attached_buffer(client)
  local current_bufnr = vim.api.nvim_get_current_buf()
  if client.attached_buffers[current_bufnr] then
    return current_bufnr
  end
  for bufnr, _ in pairs(client.attached_buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      return bufnr
    end
  end
end

---@param client vim.lsp.Client
---@param bufnr integer
---@return rustaceanvim.AnalyzerStatus | nil
---@return string | nil
local function get_analyzer_status(client, bufnr)
  ---@type { textDocument: lsp_text_document }
  local params = { textDocument = vim.lsp.util.make_text_document_params(bufnr) }
  ---@diagnostic disable-next-line: param-type-mismatch
  local response, err = client:request_sync('rust-analyzer/analyzerStatus', params, 1000, bufnr)
  if response == nil or response.err ~= nil then
    local message = response and response.err and response.err.message or err or 'unknown error'
    return nil, message
  end
  if type(response.result) ~= 'string' then
    return nil, 'invalid response: ' .. vim.inspect(response.result)
  end
  return {
    client_id = client.id,
    sections = parse_analyzer_status(response.result),
  }
end

local function check_analyzer_status()
  h.start('Checking rust-analyzer status')
  local clients = require('rustaceanvim.rust_analyzer').get_active_rustaceanvim_clients()
  if #clients == 0 then
    h.info('No active rust-analyzer clients.')
    return
  end
  for _, client in ipairs(clients) do
    local bufnr = find_attached_buffer(client)
    if bufnr == nil then
      h.warn(('rust-analyzer client %d has no attached buffers.'):format(client.id))
    else
      local status, err = get_analyzer_status(client, bufnr)
      if status == nil then
        local format = 'rust-analyzer client %d analyzerStatus failed: %s'
        h.error(format:format(client.id, err))
      else
        h.ok(('rust-analyzer client %d status:'):format(status.client_id))
        for _, section in ipairs(status.sections) do
          h.start(section.title)
          for _, line in ipairs(section.lines) do
            if line ~= '' then
              h.info(line)
            end
          end
        end
      end
    end
  end
end

function health.check()
  local types = require('rustaceanvim.types.internal')
  local config = require('rustaceanvim.config.internal')

  h.start('Checking for Lua dependencies')
  for _, dep in ipairs(lua_dependencies) do
    check_lua_dependency(dep)
  end

  h.start('Checking external dependencies')

  local adapter = types.evaluate(config.dap.adapter)
  ---@cast adapter rustaceanvim.dap.executable.Config | rustaceanvim.dap.server.Config | boolean

  ---@return string
  local function get_rust_analyzer_binary()
    local default = 'rust-analyzer'
    if not config then
      return default
    end
    local cmd = types.evaluate(config.server.cmd)
    if not cmd or #cmd == 0 then
      return default
    end
    return cmd[1]
  end

  ---@type rustaceanvim.ExternalDependency[]
  local external_dependencies = {
    {
      name = 'rust-analyzer',
      get_binaries = function()
        return { get_rust_analyzer_binary() }
      end,
      is_installed = function(bin)
        local success = pcall(function()
          vim.system { bin, '--version' }
        end)
        return success
      end,
      is_optional = function()
        return false
      end,
      url = '[rust-analyzer](https://rust-analyzer.github.io/)',
      info = 'Required by the LSP client.',
      extra_checks_if_not_installed = function()
        local bin = get_rust_analyzer_binary()
        if vim.fn.executable(bin) == 1 then
          h.warn("rust-analyzer wrapper detected. Run 'rustup component add rust-analyzer' to install rust-analyzer.")
        end
      end,
    },
    {
      name = 'lspmux',
      get_binaries = function()
        return { 'lspmux' }
      end,
      is_installed = function(bin)
        local success = pcall(function()
          vim.system { bin, '--version' }
        end)
        return success
      end,
      is_optional = function()
        return true
      end,
      url = '[lspmux](https://codeberg.org/p2502/lspmux)',
      info = 'Multiplex server for rust-analyzer.',
    },
    {
      name = 'Cargo',
      get_binaries = function()
        return { 'cargo' }
      end,
      is_optional = function()
        return true
      end,
      url = '[Cargo](https://doc.rust-lang.org/cargo/)',
      info = [[
      The Rust package manager.
      Required by rust-analyzer for non-standalone files, and for debugging features.
      Not required in standalone files.
    ]],
    },
    {
      name = 'rustc',
      get_binaries = function()
        return { 'rustc' }
      end,
      is_optional = function()
        return true
      end,
      url = '[rustc](https://doc.rust-lang.org/rustc/what-is-rustc.html)',
      info = [[
      The Rust compiler.
      Called by `:RustLsp explainError`.
    ]],
    },
  }

  if config.tools.cargo_override then
    table.insert(external_dependencies, {
      name = 'Cargo override: ' .. config.tools.cargo_override,
      get_binaries = function()
        return { config.tools.cargo_override }
      end,
      is_optional = function()
        return true
      end,
      url = '',
      info = [[
      Set in the config to override the 'cargo' command for debugging and testing.
    ]],
    })
  elseif config.tools.enable_nextest then
    table.insert(external_dependencies, {
      name = 'cargo-nextest',
      required_version_spec = '>=0.9.81',
      get_binaries = function()
        return { 'cargo-nextest' }
      end,
      is_optional = function()
        return false
      end,
      url = '[cargo-nextest](https://nexte.st)',
      info = [[
      Next generation test runner for Rust projects.
      Optional dependency, required if the 'tools.enable_nextest' option is set.
    ]],
    })
  end

  if adapter ~= false then
    table.insert(external_dependencies, {
      name = adapter.name or 'debug adapter',
      get_binaries = function()
        if adapter.type == 'executable' then
          ---@cast adapter rustaceanvim.dap.executable.Config
          return { 'lldb', adapter.command }
        else
          ---@cast adapter rustaceanvim.dap.server.Config
          return { 'codelldb', adapter.executable.command }
        end
      end,
      is_optional = function()
        return true
      end,
      url = '[lldb](https://lldb.llvm.org/)',
      info = [[
      A debug adapter (defaults to: LLDB).
      Required for debugging features.
    ]],
    })
  end
  if adapter == false and is_dap_enabled() then
    h.warn('No debug adapter detected. Make sure either lldb or codelldb is available on the path.')
  end
  for _, dep in ipairs(external_dependencies) do
    check_external_dependency(dep)
  end
  check_config(config)
  check_for_conflicts()
  check_tree_sitter()
  check_analyzer_status()
end

return health
