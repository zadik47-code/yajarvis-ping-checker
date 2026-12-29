-- Локальные тесты пинг-чекера с mock-рантаймом jarvis (без реальной сети).

local cyr_upper = {
  "А","Б","В","Г","Д","Е","Ё","Ж","З","И","Й","К","Л","М","Н","О","П",
  "Р","С","Т","У","Ф","Х","Ц","Ч","Ш","Щ","Ъ","Ы","Ь","Э","Ю","Я",
}
local cyr_lower = {
  "а","б","в","г","д","е","ё","ж","з","и","й","к","л","м","н","о","п",
  "р","с","т","у","ф","х","ц","ч","ш","щ","ъ","ы","ь","э","ю","я",
}

local function lower_cyr(s)
  for i = 1, #cyr_upper do
    s = s:gsub(cyr_upper[i], cyr_lower[i])
  end
  return s
end

-- 29.12.2026 06:00:00 UTC — в Москве (UTC+3) это 09:00.
local T_0900_MSK = 1798524000000
local HOUR_MS = 3600000
local DAY_MS = 86400000

local fetch_calls = {}
local behaviours = {}
local plugin_calls = {}
local plugin_behaviour = nil
local timers_created = {}
local timers_cancelled = {}
local next_timer_id = 1
local now_ms = 100000
local last_status = ""
local last_log = ""
local logs = {}

local function mock_norm(s)
  s = lower_cyr(tostring(s or ""))
  s = s:gsub("ё", "е")
  s = s:gsub("[%p%c]", " ")
  s = s:gsub("%s+", " ")
  s = s:gsub("^%s+", ""):gsub("%s+$", "")
  return s
end

jarvis = {
  settings = {
    target_url = "https://ya.ru",
    second_url = "https://1.1.1.1/",
    timeout_ms = 2500,
    send_tg_report = false,
    report_time = "09:00",
  },
  info = { city = "Москва", timezone = "Europe/Moscow" },
  norm = mock_norm,
  normalize = function(s)
    local t = mock_norm(s)
    for _, wake in ipairs({ "джарвис", "jarvis", "алиса" }) do
      if t:sub(1, #wake + 1) == wake .. " " then
        t = t:sub(#wake + 2)
        break
      end
    end
    return t
  end,
  now = function()
    return now_ms
  end,
  status = function(s)
    last_status = tostring(s or "")
  end,
  log = function(s)
    last_log = tostring(s or "")
    logs[#logs + 1] = last_log
  end,
  fetch = function(url, opts)
    fetch_calls[#fetch_calls + 1] = { url = url, opts = opts }
    local rule = behaviours[url]
    if rule == nil then
      error("домен не разрешён в network_allow", 0)
    end
    if type(rule) == "function" then
      return rule(url, opts)
    end
    if rule.error then
      if rule.delay then now_ms = now_ms + rule.delay end
      error(rule.error, 0)
    end
    if rule.delay then now_ms = now_ms + rule.delay end
    if rule.raw ~= nil then return rule.raw end
    local status = rule.status or 200
    return {
      status = status,
      ok = status >= 200 and status < 300,
      body = rule.body or "",
    }
  end,
  plugins = {
    call = function(target, tool, args, opts)
      plugin_calls[#plugin_calls + 1] = {
        target = target,
        tool = tool,
        args = args,
        opts = opts,
      }
      if type(plugin_behaviour) == "function" then
        return plugin_behaviour(target, tool, args, opts)
      end
      if plugin_behaviour ~= nil then return plugin_behaviour end
      return { ok = true, result = { ok = true, text = "Отправил в Telegram.", message_id = 1 } }
    end,
  },
  timers = {
    after = function(ms, fn)
      local id = next_timer_id
      next_timer_id = next_timer_id + 1
      timers_created[#timers_created + 1] = { id = id, ms = ms, fn = fn }
      return id
    end,
    cancel = function(id)
      timers_cancelled[#timers_cancelled + 1] = id
      return true
    end,
  },
}

local plugin = dofile("main.lua")

local function assert_eq(actual, expected, label)
  if actual ~= expected then
    error(label .. ": ожидалось «" .. tostring(expected) .. "», получено «" .. tostring(actual) .. "»")
  end
end

local function contains(haystack, needle, label)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    error(label .. ": нет «" .. needle .. "» в «" .. tostring(haystack) .. "»")
  end
end

local function reset_defaults()
  now_ms = 100000
  fetch_calls = {}
  plugin_calls = {}
  plugin_behaviour = nil
  timers_created = {}
  timers_cancelled = {}
  next_timer_id = 1
  behaviours = {
    ["https://ya.ru"] = { delay = 45, status = 200 },
    ["https://1.1.1.1/"] = { delay = 30, status = 200 },
  }
  jarvis.settings = {
    target_url = "https://ya.ru",
    second_url = "https://1.1.1.1/",
    timeout_ms = 2500,
    send_tg_report = false,
    report_time = "09:00",
  }
  jarvis.info = { city = "Москва", timezone = "Europe/Moscow" }
  last_status = ""
  last_log = ""
  logs = {}
end

local function run_command(text)
  return plugin.command(text)
end

-- 1. init/configure и статус
reset_defaults()
plugin.init()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1; Telegram: выкл", "init status")
assert_eq(#timers_created, 0, "выключенная отправка не создаёт таймер")
jarvis.settings.second_url = ""
plugin.configure()
assert_eq(last_status, "Цели: ya.ru; Telegram: выкл", "configure one target")
jarvis.settings.timeout_ms = 500
plugin.configure()
contains(last_status, "Ошибка:", "configure bad timeout")
print("OK init/configure")

-- 2. чужие и отменяющие команды
reset_defaults()
for _, text in ipairs({
  "включи свет",
  "переведи слово пинг",
  "пинг понг",
  "отмена",
  "стоп",
  "не надо",
  "пинг не надо",
  "",
}) do
  local reply = run_command(text)
  assert_eq(reply, nil, "чужая/отменённая команда «" .. text .. "»")
end
assert_eq(#fetch_calls, 0, "fetch не должен вызываться для чужих команд")
print("OK foreign/cancel")

-- 3. нормальная проверка одного узла и фраза с «пожалуйста»
reset_defaults()
jarvis.settings.second_url = ""
local reply = run_command("Джарвис, проверь пинг, пожалуйста!")
contains(reply, "Пинг в норме", "одна цель: заголовок")
contains(reply, "до ya.ru около 45 миллисекунд", "одна цель: задержка")
assert_eq(#fetch_calls, 1, "один запрос")
assert_eq(fetch_calls[1].url, "https://ya.ru", "url")
assert_eq(fetch_calls[1].opts.method, "HEAD", "метод HEAD")
assert_eq(fetch_calls[1].opts.timeout_ms, 2500, "timeout")
print("OK normal single")

-- 4. нормальная проверка двух узлов и все триггерные фразы
reset_defaults()
local reply2 = run_command("какой пинг")
contains(reply2, "Пинг в норме", "две цели: заголовок")
contains(reply2, "до ya.ru около 45 миллисекунд", "две цели: ya.ru")
contains(reply2, "до 1.1.1.1 около 30 миллисекунд", "две цели: 1.1.1.1")
assert_eq(#fetch_calls, 2, "два запроса")

reset_defaults()
contains(run_command("проверь сеть"), "Пинг в норме", "проверь сеть")
reset_defaults()
contains(run_command("пинг"), "Пинг в норме", "пинг")
reset_defaults()
contains(run_command("Проверь пинг сейчас"), "Пинг в норме", "префикс с уточнением")
reset_defaults()
contains(run_command("проверь пинг до яндекса"), "Пинг в норме", "префикс с деталью")
print("OK normal variants")

-- 5. HTTP 4xx/5xx: сервер ответил, сеть доступна
reset_defaults()
behaviours["https://ya.ru"] = { delay = 20, status = 404 }
local reply3 = run_command("проверь пинг")
contains(reply3, "Сеть доступна", "HTTP ошибка: заголовок")
contains(reply3, "ya.ru ответил HTTP 404", "HTTP ошибка: статус")
contains(reply3, "задержка около 20 миллисекунд", "HTTP ошибка: задержка")
contains(reply3, "до 1.1.1.1 около 30 миллисекунд", "HTTP ошибка: вторая цель")
print("OK http error status")

-- 6. одна цель не ответила, вторая работает
reset_defaults()
behaviours["https://ya.ru"] = { error = "превышено время ожидания", delay = 2500 }
local reply4 = run_command("проверь пинг")
contains(reply4, "Пинг:", "частичная ошибка: заголовок")
contains(reply4, "ya.ru не ответил: превышено время ожидания", "частичная ошибка: подробности")
contains(reply4, "до 1.1.1.1 около 30 миллисекунд", "частичная ошибка: живая цель")
print("OK partial failure")

-- 7. обе цели не ответили (pcall ловит ошибки fetch)
reset_defaults()
behaviours["https://ya.ru"] = { error = "ошибка DNS" }
behaviours["https://1.1.1.1/"] = { error = "timed out" }
local reply5 = run_command("проверь пинг")
contains(reply5, "Не удалось проверить пинг", "все ошибки: заголовок")
contains(reply5, "ya.ru не ответил: ошибка DNS", "все ошибки: DNS")
contains(reply5, "1.1.1.1 не ответил: превышено время ожидания", "все ошибки: timeout")
print("OK all failures")

-- 8. network_allow и неожиданные ответы fetch
reset_defaults()
behaviours["https://ya.ru"] = { error = "домен не разрешён в network_allow" }
behaviours["https://1.1.1.1/"] = { delay = 30, status = 200 }
local reply6 = run_command("проверь пинг")
contains(reply6, "адрес не разрешён в network_allow", "network_allow ошибка")

reset_defaults()
jarvis.settings.second_url = ""
behaviours["https://ya.ru"] = { raw = "строка вместо таблицы" }
contains(run_command("проверь пинг"), "некорректный ответ", "не-таблица")

reset_defaults()
jarvis.settings.second_url = ""
behaviours["https://ya.ru"] = { raw = {} }
contains(run_command("проверь пинг"), "нет HTTP-статуса", "пустая таблица")

reset_defaults()
jarvis.settings.second_url = ""
behaviours["https://ya.ru"] = { delay = 15, status = 700 }
contains(run_command("проверь пинг"), "HTTP 700", "неожиданный статус")
print("OK network_allow/unexpected")

-- 9. ошибки настроек не роняют плагин и не делают запрос
local bad_settings = {
  { target_url = "", second_url = "", timeout_ms = 2500, phrase = "пустой адрес" },
  { target_url = "ftp://ya.ru", second_url = "", timeout_ms = 2500, phrase = "ftp" },
  { target_url = "https://user:pass@ya.ru/", second_url = "", timeout_ms = 2500, phrase = "логин пароль" },
  { target_url = "https://ya.ru/ с пробелом", second_url = "", timeout_ms = 2500, phrase = "пробел" },
  { target_url = "https://ya.ru", second_url = "not-a-url", timeout_ms = 2500, phrase = "второй адрес" },
  { target_url = "https://ya.ru", second_url = "", timeout_ms = 999, phrase = "таймаут меньше" },
  { target_url = "https://ya.ru", second_url = "", timeout_ms = 10001, phrase = "таймаут больше" },
  { target_url = "https://ya.ru", second_url = "", timeout_ms = "abc", phrase = "таймаут строка" },
  { target_url = "https://ya.ru", second_url = "", timeout_ms = 1500.5, phrase = "таймаут дробь" },
}
for _, case in ipairs(bad_settings) do
  reset_defaults()
  jarvis.settings = {
    target_url = case.target_url,
    second_url = case.second_url,
    timeout_ms = case.timeout_ms,
    send_tg_report = false,
    report_time = "09:00",
  }
  local text = run_command("проверь пинг")
  contains(text, "Не удалось проверить пинг", "ошибка настроек: " .. case.phrase)
  assert_eq(#fetch_calls, 0, "запрос при ошибке настроек: " .. case.phrase)
end
print("OK bad settings")

-- 10. panel_action: проверка и ручная отправка
reset_defaults()
local panel = plugin.panel_action({ action = "check" })
contains(panel.message, "Пинг в норме", "panel check")
local unknown = plugin.panel_action({ action = "nope" })
contains(unknown.message, "Неизвестное действие", "panel unknown")
local nil_panel = plugin.panel_action(nil)
contains(nil_panel.message, "Неизвестное действие", "panel nil")

-- отправка выключена в настройках
reset_defaults()
local off = plugin.panel_action({ action = "send-report" })
contains(off.message, "Отправка отчёта в Telegram выключена в настройках.", "panel send off")
assert_eq(#plugin_calls, 0, "при выключенной отправке tg-sender не вызывается")

-- ручная отправка включена
reset_defaults()
now_ms = T_0900_MSK
jarvis.settings.send_tg_report = true
local manual = plugin.panel_action({ action = "send-report" })
contains(manual.message, "Отчёт отправлен в Telegram.", "panel send ok")
assert_eq(#plugin_calls, 1, "один вызов tg-sender")
local call = plugin_calls[1]
assert_eq(call.target, "tg-sender", "цель вызова")
assert_eq(call.tool, "send", "инструмент send")
assert_eq(call.opts.timeout_ms, 8000, "таймаут вызова tg-sender")
assert_eq(type(call.args), "table", "аргументы — таблица")
local sent_text = call.args.text
contains(sent_text, "Отчёт пинга", "заголовок ручного отчёта")
contains(sent_text, "Пинг в норме", "результат пинга в отчёте")
contains(sent_text, "Время: 29.12.2026 09:00", "время отчёта в часовом поясе")
print("OK panel_action")

-- 11. ошибки tg-sender
reset_defaults()
jarvis.settings.send_tg_report = true

plugin_behaviour = { ok = false, code = "not_found", error = "Плагин «tg-sender» не установлен" }
local nf = plugin.panel_action({ action = "send-report" })
contains(nf.message, "tg-sender не установлен", "not_found")

plugin_behaviour = { ok = false, code = "timeout", error = "Плагин не ответил вовремя" }
local to = plugin.panel_action({ action = "send-report" })
contains(to.message, "tg-sender не ответил вовремя", "timeout")

plugin_behaviour = { ok = false, code = "busy", error = "Плагин занят" }
local busy = plugin.panel_action({ action = "send-report" })
contains(busy.message, "tg-sender занят", "busy")

plugin_behaviour = { ok = true, result = { ok = false, error = "not_configured", text = "Не настроен Telegram: укажите bot_token и chat_id в настройках плагина." } }
local notconf = plugin.panel_action({ action = "send-report" })
contains(notconf.message, "Не настроен Telegram", "tg-sender result error")

plugin_behaviour = function()
  error("сбой внутри вызова")
end
local crashed = plugin.panel_action({ action = "send-report" })
contains(crashed.message, "Не удалось отправить отчёт", "исключение plugins.call")
contains(crashed.message, "сбой внутри вызова", "текст исключения")

plugin_behaviour = nil
print("OK tg-sender errors")

-- 12. статус при включённой отправке
reset_defaults()
jarvis.settings.send_tg_report = true
jarvis.settings.report_time = "08:30"
plugin.configure()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1; Telegram: ежедневно в 08:30", "status daily")
jarvis.settings.report_time = "9:05"
plugin.configure()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1; Telegram: ежедневно в 09:05", "status нормализует время")
jarvis.settings.report_time = "abc"
plugin.configure()
contains(last_status, "Ошибка: время должно быть в формате ЧЧ:ММ", "status bad format")
jarvis.settings.report_time = "08:30"
timers_created = {}
plugin.configure()
assert_eq(#timers_created, 1, "status daily создаёт таймер")
timers_created = {}
timers_cancelled = {}
jarvis.settings.report_time = ""
plugin.configure()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1; Telegram: вручную", "status manual")
assert_eq(#timers_created, 0, "пустое время не создаёт таймер")
assert_eq(#timers_cancelled, 1, "пустое время отменяет старый таймер")
jarvis.settings.report_time = "25:00"
plugin.configure()
contains(last_status, "Ошибка: время должно быть от 00:00 до 23:59", "status bad time")
assert_eq(#timers_created, 0, "неверное время не создаёт таймер")
print("OK status tg")

-- 13. расписание: ежедневный таймер и перепланирование
reset_defaults()
jarvis.settings.send_tg_report = true
jarvis.settings.report_time = "09:00"
now_ms = T_0900_MSK - HOUR_MS
plugin.configure()
assert_eq(#timers_created, 1, "один таймер")
assert_eq(timers_created[1].ms, HOUR_MS, "задержка до 09:00 по Москве")

-- повторный configure с теми же настройками не пересоздаёт таймер
local cancelled_before = #timers_cancelled
plugin.configure()
assert_eq(#timers_created, 1, "таймер не пересоздан")
assert_eq(#timers_cancelled, cancelled_before, "таймер не отменялся")

-- смена времени пересоздаёт таймер
jarvis.settings.report_time = "10:00"
plugin.configure()
assert_eq(#timers_created, 2, "таймер пересоздан при смене времени")
assert_eq(timers_created[2].ms, 2 * HOUR_MS, "задержка до 10:00")

-- срабатывание таймера: плановый отчёт и новый таймер на следующие сутки
now_ms = T_0900_MSK + HOUR_MS
local due_fn = timers_created[2].fn
local ok_auto = pcall(due_fn)
assert(ok_auto, "on_report_timer не должен бросать ошибку")
assert_eq(#plugin_calls, 1, "плановый отчёт вызвал tg-sender")
contains(plugin_calls[1].args.text, "Плановый отчёт пинга", "заголовок планового отчёта")
contains(plugin_calls[1].args.text, "Время: 29.12.2026 10:00", "время планового отчёта")
assert_eq(#timers_created, 3, "после отправки таймер перепланирован")
assert_eq(timers_created[3].ms, DAY_MS - 0, "следующее срабатывание через сутки")
print("OK schedule timer")

-- 14. часовой пояс: смещения, неизвестная зона, now=0
reset_defaults()
now_ms = T_0900_MSK
jarvis.info = { timezone = "UTC+05:30" }
jarvis.settings.send_tg_report = true
local tz_panel = plugin.panel_action({ action = "send-report" })
assert_eq(plugin_calls[1].args.text, "Отчёт пинга\nПинг в норме: до ya.ru около 45 миллисекунд; до 1.1.1.1 около 30 миллисекунд.\nВремя: 29.12.2026 11:30", "UTC+05:30")

jarvis.info = { timezone = "Unknown/Zone" }
now_ms = T_0900_MSK
plugin.panel_action({ action = "send-report" })
contains(plugin_calls[2].args.text, "Время: 29.12.2026 06:00", "неизвестный пояс = UTC")

jarvis.info = { timezone = "Europe/Moscow" }
now_ms = 0
timers_created = {}
plugin.configure()
assert_eq(#timers_created, 1, "таймер при now=0")
-- 0 мс = 01.01.1970 00:00 UTC = 03:00 Москвы; до 09:00 остаётся 6 часов
assert_eq(timers_created[1].ms, 6 * HOUR_MS, "задержка при now=0")
print("OK timezone/now0")

-- 15. отсутствие jarvis.timers и jarvis.plugins не роняет плагин
reset_defaults()
local saved_timers = jarvis.timers
jarvis.timers = nil
jarvis.settings.send_tg_report = true
jarvis.settings.report_time = "07:15"
plugin.configure()
assert_eq(#timers_created, 0, "без timers таймер не создаётся")
contains(last_log, "jarvis.timers недоступен", "лог без timers")
jarvis.timers = saved_timers

local saved_plugins = jarvis.plugins
jarvis.settings.send_tg_report = true
jarvis.plugins = nil
local no_plugins = plugin.panel_action({ action = "send-report" })
contains(no_plugins.message, "jarvis.plugins.call недоступен", "без plugins")
jarvis.plugins = saved_plugins
print("OK missing api")

-- 16. ограничение таймаута проверки в отчёте под лимит wall-clock
reset_defaults()
jarvis.settings.send_tg_report = true
jarvis.settings.timeout_ms = 10000
plugin.panel_action({ action = "send-report" })
assert_eq(#fetch_calls, 2, "проверка двух целей")
assert_eq(fetch_calls[1].opts.timeout_ms, 5000, "таймаут проверки ограничен 5000")
assert_eq(fetch_calls[2].opts.timeout_ms, 5000, "таймаут проверки ограничен 5000 для второй цели")

-- ручная команда проверки при этом не ограничена
reset_defaults()
jarvis.settings.timeout_ms = 10000
run_command("проверь пинг")
assert_eq(fetch_calls[1].opts.timeout_ms, 10000, "обычная проверка использует таймаут из настроек")

-- при некорректных настройках отчёт не отправляется
reset_defaults()
jarvis.settings.send_tg_report = true
jarvis.settings.timeout_ms = 500
local bad_report = plugin.panel_action({ action = "send-report" })
contains(bad_report.message, "Не удалось отправить отчёт", "отчёт при плохом таймауте")
contains(bad_report.message, "некорректный таймаут", "текст плохого таймаута")
assert_eq(#fetch_calls, 0, "без запросов при плохом таймауте")
assert_eq(#plugin_calls, 0, "без отправки при плохом таймауте")
reset_defaults()
jarvis.settings.send_tg_report = true
jarvis.settings.target_url = "ftp://ya.ru"
local bad_target = plugin.panel_action({ action = "send-report" })
contains(bad_target.message, "некорректный основной адрес", "отчёт при плохом адресе")
assert_eq(#plugin_calls, 0, "без отправки при плохом адресе")
print("OK report timeout budget")

print("ALL PING TESTS PASSED")
