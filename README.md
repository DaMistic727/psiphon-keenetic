# psiphon-keenetic — Phase 3 (установщик, релизы, жизненный цикл CLI)

Нативная адаптация логики `Chara-Freedom/vps-psiphon` для Keenetic / Netcraze с Entware: без Docker и systemd, с запуском `psiphon-tunnel-core` из `/opt`, локальным SOCKS5 только на `127.0.0.1`, watchdog-проверками, автоматической ротацией при проблемном туннеле, установщиком релизов и командами `update` / `uninstall` / `region` / `doctor`. Маршрутизация `ndm` не изменяется, скрипты не вызывают `iptables`, `nft` или `ip rule`.

## Что реализовано

Phase 1:

- GitHub Actions workflow кросс-компиляции `psiphon-tunnel-core` под `aarch64`, `armv7`, `mipsel`, `mips` с QEMU-проверкой;
- `psiphon-run`: рендер конфига из шаблона и запуск клиента с `GOMEMLIMIT` / `GOGC=50`;
- `psiphon-supervisor`: перезапуск клиента с backoff и обработка ротации через `/tmp/psiphon/run/rotate.request` + `SIGUSR1`;
- `/opt/etc/init.d/S99psiphon` и минимальный CLI `/opt/bin/psiphon`.

Phase 2:

- `psiphon-watchdog`: one-shot проверка туннеля (WAN gate, listener, liveness через SOCKS, exit IP/страна, опциональные google/speed-проверки, ротация не более одного раза за вызов);
- `psiphon-watchdogd`: планировщик с daemon-lock, embargo после неудачной ротации, почасовым лимитом ротаций и режимом `--once` для cron;
- ротация логов `client.log`, `supervisor.log`, `watchdog.log` на месте (`.log.1` + truncate);
- расширенные CLI (`logs`, `check`, `watchdog`), init-скрипт (подкоманды watchdog, остановка демона раньше supervisor) и `status`.

Phase 3:

- `install.sh` (POSIX sh, запускается через `curl ... | sh` и как `sh install.sh`): preflight-проверки, определение архитектуры, скачивание и проверка SHA256, версионированная установка в `/opt/lib/psiphon/<version>`, абсолютные симлинки, интерактивные вопросы через `/dev/tty`, обновление/переустановка с откатом;
- релизные артефакты на тег `v<version>` или вручную через `workflow_dispatch`: четыре архива `psiphon-keenetic-<version>-<arch>.tar.gz`, `install.sh`, `VERSION`, `SHA256SUMS`;
- команды CLI `update`, `uninstall`, `region`, `doctor`, проверка root для изменяющих команд;
- единый набор тестов `tests/run-all.sh` (Phase 1+2+3) и прогон под BusyBox ash в Alpine в CI.

TUN/packet path, пул туннелей, несколько инстансов, `curl-impersonate` и проверки Gemini/YouTube captcha в эту фазу не входят.

## Состав репозитория

| Файл в репозитории | Куда устанавливается / назначение |
|---|---|
| `install.sh` | установщик/обновлятор (также релизный asset `install.sh`) |
| `VERSION` | версия пакета (одна строка, например `0.1.1`) |
| `LICENSE` | GPLv3 |
| `.github/workflows/build-psiphon.yml` | GitHub Actions: сборка, упаковка, тесты, релиз |
| `sbin/psiphon-run` | `/opt/sbin/psiphon-run` -> `/opt/lib/psiphon/<version>/sbin/psiphon-run` |
| `sbin/psiphon-supervisor` | `/opt/sbin/psiphon-supervisor` -> `/opt/lib/psiphon/<version>/sbin/psiphon-supervisor` |
| `sbin/psiphon-watchdog` | `/opt/sbin/psiphon-watchdog` -> `/opt/lib/psiphon/<version>/sbin/psiphon-watchdog` |
| `sbin/psiphon-watchdogd` | `/opt/sbin/psiphon-watchdogd` -> `/opt/lib/psiphon/<version>/sbin/psiphon-watchdogd` |
| `sbin/psiphon-tunnel-core` (из релизного архива) | `/opt/sbin/psiphon-tunnel-core` -> `/opt/lib/psiphon/<version>/sbin/psiphon-tunnel-core` |
| `etc/init.d/S99psiphon` | `/opt/etc/init.d/S99psiphon` -> `/opt/lib/psiphon/<version>/etc/init.d/S99psiphon` |
| `bin/psiphon` | `/opt/bin/psiphon` -> `/opt/lib/psiphon/<version>/bin/psiphon` |
| `etc/psiphon/settings.conf` | шаблон для `/opt/etc/psiphon/settings.conf` (реальный файл пользователя, `0600`) |
| `etc/psiphon/psiphon.config.in` | `/opt/etc/psiphon/psiphon.config.in` -> `/opt/lib/psiphon/<version>/etc/psiphon/psiphon.config.in` |
| `tests/` | локальные POSIX-тесты (не устанавливаются) |

### Установленное размещение

```text
/opt/lib/psiphon/<version>/                       точное содержимое релизного архива
/opt/lib/psiphon/current                          обычный файл с активной версией, 0644
/opt/bin/psiphon              -> /opt/lib/psiphon/<version>/bin/psiphon
/opt/sbin/psiphon-run         -> /opt/lib/psiphon/<version>/sbin/psiphon-run
/opt/sbin/psiphon-supervisor  -> /opt/lib/psiphon/<version>/sbin/psiphon-supervisor
/opt/sbin/psiphon-watchdog    -> /opt/lib/psiphon/<version>/sbin/psiphon-watchdog
/opt/sbin/psiphon-watchdogd   -> /opt/lib/psiphon/<version>/sbin/psiphon-watchdogd
/opt/sbin/psiphon-tunnel-core -> /opt/lib/psiphon/<version>/sbin/psiphon-tunnel-core
/opt/etc/init.d/S99psiphon   -> /opt/lib/psiphon/<version>/etc/init.d/S99psiphon
/opt/etc/psiphon/psiphon.config.in -> /opt/lib/psiphon/<version>/etc/psiphon/psiphon.config.in
/opt/etc/psiphon/settings.conf                    реальный файл настроек (0600), сохраняется при обновлении
/opt/etc/psiphon/psiphon.config                   генерируется psiphon-run при старте
/opt/var/lib/psiphon/data/                        datastore Psiphon (0700), сохраняется при обновлении
```

Ссылки — абсолютные симлинки на каталог активной версии (не wrapper-скрипты), поэтому командные строки процессов сохраняют шаблоны `/opt/sbin/psiphon-*`. Файл `current` — единственный источник истины об установленной версии; указатель и ссылки переключаются вместе при остановленном сервисе. После успешной установки/обновления остаётся только каталог активной версии. Временные каталоги установщика живут в `/tmp/psiphon-install.<pid>`, staging для распаковки — в `/opt/lib/psiphon/.staging.<pid>` (на той же ФС) и удаляются при выходе.

Рабочие пути на роутере:

- итоговый конфиг клиента: `/opt/etc/psiphon/psiphon.config` (генерируется при каждом старте, `0600`);
- datastore Psiphon: `/opt/var/lib/psiphon/data`;
- PID, generation, запросы, lock-каталоги: `/tmp/psiphon/run` (`supervisor.pid`, `client.pid`, `generation`, `supervisor.state`, `rotate.request`, `watchdogd.pid`, `watchdog.lock/`, `watchdog.check.lock/`);
- состояние watchdog: `/tmp/psiphon/state/watchdog.state` (результат core-проверки) и `/tmp/psiphon/state/watchdogd.state` (планировщик/backoff/час);
- логи: `/tmp/psiphon/log/client.log`, `supervisor.log`, `watchdog.log` и их предыдущие хвосты `*.log.1`.

## Установка (`install.sh`)

Одна команда для репозитория по умолчанию `DaMistic727/psiphon-keenetic`:

```sh
curl -fsSL https://github.com/DaMistic727/psiphon-keenetic/releases/latest/download/install.sh | sh
```

С флагами (аргументы передаются после `sh -s --`):

```sh
curl -fsSL https://github.com/DaMistic727/psiphon-keenetic/releases/latest/download/install.sh \
  | sh -s -- --region DE --socks-port 10810 --no-watchdog
```

Также работает скачанный файл: `sh install.sh [флаги]`. При запуске через pipe stdin занят текстом скрипта, поэтому все интерактивные вопросы читаются напрямую из `/dev/tty`, а `curl`/`tar` не читают stdin.

Репозиторий и URL релиза можно переопределить без правки файлов:

```sh
PSIPHON_REPO="owner/repo" \
PSIPHON_RELEASE_BASE_URL="https://github.com/owner/repo/releases" \
  sh install.sh --version 0.2.0
```

`PSIPHON_RELEASE_BASE_URL` по умолчанию равен `https://github.com/$PSIPHON_REPO/releases` (или `DEFAULT_REPO`, если `PSIPHON_REPO` не задан). Если публикуете проект под другим owner/repo, поправьте `DEFAULT_REPO="DaMistic727/psiphon-keenetic"` в `install.sh` и `bin/psiphon` либо задавайте env-переменные. URL-схема релиза: `${BASE}/latest/download/VERSION` и `${BASE}/download/v<version>/<asset>`.

### Флаги

| Флаг | Значение |
|---|---|
| `--region CC\|auto` | желаемый регион выхода: две ASCII-буквы (регистр не важен, нормализуется в верхний) или `auto`/пусто -> `""` |
| `--socks-port N` | локальный SOCKS5-порт, по умолчанию `10810` (1..65535, без ведущих нулей) |
| `--http-port N` | включает локальный HTTP-прокси на порту `N` (по умолчанию выключен; должен отличаться от SOCKS-порта) |
| `--no-watchdog` | записывает `WATCHDOG_ENABLED=0` |
| `--version X` | целевая версия пакета (ведущая `v` отбрасывается; по умолчанию берётся `latest/download/VERSION`) |
| `--update` | внутренний режим обновления: требует существующей установки, никогда не задаёт вопросы и не меняет настройки; `--region`/`--socks-port`/`--http-port`/`--no-watchdog` с ним отклоняются (rc 2) |
| `--force` | при совпадении версии переустановить/обновить всё равно (иначе `already up to date (<ver>)`, rc 0) |
| `--help` | справка, rc 0 |

Неизвестный флаг, отсутствующий аргумент или неверное значение (порт, регион, версия, одинаковые SOCKS/HTTP-порты) -> ошибка использования rc 2 до любых изменений.

### Preflight и проверки

- root (`id -u` = 0) обязателен, кроме тестового `PSIPHON_ROOT`;
- `/opt` (`$PREFIX`) должен существовать и быть записываемым;
- `opkg` должен находиться в `PATH` или `/opt/bin/opkg`;
- `curl` и CA bundle (`/opt/etc/ssl/certs/ca-certificates.crt` или `/etc/ssl/certs/ca-certificates.crt`): при отсутствии выполняется попытка `opkg update` и `opkg install curl ca-certificates`, затем повторная проверка; если всё ещё нет — rc 1;
- свободное место: `df -Pk /opt` >= 51200 КБ (50 МиБ), иначе rc 1;
- архитектура: сначала `opkg print-architecture` (`*aarch64*`/`*arm64*`, `*armv7*`, `*mipsel*`/`*mipsle*`, `*mips*` кроме `mipsel`/`mips64`), затем fallback `uname -m`; для неоднозначного `mips` байт 5 ELF-заголовка `opkg` (`od -An -tu1 -j5 -N1`) определяет `mipsel` (1) или `mips` (2); неподдерживаемая архитектура -> понятная ошибка rc 1;
- для свежей установки без существующего указателя `current` проверяется, что порты SOCKS (и HTTP, если включён) не заняты LISTEN-сокетом (`0A`) в `PSIPHON_NET_TCP_FILE`/`PSIPHON_NET_TCP6_FILE`; занятый порт -> rc 1 до изменений; если ни один proc-файл не читается — предупреждение и продолжение;
- скачивание в `/tmp/psiphon-install.<pid>`: `SHA256SUMS`, архив `psiphon-keenetic-<version>-<arch>.tar.gz` и `VERSION` (только при определении latest); SHA256 проверяется через `sha256sum`, `shasum -a 256` или `openssl dgst -sha256`; несовпадение/отсутствие строки -> rc 1 без изменений;
- распаковка в `/opt/lib/psiphon/.staging.<pid>` и валидация: один верхний каталог `psiphon-keenetic-<version>-<arch>/`, наличие всех обязательных файлов, executable-биты у `bin/psiphon`, `sbin/*`, `etc/init.d/S99psiphon`, `manifest` с `FORMAT_VERSION=1`, `PACKAGE_VERSION=<version>`, `ARCH=<arch>`;
- новая бинарка не выполняется до активации (кросс-архитектурные пакеты устанавливаются/тестируются без запуска).

### Интерактивные вопросы и значения по умолчанию

Весь интерфейс установщика — на английском. Вопросы задаются **только** при свежей установке без существующего `settings.conf`, без `--update`, если `PSIPHON_NONINTERACTIVE != 1` и `/dev/tty` доступен для чтения и записи. Флаги для соответствующего пункта пропускают вопрос. `/dev/tty` открывается один раз на весь мастер (отдельные fd для чтения и записи), каждый ответ читается отдельной строкой; при EOF (Ctrl-D) установка аварийно завершается с кодом 1 и не подставляет значение по умолчанию. Неверные ответы переспрашиваются на том же шаге. При неинтерактивном запуске (pipe без tty, `PSIPHON_NONINTERACTIVE=1`) используются значения по умолчанию/флаги.

| Шаг | Параметр | По умолчанию | Подсказка |
|---|---|---|---|
| `Step 1/4` | Exit region | `auto` -> `EGRESS_REGION=""` | `Exit region [auto]: ` — two-letter code like `DE`, `NL`, `US`, or `auto` |
| `Step 2/4` | Local SOCKS5 port | `10810` | `Local SOCKS5 port [10810]: ` — `127.0.0.1` only |
| `Step 3/4` | Local HTTP proxy | выключен (`HTTP_ENABLED=0`, `HTTP_PORT=8080`) | `Local HTTP proxy port [disabled]: ` — порт или пусто, чтобы отключить |
| `Step 4/4` | Watchdog | включён (`WATCHDOG_ENABLED=1`) | `Enable watchdog? [Y/n]: ` — auto-checks tunnel and rotates exit IP on failure |

Перед началом установки (после ответов или при неинтерактивном запуске со свежими настройками) выводится краткий английский summary выбранных параметров: `Installation summary:` с полями `Region`, `SOCKS5`, `HTTP`, `Watchdog`.

Настройки пишутся в `/opt/etc/psiphon/settings.conf` (реальный файл, `0600`) через безопасное DATA-ONLY переписывание ключей (awk, временный файл в том же каталоге + `mv`; файл никогда не исполняется как shell). Свежая установка копирует шаблон `settings.conf` из архива и применяет `EGRESS_REGION="CC"`/`""`, `SOCKS_PORT`, `HTTP_ENABLED`, `HTTP_PORT`, `WATCHDOG_ENABLED`. Каталог данных `/opt/var/lib/psiphon/data` создаётся с режимом `0700`.

### Свежая установка, переустановка, обновление и откат

- Существующая установка определяется по валидному `/opt/lib/psiphon/current` и наличию `/opt/lib/psiphon/<version>/manifest`. `--update` без неё -> rc 1.
- Если целевая версия совпадает с установленной и нет `--force`: печатается `already up to date (<ver>)`, rc 0, ничего не меняется.
- **Обновление (`--update`)**: существующие `settings.conf` и `data/` сохраняются байт-в-байт; настройки не переписываются. Старый сервис останавливается через существующий `/opt/etc/init.d/S99psiphon stop`.
- **Переустановка без `--update`** (в т.ч. с `--force`): существующие настройки сохраняются; применяются только явно переданные флаги (`--region`, `--socks-port`, `--http-port` -> `HTTP_ENABLED=1` + `HTTP_PORT`, `--no-watchdog`); без флагов файл не меняется. Если существующий `settings.conf` уже включает HTTP, он сохраняется.
- Активация: при совпадении версии старый каталог версии переносится в `/opt/lib/psiphon/.old.<pid>`, staged-каталог переименовывается в `/opt/lib/psiphon/<version>`, атомарно (temp+mv) пишутся `current` (`0644`) и все стабильные симлинки.
- Запуск через стабильный `/opt/etc/init.d/S99psiphon start`; затем проверка жизнеспособности: через 1 с до 5 попыток (с интервалом 1 с) проверяются числовые PID supervisor и клиента, их живость, командные строки с `$PREFIX/sbin/psiphon-supervisor` и `$PREFIX/sbin/psiphon-tunnel-core`/`psiphon-run`, а также `supervisor.state` со `state=running` и пустым `last_exit`. Связность туннеля/SOCKS-listener здесь не требуются; бинарник, который падает/уходит в backoff, проверку не проходит.
- При неудаче запуска/проверки: новый сервис останавливается, новый каталог версии удаляется, при наличии восстанавливается `.old.<pid>`, `current` и все ссылки переписываются на `OLD_VER`, прежние настройки (для переустановки с флагами — из снимка) восстанавливаются, старый сервис запускается и проверяется. Печатается `update failed; rolled back to <old>` (или `update failed; rollback failed`) и возвращается rc 1.
- При успехе удаляются `.old.<pid>`, staging/временные файлы и все прочие каталоги версий в `/opt/lib/psiphon`; печатается `installed psiphon-keenetic <ver> (<arch>)` для свежей установки или `updated psiphon-keenetic <old> -> <ver>` при замене существующей.
- При неудаче свежей установки удаляются созданные этим запуском каталог версии, ссылки, `current`, настройки, данные и runtime; уже существовавшие до запуска файлы/каталоги не трогаются.

## CLI: новые команды

```text
psiphon update [--force] [--version X]
psiphon uninstall [--yes] [--keep-config]
psiphon region <CC|auto>
psiphon doctor
```

Изменяющие команды (`start`, `stop`, `rotate`, `check`, `watchdog on|off|once`, `update`, `uninstall`, `region`) требуют root (`id -u` = 0), если `PSIPHON_ROOT` пуст (в тестовом корне проверка пропускается). `status`, `logs`, `watchdog status`, `doctor` доступны без root.

### `psiphon update [--force] [--version X]`

- Читает установленную версию из `/opt/lib/psiphon/current`. Целевая версия — `--version X` (ведущая `v` отбрасывается) либо `latest/download/VERSION`; при совпадении с установленной и без `--force` печатает `already up to date (<ver>)`, rc 0, не скачивая установщик.
- Скачивает в `/tmp/psiphon-update.<pid>` файлы `install.sh` и `SHA256SUMS` из `/download/v<target>/`, проверяет SHA256 `install.sh` (с fallback `sha256sum` -> `shasum -a 256` -> `openssl dgst -sha256`); ошибка скачивания/хэша -> rc 1, ничего не изменено, временный каталог удаляется.
- Запускает `sh install.sh --update --version <target>` (плюс `--force`), явно передавая в окружение `PSIPHON_REPO`, `PSIPHON_RELEASE_BASE_URL` (и `PSIPHON_ROOT`), пробрасывает stdout/stderr и код возврата установщика; откат выполняет установщик. Временный каталог удаляется.
- Неизвестные/лишние аргументы, отсутствующий аргумент `--version`, некорректная версия -> rc 2 без сетевых вызовов.

### `psiphon uninstall [--yes] [--keep-config]`

- Без `--yes` запрос подтверждения выводится **только** в `/dev/tty`; требуется буквально `yes` (регистр и пробелы важны). Если `/dev/tty` недоступен — сообщение и rc 1 без изменений; любой другой ответ — отказ rc 1 без изменений.
- Останавливает сервис через `/opt/etc/init.d/S99psiphon stop` (если существует, ошибки игнорируются), затем добивает оставшиеся отслеживаемые процессы по PID-файлам с проверкой cmdline (`SIGTERM`, ожидание, при необходимости `SIGKILL`).
- Удаляет стабильные симлинки (`/opt/bin/psiphon`, `/opt/sbin/psiphon-run|psiphon-supervisor|psiphon-watchdog|psiphon-watchdogd|psiphon-tunnel-core`, `/opt/etc/init.d/S99psiphon`, `/opt/etc/psiphon/psiphon.config.in`), `/opt/lib/psiphon` целиком (все версии и `current`), runtime `/tmp/psiphon`, сгенерированный `/opt/etc/psiphon/psiphon.config`.
- Без `--keep-config` удаляет также `/opt/etc/psiphon` и `/opt/var/lib/psiphon` (настройки, шаблон, datastore, конфиг). С `--keep-config` сохраняет **только** реальные `/opt/etc/psiphon/settings.conf` и каталог `/opt/var/lib/psiphon/data/` (и их родительские каталоги), остальное в этих каталогах удаляется.
- Все удаления устойчивы к уже отсутствующим путям; пустые родительские каталоги подчищаются безопасным `rmdir`. Запущенный файл CLI удаляется в конце (unlink открытого скрипта безопасен). Печатается итоговая сводка, rc 0. Неизвестный аргумент -> rc 2 без изменений.

### `psiphon region <CC|auto>`

- Проверяет ровно один аргумент: `auto` или пустая строка -> `""`; две ASCII-буквы нормализуются в верхний регистр (`de` -> `DE`); иначе rc 2, настройки не меняются.
- Записывает `EGRESS_REGION="CC"` или `EGRESS_REGION=""` тем же безопасным атомарным переписыванием ключа (комментарии и остальные строки сохраняются, режим `0600`).
- Если supervisor жив (PID и cmdline проверены), выполняется чистая ротация по существующему протоколу (`rotate.request` + `SIGUSR1`, ожидание нового generation и живого клиента, как в `rotate`): supervisor сам очищает datastore и запускает нового клиента, `psiphon-run` рендерит конфиг с новым регионом; watchdogd и supervisor не останавливаются. Результат ротации и регион выводятся, ошибка ротации пробрасывается.
- Если сервис не запущен, регион только сохраняется в `settings.conf` с сообщением, что сервис не запущен.

### `psiphon doctor`

Строго локальная диагностика: без сети, без вызова `curl`/core/демонов и без изменения файлов. Каждая строка начинается с `OK  `, `WARN` или `FAIL`; код возврата `0`, если нет ни одного `FAIL`, иначе `1`.

Проверки:

1. **root**: при пустом `PSIPHON_ROOT` и `id -u` != 0 -> `WARN` (диагностика всё равно выполняется); в тестовом корне проверка пропускается.
2. **curl и CA bundle**: `curl` в `PATH`; CA bundle в `$PREFIX/etc/ssl/certs/ca-certificates.crt` или `/etc/ssl/certs/ca-certificates.crt`; отсутствие -> `FAIL`.
3. **часы**: `date +%s` — число >= `1577836800` (2020-01-01), иначе `FAIL`.
4. **свободное место**: `df -Pk "$PREFIX"` >= 51200 КБ, иначе `FAIL`.
5. **размещение и права**: `current` — обычный непустой файл с валидной версией; каталог активной версии и `manifest` читаемы (версия/архитектура из manifest показываются); все стабильные симлинки указывают на активный каталог и разрешаются в исполняемые entrypoints; файлы `bin/psiphon`, `sbin/*`, init исполняемы в активном каталоге; `settings.conf` читаем; каталог данных записываем; `$PREFIX` записываем — нарушение любого пункта -> `FAIL`.
6. **порты** (SOCKS и HTTP, если включён) по `PSIPHON_NET_TCP_FILE`/`PSIPHON_NET_TCP6_FILE`; запущенность сервиса определяется по PID supervisor:
   - нет LISTEN: сервис остановлен -> `OK` (порт свободен); сервис запущен -> `WARN` (ещё не слушает);
   - только loopback (`0100007F`/`7F000001`, а также IPv6 `::1`) и сервис запущен -> `OK`;
   - loopback-listener при остановленном сервисе -> `FAIL` (порт занят другим процессом);
   - wildcard/не-loopback listener -> `FAIL`;
   - ни один proc-файл не читается -> `WARN` (не `FAIL`).
7. **признаки прозрачного проксирования** (без вызовов `iptables`/`ip rule`): непустые `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `http_proxy`, `https_proxy`, `all_proxy` -> `WARN` со списком переменных; имена процессов `xray`, `sing-box`, `v2ray`, `xkeen`, `tproxy`, `redsocks` в выводе обычного `ps` (регистр не важен) -> `WARN` с напоминанием исключить трафик Psiphon из прозрачного перехвата. Отсутствие или ошибка `ps` -> `WARN`, не `FAIL`.

## Релизы и GitHub Actions

Workflow `.github/workflows/build-psiphon.yml`:

- запускается на push в `main`/`master`, на теги `v*`, на `pull_request`, по расписанию (еженедельно) и вручную (`workflow_dispatch` с полями `upstream_tag`, `package_version`, `publish_release=false|true`);
- resolve-job определяет upstream-тег (`upstream_tag` или последний release `psiphon-tunnel-core`), версию Go из upstream `go.mod` и версию пакета: `package_version` из входа, либо из тега `v<version>` (обязано совпадать с `VERSION`), либо из `VERSION`; ведущая `v` во входной версии отбрасывается, версия проверяется по `[0-9A-Za-z][0-9A-Za-z._-]*`;
- build-matrix собирает статические бинарники для `aarch64` (`arm64`), `armv7` (`arm`, `GOARM=7`), `mipsel` (`mipsle`, `GOMIPS=softfloat`), `mips` (`mips`, `GOMIPS=softfloat`) с `CGO_ENABLED=0`, `-tags netgo`, `-trimpath`, `-buildvcs=false`, `-s -w`; проверяет статическую линковку (`file`) и `-version` под `qemu-*-static`;
- package-job собирает четыре архива `psiphon-keenetic-<version>-<arch>.tar.gz` с точным layout (`bin/psiphon`, `sbin/psiphon-run`, `sbin/psiphon-supervisor`, `sbin/psiphon-watchdog`, `sbin/psiphon-watchdogd`, `sbin/psiphon-tunnel-core`, `etc/init.d/S99psiphon`, `etc/psiphon/settings.conf`, `etc/psiphon/psiphon.config.in`, `LICENSE`, `manifest`, `VERSION`), манифестом `FORMAT_VERSION=1`, `PACKAGE_VERSION`, `UPSTREAM_TAG`, `UPSTREAM_REV`, `ARCH`, `GO_VERSION`, `BUILD_DATE`; прикладывает `install.sh`, `VERSION` и `SHA256SUMS` (хэши всех четырёх архивов и `install.sh`) в артефакт `psiphon-keenetic-release-<version>`;
- tests-job запускает `shellcheck -s sh` для production- и test-скриптов, `actionlint` для workflow и полный `ash tests/run-all.sh` в Alpine 3.20 (BusyBox ash) в Docker;
- release-job выполняется только для тега `v*` или при `workflow_dispatch` с `publish_release == 'true'` (нужны `contents: write`): скачивает релизный артефакт, проверяет `SHA256SUMS`, создаёт/обновляет GitHub release с тегом `v<version>` на `$GITHUB_SHA` (`gh release create`, при существующем релизе — `upload --clobber`) и прикрепляет архивы, `install.sh`, `VERSION`, `SHA256SUMS`. Из PR релиз никогда не публикуется; `publish_release=false` — сухой прогон только с Actions-артефактами.

### Как опубликовать релиз

Тегом (рекомендуется):

```sh
# 1. Обновите VERSION (например, 0.2.0), закоммитьте и отправьте в репозиторий
git add VERSION && git commit -m "Release 0.2.0" && git push
# 2. Тег должен совпадать с VERSION (без ведущей v)
git tag v0.2.0
git push origin v0.2.0
```

Вручную через `workflow_dispatch` (GitHub CLI):

```sh
# Сухой прогон: только артефакты Actions, без GitHub release
gh workflow run build-psiphon.yml -f package_version=0.2.0 -f publish_release=false
# Публикация релиза v0.2.0 (при необходимости можно указать -f upstream_tag=v...)
gh workflow run build-psiphon.yml -f package_version=0.2.0 -f publish_release=true
```

Workflow не коммитит и не пушит изменения в репозиторий.

## Настройки

`/opt/etc/psiphon/settings.conf` — простой `KEY=value`; файл разбирается как данные, команды из него не исполняются. Кавычки вокруг значения необязательны, комментарии — только целой строкой (`#` в начале строки); неизвестные ключи игнорируются. Изменение ключей из CLI (`watchdog on/off`, `region`) и установщика идёт через awk + временный файл в том же каталоге + `mv`, режим `0600`, комментарии и остальные строки сохраняются.

| Ключ | По умолчанию | Значение |
|---|---|---|
| `EGRESS_REGION` | пусто | Желаемая страна выхода (две заглавные латинские буквы) или авто; хранится как `EGRESS_REGION="CC"`/`EGRESS_REGION=""` |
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
| `STARTUP_GRACE_SEC` | `90` | Grace по возрасту клиента (1–3600 с) и начальная пауза демона перед первой проверкой; холодный DPI-старт занимает 50–60 с, поэтому дефолт 90 с |
| `DENY_REGIONS` | `RU BY IR SY CU KP CN VE` | Коды стран exit IP (через пробел), требующие ротации; пустое значение — не использовать |
| `FAIL_THRESHOLD` | `2` | Сколько подряд медленных проверок скорости нужно для ротации (1–10) |
| `BULK_TEST_MB` | `0` | Размер теста скорости в МБ; `0` отключает тест (0–32) |
| `MIN_THROUGHPUT_KBPS` | `800` | Минимальная скорость в КБ/с (1–1000000) |
| `GOOGLE_CHECK_INTERVAL_SEC` | `3600` | Минимальный интервал проверок YouTube; `0` — каждый google-цикл (0–86400) |
| `ROTATE_TIMEOUT_SEC` | `20` | Ожидание нового generation/клиента после запроса ротации (1–300) |
| `TUNNEL_READY_TIMEOUT_SEC` | `90` | Ожидание liveness нового туннеля после ротации (1–300); дефолт 90 с для холодного DPI-старта |
| `POST_ROTATE_POLL_SEC` | `3` | Интервал опроса при ожидании нового туннеля (1–30) |
| `MAX_ROTATIONS_PER_HOUR` | `6` | Жёсткий лимит автоматических ротаций на фиксированный час (0–100); `0` — не ротировать автоматически |
| `LOG_MAX_KB` | `256` | Порог размера активного лога для ротации в КБ (1–1048576) |
| `LOG_KEEP_KB` | `128` | Сколько последних КБ сохранять в `.1`, не больше `LOG_MAX_KB` (1–`LOG_MAX_KB`) |

Адрес прослушивания не настраивается. В шаблоне нет `ListenInterface` — при таком конфиге сам `psiphon-tunnel-core` слушает `127.0.0.1`. `psiphon-run` отказывается запускаться, если поле `ListenInterface` появилось в итоговом конфиге.

Шаблон `psiphon.config.in` основан на рабочем конфиге из `psiphon-docker`/`vps-psiphon`: сохранены `NetworkID`, `PropagationChannelId`, `SponsorId`, `RemoteServerListURLs`, публичные ключи и остальные поля рабочей конфигурации. Изменены пути, регион, порты и управляемые поля (`TunnelPoolSize: 1`, отключение HTTP-прокси по умолчанию, `SSHChannelWindowSize`). Для обхода DPI из коробки `DisableTactics` установлен в `false`, блок `LimitTunnelProtocols` удалён (серверные тактики и все доступные протоколы Psiphon помогают подключиться на домашнем провайдере с DPI); `EmitDiagnosticNotices` не включается и остаётся выключенным по умолчанию.

## CLI и init-скрипт

```text
psiphon start              # через S99psiphon
psiphon stop
psiphon restart            # stop + start через S99psiphon
psiphon status             # локальный статус, без сетевых проверок; 0 если supervisor запущен, иначе 1
psiphon rotate             # новый клиент с очищенным datastore
psiphon logs [n]           # последние n строк (1..1000, по умолчанию 50) client.log и watchdog.log
psiphon check [--rotate]   # ручная core-проверка в foreground; по умолчанию --no-rotate
psiphon watchdog [status|on|off|once]
psiphon update [--force] [--version X]
psiphon uninstall [--yes] [--keep-config]
psiphon region <CC|auto>
psiphon doctor
```

`/opt/etc/init.d/S99psiphon` поддерживает `start|stop|restart|status|watchdog-start|watchdog-stop|watchdog-restart`.

Поведение Phase 1–2:

- `S99psiphon start` запускает supervisor (идемпотентно, в том числе если он уже работает), затем — при `WATCHDOG_ENABLED=1` и `WATCHDOG_MODE=daemon` — `psiphon-watchdogd` в фоне с дописыванием stdout/stderr в `/tmp/psiphon/log/watchdog.log`. Init ждёт появления `watchdogd.pid` и проверяет PID и `/proc/<pid>/cmdline`; при ошибке запуска возвращает ненулевой код. В режиме `cron` или при `WATCHDOG_ENABLED=0` демон не запускается.
- `S99psiphon stop` сначала останавливает watchdogd (`SIGTERM`, ожидание до 15 с, затем `SIGKILL`, проверка PID по cmdline, удаление устаревших `watchdogd.pid` и `watchdog.lock` если демон мёртв), затем supervisor и клиента как в Phase 1. Это выполняется даже если supervisor уже остановлен. `watchdog-start`/`watchdog-stop`/`watchdog-restart` управляют только watchdogd; `status` показывает и состояние watchdogd.
- `psiphon restart` — тонкая обёртка над `S99psiphon restart` (полный stop + start сервиса, включая watchdogd), доступная наравне с `start`/`stop`.
- `psiphon status` не выполняет сетевых вызовов. Помимо состояния supervisor/клиента, региона, пути SOCKS/HTTP, памяти, generation и LISTEN-проверки по `NET_TCP_FILE` (`PSIPHON_NET_TCP_FILE`, по умолчанию `/proc/net/tcp`), он печатает: watchdog enabled/mode/profile и состояние демона; `watchdog.state` (`state`, `last_result`, `last_reason`, `last_check`, `last_success`, `last_exit_ip`, `last_country`, `generation`, `slow_fail_count`, `rotation_performed`, `rotation_suppressed`, `last_rotation_at`); `watchdogd.state` (`next_run`, остаток embargo `backoff_remaining`, `backoff_stage`, `hour_rotations`); размеры логов в байтах, включая существующие `.1`. Код возврата `0`, если supervisor запущен, и `1`, если остановлен.
- `psiphon logs [n]` не обращается к сети: печатает заголовки и `tail -n n` для `client.log` и `watchdog.log`; при отсутствии файла выводит сообщение.
- `psiphon check [--rotate]` запускает `/opt/sbin/psiphon-watchdog` в foreground и возвращает его код выхода; без `--rotate` передаётся `--no-rotate` (ротация подавляется, `rotation_suppressed=1`), с `--rotate` — без флага. Ручная проверка разрешена и при выключенном watchdog.
- `psiphon watchdog status` печатает состояние подсистемы watchdog без сети.
- `psiphon watchdog on` записывает `WATCHDOG_ENABLED=1` в `settings.conf` атомарно (временный файл в том же каталоге + `mv`, режим `0600`, комментарии и остальные строки сохраняются, файл не source-ится) и вызывает init `watchdog-start`; в режиме `cron` печатает примечание о запуске `psiphon watchdog once` из cron.
- `psiphon watchdog off` записывает `WATCHDOG_ENABLED=0` тем же безопасным способом и вызывает init `watchdog-stop`.
- `psiphon watchdog once` при `WATCHDOG_ENABLED != 1` объясняет причину и выходит с кодом 1 без вызова core; иначе запускает `psiphon-watchdogd --once` и возвращает его код выхода.
- `psiphon rotate` создаёт `/tmp/psiphon/run/rotate.request` и посылает supervisor `SIGUSR1`. Supervisor останавливает клиента, удаляет **только** `/opt/var/lib/psiphon/data`, увеличивает generation и запускает нового клиента. CLI ждёт до 20 секунд подтверждения нового поколения и PID клиента; готовность туннеля к трафику наступает позже и видна в логах.
- PID перед сигналом проверяется по `/proc/<pid>/cmdline` (через `tr '\0' ' '`), чтобы не задеть переиспользованный PID.

Команды `update`, `uninstall`, `region`, `doctor` описаны в разделе «CLI: новые команды» выше.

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

## Использование SOCKS5 с sing-box и xray (XKeen)

Psiphon поднимает локальный SOCKS5 только на `127.0.0.1` (по умолчанию порт `10810`). Его можно указать исходящим SOCKS5-outbound в sing-box или Xray (XKeen). Скрипты проекта не настраивают XKeen/sing-box и не меняют firewall/маршрутизацию.

Важные ограничения SOCKS-пути Psiphon:

- **только TCP**: `UDP ASSOCIATE` не поддерживается; не направляйте UDP/QUIC через этот outbound (QUIC-браузеры обычно откатываются на TCP, либо отключите QUIC/направьте UDP в `direct` или другой outbound);
- сервер Psiphon может закрывать **простаивающее соединение примерно через 30 секунд**; это ограничение самого SOCKS-пути, а не скриптов — клиентам нужны переподключения/keepalive;
- **DNS/домены**: если клиент передаёт в SOCKS5 доменное имя (`ATYP=DOMAINNAME`), имя разрешается на стороне Psiphon; если маршрутизатор уже разрешил домен локально (fake-dns, IP-правила, `domain_strategy`), в SOCKS5 уйдёт IP-адрес. Не рассчитывайте на UDP-DNS через Psiphon.

### sing-box

Фрагмент outbound (добавьте в массив `outbounds` и укажите его в правилах `route.rules` для нужных доменов/адресов):

```json
{
  "type": "socks",
  "tag": "psiphon",
  "server": "127.0.0.1",
  "server_port": 10810,
  "version": "5"
}
```

Не включайте для этого outbound UDP/QUIC-маршруты и не полагайтесь на UDP-ассоциации. Если sing-box получает доменное имя в маршруте, SOCKS5-outbound передаёт его прокси как имя; при локальном DNS/fake-dns в правиле окажется IP.

### xray (XKeen)

Фрагмент outbound (в XKeen конфигурация Xray обычно разложена по файлам в `/opt/etc/xray/configs/`, например `04_outbounds.json`; путь может отличаться в вашей версии XKeen):

```json
{
  "tag": "psiphon",
  "protocol": "socks",
  "settings": {
    "servers": [
      { "address": "127.0.0.1", "port": 10810 }
    ]
  }
}
```

В маршрутизации Xray направьте нужные правила на `"outboundTag": "psiphon"`. Не направляйте через этот outbound UDP/QUIC; SOCKS5 Psiphon работает только с TCP.

### Предупреждение о петле прозрачного проксирования

Трафик самого Psiphon (`psiphon-tunnel-core` / `psiphon-run`) должен выходить в WAN **напрямую**. Если XKeen или sing-box прозрачно перехватывают трафик роутера (tproxy/redirect/TPROXY), трафик Psiphon нужно исключить из перехвата (например, правилами XKeen/nftables по процессу/метке или отдельной цепочкой обхода — настраивается на стороне XKeen/sing-box). Иначе исходящие соединения Psiphon попадут в SOCKS5 Psiphon и возникнет петля. Скрипты проекта **никогда не вызывают `iptables`, `nft` или `ip rule`** и не меняют маршруты/файрвол. `psiphon doctor` предупреждает о выставленных proxy-переменных окружения и процессах `xray`/`sing-box`/`v2ray`/`xkeen`/`tproxy`/`redsocks`, но не проверяет и не меняет правила firewall.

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

Скрипты написаны на POSIX `sh` (BusyBox ash) без bash-измов, `jq`, `flock`, `local`, `date -d`, GNU-only флагов; проверяются `shellcheck -s sh` и `dash -n` (или `sh -n`).

Единая точка входа тестов:

```sh
sh tests/run-all.sh       # или dash tests/run-all.sh / ash tests/run-all.sh
```

`tests/run-all.sh` запускает все `tests/test_*.sh` (Phase 1+2+3) тем же shell, которым он запущен, печатает общий итог, чистит временные файлы и фоновые процессы и возвращает ненулевой код при любом провале. CI прогоняет тот же набор под BusyBox ash в Alpine:

```sh
docker run --rm -v "$PWD:/repo" -w /repo alpine:3.20 sh -c \
  'apk add --no-cache curl ca-certificates tar gzip coreutils findutils diffutils python3 && ash tests/run-all.sh'
```

Для функциональных тестов без установки в реальные `/opt` и `/tmp/psiphon` используются переменные окружения:

| Переменная | Назначение |
|---|---|
| `PSIPHON_ROOT` | тестовый корень: все пути считаются от него (`$PSIPHON_ROOT/opt/...`, `$PSIPHON_ROOT/tmp/psiphon/...`); в production не задаётся |
| `PSIPHON_REPO` | переопределение owner/repo для URL релиза (по умолчанию `DaMistic727/psiphon-keenetic`) |
| `PSIPHON_RELEASE_BASE_URL` | переопределение базы релиза (например, локальный mirror/мок) |
| `PSIPHON_NET_TCP_FILE` | fixture-файл списка LISTEN-сокетов IPv4 (по умолчанию `/proc/net/tcp`) |
| `PSIPHON_NET_TCP6_FILE` | fixture-файл списка LISTEN-сокетов IPv6 (по умолчанию `/proc/net/tcp6`) |
| `PSIPHON_NONINTERACTIVE` | `1` запрещает интерактивные вопросы установщика |

Тесты используют изолированный временный `PSIPHON_ROOT`, fake-клиент, mock `curl`/`opkg`/`uname`/`od`/`df`/`ps`/`date`/`id` через `PATH` и fixtures для `/proc/net/tcp*`; реальные `/opt` и `/tmp/psiphon` не затрагиваются. В production-режиме переменные не задаются, и пути соответствуют указанным выше (`/opt`, `/tmp`).

## Ограничения текущей фазы

- Нет TUN/packet path, пула туннелей, нескольких инстансов, `curl-impersonate` и проверок Gemini/YouTube captcha (в профиле `google` выполняется только проверка страны YouTube по `"GL"`; `lite` — liveness/exit trace и опциональный тест скорости).
- SOCKS5 Psiphon работает только с TCP (без UDP/QUIC); сервер может закрывать простаивающее соединение примерно через 30 секунд. Это ограничение самого SOCKS-пути, а не скриптов.
- Трафик самого Psiphon должен выходить в WAN напрямую. Если прозрачное проксирование Keenetic/XKeen/sing-box перехватывает трафик роутера, трафик Psiphon нужно исключить из перехвата средствами XKeen/sing-box — скрипты не меняют iptables/nft/ip rule и не настраивают маршруты. `psiphon doctor` лишь сообщает о признаках прокси-процессов и proxy-переменных.
- Установка/обновление требуют root, Entware `/opt`, `opkg`, `curl`, `ca-certificates` и не менее 50 МиБ свободного места; архитектуры — `aarch64`, `armv7`, `mipsel`, `mips`.
