-- Пинг-чекер: лёгкая проверка доступности и задержки через HTTP HEAD.
-- Это не ICMP: измеряется время HTTP-запроса (DNS + TCP/TLS + ответ сервера).

local DEFAULT_TARGET = "https://ya.ru"
local DEFAULT_SECOND = "https://1.1.1.1/"
local DEFAULT_TIMEOUT_MS = 2500
local MIN_TIMEOUT_MS = 1000
local MAX_TIMEOUT_MS = 10000

local PING_COMMANDS = {
  ["проверь пинг"] = true,
  ["какой пинг"] = true,
  ["проверь сеть"] = true,
  ["пинг"] = true,
}

local PING_PREFIXES = {
  "проверь пинг",
  "какой пинг",
  "проверь сеть",
}

local CANCEL_COMMANDS = {
  ["отмена"] = true,
  ["отмени"] = true,
  ["стоп"] = true,
  ["не надо"] = true,
}

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize(raw)
  local s = tostring(raw or "")
  if type(jarvis) == "table" and type(jarvis.normalize) == "function" then
    return jarvis.normalize(s)
  end
  if type(jarvis) == "table" and type(jarvis.norm) == "function" then
    return jarvis.norm(s)
  end
  return trim(s)
end

local function settings_table()
  return type(jarvis) == "table" and type(jarvis.settings) == "table" and jarvis.settings or {}
end

local function parse_url(raw)
  local s = trim(raw)
  if s == "" then return nil, "адрес не указан" end
  if s:find("%s") or s:find("%c") then return nil, "адрес содержит пробелы или управляющие символы" end
  local scheme, rest = s:match("^([Hh][Tt][Tt][Pp][Ss]?)://(.+)$")
  if not scheme then return nil, "адрес должен начинаться с http:// или https://" end
  if rest == "" then return nil, "в адресе нет хоста" end
  -- Логин/пароль в URL запрещены правилами jarvis.fetch.
  local authority = rest:match("^([^/?#]+)")
  if not authority or authority == "" then return nil, "в адресе нет хоста" end
  if authority:find("@", 1, true) then return nil, "логин и пароль в адресе не поддерживаются" end
  local host
  if authority:sub(1, 1) == "[" then
    host = authority:match("^%[([^%]]+)%]")
  else
    host = authority:match("^([^:]+)")
  end
  if not host or host == "" then return nil, "некорректный хост" end
  return s, host
end

local function timeout_from(settings)
  local raw = (settings or settings_table()).timeout_ms
  if raw == nil or raw == "" then return DEFAULT_TIMEOUT_MS end
  local n = tonumber(raw)
  if not n or n ~= n or n % 1 ~= 0 then return nil end
  if n < MIN_TIMEOUT_MS or n > MAX_TIMEOUT_MS then return nil end
  return math.floor(n)
end

local function targets_from(settings)
  local s = settings or settings_table()
  local raw1 = s.target_url
  if raw1 == nil then raw1 = DEFAULT_TARGET end
  local first, host1 = parse_url(raw1)
  if not first then
    return nil, "некорректный основной адрес: " .. tostring(host1)
  end
  local list = { { url = first, host = host1 } }

  local raw2 = s.second_url
  if raw2 == nil then raw2 = DEFAULT_SECOND end
  if trim(raw2) ~= "" then
    local second, host2 = parse_url(raw2)
    if not second then
      return nil, "некорректный второй адрес: " .. tostring(host2)
    end
    list[#list + 1] = { url = second, host = host2 }
  end
  return list
end

local function truncate_utf8(s, max_chars)
  local len = utf8.len(s)
  if not len then return "ошибка сети" end
  if len <= max_chars then return s end
  local cut = utf8.offset(s, max_chars + 1)
  if not cut then return "ошибка сети" end
  return s:sub(1, cut - 1) .. "..."
end

local function clean_error(err)
  local e = tostring(err or "")
  e = e:gsub("^runtime error:%s*", "")
  e = e:gsub("[%c]+", " ")
  e = e:gsub("%s+", " ")
  e = trim(e)
  if e == "" then e = "неизвестная ошибка" end
  return truncate_utf8(e, 120)
end

local function describe_net_error(err)
  local e = clean_error(err)
  if e:find("network_allow", 1, true) then
    return "адрес не разрешён в network_allow"
  end
  local normalized = normalize(e)
  if normalized:find("networkallow", 1, true) then
    return "адрес не разрешён в network_allow"
  end
  if normalized:find("timeout", 1, true)
      or normalized:find("timed out", 1, true)
      or normalized:find("время", 1, true) then
    return "превышено время ожидания"
  end
  if normalized:find("certificate", 1, true) or normalized:find("сертификат", 1, true) then
    return "ошибка сертификата"
  end
  return e
end

local function check_target(target, timeout_ms)
  local started = jarvis.now()
  local ok, res = pcall(jarvis.fetch, target.url, {
    method = "HEAD",
    timeout_ms = timeout_ms,
  })
  local elapsed = jarvis.now() - started
  if type(elapsed) ~= "number" or elapsed < 0 then elapsed = 0 end
  local ms = math.floor(elapsed + 0.5)

  if not ok then
    return {
      host = target.host,
      ok = false,
      ms = ms,
      error = describe_net_error(res),
    }
  end
  if type(res) ~= "table" then
    return { host = target.host, ok = false, ms = ms, error = "некорректный ответ" }
  end
  local status = tonumber(res.status)
  if not status then
    return { host = target.host, ok = false, ms = ms, error = "нет HTTP-статуса" }
  end
  if status >= 100 and status < 400 then
    return { host = target.host, ok = true, ms = ms, status = math.floor(status) }
  end
  if status >= 400 and status < 600 then
    -- Сервер ответил: сеть и TLS работают, но HTTP вернул ошибку.
    return {
      host = target.host,
      ok = true,
      ms = ms,
      status = math.floor(status),
      warn = true,
    }
  end
  return {
    host = target.host,
    ok = false,
    ms = ms,
    error = "HTTP " .. tostring(math.floor(status)),
  }
end

local function join_parts(parts)
  return table.concat(parts, "; ")
end

local function format_results(results)
  local all_ok = true
  local all_normal = true
  local any_ok = false
  local parts = {}

  for _, r in ipairs(results) do
    if not r.ok then
      all_ok = false
      all_normal = false
      parts[#parts + 1] = r.host .. " не ответил: " .. tostring(r.error)
    else
      any_ok = true
      if r.warn then
        all_normal = false
        parts[#parts + 1] = r.host .. " ответил HTTP " .. tostring(r.status)
          .. ", задержка около " .. tostring(r.ms) .. " миллисекунд"
      else
        parts[#parts + 1] = "до " .. r.host .. " около " .. tostring(r.ms) .. " миллисекунд"
      end
    end
  end

  if all_ok and all_normal then
    return "Пинг в норме: " .. join_parts(parts) .. "."
  end
  if all_ok then
    return "Сеть доступна: " .. join_parts(parts) .. "."
  end
  if any_ok then
    return "Пинг: " .. join_parts(parts) .. "."
  end
  return "Не удалось проверить пинг: " .. join_parts(parts) .. "."
end

local function run_check()
  local settings = settings_table()
  local timeout = timeout_from(settings)
  if not timeout then
    return "Не удалось проверить пинг: некорректный таймаут в настройках плагина."
  end
  local targets, err = targets_from(settings)
  if not targets then
    return "Не удалось проверить пинг: " .. tostring(err) .. "."
  end
  local results = {}
  for _, target in ipairs(targets) do
    results[#results + 1] = check_target(target, timeout)
  end
  return format_results(results)
end

local function is_ping_command(text)
  if PING_COMMANDS[text] == true then return true end
  for _, prefix in ipairs(PING_PREFIXES) do
    if text:sub(1, #prefix) == prefix and text:sub(#prefix + 1, #prefix + 1) == " " then
      return true
    end
  end
  return false
end

local function is_cancel(text)
  if CANCEL_COMMANDS[text] == true then return true end
  return text:find(" не надо", 1, true) ~= nil
    and (text:find("отмен", 1, true) ~= nil or text:find("стоп", 1, true) ~= nil)
end

local function status_line()
  local settings = settings_table()
  local timeout = timeout_from(settings)
  if not timeout then return "Ошибка: некорректный таймаут" end
  local targets, err = targets_from(settings)
  if not targets then return "Ошибка: " .. tostring(err) end
  local names = {}
  for _, t in ipairs(targets) do names[#names + 1] = t.host end
  return "Цели: " .. table.concat(names, ", ")
end

return {
  init = function()
    jarvis.status(status_line())
  end,

  configure = function()
    jarvis.status(status_line())
  end,

  command = function(text)
    local normalized = normalize(text)
    if is_cancel(normalized) then return nil end
    if not is_ping_command(normalized) then return nil end
    return run_check()
  end,

  panel_action = function(req)
    local action = req and req.action
    if action == "check" then
      return { message = run_check() }
    end
    return { message = "Неизвестное действие" }
  end,
}
