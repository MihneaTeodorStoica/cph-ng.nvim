local T, R = require('cph_ng.store'), require('cph_ng.runner')
local api, null = vim.api, vim.NIL
local M = {}
local ns = api.nvim_create_namespace('cph_ng')
local badges = { AC = 'DiagnosticOk', PE = 'DiagnosticWarn', WA = 'DiagnosticError', OLE = 'DiagnosticError',
  TLE = 'DiagnosticError', MLE = 'DiagnosticError', CE = 'DiagnosticError', RE = 'DiagnosticError',
  SE = 'DiagnosticError', RJ = 'DiagnosticInfo',
  title = 'Title', muted = 'Comment' }
local fields = { stdin = 'Input', answer = 'Expected', stdout = 'Actual', stderr = 'Stderr', msg = 'Diagnostic' }
local order = { 'stdin', 'answer', 'stdout', 'stderr', 'msg' }
local function exists(value) return value ~= nil and value ~= null end

function M.highlights()
  for key, link in pairs(badges) do api.nvim_set_hl(0, 'CphNg_' .. key, { default = true, link = link }) end
end
function M.content(ctx, id, key, max)
  local c = ctx.snapshot.problem.testcases[id]
  local result = ctx.overlay and ctx.overlay.results[id] or c.result
  local field
  if key == 'stdin' or key == 'answer' then field = c[key]
  elseif exists(result) then field = result[key] end
  if not exists(field) then return nil end
  if key == 'msg' then return tostring(field) end
  return T.read(field, ctx.src, 'Case ' .. id .. ' ' .. fields[key], max)
end
local function text_lines(text)
  local lines = vim.split(text, '\n', { plain = true })
  local eol = text:sub(-1) == '\n'
  if eol then table.remove(lines) end
  return lines, eol
end
local function decorate(win)
  local wo = vim.wo[win]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, 'no', '0'
  wo.spell, wo.wrap, wo.list = false, true, false
  wo.cursorline, wo.colorcolumn, wo.statuscolumn = false, '', ''
end
function M.buffer(label, text, editable, save, group)
  local b = api.nvim_create_buf(false, true)
  vim.bo[b].bufhidden = 'wipe'
  vim.bo[b].buftype = editable and 'acwrite' or 'nofile'
  vim.bo[b].swapfile = false
  vim.bo[b].undofile = false
  api.nvim_buf_set_name(b, 'cph-ng://' .. (editable and 'edit/' or 'view/') .. b .. '/' .. label)
  local lines, eol = text_lines(text)
  api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].endofline, vim.bo[b].fixendofline, vim.bo[b].modified = eol, false, false
  vim.bo[b].modifiable, vim.bo[b].readonly = editable, not editable
  if editable then
    api.nvim_create_autocmd('BufWriteCmd', { buffer = b, group = group, callback = function()
      local lines_now = api.nvim_buf_get_lines(b, 0, -1, false)
      local data = table.concat(lines_now, '\n') .. (vim.bo[b].endofline and '\n' or '')
      if save(data) then vim.bo[b].modified = false end
    end })
    api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = b, group = group, callback = function()
      error('Write this case editor with :write (no filename or range)', 0)
    end })
  end
  return b
end
function M.open_buffer(b)
  vim.cmd('aboveleft split')
  api.nvim_win_set_buf(0, b)
  local win = api.nvim_get_current_win()
  decorate(win)
  return win
end
function M.close(tab)
  local win = tab.panel
  tab.panel, tab.lines = nil, nil
  if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
end
function M.ensure(tab, editor, action)
  local existing = tab.panel and api.nvim_win_is_valid(tab.panel)
  local width = math.min(42, vim.o.columns - math.max(30, vim.o.winminwidth + 1) - 1)
  if width < math.max(16, vim.o.winminwidth) then
    if existing then M.close(tab) end
    return
  end
  if existing then
    if api.nvim_win_get_width(tab.panel) ~= width then pcall(api.nvim_win_set_width, tab.panel, width) end
    return
  end
  local b = api.nvim_create_buf(false, true)
  vim.bo[b].buftype, vim.bo[b].bufhidden, vim.bo[b].filetype = 'nofile', 'wipe', 'cph_ng'
  vim.bo[b].modifiable, vim.bo[b].swapfile = false, false
  local ok, win = pcall(api.nvim_open_win, b, false, { split = 'right', win = -1, width = width })
  if not ok then api.nvim_buf_delete(b, { force = true }); return end
  tab.panel, tab.lines = win, {}
  decorate(win)
  vim.wo[win].winfixwidth = true
  for _, key in ipairs({ 'a', 'i', 'e', 'd', 'x', '<CR>', 'v', 'r', 'R', 's', 'q' }) do
    vim.keymap.set('n', key, function()
      local row = api.nvim_win_get_cursor(win)[1]
      action(tab, key, tab.lines[row])
    end, { buffer = b, nowait = true, silent = true })
  end
  if api.nvim_win_is_valid(editor) and api.nvim_get_current_win() ~= editor then api.nvim_set_current_win(editor) end
end

local function display(line) return (line:gsub('[%z\1-\8\11-\31\127]', function(c) return ('<%02x>'):format(c:byte()) end)) end
function M.render(tab)
  local win, ctx = tab.panel, tab.ctx
  if not win or not api.nvim_win_is_valid(win) then return end
  local buf = api.nvim_win_get_buf(win)
  local old_row, col = unpack(api.nvim_win_get_cursor(win))
  local anchor = tab.lines and tab.lines[old_row]
  local lines, targets, marks, new_row = {}, {}, {}, nil
  local function line(text, target, hl)
    local n = #lines + 1
    lines[n] = display(text)
    if target then
      targets[n] = target
      if anchor and target.id == anchor.id and target.key == anchor.key and target.offset == anchor.offset then new_row = n end
    end
    if hl and badges[hl] then marks[#marks + 1] = { n - 1, hl } end
  end
  local function message(text, hl)
    for _, piece in ipairs(vim.split(tostring(text), '\n', { plain = true })) do line(piece, nil, hl) end
  end
  line('CPH-NG', nil, 'title')
  if not ctx then
    line('Open a C++ source in this workspace.', nil, 'muted')
    line(':CphNew {cpp-path} [samples.json]', nil, 'muted')
  else
    local p, s = ctx.snapshot and ctx.snapshot.problem, ctx.settings
    message(p and p.name or vim.fs.basename(ctx.src), 'title')
    if ctx.error then message(ctx.error, 'RE') end
    if ctx.status then message(ctx.status, 'muted') end
    if p then
      local ms, mb = R.limits(ctx.snapshot)
      line(('%d ms | %d MiB'):format(ms, mb), nil, 'muted')
    end
    line('a Add  i Input  e Expected  d Delete', nil, 'muted')
    line('x Disable  Enter Expand  v View', nil, 'muted')
    line('r Run case  R Run all  s Stop  q Source', nil, 'muted')
    if s and s['sidebar.showOobe'] then line('Tip: import samples with :CphImport.', nil, 'muted') end
    line('')
    if p and #p.testcaseOrder == 0 then line('No cases', nil, 'muted') end
    for i, id in ipairs(p and p.testcaseOrder or {}) do
      local c = p.testcases[id]
      local result = ctx.overlay and ctx.overlay.results[id] or c.result
      local expanded = ctx.overlay and ctx.overlay.expanded[id]
      if expanded == nil then expanded = c.isExpand end
      local verdict = exists(result) and result.verdict or nil
      local badge = c.isDisabled and 'Disabled' or verdict or 'Untested'
      local time = exists(result) and result.timeMs or nil
      local memory = exists(result) and result.memoryMb or nil
      local hidden = vim.tbl_contains(s['sidebar.hiddenStatuses'], badge)
      local label = ('%s %d. Case %d'):format(expanded and '-' or '+', i, i)
      if not hidden then label = label .. '  ' .. badge end
      if not c.isDisabled and s['sidebar.showTimer'] and type(time) == 'number' then label = label .. ('  %.1f ms'):format(time) end
      if not c.isDisabled and type(memory) == 'number' then label = label .. ('  %.1f MiB'):format(memory) end
      line(label, { id = id }, not hidden and not c.isDisabled and verdict or nil)
      if expanded then
        for _, key in ipairs(order) do
          local ok, content = pcall(M.content, ctx, id, key, 4097)
          if not ok or content ~= nil then
            line('  ' .. fields[key], { id = id, key = key, offset = 0 }, 'title')
            if not ok then
              for _, piece in ipairs(vim.split(content, '\n', { plain = true })) do
                line('    [Missing or unreadable] ' .. piece, { id = id, key = key, offset = 1 }, 'RE')
              end
            elseif content == '' then line('    [empty]', { id = id, key = key, offset = 1 }, 'muted')
            else
              local cut = #content > 4096
              local boundary = 4097
              if cut then
                while boundary > 1 and bit.band(content:byte(boundary), 0xc0) == 0x80 do boundary = boundary - 1 end
              end
              local shown = cut and content:sub(1, boundary - 1) or content
              local parts = text_lines(shown)
              for j = 1, math.min(12, #parts) do line('    ' .. parts[j], { id = id, key = key, offset = j }) end
              if cut or #parts > 12 then line('    … (v for full content)', { id = id, key = key, offset = 13 }, 'muted') end
            end
          end
        end
      end
    end
  end
  tab.lines = targets
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, mark[1], 0, { line_hl_group = 'CphNg_' .. mark[2] })
  end
  api.nvim_win_set_cursor(win, { new_row or math.min(old_row, #lines), col })
end
return M
