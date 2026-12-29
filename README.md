# psiphon-keenetic

Нативная интеграция `psiphon-tunnel-core` для роутеров Keenetic (Entware). Поднимает локальный SOCKS5-прокси (`127.0.0.1:10810`) без вмешательства в системную маршрутизацию, `iptables` и NDM.

Предназначен для использования в качестве outbound-прокси в **awg-manager**, **XKeen** и любых сборках `sing-box` / `xray`.

## Особенности

- **Без Docker и лишних зависимостей:** статический Go-бинарник, `init.d`-скрипт и встроенный supervisor.
- **Низкое потребление памяти:** лимиты `GOMEMLIMIT=64MiB` и `GOGC=50` из коробки.
- **Автономный Watchdog 2.0:** проверяет доступность туннеля, различает ошибки WAN/DNS/TLS/SOCKS5/endpoint, поддерживает опциональные service-aware проверки (`YouTube`, `Gemini`, `Google AI Studio`, `Custom`), пул стран (`REGION_POOL`), post-rotation валидацию, Turbo Mode и адаптивные интервалы; все тяжёлые проверки выключены по умолчанию (`WATCHDOG_PROFILE=lite`).
- **Надёжные обновления и откат:** одна предыдущая рабочая версия сохраняется, активация транзакционная, незавершённые операции восстанавливаются, остановленный сервис остаётся остановленным, доступна команда `psiphon rollback`.
- **Логи с ограничением размера даже без watchdog:** supervisor ротирует `client.log`/`supervisor.log` по `LOG_MAX_KB`/`LOG_KEEP_KB`.
- **Понятное состояние сервиса:** процесс supervisor, процесс клиента и готовность туннеля различаются; `psiphon status --json` отдаёт стабильный JSON для автоматизации.
- **Обход DPI из коробки + экспериментальный профиль:** по умолчанию включены тактики Psiphon (`DisableTactics: false`) и полный набор протоколов; опционально доступен `DPI_PROTECTION=experimental` с нативной фрагментацией/TLS padding/OSSH padding самого Psiphon Tunnel Core (см. [docs/dpi-protection.md](docs/dpi-protection.md)).
- **Проверяемые security-обновления зависимостей:** upstream `psiphon-tunnel-core` закреплён на `v2.0.44`, а минимальный downstream-патч зависимостей/Go toolchain воспроизводимо применяется в CI (`patches/UPSTREAM_PATCH.md`), проверяется `govulncheck` и попадает в manifest/provenance артефактов.

## Требования и архитектуры

- KeeneticOS/NetcrazeOS с установленным **Entware** (`/opt`), штатным
  `/bin/sh`/BusyBox `ash`, `curl` и `ca-certificates`, а также `opkg` для
  установки предварительных пакетов (и `sha256sum` в BusyBox/Entware либо
  `openssl`).
- Свободное место в `/opt`: от 50 МБ, в `/tmp` (tmpfs): от 20 МБ.
- **Не требуются:** GNU coreutils, GNU `od`/`find`/`xargs`, полноценный
  netcat, `timeout`, `jq`, `flock`, `pgrep`, `pidof`, `ss`/`netstat`,
  systemd или GUI. Проверка готовности SOCKS5 выполняется встроенным в
  основной архив Go-бинарником `sbin/psiphon-probe` (RFC 1928 method
  negotiation с жёстким deadline; без WAN и без `nc`/`timeout`/`od`/`dd`).
- **Поддерживаемые архитектуры:**
  - `aarch64` — эмуляция/QEMU и CI; физическая проверка Netcraze NC-1812
    выполняется отдельно (см. `docs/hardware-field-test-nc1812.md`).
  - `armv7`, `mipsel`, `mips` — собраны и проверены в QEMU (*experimental*,
    приветствуется обратная связь на роутерах со 128 МБ ОЗУ).
- Полный минимальный контракт окружения и матрица совместимости:
  [docs/compatibility.md](docs/compatibility.md).

## Установка

Перед запуском загрузите `install.sh` полностью во временный каталог и проверьте его контрольную сумму SHA-256 по независимо полученному значению из релиза (`SHA256SUMS` на странице [релизов](https://github.com/DaMistic727/psiphon-keenetic/releases/tag/v0.4.3)):

```sh
(
    set -eu
    umask 077
    ver=0.4.3
    base="https://github.com/DaMistic727/psiphon-keenetic/releases/download/v${ver}"
    : "${INSTALL_SHA256:?set INSTALL_SHA256 from an independently verified SHA256SUMS first}"
    dir=$(mktemp -d /tmp/psiphon-bootstrap.XXXXXX)
    trap 'rm -rf "$dir"' 0
    trap 'exit 1' HUP INT TERM
    curl -q --proto '=https' --proto-redir '=https' -fsSL \
        --connect-timeout 15 --max-time 120 -o "$dir/install.sh" -- "$base/install.sh"
    got=$(sha256sum "$dir/install.sh")
    [ "${got%% *}" = "$INSTALL_SHA256" ] || { echo "SHA-256 mismatch for install.sh" >&2; exit 1; }
    sh "$dir/install.sh" --version "$ver"
)
```

*Не запускайте `install.sh` через конвейер `curl ... | sh`: при обрыве загрузки shell может успеть выполнить неполный скрипт до его проверки.*

Пошаговый мастер спросит регион выхода (`auto` или код страны, например `DE`, `NL`), порт SOCKS5 (по умолчанию `10810`), опциональный HTTP-прокси и включение watchdog.

Поддерживаются опциональные флаги неинтерактивной установки:

```sh
sh install.sh --region DE,NL,FR --profile ai --turbo --protocol-policy dpi-auto
```

- `--region CC|auto|CC1,CC2,...` — одна страна (`EGRESS_REGION`), `auto`, либо список из 2+ стран для `REGION_POOL`;
- `--profile lite|generic|google|youtube|gemini|aistudio|ai|custom` — профиль watchdog (по умолчанию `lite`);
- `--turbo` — включает `TURBO_MODE=1` и `BULK_TEST_MB=1` (быстрая ротация с 1-го подтверждённого медленного замера);
- `--seek-gl-ru` — включает поиск YouTube `GL=RU` (`SEEK_GL_RU=1`, убирает `RU` из `DENY_REGIONS`);
- `--protocol-policy dpi-auto|no-inproxy|direct-tcp` — политика протоколов Psiphon (по умолчанию `dpi-auto`);
- `--dpi-protection default|experimental` — режим DPI-защиты (по умолчанию `default`; экспериментальный профиль включается осознанно, см. [docs/dpi-protection.md](docs/dpi-protection.md)).

После первого запуска подождите **30–90 секунд** для холодного старта через DPI, затем проверьте туннель:

```sh
psiphon check
```

## Основные команды

```sh
psiphon menu                # интерактивное меню TUI (или psiphon без аргументов в TTY)
psiphon status              # состояние сервиса, туннеля, памяти, watchdog
psiphon status --json       # то же в стабильном JSON (schema_version=1)
psiphon status --kv         # построчный key=value для TUI (docs/status-kv.md)
psiphon status --strict     # exit 0 только при подтверждённом CONNECTED
psiphon check               # ручная проверка туннеля (без ротации)
psiphon check --rotate      # проверка с разрешённой ротацией при отказе
psiphon check --service all # проверка сервисов (generic|youtube|gemini|aistudio|custom|all)
psiphon wait --timeout 120  # ждать подтверждённого CONNECTED (по умолчанию 120s)
psiphon version             # версия проекта, upstream Core, Go, архитектура
psiphon region DE           # сменить регион выхода (или 'auto')
psiphon pool "DE NL FR"     # задать пул стран выхода (show / список / clear)
psiphon instance list       # управление изолированными экземплярами (create/delete/status)
psiphon -i <name> status    # выполнить любую команду для конкретного экземпляра
psiphon probe status        # статус/диагностика опционального psiphon-probe (uTLS)
psiphon ndm status          # статус/настройка Keenetic NDM Proxy (experimental)
psiphon rotate              # перезапуск клиента с очисткой datastore (см. ниже)
psiphon restart             # перезапустить сервис (также start / stop)
psiphon logs 50             # последние 50 строк логов клиента и watchdog
psiphon watchdog on|off     # включить/выключить фоновый watchdog
psiphon watchdog once       # один цикл watchdog (для cron)
psiphon doctor              # диагностика окружения, памяти, конфига, процессов
psiphon speedtest --size 5 --parallel 2  # HTTPS-тест через SOCKS5 (1..4 потока)
psiphon report --output /tmp/report.txt  # локальный отчёт с маскированием
psiphon regions             # подтверждённые регионы Psiphon Core (свежесть/generation)
psiphon config schema       # параметры, диапазоны, значения по умолчанию
psiphon config set KEY VAL  # валидированное атомарное изменение настройки
psiphon autostart status    # автозапуск через Entware rc.unslung (on|off)
psiphon export socks5       # socks5|http|sing-box|xray|xray-legacy
psiphon update --check      # проверить наличие обновления без установки
psiphon update              # обновиться до последнего релиза
psiphon rollback            # вернуться к предыдущей рабочей версии
psiphon remove              # полностью удалить сервис и все его следы (алиас uninstall)
psiphon uninstall           # то же самое; --keep-config сохранит настройки и data профиля default и всех именованных/архивных профилей
```

*Если команда `psiphon` не найдена, используйте полный путь `/opt/bin/psiphon` или добавьте `/opt/bin` в `PATH`.*

### TUI

`psiphon menu` (или `psiphon` без аргументов в интерактивном терминале) открывает
минималистичное меню: `Connection`, `Settings`, `Diagnostics`, `Update`,
`Uninstall`. Переменные окружения: `PSIPHON_TUI_ALTSCREEN=0` отключает
alternate screen, `PSIPHON_PLAIN=1` — управляющие последовательности,
`NO_COLOR=1` — цвета (рамки остаются), `PSIPHON_ASCII=1` — ASCII-глифы,
`PSIPHON_LANG=ru` — русский язык. Машинный формат `status --kv` описан в
`docs/status-kv.md`. TUI не выполняет сетевых запросов при навигации: только
явные действия (check, speedtest, update --check/update, region/rotate) и
существующий watchdog обращаются к сети.

### Состояния сервиса и туннеля

`psiphon status` различает состояние процесса и готовность туннеля:

- `STOPPED` — supervisor не запущен;
- `CONNECTING` — сервис запущен, но подтверждённой проверки текущего поколения ещё нет (стартовый grace-период);
- `CONNECTED` — клиент жив и есть свежая успешная проверка туннеля для текущего `generation`;
- `RECONNECTING` / `BACKOFF` — перезапуск клиента или ожидание backoff;
- `UPSTREAM_DOWN` — недоступен WAN/DNS;
- `LOCAL_ERROR` — локальная ошибка (TLS, права, loopback-порт и т.п.);
- `UNKNOWN` — процесс запущен, но актуального подтверждения туннеля нет.

Устаревшие или относящиеся к старому `generation` exit IP/страна не показываются как текущие: в текстовом выводе они помечаются `unverified`, а в JSON поля `exit_ip`/`country` равны `null`. Коды возврата `status` сохранены: `0` — supervisor запущен, `1` — остановлен (даже если состояние `UNKNOWN`). Для строгой проверки используйте `psiphon status --strict` или `psiphon wait`.

JSON (`psiphon status --json`, schema v1) содержит поля `state`, `strict_ok`, `service`, `client`, `tunnel`, `listener`, `watchdog`, `region`, `services`, `protocol`, `version`, `memory`, `logs`, `last_error`, `next_command`. JSON печатается без посторонних сообщений; диагностические ошибки идут в stderr.

### Watchdog 2.0, пул регионов и профили сервисов

По умолчанию активен облегчённый профиль `WATCHDOG_PROFILE=lite` (алиас `generic`): все ресурсоёмкие проверки выключены, расход RAM и трафика минимален (< 5 КБ/проверка). Дополнительные возможности включаются опционально через `psiphon config set` или TUI (`Settings → Watchdog` / `Settings → Proxy`):

- **Пул стран (`REGION_POOL`):** `psiphon pool "DE NL FR"` хранит runtime-состояние ротации (`active_region`, `last_good_region`, счётчик исчерпания) исключительно в tmpfs (`/tmp/psiphon/state/region.state`), не изнашивая USB/flash-накопитель. При наличии свежих `NoticeAvailableEgressRegions` приоритет отдаётся подтверждённым странам; при исчерпании пула watchdog переходит в `BACKOFF` (либо однократно пробует `auto` при `REGION_POOL_FALLBACK_AUTO=1`).
- **Service-aware проверки (чистый POSIX `sh` + Entware `curl`, без `curl-impersonate`):** `WATCHDOG_PROFILE=youtube|gemini|aistudio|ai|custom` или независимые флаги `CHECK_YOUTUBE`, `CHECK_GEMINI`, `CHECK_AISTUDIO`, `CHECK_CUSTOM` с отдельными интервалами кэширования в пределах `generation`. Внешние 5xx/таймауты одного ресурса классифицируются как `inconclusive` и не вызывают ложных ротаций.
- **Post-rotation валидация, Turbo Mode и адаптивные интервалы:** `MAX_IMMEDIATE_ROTATIONS` (`1..5`, по умолчанию `1`) ограничивает цепочку быстрых ротаций с жёстким учётом `MAX_ROTATIONS_PER_HOUR` и повторной проверкой WAN; `TURBO_MODE=1` (требует `BULK_TEST_MB >= 1`) ротирует с 1-го подтверждённого медленного замера; `MIN_THROUGHPUT_KBPS=0` отключает проверку порога скорости; `STABLE_CHECK_INTERVAL_SEC` увеличивает интервал проверок после ≥ 6 последовательных `OK` в одном `generation`, а при длительном `UPSTREAM_DOWN` интервал плавно растёт `RETRY → min(2×RETRY, CHECK) → CHECK`.
- **Политика протоколов (`PROTOCOL_POLICY`):** `dpi-auto` (по умолчанию, DPI-устойчивый режим с тактиками), `no-inproxy` (исключает волонтёрские `INPROXY-*`) или `direct-tcp` (только прямые TCP-протоколы).
- **Экспериментальная DPI-защита (`DPI_PROTECTION`):** `default` (по умолчанию, штатное поведение Psiphon) или `experimental` (опциональный профиль нативной фрагментации начального участка соединения, TLS ClientHello fragmentation, TLS/Meek padding и OSSH padding). Не добавляет демонов/зависимостей и не требует WARP/Zapret; подробности, параметры и ограничения — в [docs/dpi-protection.md](docs/dpi-protection.md).

> Примечание: функции Watchdog 2.0 (`v0.3.0`), Advanced Networking (`v0.4.0`, включая `experimental` NDM Proxy), стабилизационные исправления аудита (`v0.4.1`), исправление BusyBox-совместимости обновлений/экспериментальная DPI-защита (`v0.4.2`) и системный аудит совместимости/переход readiness на Go-helper (`v0.4.3`) прошли автоматизированную и эмулируемую проверку (`dash`, Alpine BusyBox `ash`, minimal BusyBox `tar`/`od`, Go `-race`, `govulncheck`, QEMU user-mode для `aarch64`/`armv7`/`mipsel`/`mips`); полевое тестирование на реальном роутере Keenetic/Netcraze планируется отдельным этапом (см. [docs/hardware-field-test-nc1812.md](docs/hardware-field-test-nc1812.md) и [docs/dpi-protection.md](docs/dpi-protection.md)).

### Экспериментальная DPI-защита (`DPI_PROTECTION`)

Опциональный режим усиления устойчивости к DPI **средствами самого
`psiphon-tunnel-core`** (без WARP/Zapret/tpws/nfqws и без новых демонов):

```sh
psiphon config set DPI_PROTECTION experimental   # effect=restart-service
psiphon restart
psiphon status                                   # строка dpi: ...
psiphon status --json                            # protocol.transport/establish_sec/...
psiphon config set DPI_PROTECTION default        # вернуть штатный режим
psiphon restart
```

Или в TUI: `Settings → Proxy settings → DPI protection`. Значение сохраняется
в `settings.conf` и переживает обновления; в старых конфигурациях без ключа
используется `default`. Требуется перезапуск сервиса, если
`protocol.dpi_restart_required=1`.

Экспериментальный профиль централизован в `sbin/psiphon-run` и использует
только документированные параметры ядра v2.0.44: фрагментацию первых
1–2 КиБ соединения (`Fragmentor*`), фрагментацию TLS ClientHello по SNI
(`TLSFragmentClientHello*`), TLS padding для TLS-OSSH (`TLSTunnel*`) и Meek
(`Meek*`), OSSH padding (`ObfuscatedSSH*`) и локальные диагностические notices
без сетевых параметров (`EmitDiagnosticNotices`). Серверные Tactics остаются
включены и могут переопределять часть параметров; `PROTOCOL_POLICY` и
`DISABLE_TACTICS` работают как раньше. Подробное описание семантики,
значений, ограничений и процедуры проверки — в
[docs/dpi-protection.md](docs/dpi-protection.md).

> Улучшенная фрагментация **не гарантирует** обход ТСПУ/DPI и не помогает при
> блокировке по IP-адресу; эффективность нужно проверять на конкретной сети.
> Новый режим — экспериментальный, сам релиз `v0.4.3` является стабильным.

### Обновление, rollback и транзакции

- `psiphon update` / `install.sh --update` сохраняет настройки и datastore, оставляет **одну предыдущую рабочую версию** и удаляет более старые.
- Активация выполняется транзакционно (`.transaction`): при ошибке запуска/проверки выполняется автоматический откат на старую версию.
- Если сервис был остановлен до обновления, после успешного или неудачного обновления он остаётся остановленным (новая версия проверяется кратковременным запуском и затем останавливается).
- `psiphon rollback` переключает указатель и симлинки на предыдущую версию, сохраняя состояние сервиса; без предыдущей версии команда возвращает ошибку.
- Прерванное обновление/SIGKILL восстанавливается при следующем запуске `install.sh`, `psiphon start`/`update`/`rollback` или standalone init-скрипта. Для повторной установки с явными флагами конфигурации прежний `settings.conf` заранее сохраняется в защищённый snapshot и восстанавливается при откате/после SIGKILL; ошибка восстановления backup/snapshot не маскируется под успешный recovery.
- `psiphon update --check` только проверяет доступную версию и не скачивает установщик.
- **Переход с `v0.4.0`/`v0.4.1`/`v0.4.2` и системное исправление v0.4.3:**
  в v0.4.1 использовались GNU-опции `od` (`-A/-t/-j/-N`), а в v0.4.2
  проверка SOCKS5 всё ещё зависела от `nc -w` и `timeout`, которых нет в
  штатном BusyBox Keenetic 1.38 (`nc` принимает только `IPADDR PORT`,
  `timeout` отсутствует). Из-за ложного отрицательного результата активация и
  rollback завершались ошибкой `service did not become viable`, оставляя
  транзакцию `activating`. В v0.4.3 handshake перенесён в единый Go-helper
  `cmd/psiphon-probe` (`--mode socks5`, capability `ops=socks5-check-v1`);
  helper входит в основной архив, проверяется по SHA-256 из manifest,
  копируется в staging для активации/rollback и не требует `nc`/`timeout`/
  `od`/`dd`. Отсутствующий/несовместимый/повреждённый helper завершает
  проверку ошибкой (никогда не считается успешным health check). Диагностика
  readiness содержит `stage`, `detail`, PID/state/identity/generation,
  порт/inode и helper. Подробная процедура обновления, bootstrap для
  зависшей транзакции `0.4.0 → 0.4.2` и восстановления повреждённых
  транзакций: [docs/upgrading-and-recovery.md](docs/upgrading-and-recovery.md).

### Ротация сервера (ограничение)

Команда `psiphon rotate` и автоматическая ротация watchdog **полностью очищают каталог datastore `/opt/var/lib/psiphon/data` (или `/opt/var/lib/psiphon/instances/<name>/data` для именованного экземпляра) и перезапускают клиент**. Это надёжный recovery-способ при залипшем сервере, но:

- частичная ротация конкретной записи сервера в datastore **не поддерживается** (NO-GO в v0.1.3): в upstream `psiphon-tunnel-core` v2.0.44 нет поддерживаемого API/сигнала для безопасной смены сервера без перезапуска, а внутренний формат datastore не является стабильным контрактом;
- `rotate` **не гарантирует** смену exit IP: новый клиент может выбрать тот же регион/узел. Проверяйте результат через `psiphon check` или `psiphon status --json`;
- для смены страны используйте `psiphon region CC` (тоже перезапускает клиент с новой конфигурацией).

### Логи и ротация без watchdog

Логи лежат в tmpfs: `/tmp/psiphon/log/`. Размер ограничивается настройками `LOG_MAX_KB` (по умолчанию 256) и `LOG_KEEP_KB` (по умолчанию 128). Supervisor ротирует логи примерно раз в 5 секунд даже при `WATCHDOG_ENABLED=0` (in-place truncate, без нового демона; открытые O_APPEND-дескрипторы клиента продолжают работать). При заполненном tmpfs или невозможности записать `.1` активный лог всё равно обрезается, чтобы освободить место. `psiphon doctor` проверяет свободное место в tmpfs и RAM.

## Полное удаление

Если сервис установлен, используйте встроенный CLI: `psiphon remove --yes` (или `psiphon uninstall --yes`). Для автономного удаления без установленного CLI скачайте `uninstall.sh` во временный каталог и проверьте его SHA-256 по независимо полученному значению `UNINSTALL_SHA256` перед запуском:

```sh
(
    set -eu
    umask 077
    ver=0.4.3
    base="https://github.com/DaMistic727/psiphon-keenetic/releases/download/v${ver}"
    : "${UNINSTALL_SHA256:?set UNINSTALL_SHA256 from an independently verified SHA256SUMS first}"
    dir=$(mktemp -d /tmp/psiphon-uninstall.XXXXXX)
    trap 'rm -rf "$dir"' 0
    trap 'exit 1' HUP INT TERM
    curl -q --proto '=https' --proto-redir '=https' -fsSL \
        --connect-timeout 15 --max-time 120 -o "$dir/uninstall.sh" -- "$base/uninstall.sh"
    got=$(sha256sum "$dir/uninstall.sh")
    [ "${got%% *}" = "$UNINSTALL_SHA256" ] || { echo "SHA-256 mismatch for uninstall.sh" >&2; exit 1; }
    sh "$dir/uninstall.sh"          # или: sh "$dir/uninstall.sh" --yes
)
```

Скрипт попросит подтверждение (`yes`), если не передан флаг `--yes`.

Флаг `--keep-config` сохраняет `settings.conf` и каталоги данных `data/` для профиля `default` и всех именованных/архивных профилей (удаляя бинарники, симлинки, runtime и сгенерированные `psiphon.config`). То же удаление доступно из установленного CLI: `psiphon remove --yes` или `psiphon uninstall --yes`. Удаление не затрагивает посторонние процессы, даже если в их аргументах встречается путь к файлам проекта.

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

**Блок `outbound` для актуального `Xray-core` (`psiphon export xray`):**

```json
{
  "tag": "psiphon-socks",
  "protocol": "socks",
  "settings": {
    "address": "127.0.0.1",
    "port": 10810
  }
}
```

Для старых сборок V2Ray / Xray, ожидающих массив `settings.servers`, доступен `psiphon export xray-legacy`.

**Важно при настройке правил:**

- **Только TCP:** локальный SOCKS5 Psiphon не поддерживает UDP. Если на сайтах вроде YouTube/Google подвисает загрузка, добавьте правило `reject` для `udp` на порт `443` (QUIC) для трафика, идущего в этот outbound.
- **Без петель:** трафик самого роутера (`psiphon-tunnel-core`) должен уходить напрямую в WAN, а не перехватываться в `sing-box`.

## Продвинутые сетевые возможности (v0.4.0)

### Multi-instance (несколько независимых экземпляров)

```sh
psiphon instance create ai --socks-port 10820 --region "DE,NL" --profile ai --gomemlimit 48MiB
psiphon -i ai start
psiphon instance list
psiphon -i ai status --json
psiphon instance delete ai --yes
```

Обычные команды без `-i` продолжают работать с экземпляром `default` с полной обратной совместимостью путей. Обновления (`update`) и откат (`rollback`) транзакционно останавливают и восстанавливают все активные экземпляры.

### Tunnel Pool (`TUNNEL_POOL_SIZE`)

```sh
psiphon config set TUNNEL_POOL_SIZE 3 --apply
psiphon config set GOMEMLIMIT 96MiB --apply
```

По умолчанию используется `TUNNEL_POOL_SIZE=1`. Значения `2..8` открывают несколько параллельных upstream-туннелей на один SOCKS5-порт, увеличивая пропускную способность и расход RAM (`~16 MiB` на дополнительный туннель). Watchdog 2.0 отслеживает частичную деградацию (`pool_degraded`) и выполняет многократные trace-пробы (`POOL_PROBE_SAMPLES`) для выявления нежелательных стран в пуле.

### Встроенный `psiphon-probe`: SOCKS5 readiness и опциональный `uTLS` (`uTLS` + HTTP/2)

Начиная с `v0.4.3` основной архив содержит статический Go-бинарник
`sbin/psiphon-probe` (симлинк `/opt/sbin/psiphon-probe` создаётся
установщиком) — единую реализацию локальной проверки SOCKS5 readiness
(`ops=socks5-check-v1`). Он не требует Python/Node/`nc`/`timeout` и работает
без WAN. Для обновлений с `v0.4.0`–`v0.4.2` новый helper берётся из
проверенного staging-архива.

Стандартный лёгкий режим проверок Watchdog остаётся `PROBE_ENGINE=curl`
(дополнительные сетевые проверки не обязательны). Для браузерного
TLS-имперсонейта (`PROBE_ENGINE=utls`) можно отдельно скачать статический
архив `psiphon-probe-0.4.3-<arch>.tar.gz` (`aarch64`, `armv7`, `mipsel` или
`mips`) со страницы [релизов](https://github.com/DaMistic727/psiphon-keenetic/releases/latest),
проверить контрольную сумму по `SHA256SUMS` и заменить `/opt/sbin/psiphon-probe`
(бинарник обязан поддерживать capability `ops=socks5-check-v1`):

```sh
ARCH=aarch64   # aarch64 | armv7 | mipsel | mips
(
    set -eu
    umask 077
    case "$ARCH" in aarch64|armv7|mipsel|mips) ;; *) echo "unsupported ARCH: $ARCH" >&2; exit 2 ;; esac
    ver=0.4.3
    base="https://github.com/DaMistic727/psiphon-keenetic/releases/download/v${ver}"
    name="psiphon-probe-${ver}-${ARCH}"
    dir=$(mktemp -d /tmp/psiphon-probe.XXXXXX)
    tmp=""
    trap 'cd /; rm -rf "$dir"; if [ -n "$tmp" ]; then rm -f "$tmp"; fi' 0
    trap 'exit 1' HUP INT TERM
    cd "$dir"
    for f in "${name}.tar.gz" SHA256SUMS; do
        curl -q --proto '=https' --proto-redir '=https' -fsSL \
            --connect-timeout 15 --max-time 300 -o "$f" -- "${base}/${f}"
    done
    awk -v file="${name}.tar.gz" '$2 == file { print $1 "  " file; n++ } END { if (n != 1) exit 1 }' SHA256SUMS > one.sum
    sha256sum -c one.sum
    gzip -dc "${name}.tar.gz" | tar -xf - "${name}/psiphon-probe"
    tmp=$(mktemp /opt/sbin/.psiphon-probe.XXXXXX)
    cp "${name}/psiphon-probe" "$tmp"
    [ -s "$tmp" ]
    chmod 755 "$tmp"
    mv -f "$tmp" /opt/sbin/psiphon-probe
    tmp=""
)

psiphon config set PROBE_ENGINE utls
psiphon config set PROBE_TLS_PROFILE chrome   # chrome | firefox | random
psiphon probe status
psiphon probe diag
```

`psiphon-probe` работает **строго через SOCKS5** (без fallback на WAN) и имитирует TLS ClientHello + HTTP/2 (`tls-h2-only`), что **не** является полной имитацией браузера (JS/DOM не выполняются). Если бинарник отсутствует, watchdog автоматически откатывается к модулям `curl`.

### Keenetic NDM Proxy (`experimental`)

> **Экспериментальная функция** (не проверена на физическом роутере Keenetic/Netcraze; см. протокол полевой проверки [docs/ndm-proxy-field-test.md](docs/ndm-proxy-field-test.md)).

```sh
psiphon ndm status
psiphon ndm setup --yes      # создаёт Proxy<N> -> socks5 127.0.0.1:<SOCKS_PORT>
psiphon ndm remove --yes     # безопасно удаляет только интерфейс psiphon-keenetic
```

Интеграция требует KeeneticOS/NetcrazeOS `>= 3.9` с установленным компонентом `proxy`, никогда не перезаписывает чужие `Proxy<N>` (`awg-manager`, `XKeen`, `Hydra`, ручные прокси) и **никогда не изменяет пользовательские политики маршрутизации**.

## Диагностика и безопасность

- `psiphon doctor` проверяет curl/CA, часы, свободное место в `/opt` и `/tmp`, свободную RAM, целостность установленной и предыдущей версии, валидность `settings.conf` и шаблона, отсутствие незавершённой транзакции, осиротевшие процессы, занятость/привязку локальных портов и признаки прозрачного прокси. Важные ошибки возвращают ненулевой код.
- Установщик и обновлятор проверяют SHA-256, не отключают TLS-верификацию, передают `curl -q --proto '=https' --proto-redir '=https'` (запрещая не-HTTPS схемы и `.curlrc`), используют таймауты/повторы curl, уникальные каталоги `0700` и безопасную проверку tar-архива.
- `settings.conf` и шаблон читаются только как данные, shell-команды из них не выполняются.
- Сообщения об уязвимостях — через GitHub Security Advisories, см. [SECURITY.md](SECURITY.md).
- Известные ограничения и результаты аудита v0.1.3 — в [V0.1.3_REPORT.md](V0.1.3_REPORT.md).
- Минимальный контракт окружения, compat matrix и ссылки на регрессионные тесты v0.4.3 — в [docs/compatibility.md](docs/compatibility.md); обновление и восстановление транзакций — в [docs/upgrading-and-recovery.md](docs/upgrading-and-recovery.md).

## Устранение неполадок

**`another operation is already running`**

Другая операция (update/start/stop/rollback и т.п.) уже выполняется или остался lock от аварийно завершённого процесса. Подождите завершения; устаревший lock (мёртвый PID или несовпавший start-token) будет автоматически очищен следующей операцией. `psiphon status` lock не использует.

**`psiphon: recovering unfinished update transaction`**

Предыдущее обновление было прервано. Команда восстановит последнюю подтверждённую версию (и перезапустит сервис, если он был запущен). Проверьте результат через `psiphon doctor` и `psiphon status`.

**Обновление с `v0.4.0`/`v0.4.1`/`v0.4.2`: `od: invalid option -- 'A'`, `nc -w`, `timeout`, `service did not become viable`**

В `v0.4.1` использовались GNU-опции `od`, а в `v0.4.2` — `nc -w`/`timeout` и
разбор `od`/`dd`; в штатном BusyBox Keenetic 1.38 их нет. В `v0.4.3`
readiness SOCKS5 выполняет встроенный Go-helper `psiphon-probe` с
`ops=socks5-check-v1`, проверяемый по SHA-256 и используемый также при
rollback. Обновляйтесь на `v0.4.3`; если старый CLI/транзакция не
восстанавливаются, выполните bootstrap-команду из
[docs/upgrading-and-recovery.md](docs/upgrading-and-recovery.md)
(`install.sh --update --version 0.4.3` после проверки SHA-256).

**`psiphon wait` завершился по таймауту**

Сервис запущен, но свежей успешной проверки для текущего `generation` нет. Выполните `psiphon check --rotate` или `psiphon doctor`; при watchdog disabled автоматические проверки не выполняются, пока не запущен `psiphon check` / `watchdog once`. Увеличьте `--timeout` при медленном холодном старте.

**Только установил, но `curl` сразу возвращает `curl: (97) cannot complete SOCKS5 connection`**

Локальный порт открывается мгновенно, но самому туннелю нужно 30–90 секунд, чтобы пробиться через DPI. Дождитесь окончания стартового grace-периода и проверьте статус через `psiphon check`.

**Встроенный тест скорости `iperf3` обрывается («соединение прервано»)**

Выходные узлы Psiphon режут нестандартные порты (включая `5201`) и UDP. Измеряйте скорость по HTTPS (порт 443):

```sh
curl --socks5-hostname 127.0.0.1:10810 -o /dev/null -w "Speed: %{speed_download} B/s | Time: %{time_total}s\n" https://speed.cloudflare.com/__down?bytes=10000000
```

**Низкая скорость (~2 Мбит/с)**

Клиент попал на загруженный узел или волонтёрский `in-proxy`. Выполните `psiphon rotate` (и при необходимости выберите ближайший европейский регион, например `psiphon region DE`). Помните, что `rotate` не гарантирует смену exit IP — проверьте результат `psiphon check`. На прямых серверах скорость достигает 50–100+ Мбит/с.

**Где лежат конфиги и логи?**

- Настройки сервиса: `/opt/etc/psiphon/settings.conf`
- Шаблон конфига Psiphon: `/opt/etc/psiphon/psiphon.config.in`
- Логи (в RAM, с авторотацией): `/tmp/psiphon/log/`

## Благодарности

Большая благодарность [Chara-Freedom/vps-psiphon](https://github.com/Chara-Freedom/vps-psiphon) — оригинальному проекту и его автору, чьи идеи и наработки легли в основу `psiphon-keenetic`.
