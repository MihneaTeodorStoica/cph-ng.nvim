local S = require('cph_ng.settings')
local uv, null = vim.uv, vim.NIL
local M = { conflict = 'CPH-NG data changed on disk; reload and retry' }
local ext = { stdin = 'in', answer = 'ans', stdout = 'out', stderr = 'err' }
local function need(ok, what) if not ok then S.fail('Invalid ' .. what) end end
local function nullable(v, check) return v == nil or v == null or check(v) end

function M.id()
  local raw, err = uv.random(16)
  if not raw then S.fail(err) end
  local b = { raw:byte(1, 16) }
  b[7], b[9] = bit.bor(bit.band(b[7], 15), 64), bit.bor(bit.band(b[9], 63), 128)
  return ('%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x'):format(unpack(b))
end
function M.empty(src)
  local base = vim.fs.basename(src)
  return { version = '0.7.13', name = base:gsub('%.[^.]+$', ''), url = null, src = { path = src, hash = null },
    checker = null, interactor = null, stressTest = { generator = null, bruteForce = null, cnt = 0, state = 'inactive' },
    timeElapsedMs = 0, overrides = { timeLimitMs = null, memoryLimitMb = null, compiler = null, compilerArgs = null,
      interpreter = null, interpreterArgs = null }, testcases = vim.empty_dict(), testcaseOrder = {} }
end
function M.case()
  return { stdin = { data = '' }, answer = { data = '' }, isExpand = false, isDisabled = false, result = null }
end
function M.add(p, c)
  local id = M.id()
  while p.testcases[id] do id = M.id() end
  p.testcaseOrder[#p.testcaseOrder + 1], p.testcases[id] = id, c or M.case()
  return id
end

local function gzip(mode, bytes)
  if vim.fn.executable('gzip') ~= 1 then S.fail('Missing tool: gzip') end
  local r = vim.system({ 'gzip', mode }, { stdin = bytes }):wait()
  if r.code ~= 0 then S.fail('gzip: ' .. vim.trim(r.stderr or 'failed')) end
  return r.stdout
end
local function checkio(v, label)
  need(S.object(v) and ((type(v.data) == 'string' and v.path == nil)
    or (v.data == nil and S.string(v.path) and v.path ~= '')), label)
end
local function validate(p)
  need(S.object(p), 'problem object')
  local version = type(p.version) == 'string' and tonumber(p.version:match('^0%.7%.(%d+)$'))
  if not version or version < 8 or version > 13 or p.version ~= '0.7.' .. version then
    S.fail('Unsupported CPH-NG version: ' .. tostring(p.version))
  end
  need(type(p.name) == 'string', 'problem name')
  need(S.object(p.src) and S.string(p.src.path) and p.src.path ~= '', 'src.path')
  need(S.object(p.overrides), 'overrides')
  for _, k in ipairs({ 'timeLimitMs', 'memoryLimitMb' }) do
    need(nullable(p.overrides[k], function(v) return S.integer(v, 1) end), 'overrides.' .. k)
  end
  for _, k in ipairs({ 'compiler', 'compilerArgs' }) do need(nullable(p.overrides[k], S.string), 'overrides.' .. k) end
  need(S.object(p.testcases) and vim.islist(p.testcaseOrder), 'testcases or testcaseOrder')
  local seen = {}
  for _, id in ipairs(p.testcaseOrder) do
    need(S.string(id) and id ~= '' and not seen[id] and S.object(p.testcases[id]), 'testcase order entry ' .. tostring(id))
    seen[id] = true
    local c = p.testcases[id]
    need(type(c.isExpand) == 'boolean' and type(c.isDisabled) == 'boolean', id .. ' flags')
    checkio(c.stdin, id .. ' stdin'); checkio(c.answer, id .. ' answer')
    need(nullable(c.result, S.object), id .. ' result')
    if c.result and c.result ~= null then
      need(type(c.result.verdict) == 'string' and c.result.verdict ~= '', id .. ' result verdict')
      need(nullable(c.result.msg, function(v) return type(v) == 'string' end), id .. ' result msg')
      for _, k in ipairs({ 'stdout', 'stderr' }) do
        if c.result[k] ~= nil and c.result[k] ~= null then checkio(c.result[k], id .. ' ' .. k) end
      end
    end
  end
  for id in pairs(p.testcases) do need(seen[id], 'unlisted testcase ' .. id) end
end

local function eachio(p, cb)
  for _, id in ipairs(p.testcaseOrder) do
    local c = p.testcases[id]
    cb(c.stdin); cb(c.answer)
    if c.result and c.result ~= null then
      for _, k in ipairs({ 'stdout', 'stderr' }) do if type(c.result[k]) == 'table' then cb(c.result[k]) end end
    end
  end
end
local function remap(p, src)
  local new = vim.fs.dirname(src)
  local old = vim.fs.dirname(S.absolute(p.src.path, new))
  if p.src.path == src then return end
  eachio(p, function(io)
    if not io.path then return end
    local original = S.absolute(io.path, old)
    local file = uv.fs_stat(original)
    if old ~= new and not file then
      local a, b = {}, {}
      for part in old:gmatch('[^/]+') do a[#a + 1] = part end
      for part in original:gmatch('[^/]+') do b[#b + 1] = part end
      local i = 1
      while a[i] and a[i] == b[i] do i = i + 1 end
      local alternative = S.absolute(('../'):rep(#a - i + 1) .. table.concat(b, '/', i), new)
      local st = uv.fs_stat(alternative)
      if st and st.type == 'file' then original = alternative end
    end
    io.path = original
  end)
end

function M.path(s, src) return S.generated(s, src, S.path(s, src, 'problem.problemFilePath')) end
function M.load(s, src)
  local path = M.path(s, src)
  local raw, p = S.read(path, true)
  if raw then
    local ok, value = pcall(function()
      need(raw:sub(1, 2) == '\31\139', 'gzip header')
      local decoded = vim.json.decode(gzip('-dc', raw))
      validate(decoded)
      remap(decoded, src)
      return decoded
    end)
    if not ok then S.fail(path .. ': ' .. tostring(value)) end
    p = value
  else p = M.empty(src) end
  return { path = path, raw = raw, problem = p, src = src, settings = s }
end
function M.read(io, src, label, max)
  if io.data ~= nil then return max and io.data:sub(1, max) or io.data end
  local ok, data = pcall(S.read, S.absolute(io.path, vim.fs.dirname(src)), false, max)
  if not ok then S.fail(label .. ': ' .. data) end
  return data
end
function M.fresh(snapshot, s)
  if M.path(s, snapshot.src) ~= snapshot.path or S.read(snapshot.path, true) ~= snapshot.raw then S.fail(M.conflict) end
end

local function uvcheck(value, err) if not value then S.fail(err) end return value end
function M.mkdir(path)
  local stat = uv.fs_stat(path)
  if stat and stat.type == 'directory' then return end
  if stat then S.fail('Not a directory: ' .. path) end
  M.mkdir(vim.fs.dirname(path))
  local ok, err, code = uv.fs_mkdir(path, 493)
  if not ok and (code ~= 'EEXIST' or (uv.fs_stat(path) or {}).type ~= 'directory') then S.fail(err) end
end
function M.stage(path, bytes)
  M.mkdir(vim.fs.dirname(path))
  local fd, tmp = uv.fs_mkstemp(vim.fs.dirname(path) .. '/.cph-ng-XXXXXX')
  if not fd then S.fail(tmp) end
  local len, err = uv.fs_write(fd, bytes, 0)
  local closed, closeerr = uv.fs_close(fd)
  if len ~= #bytes or not closed then uv.fs_unlink(tmp); S.fail(err or closeerr or 'Incomplete write: ' .. path) end
  return tmp
end
function M.create_file(path, bytes)
  local tmp = M.stage(path, bytes)
  local ok, err = uv.fs_link(tmp, path) -- atomic installation without replacing an existing name
  uv.fs_unlink(tmp)
  uvcheck(ok, err)
end
function M.pending(io, bytes) io.data, io.path = bytes, nil; return io end

-- Only changed fields listed by the caller are eligible for spilling.
function M.save(snapshot, s, p, changed)
  local src = snapshot.src
  M.fresh(snapshot, s)
  local owned, tmp
  owned = {}
  local ok, result = pcall(function()
    for _, entry in ipairs(changed or {}) do
      local id, field, io = entry[1], entry[2], entry[3]
      if #io.data > s['problem.maxInlineDataLength'] then
        local extension = assert(ext[field])
        local function target(suffix)
          return S.generated(s, src, S.path(s, src, 'problem.testcaseFilePath', { id = id:sub(1, 8), ext = suffix }))
        end
        local path = target(extension)
        local real = S.real(path)
        if real == S.real(snapshot.path) then S.fail('Testcase path aliases the sidecar: ' .. path) end
        if uv.fs_lstat(path) then
          local old_case = snapshot.problem.testcases[id]
          local old_result = old_case and old_case.result
          local previous = old_case and (old_case[field] or (type(old_result) == 'table' and old_result[field]))
          local old_path = type(previous) == 'table' and previous.path
          local collision = 'Testcase path collision: ' .. path
          local own = old_path and S.absolute(old_path, vim.fs.dirname(src)) == path
          -- An existing case can have unreferenced revisions after its IO/result was cleared.
          -- Only a case-specific template can safely allocate a new name in that namespace.
          if not own and not (old_case and s['problem.testcaseFilePath']:find('${id}', 1, true)) then S.fail(collision) end
          local revised = target(M.id():sub(1, 8) .. '.' .. extension)
          local revised_real = S.real(revised)
          if revised_real == real or revised_real == S.real(snapshot.path) or uv.fs_lstat(revised) then S.fail(collision) end
          path = revised
        end
        M.create_file(path, io.data)
        owned[#owned + 1] = path
        io.path, io.data = path, nil
      end
    end
    p.version = '0.7.13'
    if p.src.path ~= src then p.src.path, p.src.hash = src, null end
    if next(p.testcases) == nil then p.testcases = vim.empty_dict() end
    local raw = gzip('-nc', vim.json.encode(p))
    tmp = M.stage(snapshot.path, raw)
    M.fresh(snapshot, s)
    if snapshot.raw == nil then
      local linked, err, code = uv.fs_link(tmp, snapshot.path)
      if code == 'EEXIST' then S.fail(M.conflict) end
      uvcheck(linked, err)
      uv.fs_unlink(tmp)
    else uvcheck(uv.fs_rename(tmp, snapshot.path)) end
    tmp = nil
    return { path = snapshot.path, raw = raw, problem = p, src = src, settings = s }
  end)
  if not ok then
    if tmp then uv.fs_unlink(tmp) end
    for _, path in ipairs(owned) do uv.fs_unlink(path) end
    S.fail(result)
  end
  return result
end
return M
