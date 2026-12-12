-- Run from the plugin root with nvim --headless -u NONE -i NONE -n -l tests/gtags.lua
local fn = vim.fn
local function eq(expected, actual)
  assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

vim.opt.runtimepath:prepend(fn.getcwd())
vim.env.GTAGSGLOBAL = nil
vim.env.GTAGSROOT = nil
vim.env.GTAGSDBPATH = nil
vim.g.Gtags_OpenQuickfixWindow = 0
vim.g.Gtags_No_Auto_Jump = 1
vim.cmd('runtime plugin/gtags.lua')
assert(not package.loaded.gtags)

local root = fn.tempname()
fn.mkdir(root .. '/src', 'p')
vim.api.nvim_set_current_dir(root)
fn.writefile({
  'int tag_alpha(void) { return 42; }',
  'int tag_beta(void) { return tag_alpha(); }',
  'int GtagsIdentifier(void) { return 0; }',
}, 'src/main.c')
local other = "src/other's file.c"
fn.writefile({
  'int another(void) { return tag_alpha(); }',
  [[// -literal "quoted" don't]],
  '//\ttag_alpha\twith tabs',
}, other)
local output = fn.system({ 'gtags' })
assert(vim.v.shell_error == 0, output)

eq({ 'tag_alpha', 'tag_beta' }, fn.getcompletion('Gtags tag_', 'cmdline'))
eq('tag_alpha\ntag_beta\n', GtagsCandidateCore('tag_'))
eq({}, fn.getcompletion('Gtagsa -gi tag_', 'cmdline'))
eq('', GtagsCandidateCore('tag_'))
eq({ 'src/main.c' }, fn.getcompletion('Gtagsa -f src/ma', 'cmdline'))

local function check_search(args, options, pattern, count)
  local efm = vim.o.errorformat
  vim.cmd('Gtags ' .. args)
  local lines =
    fn.systemlist({ 'global', '--path-style=absolute', '--result=' .. vim.g.Gtags_Result, options, pattern })
  eq(0, vim.v.shell_error)
  eq(count, #lines)
  eq(fn.getqflist({ lines = lines, efm = vim.g.Gtags_Efm }).items, fn.getqflist())
  eq(efm, vim.o.errorformat)
end

check_search('-g tag_alpha', '-qge', 'tag_alpha', 4)
check_search('GtagsIdentifier', '-qe', 'GtagsIdentifier', 1)
check_search([[-g -e -literal "quoted" don't]], '-qge', [[-literal "quoted" don't]], 1)
check_search('-f ' .. other, '-qf', other, 1)

vim.cmd('Gtags tag_alpha')
local definition = fn.getqflist()[1]
vim.cmd('Gtagsa -r tag_alpha')
local combined = fn.getqflist()
eq(3, #combined)
eq(definition, combined[1])
vim.cmd('silent Gtagsa no_such_tag')
eq(combined, fn.getqflist())
vim.cmd('silent Gtags no_such_tag')
eq({}, fn.getqflist())

vim.cmd('edit src/main.c')
vim.g.Gtags_Emacs_Like_Mode = 1
vim.api.nvim_win_set_cursor(0, { 1, 5 })
vim.cmd('GtagsCursor')
eq(2, #fn.getqflist())
check_search('-f %', '-qf', 'src/main.c', 3)
check_search([[-ge -literal "quoted" don't]], '-qge', [[-literal "quoted" don't]], 1)
vim.g.Gtags_Emacs_Like_Mode = 0
vim.g.Gtags_Result = 'ctags'
vim.g.Gtags_Efm = '%m\t%f\t%l'
check_search('tag_beta', '-qe', 'tag_beta', 1)

-- Hold each job until its exit callback to exercise overlapping saves deterministically.
local jobstart, jobs = fn.jobstart, {}
fn.jobstart = function(argv, opts)
  if argv[3]:match('failed%.c$') then
    return -1
  end
  jobs[#jobs + 1] = { file = argv[3], finish = opts.on_exit }
  return #jobs
end
local gtags = require('gtags')
vim.cmd('GtagsUpdate')
gtags.auto_update('failed.c')
gtags.auto_update(other)
gtags.auto_update(other)
gtags.auto_update('src/main.c')
eq(1, #jobs)
for i, file in ipairs({ 'src/main.c', other, 'src/main.c' }) do
  eq('--single-update=' .. fn.fnamemodify(file, ':p'), jobs[i].file)
  jobs[i].finish(i, 0, 'exit')
end
eq(3, #jobs)
gtags.auto_update(other)
eq(4, #jobs)
jobs[4].finish(4, 0, 'exit')
fn.jobstart = jobstart
print('Gtags tests passed')
