local api, uv = vim.api, vim.uv
local plugin = require('cph_ng')
local root = vim.fn.tempname()
local function put(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  assert(vim.fn.writefile(lines, path) == 0)
end
local function wait(f) assert(vim.wait(3000, f, 5), 'Timed out') end
local function reserve()
  local handle = assert(uv.new_tcp())
  assert(handle:bind('127.0.0.1', 0))
  return handle, handle:getsockname().port
end
local reservation, port = reserve()
reservation:close()
local function send(header, body, split)
  local client, connected, response = assert(uv.new_tcp()), nil, nil
  assert(client:connect('127.0.0.1', port, function(err)
    connected = err or true
    if err then client:close(); return end
    local chunks = {}
    client:read_start(function(read_err, part)
      if not part or read_err then response = table.concat(chunks); client:close()
      else chunks[#chunks + 1] = part end
    end)
    client:write(header .. body:sub(1, split or #body))
  end))
  wait(function() return connected ~= nil end)
  if connected ~= true then return nil, connected end
  if split then
    vim.wait(20, function() return false end, 5)
    assert(client:write(body:sub(split + 1)))
  end
  wait(function() return response ~= nil end)
  return assert(tonumber(response:match('^HTTP/1%.1 (%d%d%d)')), response)
end
local function post(body, split)
  return send(('POST / HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n'):format(#body), body, split)
end
local function payload(name, size, url)
  return vim.json.encode({ name = name, url = url or 'https://example.test/task', timeLimit = 800, memoryLimit = 64,
    tests = { { input = '1\n', output = '2\n' } }, batch = { id = 'one', size = size or 1 } })
end
local function test()
  put(root .. '/.vscode/settings.json', { '{ "cph-ng.problem.templateFile": "template.cpp" }' })
  put(root .. '/template.cpp', { '/* ${title} */', 'const char *url = "${url}";', '// ${timeLimit} / ${memoryLimit}',
    '  // TODO: solve', '// TODO: another match' })
  vim.cmd('filetype on')
  local config = { roots = { root }, companion = { root = root, port = port } }
  plugin.setup(config)
  plugin.setup(config)
  assert(api.nvim_buf_get_name(0) == '')
  assert(post(payload('A. First', 1), 19) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/A_First.cpp')
  assert(vim.deep_equal(api.nvim_win_get_cursor(0), { 1, 0 }))
  local function panel()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local b = api.nvim_win_get_buf(win)
      if vim.bo[b].filetype == 'cph_ng' then return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), '\n') end
    end
  end
  wait(function() return (panel() or ''):find('Case 1  Untested', 1, true) end)
  local first = root .. '/.cph-ng/A_First.cpp.bin'
  local result = vim.system({ 'gzip', '-dc', first }):wait()
  assert(result.code == 0)
  local problem = vim.json.decode(result.stdout)
  assert(problem.name == 'A. First' and problem.overrides.timeLimitMs == 800 and problem.overrides.memoryLimitMb == 64)
  local case = problem.testcases[problem.testcaseOrder[1]]
  assert(case.stdin.data == '1\n' and case.answer.data == '2\n' and case.result == vim.NIL)
  assert(vim.fn.readfile(root .. '/A_First.cpp')[2] == 'const char *url = "https://example.test/task";')
  assert(post(payload('A. First', 1, 'https://example.test/changed')) == 200)
  assert(vim.system({ 'gzip', '-dc', first }):wait().stdout == result.stdout)
  config.companion.cursor_pattern = [[^\s*\zs// TODO]]
  plugin.setup(config)
  vim.fn.setreg('/', 'previous search')
  assert(post(payload('Cursor target')) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/Cursor_target.cpp')
  assert(vim.deep_equal(api.nvim_win_get_cursor(0), { 4, 2 }))
  assert(vim.fn.getreg('/') == 'previous search')

  put(root .. '/No_match.cpp', { '// existing code', '// keep normal cursor' })
  api.nvim_create_autocmd('BufWinEnter', {
    pattern = 'No_match.cpp',
    once = true,
    callback = function() api.nvim_win_set_cursor(0, { 2, 3 }) end,
  })
  assert(post(payload('No match')) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/No_match.cpp')
  assert(vim.deep_equal(api.nvim_win_get_cursor(0), { 2, 3 }))

  config.companion.cursor_pattern = [[^/\*]]
  plugin.setup(config)
  assert(post(payload('First column')) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/First_column.cpp')
  assert(vim.deep_equal(api.nvim_win_get_cursor(0), { 1, 0 }))

  config.companion.cursor_pattern = nil
  plugin.setup(config)
  assert(post(payload('Cursor disabled')) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/Cursor_disabled.cpp')
  assert(vim.deep_equal(api.nvim_win_get_cursor(0), { 1, 0 }))
  put(root .. '/Existing.cpp', { '// existing code' })
  assert(post(payload('Existing', 2)) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/Cursor_disabled.cpp')
  assert(vim.fn.readfile(root .. '/Existing.cpp')[1] == '// existing code')
  assert(uv.fs_stat(root .. '/.cph-ng/Existing.cpp.bin'))
  assert(uv.fs_unlink(root .. '/Existing.cpp'))
  assert(post(payload('Existing', 2)) == 200)
  assert(uv.fs_stat(root .. '/Existing.cpp'))
  assert(post('{') == 400)
  assert(send('GET / HTTP/1.1\r\nHost: localhost\r\n\r\n', '') == 405)
  assert(send('POST / HTTP/1.1\r\nContent-Length: 6000000\r\nContent-Type: application/json\r\n\r\n', '') == 413)
  assert(send('POST / HTTP/1.1\r\nContent-Length: 2\r\nContent-Type: text/plain\r\n\r\n', '{}') == 415)
  assert(send('POST / HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 4\r\n\r\n', '{}') == 400)
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { '// unsaved' })
  assert(post(payload('../B */\n#include', 2, 'https://example.test/"escape')) == 200)
  assert(post(payload('C. Third', 2)) == 200)
  assert(post(payload('D. Fourth')) == 200)
  assert(api.nvim_buf_get_name(0) == root .. '/Cursor_disabled.cpp' and vim.bo.modified)
  local safe = vim.fn.readfile(root .. '/B_include.cpp')
  assert(#safe == 5 and not safe[1]:find('%*/.+%*/') and safe[2] == 'const char *url = "";')
  assert(uv.fs_stat(root .. '/C_Third.cpp') and uv.fs_stat(root .. '/D_Fourth.cpp'))
  plugin.setup({ roots = { root } })
  local status, err = post(payload('After shutdown'))
  assert(not status and err:find('ECONNREFUSED', 1, true), err)
  local occupied, collision = reserve()
  assert(occupied:listen(1, function() end))
  local notify, notice = vim.notify
  vim.notify = function(msg) notice = msg end
  plugin.setup({ roots = { root }, companion = { root = root, port = collision } })
  vim.notify = notify
  occupied:close()
  assert(notice and notice:find('EADDRINUSE', 1, true), notice)
end
local ok, err = xpcall(test, debug.traceback)
vim.fn.delete(root, 'rf')
if not ok then error(err, 0) end
print('Competitive Companion integration passed')
