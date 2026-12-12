local M = {}

local api = vim.api
local fn = vim.fn
local windows = fn.has('win32') == 1
local shell_quote = windows and '"' or "'"
local single_quote = windows and "'" or [['"'"']]
local double_quote = windows and '\\"' or '"'
local ctags_mod_efm = '%f\t%l\t%m'

local state = {
  did_setup = false,
  option = '',
  global_command = '',
}

local function err(msg)
  api.nvim_echo({ { 'Error: ' .. msg, 'WarningMsg' } }, true, {})
end

local function parse_command_line(line)
  line = line or ''
  local options = {}
  local pos = line:match('^%s*()')
  while true do
    local option, next_pos = line:match('^%-(%S*)%s*()', pos)
    if not option then
      break
    end
    pos = next_pos
    if option:sub(1, 1) ~= '-' then
      options[#options + 1] = option
      if option:sub(-1) == 'e' then
        break
      end
    end
  end
  return table.concat(options), line:sub(pos)
end

local function working_dir(file)
  if vim.g.Gtags_Emacs_Like_Mode ~= 1 then
    return
  end
  file = file or fn.expand('%:p')
  if file ~= '' then
    return fn.fnamemodify(file, ':h')
  end
end

local function custom_quotes()
  return vim.g.Gtags_Shell_Quote_Char ~= shell_quote
    or vim.g.Gtags_Single_Quote_Char ~= single_quote
    or vim.g.Gtags_Double_Quote_Char ~= double_quote
end

local function command(argv, dir, pattern)
  local executable = fn.executable(argv[1]) == 1
  if executable and not dir and not (pattern and custom_quotes()) then
    if pattern then
      argv[#argv + 1] = pattern
    end
    return argv
  end

  -- GTAGSGLOBAL also accepts a shell command prefix.
  local cmd = executable and fn.shellescape(argv[1]) or argv[1]
  if dir then
    cmd = 'cd ' .. fn.shellescape(dir) .. ' && ' .. cmd
  end
  for i = 2, #argv do
    cmd = cmd .. ' ' .. fn.shellescape(argv[i])
  end
  if pattern then
    local quote = vim.g.Gtags_Shell_Quote_Char
    local escaped = pattern:gsub('[\'"]', {
      ["'"] = vim.g.Gtags_Single_Quote_Char,
      ['"'] = vim.g.Gtags_Double_Quote_Char,
    })
    cmd = cmd .. ' ' .. quote .. escaped .. quote
  end
  return cmd
end

local function file_candidates(lead)
  if fn.isdirectory(lead) == 1 and lead:sub(-1) ~= '/' then
    lead = lead .. '/'
  end
  return fn.glob(lead .. '*', false, true)
end

local function update_file(file)
  if file and file ~= '' then
    return fn.fnamemodify(file, ':p')
  end
  return fn.expand('%:p')
end

local update_order, pending = {}, {}
local first, last = 1, 0

local function start_update()
  while first <= last do
    local file = update_order[first]
    update_order[first] = nil
    first = first + 1
    local cmd = pending[file]
    -- A save during the running update must be allowed to queue the file again.
    pending[file] = nil
    if fn.jobstart(cmd, { on_exit = start_update }) > 0 then
      return
    end
  end
  first, last = 1, 0
end

function M.auto_update(file)
  file = update_file(file)
  if file == '' or pending[file] then
    return
  end

  local cmd = command({ state.global_command, '-u', '--single-update=' .. file }, working_dir(file))
  last = last + 1
  update_order[last] = file
  pending[file] = cmd
  if last == 1 then
    start_update()
  end
end

local function quickfix_data(lines)
  local efm = vim.g.Gtags_Efm
  if vim.g.Gtags_Result ~= 'ctags-mod' or efm ~= ctags_mod_efm then
    return { lines = lines, efm = efm }
  end

  -- GLOBAL emits absolute paths. Resolve each file once per search.
  local buffers, items = {}, {}
  for i, line in ipairs(lines) do
    local path, lnum, text = line:match('^([^\t]+)\t(%d+)\t(.+)$')
    if not path then
      return { lines = lines, efm = efm }
    end
    local buf = buffers[path] or fn.bufadd(path)
    buffers[path] = buf
    items[i] = { bufnr = buf, lnum = tonumber(lnum), nr = -1, text = text }
  end
  return { items = items }
end

function M.exec_load(option, long_option, pattern, flags)
  local append = (flags or ''):find('a', 1, true)
  local function fail(msg)
    if not append then
      fn.setqflist({}, 'r')
    end
    err(msg)
  end

  local isfile = option:find('f', 1, true)
  if isfile and fn.filereadable(pattern) == 0 then
    return fail('File ' .. pattern .. ' not found.')
  end
  local args = { state.global_command, '--path-style=absolute' }
  if long_option ~= '' then
    args[#args + 1] = long_option
  end
  args[#args + 1] = '--result=' .. vim.g.Gtags_Result
  args[#args + 1] = '-q' .. option:gsub('[cenpquv]', '') .. (isfile and '' or 'e')
  local dir = working_dir()
  if dir and isfile then
    pattern = fn.fnamemodify(pattern, ':p')
  end
  local cmd = command(args, dir, pattern)
  local lines = fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then
    if vim.v.shell_error == 2 then
      return fail('invalid arguments. please use the latest GLOBAL.')
    elseif vim.v.shell_error == 3 then
      return fail('GTAGS not found.')
    end
    local display = type(cmd) == 'table' and table.concat(cmd, ' ') or cmd
    return fail('global command failed. command line: ' .. display)
  end
  if #lines == 0 then
    if isfile then
      return fail('Tag not found in ' .. pattern .. '.')
    elseif option:find('P', 1, true) then
      return fail('Path which matches to ' .. pattern .. ' not found.')
    elseif option:find('g', 1, true) then
      return fail('Line which matches to ' .. pattern .. ' not found.')
    end
    local quote = vim.g.Gtags_Shell_Quote_Char
    return fail('Tag which matches to ' .. quote .. pattern .. quote .. ' not found.')
  end

  fn.setqflist({}, append and 'a' or 'r', quickfix_data(lines))
  if vim.g.Gtags_OpenQuickfixWindow == 1 then
    if vim.g.Gtags_Close_When_Single == 1 and fn.getqflist({ size = 0 }).size == 1 then
      vim.cmd('cclose')
    elseif vim.g.Gtags_VerticalWindow == 1 then
      vim.cmd('topleft vertical copen')
    else
      vim.cmd('botright copen')
    end
  end

  if not append and vim.g.Gtags_No_Auto_Jump ~= 1 then
    vim.cmd('cfirst')
  end
end

function M.run_global(line, flags)
  local option, pattern = parse_command_line(line)
  if pattern == '%' then
    pattern = fn.expand('%')
  elseif pattern == '#' then
    pattern = fn.expand('#')
  end
  if pattern == '' then
    state.option = option
    local input_line
    if option:find('f', 1, true) then
      input_line = fn.input('Gtags for file: ', fn.expand('%'), 'file')
    else
      input_line = fn.input('Gtags for pattern: ', fn.expand('<cword>'), 'custom,v:lua.GtagsCandidateCore')
    end
    local _, input_pattern = parse_command_line(input_line)
    pattern = input_pattern
    if pattern == '' then
      err('Pattern not specified.')
      return
    end
  end
  M.exec_load(option, '', pattern, flags)
end

function M.gtags_cursor()
  local pattern = fn.expand('<cword>')
  local option = string.format('--from-here=%s:%s', fn.line('.'), fn.expand('%:p'))
  M.exec_load('', option, pattern, '')
end

function M.gozilla()
  local filename = fn.expand('%:p')
  fn.system(command({ 'gozilla', '+' .. fn.line('.'), filename }, working_dir(filename)))
end

local function candidates(lead, as_list)
  if state.option:find('g', 1, true) then
    return as_list and {} or ''
  elseif state.option:find('f', 1, true) then
    local files = file_candidates(lead)
    return as_list and files or table.concat(files, '\n')
  end
  local cmd = command({ state.global_command, '-c' .. state.option, lead }, working_dir())
  return as_list and fn.systemlist(cmd) or fn.system(cmd)
end

function M.candidate_core(lead)
  return candidates(lead, false)
end

function M.command_complete(arg_lead, cmd_line)
  local args = cmd_line:gsub('^%s*Gtagsa?%s+', '')
  state.option = parse_command_line(args)
  return candidates(arg_lead, true)
end

local function setup_globals()
  if vim.g.Gtags_Use_Tags_Format ~= nil then
    vim.g.Gtags_Result = 'ctags'
    vim.g.Gtags_Efm = '%m\t%f\t%l'
  end
  local defaults = {
    Gtags_OpenQuickfixWindow = 1,
    Gtags_VerticalWindow = 0,
    Gtags_Auto_Map = 0,
    Gtags_Auto_Update = 0,
    Gtags_Emacs_Like_Mode = 0,
    Gtags_No_Auto_Jump = vim.g.Dont_Jump_Automatically or 0,
    Gtags_Close_When_Single = 0,
    Gtags_Result = 'ctags-mod',
    Gtags_Efm = ctags_mod_efm,
    Gtags_Shell_Quote_Char = shell_quote,
    Gtags_Single_Quote_Char = single_quote,
    Gtags_Double_Quote_Char = double_quote,
  }
  for name, value in pairs(defaults) do
    if vim.g[name] == nil then
      vim.g[name] = value
    end
  end

  state.global_command = vim.env.GTAGSGLOBAL
  if not state.global_command or state.global_command == '' then
    state.global_command = 'global'
  end
end

local function create_autocmd()
  if vim.g.Gtags_Auto_Update == 1 then
    local group = api.nvim_create_augroup('GtagsAutoUpdate', { clear = true })
    api.nvim_create_autocmd('BufWritePost', {
      group = group,
      pattern = '*',
      callback = function(args)
        M.auto_update(args.file)
      end,
    })
  end
end

local function create_maps()
  if vim.g.Gtags_Auto_Map == 1 then
    local opts = { remap = true }
    vim.keymap.set('n', '<F2>', ':copen<CR>', opts)
    vim.keymap.set('n', '<F4>', ':cclose<CR>', opts)
    vim.keymap.set('n', '<F5>', ':Gtags ', opts)
    vim.keymap.set('n', '<F6>', ':Gtags -f %<CR>', opts)
    vim.keymap.set('n', '<F7>', ':GtagsCursor<CR>', opts)
    vim.keymap.set('n', '<F8>', ':Gozilla<CR>', opts)
    vim.keymap.set('n', '<C-n>', ':cn<CR>', opts)
    vim.keymap.set('n', '<C-p>', ':cp<CR>', opts)
    vim.keymap.set('n', '<C-\\><C-]>', ':GtagsCursor<CR>', opts)
  end
end

function M.setup()
  if state.did_setup then
    return
  end
  setup_globals()
  _G.GtagsCandidateCore = M.candidate_core
  create_autocmd()
  create_maps()
  state.did_setup = true
  -- Explicit setup can run before Neovim sources plugin scripts.
  if not vim.g.loaded_gtags then
    vim.cmd('runtime plugin/gtags.lua')
  end
end

return M
