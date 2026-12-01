local M = {}
local uv = vim.uv
local P = 'cph-ng.'

local defaults = {
  ['languages.cppCompiler'] = 'g++', ['languages.cppCompilerArgs'] = '-O2 -std=c++14 -Wall -DCPH',
  ['languages.cppObjcopy'] = 'objcopy', ['run.compilationTimeout'] = 10000, ['run.timeAddition'] = 1000,
  ['run.memoryAddition'] = 64,
  ['run.useWrapper'] = false, ['run.useHook'] = false, ['run.unlimitedStack'] = false, ['run.useRunner'] = false,
  ['comparing.oleSize'] = 8, ['comparing.regardPEAsAC'] = false, ['comparing.ignoreError'] = true,
  ['problem.defaultTimeLimit'] = 1000, ['problem.defaultMemoryLimit'] = 512,
  ['problem.problemFilePath'] = '${workspace}/.cph-ng/${relativeDirname}/${basename}.bin',
  ['problem.testcaseFilePath'] = '${workspace}/.cph-ng/${relativeDirname}/${basename}.${id}.${ext}',
  ['problem.maxInlineDataLength'] = 65536, ['problem.templateFile'] = '',
  ['problem.unzipFolder'] = '${workspace}/.cph-ng/${zipBasenameNoExt}', ['problem.deleteAfterUnzip'] = false,
  ['problem.clearBeforeLoad'] = false, ['problem.foundMatchTestcaseBehavior'] = 'always',
  ['problem.expandBehavior'] = 'firstFailed', ['problem.inputFileExtensionList'] = { '.in' },
  ['problem.outputFileExtensionList'] = { '.ans', '.out' }, ['sidebar.showOobe'] = true,
  ['sidebar.showTimer'] = true, ['sidebar.showAcGif'] = true, ['sidebar.hiddenStatuses'] = {},
}
local enums = {
  ['problem.foundMatchTestcaseBehavior'] = { 'always', 'never', 'ask' },
  ['problem.expandBehavior'] = { 'always', 'never', 'failed', 'first', 'firstFailed', 'same' },
}
local nonnegative = { ['run.compilationTimeout'] = true, ['run.timeAddition'] = true, ['run.memoryAddition'] = true,
  ['comparing.oleSize'] = true, ['problem.maxInlineDataLength'] = true }
local empty = { ['languages.cppCompilerArgs'] = true, ['problem.templateFile'] = true }

function M.fail(message) error(message, 0) end
function M.integer(v, min)
  return type(v) == 'number' and v >= min and v <= 9007199254740991 and v == math.floor(v)
end
function M.object(v) return type(v) == 'table' and not vim.islist(v) end
function M.string(v) return type(v) == 'string' and not v:find('\0', 1, true) end
function M.absolute(path, base)
  if path:sub(1, 2) == '~/' or path == '~' then path = vim.env.HOME .. path:sub(2) end
  if path:sub(1, 1) ~= '/' then path = (base or uv.cwd()) .. '/' .. path end
  return vim.fs.normalize(path, { expand_env = false })
end

M.plugin = M.absolute(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))))

function M.inside(path, root)
  return path == root or path:sub(1, #root + (root == '/' and 0 or 1)) == (root == '/' and '/' or root .. '/')
end
-- Resolve the existing prefix, including symlinks, even for an uncreated target.
function M.real(path)
  local resolved = uv.fs_realpath(path)
  if resolved then return resolved end
  if path == '/' or uv.fs_lstat(path) then M.fail('Cannot resolve path: ' .. path) end
  local parent = M.real(vim.fs.dirname(path))
  return M.absolute(vim.fs.basename(path), parent)
end
function M.cxx(path)
  local ext = path:match('(%.[^./]+)$')
  return ext and vim.tbl_contains({ '.cpp', '.cc', '.cxx', '.c++', '.C' }, ext)
end
function M.options(options)
  local out = { roots = {}, user_settings = options.user_settings and M.absolute(options.user_settings) }
  for _, root in ipairs(options.roots or {}) do out.roots[#out.roots + 1] = M.absolute(root) end
  return out
end
function M.root(path, options, directory)
  local root
  if #options.roots > 0 then
    for _, candidate in ipairs(options.roots) do
      local match = M.inside(path, candidate) and candidate or uv.fs_realpath(candidate)
      if match and M.inside(path, match) and (not root or #match > #root) then root = match end
    end
  else
    local dir = directory and path or vim.fs.dirname(path)
    while dir do
      local st = uv.fs_stat(M.absolute('.cph-ng', dir))
      if st and st.type == 'directory' then root = dir; break end
      if dir == '/' then break end
      dir = vim.fs.dirname(dir)
    end
  end
  if root and not M.inside(M.real(path), M.real(root)) then M.fail('Source escapes CPH-NG root: ' .. path) end
  return root
end

function M.read(path, optional, max)
  local fd, err, code = uv.fs_open(path, uv.constants.O_NONBLOCK, 0)
  if not fd then
    if optional and code == 'ENOENT' then return nil end
    M.fail(path .. ': ' .. err)
  end
  local st, staterr = uv.fs_fstat(fd)
  local data, readerr
  if st and st.type == 'file' then data, readerr = uv.fs_read(fd, math.min(st.size, max or st.size), 0) end
  local closed, closeerr = uv.fs_close(fd)
  if not data or not closed then M.fail(path .. ': ' .. (staterr or readerr or closeerr or 'not a regular file')) end
  return data
end

function M.jsonc(text)
  local out, i, start = {}, 1, 1
  while i <= #text do
    local ch, pair = text:sub(i, i), text:sub(i, i + 1)
    if ch == '"' then
      i = i + 1
      while i <= #text do
        local c = text:sub(i, i)
        i = i + (c == '\\' and 2 or 1)
        if c == '"' then break end
      end
    elseif pair == '//' or pair == '/*' then
      local stop = pair == '//' and (text:find('[\r\n]', i + 2) or (#text + 1))
      if pair == '/*' then
        local at = text:find('*/', i + 2, true)
        if not at then M.fail('unterminated block comment') end
        stop = at + 2
      end
      out[#out + 1] = text:sub(start, i - 1)
      out[#out + 1] = ' '
      i, start = stop, stop
    else i = i + 1 end
  end
  out[#out + 1] = text:sub(start)
  text, out, i, start = table.concat(out), {}, 1, 1
  local previous
  while i <= #text do
    local ch = text:sub(i, i)
    if ch == '"' then
      i = i + 1
      while i <= #text do
        local c = text:sub(i, i)
        i = i + (c == '\\' and 2 or 1)
        if c == '"' then break end
      end
      previous = '"'
    else
      if ch == ',' and previous and not previous:find('[%[{,:]') and text:find('^[ \n\r\t]*[}%]]', i + 1) then
        out[#out + 1] = text:sub(start, i - 1)
        start = i + 1
      end
      if ch:find('[^ \n\r\t]') then previous = ch end
      i = i + 1
    end
  end
  out[#out + 1] = text:sub(start)
  return vim.json.decode(table.concat(out))
end

local function valid(key, value, default)
  if type(default) == 'number' then return M.integer(value, nonnegative[key] and 0 or 1) end
  if type(default) == 'boolean' then return type(value) == 'boolean' end
  if type(default) == 'string' then
    return M.string(value) and (empty[key] or value ~= '') and (not enums[key] or vim.tbl_contains(enums[key], value))
  end
  if not vim.islist(value) then return false end
  for _, item in ipairs(value) do
    if not M.string(item) or item == '' then return false end
    if key ~= 'sidebar.hiddenStatuses' and not item:match('^%.[^/]+$') then return false end
  end
  return true
end

function M.load(root, options)
  local s = vim.deepcopy(defaults)
  local user = options.user_settings
  if not user then
    local home, xdg = vim.env.HOME, vim.env.XDG_CONFIG_HOME
    if not xdg or xdg == '' then xdg = home .. '/.config' end
    for _, p in ipairs({ home .. '/.var/app/com.vscodium.codium/config/VSCodium/User/settings.json',
      xdg .. '/VSCodium/User/settings.json', xdg .. '/Code/User/settings.json' }) do
      if vim.fn.filereadable(p) == 1 then user = M.absolute(p); break end
    end
  end
  local workspace = M.absolute('.vscode/settings.json', root)
  local function layer(path, optional)
    local raw = M.read(path, optional)
    if not raw then return end
    local ok, data = pcall(M.jsonc, raw)
    if not ok or not M.object(data) then M.fail(path .. ': ' .. (ok and 'expected a settings object' or tostring(data))) end
    for key, default in pairs(defaults) do
      local v = data[P .. key]
      if v ~= nil then
        if not valid(key, v, default) then M.fail(path .. ': invalid ' .. P .. key) end
        s[key] = v
      end
    end
  end
  if user then layer(user, false) end
  layer(workspace, true)
  s.root, s.user, s.workspace_settings = root, user, workspace
  return s
end

function M.paths(s, src, vars)
  local dirname, basename = vim.fs.dirname(src), vim.fs.basename(src)
  local stem, ext = basename:match('^(.*)(%.[^.]+)$')
  local relative = dirname == s.root and '.' or dirname:sub(#s.root + (s.root == '/' and 1 or 2))
  local map = { workspace = s.root, relativeDirname = relative, dirname = dirname, extname = ext or '',
    basename = basename, basenameNoExt = stem or basename, home = vim.env.HOME, tmp = vim.env.TMPDIR or '/tmp',
    extensionPath = M.plugin }
  for k, v in pairs(vars or {}) do map[k] = v end
  return map
end
function M.expand(text, vars)
  return (text:gsub('%${([^}]*)}', function(key)
    if vars[key] == nil then M.fail('Unknown placeholder ${' .. key .. '} in ' .. text) end
    return tostring(vars[key])
  end))
end
function M.path(s, src, key, vars)
  local ok, path = pcall(M.expand, s[key], M.paths(s, src, vars))
  if not ok then M.fail(P .. key .. ': ' .. path) end
  return M.absolute(path, s.root)
end
function M.template(s, src)
  if s['problem.templateFile'] ~= '' then return M.path(s, src, 'problem.templateFile') end
end
function M.generated(s, src, path, source_creation)
  local real = M.real(path)
  if path == s.root or real == M.real(s.root) or not M.inside(path, s.root) or not M.inside(real, M.real(s.root)) then
    M.fail('Generated path escapes the workspace or is its root: ' .. path)
  end
  local targets = { M.template(s, src) or false, s.user or false, s.workspace_settings }
  if not source_creation then targets[#targets + 1] = src end
  local st = uv.fs_stat(path)
  for _, target in ipairs(targets) do
    if target then
      local other = st and uv.fs_stat(target)
      if real == M.real(target) or (other and st.dev == other.dev and st.ino == other.ino) then
        M.fail('Generated path aliases a protected file: ' .. path)
      end
    end
  end
  return path
end
return M
