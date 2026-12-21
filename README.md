# psiphon-keenetic

Нативная интеграция `psiphon-tunnel-core` для роутеров Keenetic (Entware). Поднимает локальный SOCKS5-прокси (`127.0.0.1:10810`) без вмешательства в системную маршрутизацию, `iptables` и NDM.

Предназначен для использования в качестве outbound-прокси в **awg-manager**, **XKeen** и любых сборках `sing-box` / `xray`.

## Особенности

- **Без Docker и лишних зависимостей:** статический Go-бинарник, `init.d`-скрипт и встроенный supervisor.
- **Низкое потребление памяти:** лимиты `GOMEMLIMIT=64MiB` и `GOGC=50` из коробки.
- **Автономный watchdog:** проверяет доступность туннеля и автоматически выполняет ротацию узла при обрыве.
- **Обход DPI из коробки:** включены тактики Psiphon (`DisableTactics: false`) и полный набор протоколов.

## Требования и архитектуры

- Keenetic с установленным **Entware** и `curl`.
- Свободное место в `/opt`: от 50 МБ.
- **Поддерживаемые архитектуры:**
  - `aarch64` — проверено на реальном железе.
  - `armv7`, `mipsel`, `mips` — собраны и проверены в QEMU (*experimental*, приветствуется обратная связь на роутерах со 128 МБ ОЗУ).

## Установка

Выполните по SSH на роутере:

```sh
curl -fsSL https://github.com/DaMistic727/psiphon-keenetic/releases/latest/download/install.sh | sh
```

Пошаговый мастер спросит регион выхода (`auto` или код страны, например `DE`, `NL`), порт SOCKS5 (по умолчанию `10810`), опциональный HTTP-прокси и включение watchdog.

После первого запуска подождите **30–90 секунд** для холодного старта через DPI, затем проверьте туннель:

```sh
psiphon check
```

## Основные команды

```sh
psiphon status          # состояние сервиса, текущий IP, страна, память, watchdog
psiphon check           # ручная проверка туннеля
psiphon region DE       # сменить регион выхода (или 'auto')
psiphon rotate          # принудительно сменить сервер/IP
psiphon restart         # перезапустить сервис (также start / stop)
psiphon logs 50         # последние 50 строк логов клиента и watchdog
psiphon watchdog on|off # включить/выключить фоновый watchdog
psiphon doctor          # диагностика окружения и прав
psiphon update          # обновиться до последнего релиза
psiphon remove          # полностью удалить сервис и все его следы (алиас uninstall)
psiphon uninstall       # то же самое; --keep-config сохранит настройки и data
```

*Если команда `psiphon` не найдена, используйте полный путь `/opt/bin/psiphon` или добавьте `/opt/bin` в `PATH`.*

## Полное удаление

Удалить Psiphon вместе с сервисом, версиями, симлинками, настройками, datastore, логами, PID/lock-файлами, временными каталогами и всеми процессами (включая осиротевшие) можно одной командой по SSH:

```sh
curl -fsSL https://github.com/DaMistic727/psiphon-keenetic/releases/latest/download/uninstall.sh | sh
```

Скрипт попросит подтверждение (`yes`). Для неинтерактивного запуска добавьте `--yes`:

```sh
curl -fsSL https://github.com/DaMistic727/psiphon-keenetic/releases/latest/download/uninstall.sh | sh -s -- --yes
```

Флаг `--keep-config` сохраняет только `/opt/etc/psiphon/settings.conf` и каталог данных. То же удаление доступно из установленного CLI: `psiphon remove --yes` или `psiphon uninstall --yes`.

## Интеграция с awg-manager / sing-box / XKeen

Psiphon работает как обычный локальный SOCKS5-прокси без авторизации.

**Ссылка (URI) для импорта:**

```text
socks5://127.0.0.1:10810#Psiphon
```

**Блок `outbound` для JSON-конфига `sing-box`:**

```json
{
  "type": "socks",
  "tag": "psiphon",
  "server": "127.0.0.1",
  "server_port": 10810,
  "version": "5"
}
```

**Важно при настройке правил:**

- **Только TCP:** локальный SOCKS5 Psiphon не поддерживает UDP. Если на сайтах вроде YouTube/Google подвисает загрузка, добавьте правило `reject` для `udp` на порт `443` (QUIC) для трафика, идущего в этот outbound.
- **Без петель:** трафик самого роутера (`psiphon-tunnel-core`) должен уходить напрямую в WAN, а не перехватываться в `sing-box`.

## FAQ

**Только установил, но `curl` сразу возвращает `curl: (97) cannot complete SOCKS5 connection`**

Локальный порт открывается мгновенно, но самому туннелю нужно 30–90 секунд, чтобы пробиться через DPI. Дождитесь окончания стартового grace-периода и проверьте статус через `psiphon check`.

**Встроенный тест скорости `iperf3` обрывается («соединение прервано»)**

Выходные узлы Psiphon режут нестандартные порты (включая `5201`) и UDP. Измеряйте скорость по HTTPS (порт 443):

```sh
curl --socks5-hostname 127.0.0.1:10810 -o /dev/null -w "Speed: %{speed_download} B/s | Time: %{time_total}s\n" https://speed.cloudflare.com/__down?bytes=10000000
```

**Низкая скорость (~2 Мбит/с)**

Клиент попал на загруженный узел или волонтёрский `in-proxy`. Выполните `psiphon rotate` (и при необходимости выберите ближайший европейский регион, например `psiphon region DE`). На прямых серверах скорость достигает 50–100+ Мбит/с.

**Где лежат конфиги и логи?**

- Настройки сервиса: `/opt/etc/psiphon/settings.conf`
- Шаблон конфига Psiphon: `/opt/etc/psiphon/psiphon.config.in`
- Логи (в RAM, с авторотацией): `/tmp/psiphon/log/`

## Благодарности

Большая благодарность [Chara-Freedom/vps-psiphon](https://github.com/Chara-Freedom/vps-psiphon) — оригинальному проекту и его автору, чьи идеи и наработки легли в основу `psiphon-keenetic`.
