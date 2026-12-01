local S, T = require('cph_ng.settings'), require('cph_ng.store')
local uv, null = vim.uv, vim.NIL
local M = {}
local jobs = {}
local compiler_cap, output_cap = 256 * 1024, 8 * 1024 * 1024

function M.args(text)
  local argv, word, quote, active = {}, {}, nil, false
  local i = 1
  while i <= #text do
    local c = text:sub(i, i)
    if c == '\\' and quote ~= "'" then
      i = i + 1
      if i > #text then S.fail('Trailing escape in compiler arguments') end
      word[#word + 1], active = text:sub(i, i), true
    elseif quote then
      if c == quote then quote = nil else word[#word + 1] = c end
    elseif c == '"' or c == "'" then quote, active = c, true
    elseif c:match('%s') then
      if active then argv[#argv + 1], word, active = table.concat(word), {}, false end
    else word[#word + 1], active = c, true end
    i = i + 1
  end
  if quote then S.fail('Unclosed quote in compiler arguments') end
  if active then argv[#argv + 1] = table.concat(word) end
  return argv
end

local function chosen(v, default) if v == nil or v == null or v == '' then return default end return v end
function M.limits(snapshot)
  local o, s = snapshot.problem.overrides, snapshot.settings
  return chosen(o.timeLimitMs, s['problem.defaultTimeLimit']), chosen(o.memoryLimitMb, s['problem.defaultMemoryLimit'])
end
local function tool(name, cwd)
  local path = name:find('/', 1, true) and S.absolute(name, cwd) or vim.fn.exepath(name)
  if path == '' or vim.fn.executable(path) ~= 1 then S.fail('Missing tool: ' .. name) end
  return path
end
function M.prepare(snapshot, index)
  local p, s = snapshot.problem, snapshot.settings
  if jobs[snapshot.src] then S.fail('A run is already active for this source') end
  if s['run.useRunner'] and s['run.useWrapper'] then S.fail('Cannot use both run.useRunner and run.useWrapper') end
  for _, key in ipairs({ 'checker', 'interactor' }) do
    if p[key] ~= nil and p[key] ~= null then S.fail('CPH-NG ' .. key .. ' problems are not supported') end
  end
  local order, tests = p.testcaseOrder, {}
  if index and (not S.integer(index, 1) or not order[index]) then S.fail('Invalid case number: ' .. tostring(index)) end
  for i, id in ipairs(order) do
    if not index or i == index then
      local c = p.testcases[id]
      if index and c.isDisabled then S.fail('Case ' .. i .. ' is disabled') end
      if not c.isDisabled then
        local label = 'Case ' .. i .. ' (' .. id .. ') '
        tests[#tests + 1] = { id = id, input = T.read(c.stdin, snapshot.src, label .. 'input'),
          expected = T.read(c.answer, snapshot.src, label .. 'expected') }
      end
    end
  end
  if #tests == 0 then S.fail('No runnable cases') end
  local cwd = vim.fs.dirname(snapshot.src)
  local compiler = tool(chosen(p.overrides.compiler, s['languages.cppCompiler']), cwd)
  tool('gzip', cwd)
  local flags = M.args(chosen(p.overrides.compilerArgs, s['languages.cppCompilerArgs']))
  local objcopy = s['run.useWrapper'] and tool(s['languages.cppObjcopy'], cwd) or nil
  local limit, memory = M.limits(snapshot)
  return { src = snapshot.src, settings = s, cwd = cwd, tests = tests, compiler = compiler, flags = flags,
    objcopy = objcopy, limit = limit, memory = memory, results = {} }
end

local function whitespace(cp)
  return (cp >= 9 and cp <= 13) or cp == 32 or cp == 0xa0 or cp == 0x1680
    or (cp >= 0x2000 and cp <= 0x200a) or cp == 0x2028 or cp == 0x2029 or cp == 0x202f
    or cp == 0x205f or cp == 0x3000 or cp == 0xfeff
end
local function trail(v) return v and v >= 128 and v < 192 end
local function nextchar(text, i)
  local a = text:byte(i)
  if a < 128 then return a, i + 1 end
  local b, c, d = text:byte(i + 1, i + 3)
  if a >= 194 and a <= 223 and trail(b) then return (a - 192) * 64 + b - 128, i + 2 end
  if a >= 224 and a <= 239 and trail(b) and trail(c) then
    local cp = (a - 224) * 4096 + (b - 128) * 64 + c - 128
    if cp >= 2048 and (cp < 0xd800 or cp > 0xdfff) then return cp, i + 3 end
  end
  if a >= 240 and a <= 244 and trail(b) and trail(c) and trail(d) then
    local cp = (a - 240) * 262144 + (b - 128) * 4096 + (c - 128) * 64 + d - 128
    if cp >= 65536 and cp <= 0x10ffff then return cp, i + 4 end
  end
  return 0xfffd, i + 1
end
-- Length and byte boundary after trimming every line on the right, then the whole output.
local function measure(text)
  local i, total, units, keep, size, last = 1, 0, 0, 0, 0, 0
  while i <= #text do
    local cp, after = nextchar(text, i)
    if cp == 10 then total, units, keep = total + keep + 1, 0, 0
    else
      units = units + (cp > 65535 and 2 or 1)
      if not whitespace(cp) then keep, size, last = units, total + units, i end
    end
    i = after
  end
  return size, last
end
local function compact(text)
  local i = 1
  return function()
    while i <= #text do
      local cp; cp, i = nextchar(text, i)
      if not whitespace(cp) then return cp end
    end
  end
end
local function trimmed(text, last)
  local i, run_end = 1, 0
  return function()
    if i > last then return end
    local cp, after = nextchar(text, i)
    if i >= run_end and cp ~= 10 and whitespace(cp) then
      local j = after
      while j <= last do
        local next, next_i = nextchar(text, j)
        if next == 10 then i = next_i; return 10 end
        if not whitespace(next) then break end
        j = next_i
      end
      run_end = j
    end
    i = after
    return cp
  end
end
local function equal(a, b)
  while true do
    local x, y = a(), b()
    if x ~= y then return false end
    if x == nil then return true end
  end
end
function M.compare(actual, expected, s)
  if actual == expected then return 'AC' end
  local ratio, regard = s['comparing.oleSize'], s['comparing.regardPEAsAC']
  local al, a, el, e
  if ratio > 0 or not regard then
    al, a = measure(actual)
    el, e = measure(expected)
    if ratio > 0 and al > el * ratio then return 'OLE' end
  end
  if not equal(compact(actual), compact(expected)) then return 'WA' end
  if not regard and (al ~= el or not equal(trimmed(actual, a), trimmed(expected, e))) then return 'PE' end
  return 'AC'
end
local function has_text(text)
  local i = 1
  while i <= #text do
    local cp; cp, i = nextchar(text, i)
    if not whitespace(cp) then return true end
  end
  return false
end

local function kill(job)
  if job.process then uv.kill(-job.process.pid, 'sigkill') end
end
local function close_timer(job)
  if job.timer then job.timer:stop(); job.timer:close(); job.timer = nil end
end
local function spawn(job, argv, input, ms, cap, hard_cap, done)
  local out, err, len, truncated, timed, io_error = {}, {}, 0, false, false, nil
  local function capture(chunks)
    return function(e, data)
      if e then io_error = tostring(e) end
      if not data or data == '' then return end
      local left = cap - len
      if #data > left then
        truncated = true
        if hard_cap then kill(job) end
        data = data:sub(1, left)
      end
      if data ~= '' then len = len + #data; chunks[#chunks + 1] = data end
    end
  end
  local start = uv.hrtime()
  local started, proc = pcall(vim.system, argv, { cwd = job.cwd, stdin = input,
    detach = true, stdout = capture(out), stderr = capture(err) }, function(status)
    local elapsed = (uv.hrtime() - start) / 1e6
    close_timer(job)
    if input == nil then kill(job) end -- The case supervisor handles its own group cleanup.
    vim.schedule(function()
      if jobs[job.src] ~= job then return end
      job.process = nil
      done({ code = status.code, signal = status.signal, stdout = table.concat(out), stderr = table.concat(err),
        truncated = truncated, timed = timed, error = io_error, elapsed = elapsed })
    end)
  end)
  if not started then
    done({ code = -1, signal = 0, stdout = '', stderr = '', error = tostring(proc) })
    return
  end
  job.process = proc
  if ms > 0 then
    job.timer = assert(uv.new_timer())
    job.timer:start(ms, 0, function() timed = true; kill(job) end)
  end
end
local function argv(...)
  local out = {}
  for _, part in ipairs({ ... }) do
    if type(part) == 'table' then vim.list_extend(out, part) else out[#out + 1] = part end
  end
  return out
end
local function steps(job)
  local exe, c, f = job.dir .. '/solution', job.compiler, job.flags
  local stage = { argv(c, S.plugin .. '/native/runner.cpp', '-std=c++14', '-O2', '-o', job.dir .. '/runner') }
  if not job.objcopy then
    stage[#stage + 1] = argv(c, job.src, f, '-o', exe)
    return stage
  end
  local object, wrapper, io = job.dir .. '/solution.o', job.dir .. '/wrapper.o', job.dir .. '/stdio.o'
  stage[#stage + 1] = argv(c, job.src, f, '-c', '-o', object)
  stage[#stage + 1] = { job.objcopy, '--redefine-sym', 'main=cph_ng_solution_main', object }
  stage[#stage + 1] = argv(c, S.plugin .. '/native/wrapper.cpp', '-std=c++14', '-O2', '-c', '-o', wrapper)
  local objects, hook_flags = { object, wrapper }, {}
  if job.settings['run.useHook'] then
    stage[#stage + 1] = argv(c, S.plugin .. '/native/stdio.cpp', '-std=c++14', '-O2', '-c', '-o', io)
    objects[#objects + 1] = io
    hook_flags = { '-rdynamic', '-ldl' }
  end
  stage[#stage + 1] = argv(c, objects, f, hook_flags, '-o', exe)
  return stage
end
local function result(verdict, time, memory, stdout, stderr, msg)
  return { verdict = verdict, timeMs = time or null, memoryMb = memory or null, stdout = stdout and { data = stdout } or null,
    stderr = stderr and { data = stderr } or null, msg = msg or null }
end
local function finish(job)
  jobs[job.src] = nil
  close_timer(job)
  vim.fn.delete(job.dir, 'rf')
  job.finish(job.results, job.stopped)
end
local function report_text(path)
  local ok, text = pcall(S.read, path, true, 256)
  return ok and text or ''
end
local function measurements(path)
  local reason, wall, cpu, memory, code, signal =
    report_text(path):match('^([TM%-]) (%d+%.%d+) (%d+%.%d+) (%d+%.%d+) (%d+) (%d+)\n$')
  if reason then return reason, tonumber(wall), tonumber(cpu), tonumber(memory), tonumber(code), tonumber(signal) end
end

local function run_case(job, index)
  local test = job.tests[index]
  if not test or job.stopped then finish(job); return end
  job.progress('Running case ' .. index .. '/' .. #job.tests)
  local s = job.settings
  local report = job.dir .. '/run-' .. index
  local hard_ms = job.limit + s['run.timeAddition']
  local stack = s['run.unlimitedStack'] and (job.objcopy or s['run.useRunner'])
  local command = { job.dir .. '/runner', report, tostring(hard_ms), tostring(job.memory + s['run.memoryAddition']),
    stack and '1' or '0', job.dir .. '/solution' }
  local wrapper_report
  if job.objcopy then
    wrapper_report = job.dir .. '/time-' .. index
    command[#command + 1] = wrapper_report
  end
  -- The supervisor enforces the deadline; the outer timer only backs up a stuck supervisor.
  spawn(job, command, test.input, hard_ms + 1000, output_cap, true, function(r)
    local reason, wall, cpu, memory, code, signal = measurements(report)
    local time = s['run.useRunner'] and cpu or wall
    if wrapper_report then time = tonumber(report_text(wrapper_report):match('^(%d+%.%d+)\n$')) or time end
    time = time or r.elapsed
    local verdict, msg
    if job.stopped then verdict, msg = 'RJ', 'Stopped'
    elseif r.truncated then verdict, msg = 'OLE', 'Output truncated at the combined 8 MiB capture limit'
    elseif r.timed or reason == 'T' then verdict, msg = 'TLE', 'Hard deadline exceeded'
    elseif reason == 'M' then verdict, msg = 'MLE', 'Hard memory limit exceeded'
    elseif not reason or r.error then verdict, msg = 'SE', r.error or 'CPH-NG runner did not report a result'
    elseif time > job.limit then verdict = 'TLE'
    elseif s['run.useRunner'] and wall > job.limit then
      verdict, msg = 'TLE', ('Wall time %.1f ms exceeded %d ms'):format(wall, job.limit)
    elseif memory > job.memory then verdict = 'MLE'
    elseif code ~= 0 or signal ~= 0 then verdict, msg = 'RE', ('Exit status %s, signal %s'):format(code, signal)
    elseif not s['comparing.ignoreError'] and has_text(r.stderr) then verdict, msg = 'RE', 'Non-whitespace stderr'
    else verdict = M.compare(r.stdout, test.expected, s) end
    job.results[test.id] = result(verdict, time, memory, r.stdout, r.stderr, msg)
    run_case(job, index + 1)
  end)
end
local function compile(job, pipeline, index)
  if not pipeline[index] then run_case(job, 1); return end
  job.progress('Compiling' .. (#pipeline > 1 and (' %d/%d'):format(index, #pipeline) or ''))
  spawn(job, pipeline[index], nil, job.settings['run.compilationTimeout'], compiler_cap, false, function(r)
    if job.stopped or r.timed or r.code ~= 0 or r.signal ~= 0 or r.error then
      local msg = job.stopped and 'Stopped' or r.timed and 'Compilation timed out' or r.error or 'Compilation failed'
      if r.truncated then msg = msg .. ' (diagnostics truncated at 256 KiB)' end
      if job.stopped then
        job.results[job.tests[1].id] = result('RJ', nil, nil, r.stdout, r.stderr, msg)
      else
        for _, test in ipairs(job.tests) do job.results[test.id] = result('CE', nil, nil, r.stdout, r.stderr, msg) end
      end
      finish(job)
    else compile(job, pipeline, index + 1) end
  end)
end
function M.start(job, progress, done)
  if jobs[job.src] then S.fail('A run is already active for this source') end
  local dir, err = uv.fs_mkdtemp(vim.fn.tempname() .. '-cph-ng-XXXXXX')
  if not dir then S.fail(err) end
  job.dir, job.progress, job.finish = dir, progress, done
  jobs[job.src] = job
  compile(job, steps(job), 1)
end
function M.active(src) return jobs[src] ~= nil end
function M.stop(src)
  local job = jobs[src]
  if not job then S.fail('No run is active for this source') end
  job.stopped = true
  kill(job)
end
function M.shutdown()
  for src, job in pairs(jobs) do
    jobs[src] = nil
    close_timer(job)
    kill(job)
    vim.fn.delete(job.dir, 'rf')
  end
end
return M
