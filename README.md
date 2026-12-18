# psiphon-keenetic — Phase 2 (watchdog)

Нативная адаптация логики `Chara-Freedom/vps-psiphon` для Keenetic / Netcraze с Entware: без Docker и systemd, с запуском `psiphon-tunnel-core` из `/opt`, локальным SOCKS5 только на `127.0.0.1`, watchdog-проверками и автоматической ротацией при проблемном туннеле. Маршрутизация `ndm` не изменяется.

В Phase 1 реализованы:

- GitHub Actions workflow кросс-компиляции `psiphon-tunnel-core` под `aarch64`, `armv7`, `mipsel`, `mips` с QEMU-проверкой;
- `psiphon-run`: рендер конфига из шаблона и запуск клиента с `GOMEMLIMIT` / `GOGC=50`;
- `psiphon-supervisor`: перезапуск клиента с backoff и обработка ротации через `/tmp/psiphon/run/rotate.request` + `SIGUSR1`;
- `/opt/etc/init.d/S99psiphon` и минимальный CLI `/opt/bin/psiphon`.

В Phase 2 добавлены:

- `psiphon-watchdog`: one-shot проверка туннеля (WAN gate, listener, liveness через SOCKS, exit IP/страна, опциональные google/speed-проверки, ротация не более одного раза за вызов);
- `psiphon-watchdogd`: планировщик с daemon-lock, embargo после неудачной ротации, почасовым лимитом ротаций и режимом `--once` для cron;
- ротация логов `client.log`, `supervisor.log`, `watchdog.log` на месте (`.log.1` + truncate);
- расширенные CLI (`logs`, `check`, `watchdog`), init-скрипт (подкоманды watchdog, остановка демона раньше supervisor) и `status`.

Установщик, `update`/`uninstall`, TUN и пул туннелей в эту фазу не входят.

## Состав репозитория

| Файл в репозитории | Куда устанавливается |
|---|---|
| `.github/workflows/build-psiphon.yml` | GitHub Actions |
| `sbin/psiphon-run` | `/opt/sbin/psiphon-run` |
| `sbin/psiphon-supervisor` | `/opt/sbin/psiphon-supervisor` |
| `sbin/psiphon-watchdog` | `/opt/sbin/psiphon-watchdog` |
| `sbin/psiphon-watchdogd` | `/opt/sbin/psiphon-watchdogd` |
| `etc/init.d/S99psiphon` | `/opt/etc/init.d/S99psiphon` |
| `bin/psiphon` | `/opt/bin/psiphon` |
| `etc/psiphon/settings.conf` | `/opt/etc/psiphon/settings.conf` |
| `etc/psiphon/psiphon.config.in` | `/opt/etc/psiphon/psiphon.config.in` |
| бинарник из artifact workflow | `/opt/sbin/psiphon-tunnel-core` |
| `tests/` | локальные POSIX-тесты (не устанавливаются) |

Рабочие пути на роутере:

- итоговый конфиг клиента: `/opt/etc/psiphon/psiphon.config` (генерируется при каждом старте, `0600`);
- datastore Psiphon: `/opt/var/lib/psiphon/data`;
- PID, generation, запросы, lock-каталоги: `/tmp/psiphon/run` (`supervisor.pid`, `client.pid`, `generation`, `supervisor.state`, `rotate.request`, `watchdogd.pid`, `watchdog.lock/`, `watchdog.check.lock/`);
- состояние watchdog: `/tmp/psiphon/state/watchdog.state` (результат core-проверки) и `/tmp/psiphon/state/watchdogd.state` (планировщик/backoff/час);
- логи: `/tmp/psiphon/log/client.log`, `supervisor.log`, `watchdog.log` и их предыдущие хвосты `*.log.1`.

## GitHub Actions: сборка бинарников

Workflow `.github/workflows/build-psiphon.yml`:

- запускается вручную (`workflow_dispatch`, можно указать тег `psiphon-tunnel-core`) и по расписанию раз в неделю;
- берёт последний upstream release либо указанный тег;
- определяет версию Go из `upstream/go.mod` (`toolchain`, иначе `go`);
- собирает статические бинарники с `CGO_ENABLED=0`, `-tags netgo`, `-trimpath`, `-buildvcs=false`, `-s -w`;
- для ARM — `GOARM=7`, для MIPS — `GOMIPS=softfloat`;
- проверяет, что бинарник действительно statically linked, и запускает `-version` под соответствующим `qemu-*-static`;
- загружает артефакты `psiphon-tunnel-core-linux-<arch>` и `.sha256`.

| Архитектура роутера | Артефакт | Go target |
|---|---|---|
| `aarch64` | `psiphon-tunnel-core-linux-aarch64` | `GOARCH=arm64` |
| `armv7l` | `psiphon-tunnel-core-linux-armv7` | `GOARCH=arm`, `GOARM=7` |
| `mipsel` / `mipsle` | `psiphon-tunnel-core-linux-mipsel` | `GOARCH=mipsle`, `GOMIPS=softfloat` |
| `mips` | `psiphon-tunnel-core-linux-mips` | `GOARCH=mips`, `GOMIPS=softfloat` |

Распакованный бинарник кладётся в `/opt/sbin/psiphon-tunnel-core` с правами `0755`.

## Ручная установка для проверки

Пока нет установщика (фаза 3), файлы раскладываются вручную:

```sh
opkg update
opkg install ca-certificates curl
```

1. Скопировать `bin/psiphon`, `etc/init.d/S99psiphon`, `sbin/psiphon-run`, `sbin/psiphon-supervisor`, `sbin/psiphon-watchdog`, `sbin/psiphon-watchdogd` в соответствующие пути `/opt/...` и выставить `chmod 755`.
2. Положить `etc/psiphon/settings.conf` и `etc/psiphon/psiphon.config.in` в `/opt/etc/psiphon/` (`settings.conf` — `0600`).
3. Создать `/opt/var/lib/psiphon/data` (`chmod 700`) и положить бинарник из artifact в `/opt/sbin/psiphon-tunnel-core` (`chmod 755`).
4. Запустить `/opt/etc/init.d/S99psiphon start`, проверить `/opt/bin/psiphon status` и `/opt/bin/psiphon watchdog status`.

Клиент Psiphon сам обращается к HTTPS-спискам серверов. Watchdog использует установленный в Entware `curl` для WAN/tunnel-проверок; нужен пакет `ca-certificates` (и `curl`). `psiphon-run` экспортирует `SSL_CERT_FILE=/opt/etc/ssl/certs/ca-certificates.crt` и `SSL_CERT_DIR=/opt/etc/ssl/certs`, если они существуют.

## Настройки

`/opt/etc/psiphon/settings.conf` — простой `KEY=value`; файл разбирается как данные, команды из него не исполняются. Кавычки вокруг значения необязательны, комментарии — только целой строкой (`#` в начале строки); неизвестные ключи игнорируются.

| Ключ | По умолчанию | Значение |
|---|---|---|
| `EGRESS_REGION` | пусто | Желаемая страна выхода (две заглавные латинские буквы) или авто |
| `DEVICE_REGION` | пусто | Регион, сообщаемый клиентом (косметический) |
| `SOCKS_PORT` | `10810` | Порт локального SOCKS5 на `127.0.0.1` |
| `HTTP_ENABLED` | `0` | `1` включает локальный HTTP-прокси (тоже только loopback) |
| `HTTP_PORT` | `8080` | Порт HTTP-прокси, если включён |
| `SSH_CHANNEL_WINDOW` | `32` | Размер SSH-окна в блоках по 32 КиБ, допустимо 1–128 |
| `GOMEMLIMIT` | `64MiB` | Мягкий лимит памяти Go (`64MiB`, `128MiB`, `off` и т.п.); `GOGC=50` задаётся жёстко в `psiphon-run` |
| `WATCHDOG_ENABLED` | `1` | `1` — watchdog включён; `0` — выключен (`watchdog once`/`--once` выходит с кодом 1 без вызова core) |
| `WATCHDOG_MODE` | `daemon` | `daemon` — фоновый `psiphon-watchdogd`; `cron` — только `psiphon watchdog once` по расписанию, init не запускает демона |
| `WATCHDOG_PROFILE` | `lite` | `lite` — liveness + exit IP/страна; `google` — дополнительно проверка страны YouTube |
| `CHECK_INTERVAL_SEC` | `300` | Пауза после успешной проверки (OK) в режиме daemon |
| `RETRY_INTERVAL_SEC` | `60` | Пауза для `UPSTREAM_DOWN`/`LOCAL_ERROR`/`STARTING`, lock-busy и ошибки запроса ротации |
| `STARTUP_GRACE_SEC` | `90` | Grace по возрасту клиента (1–3600 с) и начальная пауза демона перед первой проверкой |
| `DENY_REGIONS` | `RU BY IR SY CU KP CN VE` | Коды стран exit IP (через пробел), требующие ротации; пустое значение — не использовать |
| `FAIL_THRESHOLD` | `2` | Сколько подряд медленных проверок скорости нужно для ротации (1–10) |
| `BULK_TEST_MB` | `0` | Размер теста скорости в МБ; `0` отключает тест (0–32) |
| `MIN_THROUGHPUT_KBPS` | `800` | Минимальная скорость в КБ/с (1–1000000) |
| `GOOGLE_CHECK_INTERVAL_SEC` | `3600` | Минимальный интервал проверок YouTube; `0` — каждый google-цикл (0–86400) |
| `ROTATE_TIMEOUT_SEC` | `20` | Ожидание нового generation/клиента после запроса ротации (1–300) |
| `TUNNEL_READY_TIMEOUT_SEC` | `45` | Ожидание liveness нового туннеля после ротации (1–300) |
| `POST_ROTATE_POLL_SEC` | `3` | Интервал опроса при ожидании нового туннеля (1–30) |
| `MAX_ROTATIONS_PER_HOUR` | `6` | Жёсткий лимит автоматических ротаций на фиксированный час (0–100); `0` — не ротировать автоматически |
| `LOG_MAX_KB` | `256` | Порог размера активного лога для ротации в КБ (1–1048576) |
| `LOG_KEEP_KB` | `128` | Сколько последних КБ сохранять в `.1`, не больше `LOG_MAX_KB` (1–`LOG_MAX_KB`) |

Адрес прослушивания не настраивается. В шаблоне нет `ListenInterface` — при таком конфиге сам `psiphon-tunnel-core` слушает `127.0.0.1`. `psiphon-run` отказывается запускаться, если поле `ListenInterface` появилось в итоговом конфиге.

Шаблон `psiphon.config.in` основан на рабочем конфиге из `psiphon-docker`/`vps-psiphon`: сохранены `NetworkID`, `PropagationChannelId`, `SponsorId`, `RemoteServerListURLs`, публичные ключи и остальные поля рабочей конфигурации. Изменены только пути, регион, порты и добавлены управляемые поля (`TunnelPoolSize: 1`, отключение HTTP-прокси по умолчанию, `SSHChannelWindowSize`, `DisableTactics`, `LimitTunnelProtocols`).

## CLI и init-скрипт

```text
psiphon start              # через S99psiphon
psiphon stop
psiphon status             # локальный статус, без сетевых проверок; 0 если supervisor запущен, иначе 1
psiphon rotate             # новый клиент с очищенным datastore
psiphon logs [n]           # последние n строк (1..1000, по умолчанию 50) client.log и watchdog.log
psiphon check [--rotate]   # ручная core-проверка в foreground; по умолчанию --no-rotate
psiphon watchdog [status|on|off|once]
```

`/opt/etc/init.d/S99psiphon` поддерживает `start|stop|restart|status|watchdog-start|watchdog-stop|watchdog-restart`.

Поведение:

- `S99psiphon start` запускает supervisor (идемпотентно, в том числе если он уже работает), затем — при `WATCHDOG_ENABLED=1` и `WATCHDOG_MODE=daemon` — `psiphon-watchdogd` в фоне с дописыванием stdout/stderr в `/tmp/psiphon/log/watchdog.log`. Init ждёт появления `watchdogd.pid` и проверяет PID и `/proc/<pid>/cmdline`; при ошибке запуска возвращает ненулевой код. В режиме `cron` или при `WATCHDOG_ENABLED=0` демон не запускается.
- `S99psiphon stop` сначала останавливает watchdogd (`SIGTERM`, ожидание до 15 с, затем `SIGKILL`, проверка PID по cmdline, удаление устаревших `watchdogd.pid` и `watchdog.lock` если демон мёртв), затем supervisor и клиента как в Phase 1. Это выполняется даже если supervisor уже остановлен. `watchdog-start`/`watchdog-stop`/`watchdog-restart` управляют только watchdogd; `status` показывает и состояние watchdogd.
- `psiphon status` не выполняет сетевых вызовов. Помимо состояния supervisor/клиента, региона, пути SOCKS/HTTP, памяти, generation и LISTEN-проверки по `NET_TCP_FILE` (`PSIPHON_NET_TCP_FILE`, по умолчанию `/proc/net/tcp`), он печатает: watchdog enabled/mode/profile и состояние демона; `watchdog.state` (`state`, `last_result`, `last_reason`, `last_check`, `last_success`, `last_exit_ip`, `last_country`, `generation`, `slow_fail_count`, `rotation_performed`, `rotation_suppressed`, `last_rotation_at`); `watchdogd.state` (`next_run`, остаток embargo `backoff_remaining`, `backoff_stage`, `hour_rotations`); размеры логов в байтах, включая существующие `.1`. Код возврата `0`, если supervisor запущен, и `1`, если остановлен.
- `psiphon logs [n]` не обращается к сети: печатает заголовки и `tail -n n` для `client.log` и `watchdog.log`; при отсутствии файла выводит сообщение.
- `psiphon check [--rotate]` запускает `/opt/sbin/psiphon-watchdog` в foreground и возвращает его код выхода; без `--rotate` передаётся `--no-rotate` (ротация подавляется, `rotation_suppressed=1`), с `--rotate` — без флага. Ручная проверка разрешена и при выключенном watchdog.
- `psiphon watchdog status` печатает состояние подсистемы watchdog без сети.
- `psiphon watchdog on` записывает `WATCHDOG_ENABLED=1` в `settings.conf` атомарно (временный файл в том же каталоге + `mv`, режим `0600`, комментарии и остальные строки сохраняются, файл не source-ится) и вызывает init `watchdog-start`; в режиме `cron` печатает примечание о запуске `psiphon watchdog once` из cron.
- `psiphon watchdog off` записывает `WATCHDOG_ENABLED=0` тем же безопасным способом и вызывает init `watchdog-stop`.
- `psiphon watchdog once` при `WATCHDOG_ENABLED != 1` объясняет причину и выходит с кодом 1 без вызова core; иначе запускает `psiphon-watchdogd --once` и возвращает его код выхода.
- `psiphon rotate` создаёт `/tmp/psiphon/run/rotate.request` и посылает supervisor `SIGUSR1`. Supervisor останавливает клиента, удаляет **только** `/opt/var/lib/psiphon/data`, увеличивает generation и запускает нового клиента. CLI ждёт до 20 секунд подтверждения нового поколения и PID клиента; готовность туннеля к трафику наступает позже и видна в логах.
- PID перед сигналом проверяется по `/proc/<pid>/cmdline`, чтобы не задеть переиспользованный PID.

### Коды выхода `psiphon-watchdog` (и `--once`/`watchdog once`)

| Код | Значение |
|---|---|
| `0` | OK: туннель здоров (возможна успешная ротация с немедленной перепроверкой) |
| `1` | BAD / BACKOFF: требуется ротация и она не удалась, либо ротация подавлена (`--no-rotate`) |
| `2` | UPSTREAM_DOWN: не проходят прямые WAN-пробы (сеть/провайдер) |
| `3` | LOCAL_ERROR: локальная ошибка (TLS/сертификаты/часы/запуск curl, listener не loopback и т.п.) |
| `4` | STARTING / GRACE / inconclusive / generation changed / нет supervisor или клиента / неразбираемый trace |
| `75` | Занят `watchdog.check.lock`: другой экземпляр core-проверки уже выполняется; `watchdog.state` не изменяется |

## Как устроен watchdogd и планировщик

- Долгоживущий режим (`psiphon-watchdogd` без аргументов) берёт daemon-lifetime lock атомарным `mkdir /tmp/psiphon/run/watchdog.lock`, пишет свой PID в `watchdog.lock/pid` и в `/tmp/psiphon/run/watchdogd.pid`. Если lock уже есть: живой PID с совпадающим cmdline `.../sbin/psiphon-watchdogd` — печатает `already running` и выходит `0`; иначе lock считается устаревшим, удаляется и попытка повторяется. `SIGHUP` игнорируется; `SIGINT`/`SIGTERM` устанавливают флаг остановки, будят ожидание, пересылают `SIGTERM` запущенному core-процессу и дожидаются его завершения. При выходе удаляются только собственные pid-файл и lock.
- Все длительные ожидания — `sleep N & wait $!`; core-проверка запускается в фоне и ожидается через `wait`, поэтому сигналы обрабатываются сразу. После взятия lock и записи PID демон делает начальную прерываемую паузу `STARTUP_GRACE_SEC` (в `watchdogd.state` сразу записывается `next_run`), затем в цикле перечитывает настройки на каждой итерации.
- `psiphon-watchdogd --once` не берёт daemon-lock, не спит начальный grace и выполняет ровно одну итерацию планировщика, обновляя `watchdogd.state`, и выходит с кодом core. При `WATCHDOG_ENABLED=0` печатает `disabled` и выходит с кодом `1`, не вызывая core.
- Политика ротации живёт в демоне: ротация разрешена, только если `now >= backoff_until` **и** `hour_rotations < MAX_ROTATIONS_PER_HOUR` в текущем фиксированном часовом интервале (`hour_start = now - now % 3600`). Когда ротация запрещена, core вызывается с `--no-rotate`. Сам демон ничего не ротирует.
- `watchdogd.state` (атомарная запись temp+mv): `backoff_stage` (0..5), `backoff_until`, `hour_start`, `hour_rotations`, `next_run`, `last_delay_sec`, `last_core_exit`, `last_rotation_performed`, `updated`. Отсутствующие поля читаются как `0`.
- Итоги итерации:
  - `OK`: `backoff_stage=0`, `backoff_until=0`, задержка `CHECK_INTERVAL_SEC`.
  - `BACKOFF` после выполненной ротации (`rotation_performed=1`): стадия увеличивается до 5, задержки `60 → 120 → 300 → 600 → 900` секунд, устанавливается embargo `backoff_until = now + delay`. Ротация учитывается в `hour_rotations` при любом финальном состоянии (успешная и неудачная попытка).
  - `BACKOFF` без ротации (подавлена `--no-rotate`): стадия и счётчик часа не меняются; если embargo ещё активно — ожидание остатка `backoff_until`, если упёрлись в почасовой лимит — до конца часа; если политика разрешала ротацию, но запрос ротации не удался (`rotation_suppressed=1`) — `RETRY_INTERVAL_SEC` без embargo.
  - `UPSTREAM_DOWN` / `LOCAL_ERROR` / `STARTING`: задержка `RETRY_INTERVAL_SEC`, стадия и embargo не меняются (ротация, если была, уже учтена в счётчике часа).
  - Код core `75` или неожиданный код (сигнал/убит): состояние `watchdog.state` не читается и не пост-обрабатывается, счётчики/стадия/embargo остаются прежними, задержка `RETRY_INTERVAL_SEC`.
  - В конце итерации обновляются `next_run = now + delay`, `last_delay_sec`, `last_core_exit`, `last_rotation_performed`, `updated`.

### Режим cron

Если фоновый демон не нужен, задайте в `settings.conf`:

```ini
WATCHDOG_ENABLED=1
WATCHDOG_MODE=cron
```

и добавьте запуск `psiphon watchdog once` в cron (пример — раз в 5 минут; частоту выбирайте под свой сценарий):

```text
*/5 * * * * /opt/bin/psiphon watchdog once >> /tmp/psiphon/log/watchdog.log 2>&1
```

В режиме `cron` init-скрипт не запускает `watchdogd`; каждая cron-итерация вызывает `psiphon-watchdogd --once` (одна проверка, обновление `watchdogd.state`, код выхода core). `psiphon watchdog on` в этом режиме выведет примечание; `psiphon watchdog off` останавливает демон (если был запущен) и выключает watchdog.

## Логи и их ротация

- `/tmp/psiphon/log/supervisor.log` — старт/остановка supervisor, ротации, падения клиента, backoff;
- `/tmp/psiphon/log/client.log` — вывод `psiphon-run` и `psiphon-tunnel-core`;
- `/tmp/psiphon/log/watchdog.log` — вывод `psiphon-watchdog`, `psiphon-watchdogd` и core-проверок.

Перед началом и в конце core-проверки активные логи проверяются на размер: если файл больше `LOG_MAX_KB * 1024` байт, последние `LOG_KEEP_KB * 1024` байт копируются в `*.log.1` (перезапись), а активный файл обнуляется на месте (`: > файл`), без `mv`/chmod. Открытые дескрипторы и inode сохраняются, писатели продолжают дописывать (`>>`). `psiphon logs [n]` показывает хвосты `client.log` и `watchdog.log`; `psiphon status` — размеры логов в байтах, включая существующие `.1`.

## Как устроен supervisor

- Запускается в фоне из `S99psiphon`; PID — `/tmp/psiphon/run/supervisor.pid`.
- После падения клиента перезапускает его с backoff `5 → 10 → 20 → 40 → 60 → 300` секунд. Backoff сбрасывается, если клиент проработал не менее 60 секунд.
- Ротация и остановка обрабатываются как через файл-запрос, так и через сигнал-«будильник» (`SIGUSR1` для ротации, `SIGTERM` для остановки). Сигнал не является единственным источником истины: файл запроса проверяется на границах цикла.
- Все длительные ожидания в supervisor реализованы как `sleep N & wait $!`. Это важно для BusyBox `ash`: сигнал прерывает `wait`, обработчик срабатывает сразу, а фоновый `sleep` убивается обработчиком. Длинный foreground `sleep` не используется.
- Ожидание завершения клиента при `stop`/`rotate` — до 10 секунд после `SIGTERM`, затем `SIGKILL`.
- Generation хранится в `/tmp/psiphon/run/generation`, переживает перезапуск supervisor в пределах загрузки и сбрасывается только при очистке `/tmp`.
- При остановке supervisor удаляет свои PID-файлы и запрос ротации; состояние `stopped` остаётся в `/tmp/psiphon/run/supervisor.state`.

## Проверка скриптов и тестовый режим

Скрипты написаны на POSIX `sh` без bash-измов и проверяются `shellcheck -s sh` и `dash -n`. Для функциональных тестов без установки в `/opt` используется переменная `PSIPHON_ROOT`: если она задана, все пути считаются от этого корня (`$PSIPHON_ROOT/opt/...`, `$PSIPHON_ROOT/tmp/psiphon/...`). В production-режиме переменная не задаётся, и пути соответствуют указанным выше. Тесты в `tests/` используют изолированный временный `PSIPHON_ROOT`, fake-клиент, mock `curl` и hook `PSIPHON_NET_TCP_FILE`; реальные `/opt` и `/tmp/psiphon` не затрагиваются.

## Ограничения текущей фазы

- Нет установщика, `update`, `uninstall`, версионированных каталогов и отката (фаза 3).
- Нет TUN/packet path, пула туннелей, нескольких инстансов, `curl-impersonate` и проверок Gemini/YouTube captcha (в профиле `google` выполняется только проверка страны YouTube по `"GL"`; `lite` — liveness/exit trace и опциональный тест скорости).
- SOCKS5 Psiphon работает только с TCP (без UDP); сервер может закрывать простаивающее соединение примерно через 30 секунд. Это ограничение самого SOCKS-пути, а не скриптов.
- Трафик самого Psiphon должен выходить в WAN напрямую. Если прозрачное проксирование Keenetic/XKeen перехватывает трафик роутера, трафик Psiphon нужно исключить из перехвата — скрипты не меняют iptables и маршруты.
