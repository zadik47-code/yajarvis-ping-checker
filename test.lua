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

local fetch_calls = {}
local behaviours = {}
local now_ms = 100000
local last_status = ""
local last_log = ""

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
  },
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
  behaviours = {
    ["https://ya.ru"] = { delay = 45, status = 200 },
    ["https://1.1.1.1/"] = { delay = 30, status = 200 },
  }
  jarvis.settings = {
    target_url = "https://ya.ru",
    second_url = "https://1.1.1.1/",
    timeout_ms = 2500,
  }
  last_status = ""
end

local function run_command(text)
  return plugin.command(text)
end

-- 1. init/configure
reset_defaults()
plugin.init()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1", "init status")
jarvis.settings.second_url = ""
plugin.configure()
assert_eq(last_status, "Цели: ya.ru", "configure one target")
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
  }
  local text = run_command("проверь пинг")
  contains(text, "Не удалось проверить пинг", "ошибка настроек: " .. case.phrase)
  assert_eq(#fetch_calls, 0, "запрос при ошибке настроек: " .. case.phrase)
end
print("OK bad settings")

-- 10. panel_action
reset_defaults()
local panel = plugin.panel_action({ action = "check" })
contains(panel.message, "Пинг в норме", "panel check")
local unknown = plugin.panel_action({ action = "nope" })
contains(unknown.message, "Неизвестное действие", "panel unknown")
local nil_panel = plugin.panel_action(nil)
contains(nil_panel.message, "Неизвестное действие", "panel nil")
print("OK panel_action")

-- 11. проверка, что статусы и логи не содержат секретов/лишнего (дымовая)
reset_defaults()
plugin.init()
assert_eq(last_status, "Цели: ya.ru, 1.1.1.1", "повторный init")
print("OK status")

print("ALL PING TESTS PASSED")
