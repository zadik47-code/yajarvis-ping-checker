#!/usr/bin/env python3
"""Проверка plugin.json и структуры Lua-пакета «Пинг-чекер» под YaJarvis 0.11.8."""
import ipaddress
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent
VALID_CATEGORIES = {
    "assistant", "home", "media", "info", "productivity",
    "dev", "fun", "system", "other",
}
VALID_ICONS = {
    "puzzle", "shield", "cloud", "wifi", "home", "bolt", "music", "radio",
    "mic", "speaker", "voice", "moon", "heart", "search", "tune", "link",
    "list", "refresh", "play", "done",
}
ALLOWED_LUA_PERMISSIONS = {
    "commands", "tools", "events", "say", "ask", "transcribe",
    "network", "storage", "timers", "plugins", "spectrum", "udp",
    "station_diagnostics", "dialog",
}
VALID_SETTING_TYPES = {"text", "textarea", "password", "bool", "select", "number", "range"}
OFFICIAL_IDS = {
    "chatgpt", "openai", "gemini", "grok", "elevenlabs", "homeassistant",
    "yandexhome", "smartlife", "xiaomi", "vpn", "youtube", "training", "vosk",
    "yandex-music", "telegram", "weather", "currency", "dice",
}


def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def valid_id(value):
    return isinstance(value, str) and 2 <= len(value) <= 32 and re.fullmatch(
        r"[a-z0-9][a-z0-9-]*", value
    ) is not None


def valid_network_rule(rule):
    if not isinstance(rule, str) or not rule or any(c.isspace() for c in rule):
        return False
    try:
        ipaddress.ip_network(rule, strict=False)
        return True
    except ValueError:
        pass
    if "://" in rule:
        parsed = urlparse(rule)
        return parsed.scheme in {"http", "https"} and bool(parsed.hostname)
    if rule.startswith("*."):
        host = rule[2:]
        try:
            ipaddress.ip_address(host)
            return False
        except ValueError:
            pass
        return bool(re.fullmatch(r"[A-Za-z0-9.-]+", host))
    return bool(re.fullmatch(r"[A-Za-z0-9.-]+", rule))


def host_of(url):
    parsed = urlparse(url)
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        fail(f"некорректный URL по умолчанию: {url!r}")
    return parsed.hostname


def rule_covers_host(rule, host):
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        ip = None
    rule_l = rule.lower()
    if "://" in rule_l:
        return urlparse(rule_l).hostname == host.lower()
    if rule_l.startswith("*."):
        return ip is None and host.lower().endswith(rule_l[1:])
    try:
        net = ipaddress.ip_network(rule_l, strict=False)
        return ip is not None and ip in net
    except ValueError:
        return ip is None and rule_l == host.lower()


def main():
    manifest = json.loads((ROOT / "plugin.json").read_text(encoding="utf-8"))
    main_name = manifest.get("main")
    main_lua = ROOT / main_name if isinstance(main_name, str) else None
    if not main_lua or not main_lua.is_file():
        fail(f"нет файла {main_name!r}")
    if main_lua.stat().st_size > 512 * 1024:
        fail("main.lua больше 512 КБ")

    pid = manifest.get("id")
    if not valid_id(pid) or pid in OFFICIAL_IDS:
        fail(f"некорректный или зарезервированный id {pid!r}")
    for field in ("name", "version", "description", "author"):
        if not str(manifest.get(field, "")).strip():
            fail(f"пустое поле {field}")
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})", str(manifest.get("author", ""))):
        fail(f"author должен быть GitHub-логином: {manifest.get('author')!r}")
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(manifest.get("version", ""))):
        fail("version должен быть SemVer")
    if manifest.get("kind") != "lua" or manifest.get("main") != "main.lua":
        fail("ожидается kind=lua и main=main.lua")
    if manifest.get("api") != 1:
        fail("для Lua ожидается api=1")
    if manifest.get("category") not in VALID_CATEGORIES:
        fail(f"некорректная category {manifest.get('category')!r}")
    if manifest.get("icon") not in VALID_ICONS:
        fail(f"некорректная icon {manifest.get('icon')!r}")
    min_core = manifest.get("min_core", "")
    if not re.fullmatch(r"\d+\.\d+\.\d+", min_core) or tuple(
        map(int, min_core.split("."))
    ) > (0, 11, 8):
        fail(f"min_core {min_core!r} должен быть не новее 0.11.8")

    if manifest.get("provides") != ["commands"]:
        fail(f"provides должен быть ровно ['commands']: {manifest.get('provides')!r}")
    permissions = manifest.get("permissions", [])
    expected_permissions = {"commands", "network", "plugins", "timers"}
    if set(permissions) != expected_permissions or len(permissions) != len(expected_permissions):
        fail(f"permissions должны быть ровно {sorted(expected_permissions)}: {permissions!r}")
    extra = set(permissions) - ALLOWED_LUA_PERMISSIONS
    if extra:
        fail(f"неизвестные permissions: {sorted(extra)}")

    rules = manifest.get("network_allow", [])
    if not rules:
        fail("network_allow не должен быть пустым для сетевого плагина")
    for rule in rules:
        if not valid_network_rule(rule):
            fail(f"некорректное правило network_allow: {rule!r}")

    settings = manifest.get("settings", [])
    if not isinstance(settings, list):
        fail("settings должен быть массивом")
    seen_keys = set()
    defaults = {}
    for s in settings:
        if not isinstance(s, dict):
            fail("элемент settings должен быть объектом")
        key = s.get("key", "")
        if not re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", key) or key in seen_keys:
            fail(f"некорректный или повторный ключ settings: {key!r}")
        seen_keys.add(key)
        if not str(s.get("label", "")).strip():
            fail(f"settings.{key}: пустой label")
        kind = s.get("type", "")
        if kind not in VALID_SETTING_TYPES:
            fail(f"settings.{key}: неизвестный тип {kind!r}")
        if "default" in s:
            defaults[key] = s["default"]
        if kind == "number":
            lo, hi = s.get("min"), s.get("max")
            if lo is not None and hi is not None and hi <= lo:
                fail(f"settings.{key}: max должен быть больше min")

    for required in ("target_url", "second_url", "timeout_ms", "send_tg_report", "report_time"):
        if required not in seen_keys:
            fail(f"нет настройки {required}")
    by_key = {s.get("key"): s for s in settings}
    tg_switch = by_key["send_tg_report"]
    if tg_switch.get("type") != "bool" or tg_switch.get("default") is not False:
        fail("send_tg_report должен быть bool с default=false")
    report_time = by_key["report_time"]
    if report_time.get("type") != "text" or report_time.get("default") != "09:00":
        fail("report_time должен быть text с default=\"09:00\"")
    for url_key in ("target_url", "second_url"):
        value = defaults.get(url_key, "")
        if isinstance(value, str) and value:
            host = host_of(value)
            if not any(rule_covers_host(r, host) for r in rules):
                fail(f"хост {host!r} из {url_key} не покрыт network_allow")

    actions = manifest.get("actions", [])
    if not actions or len(actions) > 16:
        fail("actions должно быть от 1 до 16")
    seen_actions = set()
    for action in actions:
        aid = action.get("id", "")
        if not valid_id(aid) or aid in seen_actions:
            fail(f"некорректный или повторный action id {aid!r}")
        seen_actions.add(aid)
        label = str(action.get("label", "")).strip()
        if not label or len(label) > 120:
            fail(f"некорректный label действия {aid!r}")
    for required in ("check", "send-report"):
        if required not in seen_actions:
            fail(f"нет действия {required}")

    lua = main_lua.read_text(encoding="utf-8")
    for needle in (
        "jarvis.fetch",
        "pcall(jarvis.fetch",
        "pcall(jarvis.plugins.call",
        "pcall(jarvis.timers.after",
        "pcall(jarvis.timers.cancel",
        "jarvis.now",
        "jarvis.norm",
        "panel_action",
        "command = function",
        "send-report",
        "tg-sender",
    ):
        if needle not in lua:
            fail(f"в main.lua нет {needle}")
    for direct in ("jarvis.fetch(", "jarvis.plugins.call(", "jarvis.timers.after(", "jarvis.timers.cancel("):
        if direct in lua:
            fail(f"прямой вызов {direct} без pcall")
    for forbidden in ("os.execute", "io.open", "require(", "string.lower", "jarvis.say", "os.clock"):
        if forbidden in lua:
            fail(f"в main.lua не должно быть {forbidden}")
    if "jarvis.http" in lua:
        fail("используется несуществующий jarvis.http вместо jarvis.fetch")
    if "--" not in lua:
        fail("ожидаются комментарии в main.lua")

    print("MANIFEST TESTS PASSED")
    print(f"id={pid} version={manifest['version']} min_core={min_core} permissions={permissions}")
    print(f"network_allow={rules}")


if __name__ == "__main__":
    main()
