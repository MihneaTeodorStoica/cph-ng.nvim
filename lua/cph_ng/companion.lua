local uv = vim.uv
local M = {}
local max_header, max_body, max_clients = 8192, 4 * 1024 * 1024, 8
local reasons = { [200] = 'OK', [400] = 'Bad Request', [404] = 'Not Found', [405] = 'Method Not Allowed',
  [409] = 'Conflict', [413] = 'Content Too Large', [415] = 'Unsupported Media Type',
  [431] = 'Request Header Fields Too Large', [500] = 'Internal Server Error' }

local function request(header)
  local first, fields = header:match('^([^\r\n]+)\r\n(.*)$')
  if not first then first, fields = header, '' end
  local method, path = first:match('^(%u+) ([^ ]+) HTTP/1%.[01]$')
  if not method then return nil, 400 end
  if method ~= 'POST' then return nil, 405 end
  if path ~= '/' then return nil, 404 end
  local headers = {}
  for line in (fields .. '\r\n'):gmatch('(.-)\r\n') do
    if line ~= '' then
      local name, value = line:match('^([%w%-]+):[ \t]*([^\r\n]-)[ \t]*$')
      if not name or headers[name:lower()] then return nil, 400 end
      headers[name:lower()] = value
    end
  end
  local length = headers['content-length']
  if headers['transfer-encoding'] or not length or not length:match('^%d+$') or tonumber(length) == 0 then return nil, 400 end
  length = tonumber(length)
  if length > max_body then return nil, 413 end
  local media = (headers['content-type'] or ''):lower():match('^[^; \t]+')
  if media ~= 'application/json' then return nil, 415 end
  return length
end

function M.listen(port, receive)
  local server = assert(uv.new_tcp())
  local clients, count = {}, 0
  local function close(client)
    local timer = clients[client]
    if timer then
      clients[client], count = nil, count - 1
      timer:close()
      client:close()
    end
  end
  local function respond(client, status, message)
    if not clients[client] then return end
    client:read_stop()
    local body = (message or reasons[status]) .. '\n'
    local response = ('HTTP/1.1 %d %s\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\n\r\n%s')
      :format(status, reasons[status], #body, body)
    local written = client:write(response, function() close(client) end)
    if not written then close(client) end
  end
  local ok, err = server:bind('127.0.0.1', port)
  if ok then
    ok, err = server:listen(max_clients, function(accept_error)
      if accept_error then return end
      local client = assert(uv.new_tcp())
      if not server:accept(client) or count >= max_clients then client:close(); return end
      local timer = assert(uv.new_timer())
      clients[client], count = timer, count + 1
      timer:start(5000, 0, function() close(client) end)
      local header, expected, size, chunks = '', nil, 0, {}
      local reading = client:read_start(function(read_error, data)
        if read_error or not data then close(client); return end
        if not expected then
          header = header .. data
          local ending = header:find('\r\n\r\n', 1, true)
          if (ending and ending - 1 or #header) > max_header then respond(client, 431); return end
          if not ending then return end
          local status
          expected, status = request(header:sub(1, ending - 1))
          if not expected then respond(client, status); return end
          data, header = header:sub(ending + 4), nil
        end
        size = size + #data
        if size > expected then respond(client, 400); return end
        if data ~= '' then chunks[#chunks + 1] = data end
        if size == expected then
          client:read_stop()
          vim.schedule(function()
            if not clients[client] then return end
            local success, status, message = pcall(receive, table.concat(chunks))
            if not success then
              vim.notify('Competitive Companion: ' .. tostring(status), vim.log.levels.ERROR)
              respond(client, 500)
            else respond(client, status, message) end
          end)
        end
      end)
      if not reading then close(client) end
    end)
  end
  if not ok then server:close(); return nil, err end
  return {
    port = server:getsockname().port,
    close = function()
      if not server:is_closing() then server:close() end
      for client in pairs(clients) do close(client) end
    end,
  }
end
return M
