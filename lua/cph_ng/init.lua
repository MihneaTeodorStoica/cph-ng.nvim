local S, T, I = require('cph_ng.settings'), require('cph_ng.store'), require('cph_ng.import')
local R, P = require('cph_ng.runner'), require('cph_ng.sidebar')
local api = vim.api
local M = {}
local options, group, queued, refresh_requested, exiting
local listener, listen_directory, cursor_pattern
local tabs, sources, scratch, mapped = {}, {}, {}, {}

local function validwin(w) return w and api.nvim_win_is_valid(w) end
local function render(ctx)
  for _, tab in pairs(tabs) do if tab.ctx == ctx then P.render(tab) end end
end
local function refresh(ctx, show)
  local ok, settings, snapshot = pcall(function()
    if ctx.root_error then S.fail(ctx.root_error) end
    local s = S.load(ctx.root, options)
    return s, T.load(s, ctx.src)
  end)
  if ok then ctx.settings, ctx.snapshot, ctx.error = settings, snapshot, nil
  else ctx.error = tostring(settings) end
  if show then render(ctx) end
end
local function guard(ctx, fn)
  local ok, value = pcall(fn)
  if not ok then
    local err = tostring(value)
    if ctx then ctx.status = err; render(ctx) end
    vim.notify(err, vim.log.levels.ERROR, { title = 'CPH-NG' })
    return false
  end
  return true, value
end
local function ordinary(w)
  return api.nvim_win_get_config(w).relative == '' and vim.bo[api.nvim_win_get_buf(w)].buftype == ''
    and vim.bo[api.nvim_win_get_buf(w)].filetype ~= 'cph_ng'
end
local function classify(w)
  local b = api.nvim_win_get_buf(w)
  local name = api.nvim_buf_get_name(b)
  if name == '' then
    if vim.bo[b].filetype ~= '' or vim.bo[b].modified then return end
    local cwd = S.absolute(api.nvim_win_call(w, function() return vim.fn.getcwd() end))
    return nil, S.root(cwd, options, true)
  end
  local src = S.absolute(name)
  if vim.bo[b].filetype ~= 'cpp' or not S.cxx(src) then return end
  local ok, root = pcall(S.root, src, options)
  if ok and not root then return end
  local ctx = sources[src] or { src = src }
  sources[src] = ctx
  ctx.root, ctx.root_error = ok and root or nil, not ok and root or nil
  return ctx
end
local function set_maps(b, enable)
  if mapped[b] == enable then return end
  if enable then
    for lhs, rhs in pairs({ ['<leader>cc'] = 'CphFocus', ['<leader>cr'] = 'CphRun' }) do
      vim.keymap.set('n', lhs, '<Cmd>' .. rhs .. '<CR>', { buffer = b, desc = rhs })
    end
    mapped[b] = true
  elseif mapped[b] then
    vim.keymap.del('n', '<leader>cc', { buffer = b })
    vim.keymap.del('n', '<leader>cr', { buffer = b })
    mapped[b] = nil
  end
end
local action
local function reconcile(force)
  if exiting or vim.v.exiting ~= vim.NIL then return end
  for id in pairs(tabs) do if not api.nvim_tabpage_is_valid(id) then tabs[id] = nil end end
  local id, win = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
  local tab = tabs[id] or {}; tabs[id] = tab
  local editor
  if ordinary(win) then
    editor = win
    local ctx, idle = classify(win)
    local buf = api.nvim_win_get_buf(win)
    set_maps(buf, ctx ~= nil and ctx.root_error == nil)
    if ctx and (tab.ctx ~= ctx or force or (not ctx.snapshot and not ctx.error)) then refresh(ctx) end
    tab.ctx, tab.idle, tab.source_win, tab.source_buf = ctx, idle, win, buf
  else
    local auxiliary
    for _, w in ipairs(api.nvim_tabpage_list_wins(id)) do
      if ordinary(w) then
        local ctx, idle = classify(w)
        if (ctx and ctx == tab.ctx) or (idle and idle == tab.idle) then editor = w; break end
        editor = editor or w
      elseif scratch[api.nvim_win_get_buf(w)] then auxiliary = w end
    end
    if not editor then
      if auxiliary then editor = auxiliary
      else
        if validwin(tab.panel) and #api.nvim_tabpage_list_wins(id) == 1 then
          vim.cmd('quit') -- do not leave a sidebar-only tab/session
        else P.close(tab) end
        tab.ctx, tab.idle = nil, nil
        return
      end
    end
    if ordinary(editor) then
      local ctx, idle = classify(editor)
      if ctx ~= tab.ctx or idle ~= tab.idle then
        tab.ctx, tab.idle, tab.source_buf = ctx, idle, api.nvim_win_get_buf(editor)
        force = true
      end
      tab.source_win = editor
    end
    if tab.ctx and force then refresh(tab.ctx) end
  end
  if tab.ctx or tab.idle then P.ensure(tab, win, action); P.render(tab)
  else P.close(tab) end
  return tab
end
local function schedule(force)
  refresh_requested = force or refresh_requested
  if queued or exiting then return end
  queued = true
  vim.schedule(function()
    local requested = refresh_requested
    queued, refresh_requested = false, false
    guard(nil, function() reconcile(requested) end)
  end)
end
local function current(allow_idle)
  local tab = reconcile(false)
  if tab then
    local w = api.nvim_get_current_win()
    local b = api.nvim_win_get_buf(w)
    local editor = scratch[b]
    if editor then return editor.ctx, tab end
    if ordinary(w) or w == tab.panel then
      if tab.ctx or (allow_idle and tab.idle) then return tab.ctx, tab end
    end
  end
  S.fail('Open a C++ source in a CPH-NG workspace' .. (allow_idle and ' or start Neovim in one' or ''))
end
local function writable(ctx)
  if R.active(ctx.src) then S.fail('Stop the current run before changing cases') end
  if ctx.root_error then S.fail(ctx.root_error) end
end
local function checked(ctx, expected, during_run)
  if not during_run then writable(ctx) end
  local s = S.load(ctx.root, options)
  local snapshot = expected or ctx.snapshot
  if not snapshot then
    if expected then S.fail(T.conflict) end
    snapshot = T.load(s, ctx.src)
  else
    local ok, err = pcall(T.fresh, snapshot, s)
    if not ok then refresh(ctx); S.fail(err) end
  end
  return snapshot, s
end
local function accept(ctx, snapshot, status)
  ctx.snapshot, ctx.settings, ctx.error, ctx.overlay, ctx.status = snapshot, snapshot.settings, nil, nil, status
  render(ctx)
end
local function change(ctx, expected, mutate)
  local snapshot, s = checked(ctx, expected)
  local problem = vim.deepcopy(snapshot.problem)
  local changed = mutate(problem)
  local ok, result = pcall(T.save, snapshot, s, problem, changed)
  if not ok then if result == T.conflict then refresh(ctx) end; S.fail(result) end
  accept(ctx, result)
  return result
end
local function selected(problem, id)
  local c = problem.testcases[id]
  if not c then S.fail('This testcase no longer exists') end
  return c
end
local function open_scratch(ctx, id, key, edit)
  local labels = { stdin = 'Input', answer = 'Expected', stdout = 'Actual', stderr = 'Stderr', msg = 'Diagnostic' }
  local expected
  if edit then expected = checked(ctx) end
  local text = P.content(ctx, id, key)
  if text == nil then S.fail('No ' .. labels[key] .. ' recorded') end
  local function save(data)
    return guard(ctx, function()
      expected = change(ctx, expected, function(p)
        local c = selected(p, id)
        c[key], c.result = T.pending({}, data), vim.NIL
        return { { id, key, c[key] } }
      end)
    end)
  end
  local b = P.buffer(labels[key], text, edit, save, group)
  scratch[b] = { ctx = ctx }
  P.open_buffer(b)
end
local function expansions(p, results, policy)
  local flags, first, failed = {}, nil, nil
  if policy == 'same' then return flags end
  for _, id in ipairs(p.testcaseOrder) do
    local res = results[id]
    if res then
      first = first or id
      if res.verdict ~= 'AC' then failed = failed or id end
    end
    if policy == 'always' or policy == 'never' or res then flags[id] = policy == 'always' or (policy == 'failed' and res.verdict ~= 'AC') end
  end
  if policy == 'first' and first then flags[first] = true end
  if policy == 'firstFailed' and first then flags[failed or first] = true end
  return flags
end
local function run(ctx, index, buf)
  if index ~= nil and not S.integer(index, 1) then S.fail('Invalid case number') end
  local snap, s = checked(ctx)
  local initial = { src = snap.src, problem = snap.problem, settings = s }
  local task = R.prepare(initial, index)
  if not buf or not api.nvim_buf_is_valid(buf) or S.absolute(api.nvim_buf_get_name(buf)) ~= ctx.src then
    buf = vim.fn.bufnr(ctx.src)
  end
  if buf > 0 and vim.bo[buf].modified then api.nvim_buf_call(buf, function() vim.cmd('update') end) end
  local source = vim.uv.fs_stat(ctx.src)
  if not source or source.type ~= 'file' then S.fail('Save the C++ source before running: ' .. ctx.src) end
  T.fresh(snap, s)
  ctx.overlay = nil
  R.start(task, function(status) ctx.status = status; render(ctx) end, function(results, stopped)
    if next(results) == nil then ctx.status = stopped and 'Stopped' or nil; render(ctx); return end
    local flags = expansions(snap.problem, results, s['problem.expandBehavior'])
    if stopped then
      for id in pairs(flags) do if not results[id] then flags[id] = nil end end
    end
    local overlay = { results = results, expanded = flags }
    local ok, saved = pcall(function()
      local _, latest = checked(ctx, snap, true)
      local p, io = vim.deepcopy(snap.problem), {}
      for id, res in pairs(results) do
        p.testcases[id].result = vim.deepcopy(res)
        for _, name in ipairs({ 'stdout', 'stderr' }) do
          local field = p.testcases[id].result[name]
          if field ~= vim.NIL then io[#io + 1] = { id, name, field } end
        end
      end
      for id, flag in pairs(flags) do p.testcases[id].isExpand = flag end
      return T.save(snap, latest, p, io)
    end)
    local all = true
    for _, res in pairs(results) do if res.verdict ~= 'AC' then all = false; break end end
    local status = stopped and 'Stopped' or (all and s['sidebar.showAcGif'] and 'All cases accepted' or 'Run complete')
    if ok then accept(ctx, saved, status)
    else
      refresh(ctx)
      ctx.overlay, ctx.status = overlay, tostring(saved) .. ' (results only in memory)'
      render(ctx)
      vim.notify(ctx.status, vim.log.levels.WARN, { title = 'CPH-NG' })
    end
  end)
end

action = function(tab, key, target)
  local ctx, id = tab.ctx, target and target.id
  guard(ctx, function()
    if key == 'q' then
      if validwin(tab.source_win) then api.nvim_set_current_win(tab.source_win) end
      return
    end
    if not ctx then S.fail('Open a C++ source first') end
    if key == 's' then R.stop(ctx.src); return end
    if key == 'R' then run(ctx, nil, tab.source_buf); return end
    if key == 'a' then change(ctx, nil, function(p) T.add(p) end); return end
    if not id then S.fail('Select a case row or section') end
    if key == 'i' or key == 'e' then open_scratch(ctx, id, key == 'i' and 'stdin' or 'answer', true)
    elseif key == 'v' then
      if not target.key then S.fail('Select an expanded section to view') end
      open_scratch(ctx, id, target.key, false)
    elseif key == 'r' then
      local index
      for i, case_id in ipairs(ctx.snapshot.problem.testcaseOrder) do if case_id == id then index = i; break end end
      if not index then S.fail('This testcase no longer exists') end
      run(ctx, index, tab.source_buf)
    elseif key == 'x' or key == '<CR>' then
      change(ctx, nil, function(p)
        local c = selected(p, id)
        local field = key == 'x' and 'isDisabled' or 'isExpand'
        local expanded = ctx.overlay and ctx.overlay.expanded[id]
        if key == '<CR>' and expanded ~= nil then c[field] = not expanded else c[field] = not c[field] end
      end)
    elseif key == 'd' then
      local expected = checked(ctx)
      vim.ui.select({ 'Delete', 'Keep' }, { prompt = 'Delete this testcase?' }, function(choice)
        if choice ~= 'Delete' then return end
        guard(ctx, function()
          change(ctx, expected, function(p)
            selected(p, id)
            p.testcases[id] = nil
            for i, value in ipairs(p.testcaseOrder) do if value == id then table.remove(p.testcaseOrder, i); break end end
          end)
        end)
      end)
    end
  end)
end

local function open_fetched(src)
  vim.cmd.edit({ args = { src } })
  if not cursor_pattern or api.nvim_buf_get_name(0) ~= src then return end
  local view = vim.fn.winsaveview()
  api.nvim_win_set_cursor(0, { 1, 0 })
  local row, col = unpack(vim.fn.searchpos(cursor_pattern, 'cnW'))
  vim.fn.winrestview(view)
  if row ~= 0 then api.nvim_win_set_cursor(0, { row, col - 1 }) end
end

local function configure_companion(config)
  local setting = config and config.companion
  if setting and type(setting) ~= 'table' then S.fail('companion must be a table') end
  local port = setting and (setting.port or 27121)
  local directory, pattern
  if setting then
    if not S.string(setting.root) or setting.root == '' or not S.integer(port, 1) or port > 65535 then
      S.fail('companion requires a workspace root and an optional port from 1 to 65535')
    end
    pattern = setting.cursor_pattern
    if pattern ~= nil and (not S.string(pattern) or pattern == '' or not pcall(vim.regex, pattern)) then
      S.fail('companion.cursor_pattern must be a non-empty Vim regex')
    end
    directory = S.absolute(setting.root)
    local st = vim.uv.fs_stat(directory)
    if not st or st.type ~= 'directory' or not S.root(directory, options, true) then
      S.fail('Companion directory is not in a CPH-NG workspace: ' .. directory)
    end
  end
  if listener and listener.port ~= port then listener.close(); listener = nil end
  listen_directory, cursor_pattern = directory, pattern
  if not setting then return end
  if listener then return end
  local err
  listener, err = require('cph_ng.companion').listen(port, function(body)
    local status, message, src, batch = I.receive(body, listen_directory, options)
    if status ~= 200 then
      vim.notify('Competitive Companion: ' .. message, vim.log.levels.WARN)
    elseif not batch and vim.api.nvim_get_mode().mode == 'n' and ordinary(api.nvim_get_current_win())
      and not vim.bo.modified then
      local opened = guard(nil, function() open_fetched(src) end)
      if not opened then vim.notify('Competitive Companion imported ' .. src) end
    else vim.notify('Competitive Companion imported ' .. src) end
    return status, message
  end)
  if not listener then S.fail(('Cannot listen for Competitive Companion on 127.0.0.1:%d: %s'):format(port, err)) end
end

function M.setup(config)
  options = S.options(config or {})
  guard(nil, function() configure_companion(config) end)
  if group then schedule(true); return end
  group = api.nvim_create_augroup('CphNg', { clear = true })
  P.highlights()
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = P.highlights })
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter', 'TabEnter', 'FileType', 'DirChanged', 'BufFilePost', 'WinClosed', 'VimResized', 'FocusGained' }, {
    group = group, callback = function(e) schedule(e.event == 'FocusGained' or e.event == 'TabEnter' or e.event == 'DirChanged') end,
  })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, { group = group, callback = function(e)
    if api.nvim_buf_get_name(e.buf) == '' then schedule() end
  end })
  api.nvim_create_autocmd('BufWipeout', { group = group, callback = function(e) scratch[e.buf], mapped[e.buf] = nil, nil end })
  api.nvim_create_autocmd('VimLeavePre', { group = group, callback = function()
    exiting = true
    if listener then listener.close(); listener = nil end
    R.shutdown()
  end })
  local function cmd(name, fn, command_options)
    api.nvim_create_user_command('Cph' .. name, function(args)
      local ctx, tab
      if not guard(nil, function() ctx, tab = current(name == 'New') end) then return end
      guard(ctx, function() fn(ctx, tab, args) end)
    end, command_options or {})
  end
  cmd('Focus', function(_, tab)
    if not validwin(tab.panel) then S.fail('Not enough room for CPH-NG sidebar') end
    api.nvim_set_current_win(tab.panel)
  end)
  cmd('Reload', function(ctx) ctx.overlay, ctx.status = nil, nil; refresh(ctx, true) end)
  cmd('Run', function(ctx, tab, a)
    local index = a.args ~= '' and tonumber(a.args) or nil
    if a.args ~= '' and (not a.args:match('^%d+$') or not index) then S.fail('Invalid case number: ' .. a.args) end
    run(ctx, index, tab.source_buf)
  end, { nargs = '?' })
  cmd('Stop', function(ctx) R.stop(ctx.src) end)
  cmd('Import', function(ctx, _, a)
    local snap, s = checked(ctx)
    I.run(snap, s, S.absolute(a.args, vim.fn.getcwd()), function(apply)
      guard(ctx, function()
        local _, latest = checked(ctx, snap)
        local ok, saved = pcall(apply, latest)
        if not ok then if saved == T.conflict then refresh(ctx) end; S.fail(saved) end
        accept(ctx, saved, 'Cases imported')
      end)
    end)
  end, { nargs = 1, complete = 'file' })
  cmd('New', function(_, _, a)
    if #a.fargs < 1 or #a.fargs > 2 then S.fail('Usage: CphNew {cpp-path} [companion-json]') end
    local cwd = vim.fn.getcwd()
    local src = S.absolute(a.fargs[1], cwd)
    I.new(src, a.fargs[2] and S.absolute(a.fargs[2], cwd), options)
    vim.cmd.edit({ args = { src } })
  end, { nargs = '+', complete = 'file' })
  schedule(true)
end
return M
