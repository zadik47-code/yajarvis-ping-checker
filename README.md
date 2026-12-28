# Пинг-чекер для YaJarvis

Лёгкая проверка доступности сети и задержки до 1–2 узлов по голосовой команде.

Плагин для [YaJarvis](https://github.com/newfpv/YaJarvis) — автор проекта **[newfpv (NewFPV)](https://github.com/newfpv)**.  
Автор плагина: **[zadik47-code](https://github.com/zadik47-code)**.

## Архитектурное решение

- **Стек:** Lua 5.4 (`kind: "lua"`, `api: 1`) — минимальный объём изменений, не нужны Rust-сборка, системные сокеты и `exec`.
- **Метод проверки:** HTTP `HEAD` через `jarvis.fetch` с `timeout_ms`. Измеряется RTT с учётом DNS/TCP/TLS-рукопожатия, а не чистый ICMP. Это компромисс: для настоящего ICMP или TCP-коннекта на произвольный порт понадобился бы `kind: "rust"`.
- **Триггеры:** «проверь пинг», «какой пинг», «проверь сеть», «пинг» (с учётом нормализации и уточнений вроде «проверь пинг пожалуйста»). Чужие фразы возвращают `nil`.
- **Отмена:** «отмена», «отмени», «стоп», «не надо» возвращают `nil`; отдельных фоновых задач плагин не запускает.
- **Ответ:** короткая строка без Markdown/эмодзи; ядро озвучивает её само, поэтому право `say` не запрашивается.
- **Сеть:** только `commands` и `network`; `network_allow` ограничен `ya.ru`, `www.ya.ru`, `1.1.1.1`, `one.one.one.one` (последний нужен для редиректа `1.1.1.1` → `one.one.one.one`).
- **Настройки:** `target_url` (по умолчанию `https://ya.ru`), `second_url` (по умолчанию `https://1.1.1.1/`, можно очистить), `timeout_ms` (1000–10000, по умолчанию 2500). Внимание: ядро `jarvis.fetch` всё равно ограничивает `timeout_ms` диапазоном 1000–25000 мс.

## Исправления относительно черновика

- `provides: ["voice_command"]` не существует в схеме: правильно `provides: ["commands"]`, `permissions: ["commands", "network"]`.
- Поле `entry` заменено на `main: "main.lua"`; добавлены `min_core`, `category`, `icon`, `actions`.
- Вместо несуществующего `jarvis.http.request` используется `jarvis.fetch(url, { method = "HEAD", timeout_ms = ... })`.
- Экспорт — таблица с `command(text)`, `panel_action(req)`, `configure()`, `init()`; ответ команды — строка (поля `say` в ответе Lua-команды нет).
- Вместо `os.clock()` используется `jarvis.now()` (Unix-время в миллисекундах).
- `jarvis.fetch` обёрнут в `pcall`, ошибки сети/таймаута/`network_allow` переводятся в короткие понятные сообщения.

## Файлы
- `plugin.json` — манифест.
- `main.lua` — плагин.
- `test.lua` — mock-тесты (нормальные сценарии, чужие/отменённые команды, ошибки, HTTP-статусы, настройки, панель).
- `test_manifest.py` — валидация манифеста и ограничений Lua-пакета.
- `jarvis-plugin.zip` — готовый пакет (`plugin.json` + `main.lua` в корне ZIP).

## Локальные проверки
```sh
luac5.4 -p main.lua
lua5.4 test.lua
python3 test_manifest.py
```
Ожидаемый результат: `ALL PING TESTS PASSED` и `MANIFEST TESTS PASSED`.

## Упаковка
```python
import zipfile
with zipfile.ZipFile("jarvis-plugin.zip", "w", zipfile.ZIP_DEFLATED) as z:
    z.write("plugin.json")
    z.write("main.lua")
```

## Что проверить на устройстве
- Установка `jarvis-plugin.zip` через «Плагины → Установить из файла» на YaJarvis v0.11.8.
- Что `network_allow` пропускает выбранные URL и редиректы (для своего домена добавьте его в `network_allow` и пересоберите ZIP).
- Реальную задержку и озвучивание ответа; что чужие команды не перехватываются.
- Поведение без сети/при неверном DNS/при таймауте.
- Особенность `jarvis.now()`: это системные часы (wall-clock), а не монотонные; при коррекции времени во время запроса возможна небольшая погрешность.
- Ограничение Lua: нельзя получить чистый ICMP или TCP RTT без HTTP; для этого нужен Rust-плагин.

## Публикация
- Репозиторий: https://github.com/zadik47-code/yajarvis-ping-checker
- Релиз: https://github.com/zadik47-code/yajarvis-ping-checker/releases/tag/v1.0.0 (`jarvis-plugin.zip` во вложении).
