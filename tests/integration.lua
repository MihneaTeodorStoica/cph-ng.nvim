local api, uv, N = vim.api, vim.uv, vim.NIL
local root = arg[1] or vim.fn.tempname()
local function put(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local f = assert(io.open(path, 'wb')); assert(f:write(text)); assert(f:close())
end
local function read(path)
  local f = assert(io.open(path, 'rb')); local data = assert(f:read('*a')); f:close(); return data
end
local function sys(args, stdin)
  local r = vim.system(args, { stdin = stdin }):wait(3000)
  assert(r.code == 0, vim.inspect(r)); return r.stdout
end
local function eq(a, b) assert(vim.deep_equal(a, b), vim.inspect(a) .. ' != ' .. vim.inspect(b)) end
local function includes(text, part) assert(text:find(part, 1, true), part .. ' not found:\n' .. text) end
local c1, c2 = 'c0ffee00-1111-4111-8111-111111111111', 'abcdef00-2222-4222-8222-222222222222'
local cases_py = [[import gzip,json,sys
with gzip.open(sys.argv[1], 'wb') as out: out.write(sys.stdin.buffer.read())]]
local function zip_json(path, data)
  vim.fn.mkdir(vim.fs.dirname(path), 'p'); sys({ 'python3', '-c', cases_py, path }, vim.json.encode(data))
end
local function sidecar(relative) return root .. '/.cph-ng/' .. relative .. '.bin' end
local function data(relative)
  local raw = sys({ 'gzip', '-dc', sidecar(relative) })
  return vim.json.decode(raw), raw
end
local function dto(relative, version, tests, overrides)
  local p = { version = version or '0.7.13', name = 'Problem ' .. relative, url = N,
    src = { path = root .. '/' .. relative, hash = N }, checker = N, interactor = N,
    stressTest = { generator = N, bruteForce = N, cnt = 0, state = 'inactive', extension = 'keep' },
    timeElapsedMs = 0, overrides = { timeLimitMs = N, memoryLimitMb = N, compiler = N, compilerArgs = N,
      interpreter = N, interpreterArgs = N }, testcases = vim.empty_dict(), testcaseOrder = {} }
  for k, v in pairs(overrides or {}) do p.overrides[k] = v end
  for i, t in ipairs(tests or {}) do
    local id = i == 1 and c1 or i == 2 and c2 or ('deadbeef-3333-4333-8333-%012d'):format(i)
    p.testcaseOrder[i], p.testcases[id] = id, { stdin = type(t[1]) == 'table' and t[1] or { data = t[1] },
      answer = type(t[2]) == 'table' and t[2] or { data = t[2] }, isDisabled = t[3] == true,
      isExpand = t[4] == true, result = t[5] or N }
  end
  return p
end
local add_cpp = [[#include <cstdio>
int main() { int x,y; if (scanf("%d %d", &x, &y) == 2) printf("%d\n", x+y); }
]]
local function fixture(rel, src, ver, overview, overrides)
  put(root .. '/' .. rel, src)
  local p = dto(rel, ver, overview, overrides); zip_json(sidecar(rel), p); return p
end
local function smoke()
  fixture('main.cpp', add_cpp, '0.7.13', { { '3 4\n', '7\n', false, true }, { '4 5\n', '10\n' } })
  put(root .. '/other.py', 'print(1)\n')
end
if arg[1] then smoke(); print(root); return end
local notices, baseline = {}, vim.notify
vim.notify = function(msg) notices[#notices + 1] = tostring(msg) end
local function wait(f) assert(vim.wait(4000, f, 10), table.concat(notices, '\n') .. '\n' .. vim.fn.execute('messages')) end
local function notice(sub) includes(notices[#notices] or '', sub) end
local function panels(tab)
  return vim.tbl_filter(function(w) return vim.bo[api.nvim_win_get_buf(w)].filetype == 'cph_ng' end,
    api.nvim_tabpage_list_wins(tab or 0))
end
local function panel() return panels()[1] end
local function lines(tab)
  local p = panels(tab)[1]; if not p then return '' end
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(p), 0, -1, false), '\n')
end
local function edit(rel)
  vim.cmd.edit({ args = { root .. '/' .. rel } })
  local w = api.nvim_get_current_win()
  local settled = false
  vim.schedule(function() settled = true end)
  wait(function() return settled and panel() end); eq(api.nvim_get_current_win(), w); eq(#panels(), 1)
  return w
end
local function key(s) api.nvim_feedkeys(api.nvim_replace_termcodes(s, true, false, true), 'mx', false) end
local function case(i, mapping)
  vim.cmd.CphFocus(); local w = assert(panel())
  for row, l in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false)) do
    if l:match('^[+-] %d+%. Case ' .. i .. '%f[%D]') then api.nvim_win_set_cursor(w, { row, 0 }); key(mapping); return end
  end
  error('Missing case ' .. i .. '\n' .. lines())
end
local function source()
  if api.nvim_get_current_win() == panel() then key('q') end
end
local function setedit(arr, eol)
  eq(vim.bo.buftype, 'acwrite'); api.nvim_buf_set_lines(0, 0, -1, false, arr); vim.bo.endofline = eol
end
local function writecase(arr, eol)
  setedit(arr, eol); vim.cmd.write(); eq(vim.bo.modified, false); vim.cmd.close(); source()
end
local function ws(s) put(root .. '/.vscode/settings.json', s); vim.cmd.CphReload() end
local function verdicts(relative, expected)
  wait(function() return lines():find('Run complete', 1, true) or lines():find('All cases accepted', 1, true)
    or lines():find('\nStopped', 1, true) end)
  local p = data(relative)
  for i, name in ipairs(expected) do
    local r = p.testcases[p.testcaseOrder[i]].result
    eq(r == N and '-' or r.verdict, name)
  end
  return p
end
local function run(relative, expected, argn)
  vim.cmd.CphRun(argn and { args = { tostring(argn) } } or {}); return verdicts(relative, expected)
end
local function test()
  smoke()
  put(root .. '/user.json', [[{ // comment
    "cph-ng.languages.cppCompiler": "not-the-workspace-compiler",
    "cph-ng.languages.cppCompilerArgs": "-DUSER",
    "cph-ng.problem.templateFile": "nested//template.cpp",
    "cph-ng.sidebar.showOobe": false, /* trailing comma allowed */
  }]])
  put(root .. '/nested/template.cpp', '// ${title} / ${timeLimit} / ${memoryLimit} / ${url}\n')
  put(root .. '/.vscode/settings.json', [[{
    "cph-ng.languages.cppCompiler": "g++", "cph-ng.languages.cppCompilerArgs": "-O2 -std=gnu++23 '-DNAME=\"A B\"'",
    "cph-ng.problem.maxInlineDataLength": 8, "cph-ng.run.timeAddition": 20,
  }]])
  local old_result = { verdict = 'WA', timeMs = 2, memoryMb = N, stdout = { data = 'old\n' }, stderr = N, msg = N, extra = 'keep' }
  put(root .. '/old.in', '1 2\n'); put(root .. '/old.ans', '3\n')
  local p = dto('nested/main.cpp', '0.7.11', { { '3 4\n', '7\n', false, true, old_result },
    { { path = '../old.in' }, { path = '../old.ans' }, true } })
  p.checker, p.extra = { path = 'example-checker', custom = 'keep' }, 'metadata'
  put(root .. '/nested/main.cpp', add_cpp); zip_json(sidecar('nested/main.cpp'), p)
  vim.cmd('filetype on')
  require('cph_ng').setup({ roots = { root }, user_settings = root .. '/user.json' })
  edit('nested/main.cpp'); includes(lines(), '3 4'); assert(not lines():find('Tip:', 1, true))
  eq(vim.fn.maparg('<leader>cc', 'n') ~= '', true)
  vim.cmd.CphRun(); notice('checker problems are not supported')
  vim.cmd.CphFocus(); key('a'); source()
  case(3, 'i'); writecase({ '123456789', 'line2' }, true)
  case(3, 'e'); writecase({ 'none' }, false)
  case(3, 'x'); source()
  local saved = data('nested/main.cpp'); local id = saved.testcaseOrder[3]
  eq(saved.version, '0.7.13'); eq(saved.testcaseOrder[1], c1); eq(saved.testcaseOrder[2], c2)
  eq(saved.testcases[c1].result, old_result); eq(saved.checker, p.checker); eq(saved.stressTest, p.stressTest); eq(saved.extra, p.extra)
  eq(saved.testcases[id].answer, { data = 'none' }); eq(saved.testcases[id].result, N)
  eq(saved.testcases[id].isDisabled, true); eq(read(saved.testcases[id].stdin.path), '123456789\nline2\n')
  local previous = saved.testcases[id].stdin.path
  case(3, 'i'); writecase({ 'a revision' }, false)
  local revised = data('nested/main.cpp').testcases[id].stdin.path
  assert(revised ~= previous); eq(read(revised), 'a revision'); eq(read(previous), '123456789\nline2\n')
  case(3, 'i'); writecase({ '123456789', 'line2' }, true)
  case(3, 'i'); eq(vim.bo.endofline, true); eq(api.nvim_buf_get_lines(0, 0, -1, false), { '123456789', 'line2' }); vim.cmd.close(); source()
  local select = vim.ui.select; vim.ui.select = function(items, _, cb) cb(items[1]) end
  case(3, 'd'); source(); eq(#data('nested/main.cpp').testcaseOrder, 2)
  eq(read(root .. '/old.in'), '1 2\n')
  case(1, 'e'); setedit({ 'stale edit' }, true)
  saved = data('nested/main.cpp'); saved.name = 'Saved elsewhere'; zip_json(sidecar('nested/main.cpp'), saved)
  api.nvim_exec_autocmds('FocusGained', {}); wait(function() return lines():find('Saved elsewhere', 1, true) end)
  vim.cmd.write(); notice('CPH-NG data changed on disk; reload and retry')
  eq(vim.bo.modified, true); eq(api.nvim_get_current_line(), 'stale edit'); eq(data('nested/main.cpp').name, 'Saved elsewhere')
  vim.cmd('close!'); source()
  case(2, 'd'); source(); case(1, 'd'); source(); local _, raw = data('nested/main.cpp')
  includes(raw, '"testcases":{}'); includes(raw, '"testcaseOrder":[]'); vim.ui.select = select

  local moved = fixture('nested/moved.cpp', add_cpp, '0.7.8', {
    { { path = root .. '/removed/place/input.in' }, '7\n', false, true },
  })
  moved.src.path, moved.src.hash = root .. '/removed/place/old.cpp', 'stale'
  put(root .. '/nested/input.in', '3 4\n'); zip_json(sidecar('nested/moved.cpp'), moved)
  edit('nested/moved.cpp'); includes(lines(), '3 4'); vim.cmd.CphFocus(); key('a'); source()
  local moved_saved = data('nested/moved.cpp')
  eq(moved_saved.src, { path = root .. '/nested/moved.cpp', hash = N })
  eq(moved_saved.testcases[c1].stdin.path, root .. '/nested/input.in')
  ws([[{"cph-ng.run.timeAddition":0,} ]])
  local moved_raw = read(sidecar('nested/moved.cpp'))
  ws([[{"cph-ng.run.timeAddition":false}]])
  includes(lines(), 'invalid cph-ng.run.timeAddition'); vim.cmd.CphRun(); eq(read(sidecar('nested/moved.cpp')), moved_raw)
  ws([[{"cph-ng.sidebar.hiddenStatuses":[,]}]])
  vim.cmd.CphFocus(); key('a'); source(); eq(read(sidecar('nested/moved.cpp')), moved_raw)
  ws([[{"cph-ng.languages.cppCompiler":"g++"}]])

  local missing = fixture('missing.cpp', add_cpp, '0.7.13', { { { path = root .. '/not-found.in' }, 'x', false, true } })
  edit('missing.cpp'); includes(lines(), '[Missing or unreadable]'); vim.cmd.CphRun(); notice('Case 1'); eq(data('missing.cpp'), missing)
  local corrupt = '\31\139not gzip'; put(sidecar('missing.cpp'), corrupt); vim.cmd.CphReload(); includes(lines(), 'gzip')
  vim.cmd.CphRun(); eq(read(sidecar('missing.cpp')), corrupt)
  missing.version = '0.8.0'; zip_json(sidecar('missing.cpp'), missing); vim.cmd.CphReload(); includes(lines(), 'Unsupported CPH-NG version')
  local before = read(root .. '/missing.cpp')
  ws([[{"cph-ng.problem.problemFilePath":"${dirname}/${basename}"}]])
  includes(lines(), 'aliases a protected file'); vim.cmd.CphFocus(); key('a'); source(); eq(read(root .. '/missing.cpp'), before)
  local outside = vim.fn.tempname(); vim.fn.mkdir(outside, 'p'); assert(uv.fs_symlink(outside, root .. '/escape'))
  ws([[{"cph-ng.problem.problemFilePath":"escape/out.bin"}]])
  includes(lines(), 'escapes the workspace'); vim.cmd.CphRun(); assert(not uv.fs_stat(outside .. '/out.bin'))
  put(outside .. '/external.cpp', add_cpp); assert(uv.fs_symlink(outside .. '/external.cpp', root .. '/escape-source.cpp'))
  vim.cmd.edit(root .. '/escape-source.cpp'); wait(function() return lines():find('Source escapes CPH-NG root', 1, true) end)
  vim.fn.delete(outside, 'rf'); edit('main.cpp')

  local cpp = [[#include <cstdio>
#include <cstring>
#ifndef NAME
#error missing workspace flags
#endif
#if __cplusplus < 202100L
#error wrong C++ version
#endif
int main() {
  if (std::strcmp(NAME,"A B") != 0) return 8;
  int x=0; if (scanf("%d",&x)!=1) return 0;
  if(x==1) puts("7 1");
  if(x==2) { puts("71"); fputs("bad",stderr); }
  if(x==3) puts("1234567890");
  if(x==4) puts("72");
  if(x==5) for(;;) {}
}
]]
  local rel = 'judge.cpp'
  fixture(rel, cpp, '0.7.13', { { '1\n', '71\n' }, { '2\n', '71\n' }, { '', '' }, { '3\n', '1\n' },
    { '4\n', '71\n' }, { '5\n', '' }, { '5\n', '', true } }, { timeLimitMs = 70, memoryLimitMb = 128 })
  edit(rel)
  ws([[{"cph-ng.languages.cppCompiler":"g++", "cph-ng.languages.cppCompilerArgs":"-O2 -std=gnu++23 '-DNAME=\"A B\"'", "cph-ng.comparing.ignoreError":false, "cph-ng.run.timeAddition":20, "cph-ng.comparing.regardPEAsAC":false}]])
  local cur = run(rel, { 'PE', 'RE', 'AC', 'OLE', 'WA', 'TLE', '-' }); includes(lines(), '128 MiB')
  assert(cur.testcases[c1].result.memoryMb > 0)
  local changed = read(root .. '/.vscode/settings.json'):gsub('"cph%-ng.comparing.regardPEAsAC":false', '"cph-ng.comparing.regardPEAsAC":true')
  put(root .. '/.vscode/settings.json', changed) -- change must take without :CphReload
  run(rel, { 'AC', 'RE', 'AC', 'OLE', 'WA', 'TLE', '-' }, 1)
  vim.cmd.CphRun({ args = { '7' } }); notice('Case 7 is disabled'); vim.cmd.CphRun({ args = { '0' } }); notice('Invalid case number')
  cur = data(rel); cur.overrides.compiler = 'g++'; cur.overrides.compilerArgs = "-std=gnu++23 '-DNAME=\"A B\"'"
  zip_json(sidecar(rel), cur); ws([[{"cph-ng.languages.cppCompiler":"missing-compiler", "cph-ng.languages.cppCompilerArgs":"-DOVERRIDDEN", "cph-ng.comparing.regardPEAsAC":true}]])
  run(rel, { 'AC', 'RE', 'AC', 'OLE', 'WA', 'TLE', '-' }, 1)
  api.nvim_buf_set_lines(0, -2, -2, false, { '#error synthetic failure' }); assert(vim.bo.modified)
  cur = run(rel, { 'CE', 'RE', 'AC', 'OLE', 'WA', 'TLE', '-' }, 1)
  eq(vim.bo.modified, false); includes(cur.testcases[c1].result.stderr.data, 'synthetic failure')
  cur.interactor = { path = 'example-interactor' }; zip_json(sidecar(rel), cur); vim.cmd.CphReload()
  vim.cmd.CphRun(); notice('interactor problems are not supported'); eq(data(rel).interactor, cur.interactor)

  local compare = require('cph_ng.runner').compare
  local settings = { ['comparing.oleSize'] = 1, ['comparing.regardPEAsAC'] = false }
  eq(compare('😺', 'x', settings), 'OLE'); eq(compare('x', '😺', settings), 'WA')
  settings['comparing.oleSize'] = 0
  eq(compare('7 1', '71\n', settings), 'PE')
  eq(compare('a \r\n \nb\t\n', 'a\n\nb', settings), 'AC')
  eq(compare('x', '', settings), 'WA')
  fixture('cap.cpp', [[#include <cstdio>
int main() { static char buf[65536] = {}; for (;;) if (!fwrite(buf, 1, sizeof buf, stdout)) return 1; }
]], '0.7.13', { { '', '' } })
  edit('cap.cpp')
  ws([[{"cph-ng.languages.cppCompiler":"g++", "cph-ng.comparing.oleSize":0}]])
  local cap = run('cap.cpp', { 'OLE' }).testcases[c1].result
  includes(cap.msg, '8 MiB'); eq(uv.fs_stat(cap.stdout.path).size, 8 * 1024 * 1024)

  local hook = [[#include <cstdio>
#include <fstream>
#include <sys/resource.h>
int main() {
  rlimit stack{};
  if(getrlimit(RLIMIT_STACK, &stack) || stack.rlim_cur != stack.rlim_max) return 9;
  if(!freopen("missing.in","r",stdin) || !freopen("named.out","w",stdout)) return 8;
  int a,b; if(scanf("%d%d",&a,&b)!=2) return 7;
  std::ofstream out("another.out");
  if (!out) return 6;
  out << a+b << '\n';
  return 0;
}
]]
  local stack_before = read('/proc/self/limits'):match('Max stack size[^\n]+')
  includes(stack_before, 'unlimited')
  fixture('hook.cpp', hook, '0.7.13', { { '3 4\n', '7\n' } }); edit('hook.cpp')
  ws([[{"cph-ng.languages.cppCompiler":"g++","cph-ng.run.useWrapper":true,"cph-ng.run.useHook":true,"cph-ng.run.unlimitedStack":true}]])
  run('hook.cpp', { 'AC' }); eq(read('/proc/self/limits'):match('Max stack size[^\n]+'), stack_before)
  assert(not uv.fs_stat(root .. '/named.out') and not uv.fs_stat(root .. '/missing.in'))
  assert(not uv.fs_stat(root .. '/another.out'))
  assert(stack_before:match('Max stack size%s+%d+%s+unlimited'), stack_before)

  local bounds = [[#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/resource.h>
int main(int argc, char **) {
  if (argc != 1) return 7;
  const int option = getchar();
  if (option == 's') {
    usleep(210000);
    puts("finished");
    return 0;
  }
  if (option == 't') { for (;;) pause(); }
  if (option == 'c') {
    rlimit stack{};
    if (getrlimit(RLIMIT_STACK, &stack) || stack.rlim_cur != stack.rlim_max) return 8;
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(25);
    while (std::chrono::steady_clock::now() < end) {}
    std::exit(0);
  }
  if (option == 'd') {
    const auto pid = fork();
    if (pid < 0) return 9;
    if (!pid) for (;;) pause(); // Keeps the output pipes open after the solution returns.
    return 0;
  }
  const int mib = option == 'a' ? 8 : option == 'm' ? 32 : 72;
  const size_t size = mib * 1024 * 1024;
  void *p = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (p == MAP_FAILED) return 4;
  auto mem = static_cast<volatile char *>(p);
  for (size_t i = 0; i < size; i += 4096) mem[i] = 1;
  if (option == 'h') { for (;;) pause(); }
  if (munmap(p, size)) return 5; // Final RSS is small; the verdict must use peak RSS.
  puts("finished");
}
]]
  fixture('bounds.cpp', bounds, '0.7.13', { { 'a', 'finished\n' }, { 's', 'finished\n' }, { 't', '' },
    { 'm', 'finished\n' }, { 'h', '' }, { 'd', '' } }, { compiler = 'g++', timeLimitMs = 150, memoryLimitMb = 24 })
  edit('bounds.cpp')
  ws([[{"cph-ng.run.compilationTimeout":0,"cph-ng.run.timeAddition":250,"cph-ng.run.memoryAddition":24}]])
  local judged = run('bounds.cpp', { 'AC', 'TLE', 'TLE', 'MLE', 'MLE', 'AC' })
  local function judged_case(p, i) return p.testcases[p.testcaseOrder[i]].result end
  local accepted, grace_time, hard_time = judged_case(judged, 1), judged_case(judged, 2), judged_case(judged, 3)
  assert(accepted.memoryMb >= 8 and accepted.memoryMb < 24)
  assert(grace_time.timeMs >= 210 and grace_time.timeMs < 400 and grace_time.msg == N)
  eq(grace_time.stdout.data, 'finished\n')
  assert(hard_time.timeMs >= 395 and hard_time.timeMs < 750); includes(hard_time.msg, 'Hard deadline')
  local grace_memory, hard_memory = judged_case(judged, 4), judged_case(judged, 5)
  assert(grace_memory.memoryMb >= 32 and grace_memory.memoryMb < 48 and grace_memory.msg == N)
  eq(grace_memory.stdout.data, 'finished\n')
  assert(hard_memory.memoryMb > 48 and hard_memory.timeMs < 300); includes(hard_memory.msg, 'Hard memory')
  includes(lines(), 'MLE'); includes(lines(), ('%.1f MiB'):format(hard_memory.memoryMb))

  fixture('cpu.cpp', bounds, '0.7.13', { { 's', 'finished\n' }, { 'c', '' } }, { compiler = 'g++', timeLimitMs = 150 })
  edit('cpu.cpp')
  ws([[{"cph-ng.run.useRunner":true,"cph-ng.run.unlimitedStack":true,"cph-ng.run.timeAddition":250}]])
  judged = run('cpu.cpp', { 'TLE', 'AC' })
  assert(judged_case(judged, 1).timeMs < 150 and judged_case(judged, 2).timeMs > 0)
  includes(judged_case(judged, 1).msg, 'Wall time')
  eq(judged_case(judged, 1).stdout.data, 'finished\n')
  ws([[{"cph-ng.run.useWrapper":true,"cph-ng.run.unlimitedStack":true}]])
  judged = run('cpu.cpp', { 'TLE', 'AC' }, 2)
  assert(judged_case(judged, 2).timeMs >= 25)
  ws([[{"cph-ng.run.useRunner":true,"cph-ng.run.useWrapper":true}]])
  vim.cmd.CphRun(); notice('Cannot use both run.useRunner and run.useWrapper')

  fixture('slow.cpp', [[#include <cstdio>
#include <unistd.h>
int main() {
  pid_t child = fork(); if (child < 0) return 1;
  if (!child) for (;;) pause();
  std::printf("%d\n", child); std::fflush(stdout);
  FILE *ready = std::fopen("running.pid", "w"); if (!ready) return 2;
  std::fprintf(ready, "%d\n", child); std::fclose(ready);
  for (;;) pause();
}
]], '0.7.13', { { '', '' }, { '', '', false, true } }, { timeLimitMs = 5000 })
  edit('slow.cpp'); ws([[{"cph-ng.languages.cppCompiler":"g++", "cph-ng.run.timeAddition":0,"cph-ng.problem.expandBehavior":"never"}]])
  vim.cmd.CphRun(); wait(function()
    local st = uv.fs_stat(root .. '/running.pid')
    return st and st.size > 0 and lines():find('Running case 1/2', 1, true)
  end)
  local pid = assert(tonumber(read(root .. '/running.pid')))
  local first_tab = api.nvim_get_current_tabpage(); vim.cmd.tabnew(); local second = api.nvim_get_current_tabpage(); edit('main.cpp')
  includes(lines(), 'Problem main.cpp'); includes(lines(first_tab), 'Problem slow.cpp'); eq(#panels(second), 1)
  vim.cmd.CphStop(); notice('No run is active for this source')
  api.nvim_set_current_tabpage(first_tab); vim.cmd.CphStop()
  local stopped = verdicts('slow.cpp', { 'RJ', '-' }); eq(stopped.testcases[c2].isExpand, true)
  wait(function()
    local f = io.open('/proc/' .. pid .. '/stat', 'rb')
    if not f then return true end
    local state = f:read('*a'):match('%) (%u) '); f:close(); return state == 'Z'
  end)
  includes(lines(second), 'Problem main.cpp')
  api.nvim_set_current_tabpage(second); vim.cmd.tabclose(); edit('slow.cpp')
  vim.cmd.CphRun({ args = { '1' } }); wait(function() return lines():find('Running case 1/1', 1, true) end)
  local external = data('slow.cpp'); external.name = 'External run update'; zip_json(sidecar('slow.cpp'), external)
  vim.cmd.CphStop(); wait(function() return lines():find('results only in memory', 1, true) end)
  eq(data('slow.cpp'), external); includes(lines(), 'Case 1  RJ')

  edit('main.cpp'); ws([[{"cph-ng.languages.cppCompiler":"g++", "cph-ng.problem.deleteAfterUnzip":true}]])
  run('main.cpp', { 'AC', 'WA' }); includes(lines(), 'Actual')
  vim.cmd.CphFocus()
  local b = api.nvim_win_get_buf(panel())
  for i, l in ipairs(api.nvim_buf_get_lines(b, 0, -1, false)) do
    if l == '  Actual' then api.nvim_win_set_cursor(panel(), { i, 0 }); key('v'); break end
  end
  eq(vim.bo.buftype, 'nofile'); eq(vim.bo.modifiable, false); eq(api.nvim_get_current_line(), '9')
  vim.cmd.close(); source()
  local old = panel(); api.nvim_win_close(old, true); wait(function() return panel() and panel() ~= old end)
  for _, rel2 in ipairs({ 'other.py', 'not.c', 'not.h', '../outside-cph.cpp' }) do
    vim.cmd.edit({ args = { root .. '/' .. rel2 } }); wait(function() return not panel() end); eq(vim.fn.maparg('<leader>cc', 'n'), '')
    edit('main.cpp')
  end
  local sample = root .. '/samples with spaces.json'
  put(sample, [[{"name":"Imported Title","url":"https://example.test/task","timeLimit":500,"memoryLimit":256,"tests":[{"input":"3 4\n","output":"7\n"}]}]])
  vim.cmd('CphNew ' .. vim.fn.fnameescape(root .. '/new source.cpp') .. ' ' .. vim.fn.fnameescape(sample))
  wait(function() return lines():find('Imported Title', 1, true) end)
  eq(read(root .. '/new source.cpp'), '// Imported Title / 500 / 256 / https://example.test/task\n')
  vim.cmd('CphNew ' .. vim.fn.fnameescape(root .. '/new source.cpp')); notice('already exists')
  vim.cmd('CphNew ' .. root .. '/local.cpp'); wait(function() return lines():find('No cases', 1, true) end)
  assert(not uv.fs_stat(sidecar('local.cpp')))
  vim.cmd('CphImport ' .. sample); local local_p = data('local.cpp'); eq(local_p.name, 'Imported Title'); eq(local_p.overrides.timeLimitMs, 500)
  put(root .. '/pairs/z.in', 'z\n'); put(root .. '/pairs/a/b.out', 'out\n'); put(root .. '/pairs/a/b.ans', 'ans\n')
  put(root .. '/pairs/a/b.in', 'in\n'); vim.cmd('CphImport ' .. root .. '/pairs')
  local_p = data('local.cpp'); eq(#local_p.testcaseOrder, 3)
  eq(local_p.testcases[local_p.testcaseOrder[2]].answer.path, root .. '/pairs/a/b.ans')
  eq(local_p.testcases[local_p.testcaseOrder[3]].answer.data, '')
  ws([[{"cph-ng.languages.cppCompiler":"g++", "cph-ng.problem.deleteAfterUnzip":true,"cph-ng.problem.foundMatchTestcaseBehavior":"ask"}]])
  vim.ui.select = function(_, _, cb) cb(nil) end
  vim.cmd('CphImport ' .. root .. '/pairs/a/b.in'); eq(#data('local.cpp').testcaseOrder, 3)
  vim.ui.select = function(items, _, cb) cb(items[2]) end
  vim.cmd('CphImport ' .. root .. '/pairs/a/b.in'); local_p = data('local.cpp')
  eq(local_p.testcases[local_p.testcaseOrder[4]].answer.data, ''); vim.ui.select = select
  sys({ 'python3', '-c', [[import sys,zipfile
for name, entry in [('good','nested/test.in'),('bad','../escape.in')]:
 with zipfile.ZipFile(sys.argv[1]+'/'+name+'.zip','w') as f: f.writestr(entry,'ok\n')]], root })
  vim.cmd('CphImport ' .. root .. '/good.zip'); local_p = data('local.cpp')
  eq(local_p.testcases[local_p.testcaseOrder[5]].stdin.path, root .. '/.cph-ng/good/nested/test.in')
  eq(read(root .. '/.cph-ng/good/nested/test.in'), 'ok\n'); assert(not uv.fs_stat(root .. '/good.zip'))
  ws([[{"cph-ng.problem.clearBeforeLoad":true,"cph-ng.problem.foundMatchTestcaseBehavior":"always"}]])
  vim.fn.mkdir(root .. '/empty', 'p'); vim.cmd('CphImport ' .. root .. '/empty')
  eq(data('local.cpp'), local_p)
  vim.cmd('CphImport ' .. root .. '/pairs/a/b.in'); local_p = data('local.cpp')
  eq(#local_p.testcaseOrder, 1); eq(local_p.testcases[local_p.testcaseOrder[1]].answer.path, root .. '/pairs/a/b.ans')
  ws([[{"cph-ng.problem.deleteAfterUnzip":true}]])
  vim.cmd('CphNew ' .. root .. '/zip-target.cpp'); wait(function() return lines():find('No cases', 1, true) end)
  local bad = read(root .. '/bad.zip'); vim.cmd('CphImport ' .. root .. '/bad.zip'); notice('unsafe entry')
  eq(read(root .. '/bad.zip'), bad); assert(not uv.fs_stat(root .. '/.cph-ng/escape.in') and not uv.fs_stat(sidecar('zip-target.cpp')))
  local child = vim.system({ vim.v.progpath, '--headless', '-u', 'NONE', '-i', 'NONE', '-n', '--cmd', 'set rtp^=.',
    '--cmd', 'filetype on', '--cmd', 'lua require("cph_ng").setup({roots={vim.env.CPH_Q_ROOT}})', root .. '/main.cpp',
    '+lua assert(vim.wait(1000, function() return #vim.api.nvim_tabpage_list_wins(0)==2 end)); vim.cmd("q")' },
    { env = { CPH_Q_ROOT = root } }):wait(2500)
  eq(child.code, 0)
end
local ok, err = xpcall(test, debug.traceback)
vim.notify = baseline
vim.fn.delete(root, 'rf')
if not ok then error(err, 0) end
print('cph-ng integration passed')
