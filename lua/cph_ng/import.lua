local S, T = require('cph_ng.settings'), require('cph_ng.store')
local uv = vim.uv
local M = {}
local function need(ok, what) if not ok then S.fail(what) end end
local function decode_companion(raw, label)
  local ok, p = pcall(vim.json.decode, raw)
  need(ok and S.object(p), label .. ': expected one Competitive Companion object')
  need(p.interactive == nil or p.interactive == false, 'Interactive Companion problems are not supported')
  need(S.string(p.name) and p.name ~= '' and S.string(p.url) and vim.islist(p.tests), 'Invalid Companion name, URL or tests')
  for _, key in ipairs({ 'timeLimit', 'memoryLimit' }) do
    need(p[key] == nil or S.integer(p[key], 1), 'Invalid Companion ' .. key)
  end
  for i, test in ipairs(p.tests) do
    need(S.object(test) and type(test.input) == 'string' and type(test.output) == 'string', 'Invalid Companion test ' .. i)
  end
  return p
end
local function companion(path)
  return decode_companion(S.read(path), path)
end
local function samples(p, data, changed)
  if #p.testcaseOrder == 0 then
    p.name, p.url = data.name, data.url
    p.overrides.timeLimitMs, p.overrides.memoryLimitMb = data.timeLimit or vim.NIL, data.memoryLimit or vim.NIL
  end
  for _, test in ipairs(data.tests) do
    local c = T.case()
    c.stdin.data, c.answer.data = test.input, test.output
    local id = T.add(p, c)
    changed[#changed + 1] = { id, 'stdin', c.stdin }
    changed[#changed + 1] = { id, 'answer', c.answer }
  end
end

local function classify(s, path)
  local ext = path:match('(%.[^./]+)$')
  if not ext then return end
  for _, field in ipairs({ 'stdin', 'answer' }) do
    local list = s[field == 'stdin' and 'problem.inputFileExtensionList' or 'problem.outputFileExtensionList']
    for i, suffix in ipairs(list) do
      if suffix == ext then return field, i, path:sub(1, -#ext - 1) end
    end
  end
end
local function regular(path)
  local st = uv.fs_lstat(path)
  return st and st.type == 'file'
end
local function links(input, output)
  local c = T.case()
  if input then c.stdin = { path = input } end
  if output then c.answer = { path = output } end
  return c
end
local function collection(s, dir, final)
  local groups = {}
  local function walk(base, relative)
    local iter, err = uv.fs_scandir(base)
    need(iter, err)
    while true do
      local name = uv.fs_scandir_next(iter)
      if not name then break end
      local path, rel = base .. '/' .. name, relative .. name
      local st = uv.fs_lstat(path)
      if st and st.type == 'directory' then walk(path, rel .. '/') end
      if st and st.type == 'file' then
        local field, rank, key = classify(s, rel)
        if field then
          local g = groups[key] or {}; groups[key] = g
          if not g[field] or rank < g[field][1] then g[field] = { rank, final .. '/' .. rel } end
        end
      end
    end
  end
  walk(dir, '')
  local keys, cases = vim.tbl_keys(groups), {}
  table.sort(keys)
  for _, key in ipairs(keys) do
    local g = groups[key]
    cases[#cases + 1] = links(g.stdin and g.stdin[2], g.answer and g.answer[2])
  end
  return cases
end
local function apply(snapshot, s, cases, data)
  local p, changed = vim.deepcopy(snapshot.problem), {}
  if data then
    need(#data.tests > 0, 'No Companion samples to import')
    samples(p, data, changed)
  else
    need(#cases > 0, 'No matching testcase files')
    if s['problem.clearBeforeLoad'] then p.testcases, p.testcaseOrder = vim.empty_dict(), {} end
    for _, c in ipairs(cases) do T.add(p, c) end
  end
  return T.save(snapshot, s, p, changed)
end
local function zip(snapshot, s, path)
  need(vim.fn.executable('python3') == 1, 'Missing tool: python3')
  local base = vim.fs.basename(path)
  local final = S.generated(s, snapshot.src, S.path(s, snapshot.src, 'problem.unzipFolder', {
    zipDirname = vim.fs.dirname(path), zipBasename = base, zipBasenameNoExt = base:sub(1, -5),
  }))
  need(not uv.fs_lstat(final), 'ZIP destination already exists: ' .. final)
  need(final ~= snapshot.path and not S.inside(snapshot.path, final), 'ZIP destination overlaps sidecar: ' .. final)
  local parent = vim.fs.dirname(final)
  T.mkdir(parent)
  local staging, err = uv.fs_mkdtemp(parent .. '/.cph-ng-zip-XXXXXX')
  need(staging, err)
  local installed = false
  local ok, result = pcall(function()
    local r = vim.system({ 'python3', S.plugin .. '/scripts/unzip.py', path, staging }):wait()
    need(r.code == 0, 'ZIP import: ' .. vim.trim(r.stderr or 'failed'))
    local cases = collection(s, staging, final)
    need(#cases > 0, 'No matching testcase files in ZIP')
    T.fresh(snapshot, s)
    -- Linux renameat2 with RENAME_NOREPLACE prevents replacing any directory, even an empty one.
    r = vim.system({ 'python3', S.plugin .. '/scripts/unzip.py', '--install', staging, final }):wait()
    need(r.code == 0, 'ZIP install: ' .. vim.trim(r.stderr or 'failed'))
    installed = true
    return apply(snapshot, s, cases)
  end)
  if not ok then vim.fn.delete(installed and final or staging, 'rf'); S.fail(result) end
  if s['problem.deleteAfterUnzip'] then
    local removed, unlinkerr = uv.fs_unlink(path)
    if not removed then vim.notify('Cases imported; could not delete ZIP: ' .. unlinkerr, vim.log.levels.WARN) end
  end
  return result
end

-- callback receives a thunk so asynchronous confirmation shares command error handling
-- and revalidates the original snapshot before applying its selection.
function M.run(snapshot, s, path, callback)
  local st = uv.fs_lstat(path)
  need(st, 'Import path does not exist: ' .. path)
  if st.type == 'directory' then
    return callback(function(latest) return apply(snapshot, latest, collection(latest, path, path)) end)
  end
  need(st.type == 'file', 'Not a regular import file: ' .. path)
  if path:lower():sub(-5) == '.json' then
    return callback(function(latest) return apply(snapshot, latest, nil, companion(path)) end)
  end
  if path:lower():sub(-4) == '.zip' then
    return callback(function(latest) return zip(snapshot, latest, path) end)
  end
  local field, _, stem = classify(s, path)
  need(field, 'Unrecognized testcase extension: ' .. path)
  local opposite = s[field == 'stdin' and 'problem.outputFileExtensionList' or 'problem.inputFileExtensionList']
  local partner
  for _, extension in ipairs(opposite) do
    if stem .. extension ~= path and regular(stem .. extension) then partner = stem .. extension; break end
  end
  local function finish(use)
    local other = use and partner or nil
    local c = field == 'stdin' and links(path, other) or links(other, path)
    callback(function(latest)
      need(regular(path) and (not other or regular(other)), 'Selected testcase file disappeared')
      return apply(snapshot, latest, { c })
    end)
  end
  local behavior = s['problem.foundMatchTestcaseBehavior']
  if partner and behavior == 'ask' then
    vim.ui.select({ 'Yes', 'No' }, { prompt = 'Include ' .. partner .. '?' }, function(choice)
      if choice then finish(choice == 'Yes') end
    end)
  else finish(behavior == 'always') end
end

local function create(src, data, options, remote)
  need(S.cxx(src), 'CphNew requires a C++ source path')
  local root = S.root(src, options)
  need(root, 'CphNew path is outside a CPH-NG workspace')
  local s = S.load(root, options)
  S.generated(s, src, src, true)
  local path = T.path(s, src)
  local source = uv.fs_lstat(src)
  local sidecar = uv.fs_lstat(path)
  if not remote and (source or sidecar) then S.fail('Source or sidecar already exists: ' .. src) end
  if source then need((uv.fs_stat(src) or {}).type == 'file', 'Not a source file: ' .. src) end
  local snapshot = T.load(s, src)
  if source and snapshot.raw then return end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(b)
    if name ~= '' and vim.bo[b].modified then
      local absolute = S.absolute(name)
      local real = uv.fs_realpath(absolute)
      need((source or (absolute ~= src and (not real or real ~= S.real(src))))
        and (snapshot.raw or (absolute ~= path and (not real or real ~= S.real(path)))),
        'A modified buffer already uses ' .. name)
    end
  end
  local body = ''
  local template = not source and S.template(s, src)
  if template then
    local text = S.read(template, true)
    if text then
      local title = data and data.name or T.empty(src).name
      local url = data and data.url or ''
      if remote then
        -- Network text is preserved in the sidecar, but cannot terminate a C++ literal or comment in a template.
        title = title:gsub('[^%w ._%-]', '_')
        if not url:match('^https?://[%w%._~:/?#@&=+%%%-]+$') then url = '' end
      end
      body = S.expand(text, { title = title, timeLimit = data and data.timeLimit or 0,
        memoryLimit = data and data.memoryLimit or 0, url = url })
    else vim.notify('CPH-NG template not found: ' .. template, vim.log.levels.WARN) end
  end
  if not source then T.create_file(src, body) end
  local ok, err = pcall(function()
    if data and not snapshot.raw then
      local changed = {}
      samples(snapshot.problem, data, changed)
      T.save(snapshot, s, snapshot.problem, changed)
    end
  end)
  if not ok then
    if not source then uv.fs_unlink(src) end
    S.fail(err)
  end
end

function M.new(src, json, options)
  create(src, json and companion(json), options)
end

function M.receive(raw, directory, options)
  local valid, data = pcall(decode_companion, raw, 'Request')
  if not valid then return 400, data end
  local stem = data.name:gsub('[^%w_%-]+', '_'):gsub('^_+', ''):sub(1, 96):gsub('_+$', '')
  if stem == '' then stem = 'problem-' .. T.id():sub(1, 8) end
  local src = S.absolute(stem .. '.cpp', directory)
  create(src, data, options, true)
  return 200, vim.fs.basename(src), src, S.object(data.batch) and S.integer(data.batch.size, 2)
end
return M
