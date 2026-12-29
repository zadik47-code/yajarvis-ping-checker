-- Пинг-чекер: лёгкая проверка доступности и задержки через HTTP HEAD.
-- Это не ICMP: измеряется время HTTP-запроса (DNS + TCP/TLS + ответ сервера).
-- Отчёт можно отправить в Telegram через плагин tg-sender сразу или ежедневно по времени.

local DEFAULT_TARGET = "https://ya.ru"
local DEFAULT_SECOND = "https://1.1.1.1/"
local DEFAULT_TIMEOUT_MS = 2500
local MIN_TIMEOUT_MS = 1000
local MAX_TIMEOUT_MS = 10000
local DEFAULT_REPORT_TIME = "09:00"
local TG_PLUGIN_ID = "tg-sender"
local TG_TIMEOUT_MS = 8000
local MAX_REPORT_CHARS = 4000
-- Запас, чтобы два адреса (2×5 с) и вызов tg-sender (до 8 с) уложились в лимит wall-clock (20 с).
local REPORT_MAX_CHECK_TIMEOUT_MS = 5000
local DAY_MS = 86400000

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

-- Часовые пояса для локального времени в расписании и отчёте.
-- В Lua-песочнице нет os.date, поэтому для неизвестных зон используется UTC.
local TZ_OFFSET_MINUTES = {
  ["UTC"] = 0, ["Etc/UTC"] = 0, ["GMT"] = 0,
  ["Europe/London"] = 0, ["Europe/Lisbon"] = 0,
  ["Europe/Berlin"] = 60, ["Europe/Paris"] = 60, ["Europe/Warsaw"] = 60,
  ["Europe/Kaliningrad"] = 120, ["Europe/Kyiv"] = 120, ["Europe/Kiev"] = 120,
  ["Europe/Moscow"] = 180, ["Europe/Minsk"] = 180, ["Europe/Istanbul"] = 180,
  ["Europe/Simferopol"] = 180,
  ["Europe/Samara"] = 240, ["Europe/Astrakhan"] = 240, ["Europe/Saratov"] = 240,
  ["Europe/Ulyanovsk"] = 240, ["Asia/Baku"] = 240, ["Asia/Yerevan"] = 240,
  ["Asia/Yekaterinburg"] = 300, ["Asia/Tashkent"] = 300, ["Asia/Almaty"] = 300,
  ["Asia/Omsk"] = 360, ["Asia/Bishkek"] = 360,
  ["Asia/Novosibirsk"] = 420,
  ["Asia/Krasnoyarsk"] = 480, ["Asia/Irkutsk"] = 480,
  ["Asia/Yakutsk"] = 540, ["Asia/Tokyo"] = 540, ["Asia/Seoul"] = 540,
  ["Asia/Vladivostok"] = 600,
  ["Asia/Magadan"] = 660, ["Asia/Sakhalin"] = 660,
  ["Asia/Kamchatka"] = 720, ["Asia/Anadyr"] = 720,
}

local timer_id = nil
local schedule_signature = nil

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

local function set_status(text)
  if type(jarvis) == "table" and type(jarvis.status) == "function" then
    local ok = pcall(jarvis.status, text)
    return ok
  end
  return false
end

local function log(text)
  if type(jarvis) == "table" and type(jarvis.log) == "function" then
    pcall(jarvis.log, text)
  end
end

local function settings_table()
  return type(jarvis) == "table" and type(jarvis.settings) == "table" and jarvis.settings or {}
end

local function bool_setting(value, default)
  if value == nil then return default end
  if type(value) == "boolean" then return value end
  if type(value) == "number" then return value ~= 0 end
  if type(value) == "string" then
    local s = normalize(value)
    if s == "true" or s == "да" or s == "вкл" or s == "включено" or s == "1"
        or s == "on" or s == "yes" then
      return true
    end
    if s == "false" or s == "нет" or s == "выкл" or s == "выключено" or s == "0"
        or s == "off" or s == "no" or s == "" then
      return false
    end
  end
  return default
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

-- Разбор времени отправки "ЧЧ:ММ". Пустая строка отключает расписание.
local function parse_report_time(raw)
  if raw == nil then
    return DEFAULT_REPORT_TIME, nil
  end
  local s = trim(raw)
  if s == "" then
    return nil, nil
  end
  local hh, mm = s:match("^(%d%d?):(%d%d)$")
  if not hh then
    return nil, "время должно быть в формате ЧЧ:ММ"
  end
  local h, m = tonumber(hh), tonumber(mm)
  if not h or not m or h < 0 or h > 23 or m < 0 or m > 59 then
    return nil, "время должно быть от 00:00 до 23:59"
  end
  return string.format("%02d:%02d", h, m), nil
end

local function timezone_offset_minutes()
  local info = type(jarvis) == "table" and jarvis.info or nil
  local tz = info and info.timezone or ""
  if type(tz) ~= "string" then return 0 end
  if TZ_OFFSET_MINUTES[tz] ~= nil then return TZ_OFFSET_MINUTES[tz] end
  local prefix, sign, hh, mm = tz:match("^(UTC)([+-])(%d%d?):(%d%d)$")
  if not prefix then
    prefix, sign, hh, mm = tz:match("^(UTC)([+-])(%d%d?)$")
  end
  if not prefix then
    prefix, sign, hh, mm = tz:match("^(GMT)([+-])(%d%d?):(%d%d)$")
  end
  if not prefix then
    prefix, sign, hh, mm = tz:match("^(GMT)([+-])(%d%d?)$")
  end
  if prefix then
    local minutes = tonumber(hh) * 60 + (tonumber(mm) or 0)
    if minutes <= 14 * 60 then
      return sign == "-" and -minutes or minutes
    end
  end
  return 0
end

local function civil_from_days(z)
  z = z + 719468
  local era = (z >= 0 and z or z - 146096) // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local d = doy - (153 * mp + 2) // 5 + 1
  local m = mp + (mp < 10 and 3 or -9)
  if m <= 2 then y = y + 1 end
  return y, m, d
end

local function now_ms()
  if type(jarvis) == "table" and type(jarvis.now) == "function" then
    local ok, value = pcall(jarvis.now)
    if ok and type(value) == "number" and value == value then
      return math.floor(value)
    end
  end
  return 0
end

local function local_datetime(ms)
  local offset_ms = timezone_offset_minutes() * 60000
  local local_ms = math.floor(ms) + offset_ms
  local day = local_ms // DAY_MS
  local rem = local_ms - day * DAY_MS
  local y, m, d = civil_from_days(day)
  local hh = rem // 3600000
  local mm = (rem % 3600000) // 60000
  return y, m, d, hh, mm
end

local function format_local_datetime(ms)
  local y, m, d, hh, mm = local_datetime(ms)
  return string.format("%02d.%02d.%04d %02d:%02d", d, m, y, hh, mm)
end

-- Ближайшее будущее срабатывание ежедневного времени ЧЧ:ММ в миллисекундах Unix.
local function next_report_at(now, hh, mm)
  local offset_ms = timezone_offset_minutes() * 60000
  local local_now = now + offset_ms
  local day = local_now // DAY_MS
  local target_minutes = hh * 60 + mm
  local candidate = day * DAY_MS + target_minutes * 60000 - offset_ms
  if candidate <= now + 500 then
    candidate = candidate + DAY_MS
  end
  return candidate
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

local function run_check(settings)
  settings = settings or settings_table()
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

local function report_text(ping_text, auto)
  local lines = {
    auto and "Плановый отчёт пинга" or "Отчёт пинга",
    ping_text,
    "Время: " .. format_local_datetime(now_ms()),
  }
  local text = table.concat(lines, "\n")
  if utf8.len(text) and utf8.len(text) > MAX_REPORT_CHARS then
    text = truncate_utf8(text, MAX_REPORT_CHARS)
  end
  return text
end

-- Отправка текста через плагин tg-sender (право plugins, ядро 0.11.2+).
local function send_via_tg_sender(text)
  if type(jarvis) ~= "table" or type(jarvis.plugins) ~= "table"
      or type(jarvis.plugins.call) ~= "function" then
    return false, "jarvis.plugins.call недоступен (нужно ядро 0.11.2+ и право plugins)"
  end
  local ok_call, reply = pcall(jarvis.plugins.call, TG_PLUGIN_ID, "send", { text = text }, { timeout_ms = TG_TIMEOUT_MS })
  if not ok_call then
    return false, "ошибка вызова tg-sender: " .. clean_error(reply)
  end
  if type(reply) ~= "table" then
    return false, "некорректный ответ tg-sender"
  end
  if reply.ok ~= true then
    local code = reply.code
    if code == "not_found" then
      return false, "tg-sender не установлен или выключен"
    end
    if code == "timeout" then
      return false, "tg-sender не ответил вовремя"
    end
    if code == "busy" then
      return false, "tg-sender занят, повторите позже"
    end
    return false, clean_error(reply.error or "tg-sender недоступен")
  end
  local result = reply.result
  if type(result) == "table" and result.ok == false then
    return false, clean_error(result.text or result.error or "tg-sender вернул ошибку")
  end
  return true, "отправлено"
end

local function run_report(settings, auto)
  settings = settings or settings_table()
  if not bool_setting(settings.send_tg_report, false) then
    return false, "Отправка отчёта в Telegram выключена в настройках."
  end
  local timeout = timeout_from(settings)
  if not timeout then
    return false, "Не удалось отправить отчёт: некорректный таймаут в настройках плагина."
  end
  local targets, target_err = targets_from(settings)
  if not targets then
    return false, "Не удалось отправить отчёт: " .. tostring(target_err) .. "."
  end
  local check_settings = settings
  if timeout and timeout > REPORT_MAX_CHECK_TIMEOUT_MS then
    check_settings = {}
    for k, v in pairs(settings) do check_settings[k] = v end
    check_settings.timeout_ms = REPORT_MAX_CHECK_TIMEOUT_MS
  end
  local ping_text = run_check(check_settings)
  local text = report_text(ping_text, auto)
  local ok, err = send_via_tg_sender(text)
  if not ok then
    return false, "Не удалось отправить отчёт в Telegram: " .. tostring(err)
  end
  return true, "Отчёт отправлен в Telegram."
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

local function status_line(settings)
  settings = settings or settings_table()
  local timeout = timeout_from(settings)
  if not timeout then return "Ошибка: некорректный таймаут" end
  local targets, err = targets_from(settings)
  if not targets then return "Ошибка: " .. tostring(err) end
  local report_time, time_err = parse_report_time(settings.report_time)
  if time_err then return "Ошибка: " .. tostring(time_err) end
  local names = {}
  for _, t in ipairs(targets) do names[#names + 1] = t.host end
  local line = "Цели: " .. table.concat(names, ", ")
  if not bool_setting(settings.send_tg_report, false) then
    line = line .. "; Telegram: выкл"
  elseif report_time then
    line = line .. "; Telegram: ежедневно в " .. report_time
  else
    line = line .. "; Telegram: вручную"
  end
  return line
end

local function cancel_timer()
  if timer_id ~= nil and type(jarvis) == "table" and type(jarvis.timers) == "table"
      and type(jarvis.timers.cancel) == "function" then
    pcall(jarvis.timers.cancel, timer_id)
  end
  timer_id = nil
  schedule_signature = nil
end

local schedule_report

local function on_report_timer()
  timer_id = nil
  schedule_signature = nil
  local fired_at = now_ms()
  local settings = settings_table()
  local ok_run, sent, err = pcall(run_report, settings, true)
  if not ok_run then
    log("ошибка планового отчёта: " .. clean_error(sent))
  elseif not sent then
    log("плановый отчёт не отправлен: " .. tostring(err))
  end
  local ok_sched, sched_err = pcall(schedule_report, settings_table(), true, fired_at)
  if not ok_sched then
    log("не удалось перепланировать отчёт: " .. clean_error(sched_err))
  end
end

schedule_report = function(settings, force, base_now)
  settings = settings or settings_table()
  local enabled = bool_setting(settings.send_tg_report, false)
  local report_time, time_err = parse_report_time(settings.report_time)
  local desired = "off"
  if enabled and report_time and not time_err then
    desired = report_time .. "|" .. tostring(timezone_offset_minutes())
  end
  if not force and desired == schedule_signature and timer_id ~= nil then
    return
  end
  cancel_timer()
  if desired == "off" then
    return
  end
  if type(jarvis) ~= "table" or type(jarvis.timers) ~= "table"
      or type(jarvis.timers.after) ~= "function" then
    log("jarvis.timers недоступен: расписание отчётов не запущено")
    return
  end
  local hh, mm = report_time:match("^(%d%d):(%d%d)$")
  local base = type(base_now) == "number" and base_now or now_ms()
  local target = next_report_at(base, tonumber(hh), tonumber(mm))
  local delay = math.max(1000, target - base)
  local ok, id = pcall(jarvis.timers.after, delay, on_report_timer)
  if ok and type(id) == "number" then
    timer_id = id
    schedule_signature = desired
  else
    log("не удалось создать таймер отчёта: " .. clean_error(id))
  end
end

local function apply_settings(settings)
  schedule_report(settings, false)
  set_status(status_line(settings))
end

return {
  init = function()
    apply_settings(settings_table())
  end,

  configure = function(settings)
    if type(settings) ~= "table" then
      settings = settings_table()
    end
    apply_settings(settings)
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
      return { message = truncate_utf8(run_check(), 500) }
    end
    if action == "send-report" then
      local ok, sent, msg = pcall(run_report, settings_table(), false)
      if not ok then
        msg = "Не удалось отправить отчёт: " .. clean_error(sent)
      elseif msg == nil then
        msg = sent and "Отчёт отправлен в Telegram." or "Не удалось отправить отчёт."
      end
      return { message = truncate_utf8(tostring(msg), 500) }
    end
    return { message = "Неизвестное действие" }
  end,
}
