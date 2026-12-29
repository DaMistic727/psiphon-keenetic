# Руководство по полевому тестированию `psiphon-keenetic` на Netcraze Ultra NC-1812

> **Статус:** Подготовлено после полного программного устранения 80 замечаний аудита (`A-01`–`A-80`).
> Все программные инварианты проверены локально под `dash`, в изолированной Linux/Alpine ВМ с BusyBox `ash` v1.37.0, через `go test -race` и в `qemu-user` для 4 архитектур (`aarch64`, `armv7`, `mipsel`, `mips`).
> **Ни один результат моков, ВМ или QEMU не заменяет проверку на реальном оборудовании.**
> Интеграция Keenetic/Netcraze NDM Proxy (`sbin/psiphon-ndm`) сохраняет статус **`experimental`** до успешного прохождения сценариев `T-16`–`T-19` на реальном роутере.

## Целевая платформа

| Параметр | Значение |
| --- | --- |
| Модель роутера | **Netcraze Ultra NC-1812** |
| Архитектура CPU | **ARM64 (`aarch64`)** |
| Оперативная память | **1 ГБ RAM** |
| Накопитель Entware | **USB Samsung Fit Plus 64 ГБ** (`/opt`) |
| Соседние сетевые сервисы | **`awg-manager`**, **`FIRC`** (должны оставаться полностью нетронутыми) |
| Компонент прошивки для `T-16`–`T-19` | **Proxy Client (`proxy`)** (проверяется перед записью в NDM) |

## Разделение проверок: стенд / QEMU vs физический роутер

| Категория | Проверено программно (macOS `dash`, Alpine BusyBox `ash`, Go `-race`, 4-arch QEMU) | Требует проверки на Netcraze Ultra NC-1812 |
| --- | --- | --- |
| Логика shell, POSIX/BusyBox `ash`, `shellcheck -s sh` | Полностью (`tests/run-all.sh` на `dash` и Alpine `ash`, включая stock BusyBox `tar`) | Повторный smoke-тест на конкретном BusyBox и ядре NetcrazeOS (`T-12`) |
| Go `psiphon-probe` (`uTLS`, HTTP/2, редиректы, лимиты) | Полностью (`go test -race`, 4-arch static build + QEMU `--version`) | Реальные ответы YouTube/Gemini/AI Studio через живой туннель (`T-22`) |
| Транзакции, recovery, rollback, multi-instance, удаление | Полностью в изолированных `PSIPHON_ROOT` + реальные сокеты Linux `/proc/<pid>/fd` | Холодный старт `rc.unslung` с USB, реальный `opkg`, сбой питания/USB (`T-01`, `T-03`, `T-04`, `T-07`) |
| Процессы, сигналы, PID reuse, монотонные часы, lock-файлы | Полностью в Linux `/proc` (`lima-firc` Alpine 6.12) | Реальные `ps`, `/proc/uptime`, cron PATH, длительный 24-ч прогон (`T-08`–`T-12`, `T-25`) |
| NDM `Proxy<N>`, `ndmc`, политики маршрутизации | Только mock `ndmc` (проверены парсинг, таймаут, lock, отказ при ошибке чтения/save) | Реальный `ndmc`, `system configuration save`, политики LAN, отсутствие петли, сосуществование с `awg-manager` и `FIRC` (`T-16`–`T-19`) |
| Внешний `psiphon-tunnel-core` и живая сеть | Контрактные тесты на заглушках и реальный ELF `--version` в QEMU | Реальный bootstrap, WAN drop/DHCP смена, DNS/SOCKS трафик, `T-13`–`T-15`, `T-24` |

## Обязательная подготовка и резервное копирование (ДО `T-01`)

Выполните на роутере по SSH **до любых изменений**:

```sh
# 1. Зафиксировать исходные метаданные среды
mkdir -p /opt/root/psiphon-field-backup
{
    uname -a
    date -u '+%Y-%m-%dT%H:%M:%SZ'
    cat /proc/uptime
    free -k 2>/dev/null || cat /proc/meminfo | head -n 5
    df -h /opt /tmp
    mount | grep -E '/opt|/tmp'
    busybox | head -n 1
    for t in sh awk sed grep curl tar mktemp ps timeout flock cmp stat; do
        printf '%s -> %s\n' "$t" "$(command -v "$t" 2>/dev/null || echo MISSING)"
    done
} > /opt/root/psiphon-field-backup/env-baseline.txt

# 2. Экспортировать конфигурацию NDM (плюс сохранить startup-config через Web UI!)
ndmc -c "show running-config" > /opt/root/psiphon-field-backup/ndm-running-before.cfg
ndmc -c "show version" > /opt/root/psiphon-field-backup/ndm-version.txt

# 3. Зафиксировать состояние соседних сервисов (awg-manager, FIRC) и слушателей
ps w > /opt/root/psiphon-field-backup/ps-before.txt
ip rule show > /opt/root/psiphon-field-backup/ip-rule-before.txt
ip route show table all > /opt/root/psiphon-field-backup/ip-route-before.txt
cat /proc/net/tcp > /opt/root/psiphon-field-backup/tcp-before.txt
cat /proc/net/tcp6 > /opt/root/psiphon-field-backup/tcp6-before.txt

# 4. Снимок существующих файлов psiphon (если ранее был установлен)
tar -czf /opt/root/psiphon-field-backup/psiphon-opt-before.tar.gz \
    /opt/etc/psiphon /opt/var/lib/psiphon /opt/lib/psiphon /opt/etc/init.d/S99psiphon 2>/dev/null || true
```

**Правила безопасности на время испытаний:**
- Имейте отдельный административный доступ к роутеру (SSH/Web UI с устройства, **не входящего** ни в одну тестовую политику маршрутизации).
- **Немедленно прекратите испытание** при изменении чужого `Proxy<N>`, остановке `awg-manager`/`FIRC`, потере SSH или аномальном росте RAM/CPU.
- Не публикуйте `ndm-running-before.cfg`, `CUSTOM_CHECK_URL` с токенами, cookies или реальные публичные IP в открытых тикетах.

---

## Группа 1 · Установка, обновление и восстановление (`T-01` — `T-06`)

### T-01 · Чистый `/opt` и проверка зависимостей (`A-48`, `A-49`, `A-50`, `A-73`)
- **Локально проверено:** `tests/test_audit_download_install.sh`, `tests/test_v021_busybox.sh` (`dash` + Alpine `ash` + BusyBox `tar`).
- **На роутере проверить:** реальный Entware `opkg`, CA-цепочка `/opt/etc/ssl/certs/ca-certificates.crt`, BusyBox `tar` с `gzip` и `curl --proto '=https' --proto-redir '=https'`.
- **Предварительные условия:** доступ к `https://github.com/DaMistic727/psiphon-keenetic/releases`; свободное место в `/opt` >= 100 МБ и `/tmp` >= 30 МБ.
- **Команды:**
  ```sh
  # Проверить наличие curl, CA и opkg
  ls -la /opt/bin/opkg /opt/bin/curl /opt/etc/ssl/certs/ca-certificates.crt
  # Безопасная загрузка и проверка install.sh (как в README.md — с независимо
  # проверенным SHA-256 со страницы релиза GitHub, без curl | sh)
  VER="0.4.0" # или целевая версия релиза
  INSTALL_SHA256="<вставьте SHA-256 для install.sh из SHA256SUMS релиза v${VER}>"
  D=$(mktemp -d /tmp/psiphon-install.XXXXXX)
  curl -q -fsSL --proto '=https' --proto-redir '=https' -o "$D/install.sh" \
      "https://github.com/DaMistic727/psiphon-keenetic/releases/download/v${VER}/install.sh"
  printf '%s  %s\n' "$INSTALL_SHA256" "$D/install.sh" | sha256sum -c -
  sh "$D/install.sh" --non-interactive --version "$VER"
  rm -rf "$D"
  psiphon doctor
  ```
- **Ожидаемый результат:** SHA-256 `install.sh` сходится, установщик определяет `aarch64`, проверяет SHA-256 архива, устанавливает только нужные пакеты (`ca-bundle`, `curl`), сервис запускается.
- **Критерии успешности:** `psiphon doctor` без `FAIL`, `uname -m` совпадает с `ARCH=aarch64` в `/opt/lib/psiphon/*/manifest`.
- **Признаки неисправности:** `opkg` сбой проглочен, распаковка без проверки контрольной суммы, ошибки `tar`/`gzip` или `curl: option --proto`.
- **Восстановление:** `psiphon uninstall --yes` (или восстановление `/opt/root/psiphon-field-backup/psiphon-opt-before.tar.gz`).

### T-02 · Загрузка, подмена контрольной суммы и опциональный `psiphon-probe` (`A-48`, `A-49`, `A-50`, `A-67`, `A-70`)
- **Локально проверено:** `tests/test_audit_download_install.sh`, `tests/test_v013_workflow.sh`, `tests/test_p3_update.sh`.
- **На роутере проверить:** реальный HTTPS-редирект GitHub Releases (`github.com` -> `objects.githubusercontent.com`) с `--proto '=https' --proto-redir '=https'`, установку `psiphon-probe` с проверкой SHA-256.
- **Предварительные условия:** выполнен `T-01`.
- **Команды:**
  ```sh
  # Проверить, что испорченная сумма останавливает установку до распаковки
  VER=$(cat /opt/lib/psiphon/current)
  ASSET="psiphon-probe-${VER}-aarch64.tar.gz"
  BASE="https://github.com/DaMistic727/psiphon-keenetic/releases/download/v${VER}"
  D=$(mktemp -d /tmp/psiphon-probe-bad.XXXXXX)
  curl -q -fsSL --proto '=https' --proto-redir '=https' -o "$D/SHA256SUMS" "${BASE}/SHA256SUMS"
  printf '0000000000000000000000000000000000000000000000000000000000000000  %s\n' "$ASSET" > "$D/BADSUM"
  curl -q -fsSL --proto '=https' --proto-redir '=https' -o "$D/$ASSET" "${BASE}/${ASSET}"
  (cd "$D" && sha256sum -c BADSUM) ; echo "bad_rc=$?"
  # Проверить реальную сумму и установить psiphon-probe (совместимо со stock BusyBox tar)
  (cd "$D" && grep "  ${ASSET}\$" SHA256SUMS | sha256sum -c -)
  gzip -dc "$D/$ASSET" | tar -xf - -C "$D"
  cp "$D/psiphon-probe-${VER}-aarch64/psiphon-probe" /opt/sbin/psiphon-probe.tmp
  chmod 755 /opt/sbin/psiphon-probe.tmp
  mv -f /opt/sbin/psiphon-probe.tmp /opt/sbin/psiphon-probe
  rm -rf "$D"
  /opt/sbin/psiphon-probe --version
  psiphon probe status
  ```
- **Ожидаемый результат:** `bad_rc=1`; настоящая сумма сходится; `/opt/sbin/psiphon-probe --version` печатает версию без ошибок ABI/FPU.
- **Критерии успешности:** `bad_rc != 0`, чистый вывод `psiphon probe status` (`binary=installed`).
- **Признаки неисправности:** `Illegal instruction`, отсутствие `VERSION` в `SHA256SUMS`, зависание или обход HTTPS.
- **Восстановление:** `rm -f /opt/sbin/psiphon-probe` и `rm -rf /tmp/psiphon-probe-bad.*`.

### T-03 · Восстановление прерванной транзакции (`A-02`, `A-06`, `A-09`, `A-30`, `A-33`, `A-34`, `A-35`)
- **Локально проверено:** `tests/test_audit_transactions.sh`, `tests/test_audit_upgrade_readiness.sh` (`dash` + Alpine `ash`).
- **На роутере проверить:** поведение `psiphon update --check`, `psiphon update` и `/opt/etc/init.d/S99psiphon start` на реальной файловой системе USB при наличии файла `/opt/lib/psiphon/.transaction`.
- **Предварительные условия:** установленная рабочая версия, снят бэкап `psiphon-opt-before.tar.gz`.
- **Команды:**
  ```sh
  CUR=$(cat /opt/lib/psiphon/current)
  # Имитировать незавершённую транзакцию (реальная схема v2: op/phase/from/to/...)
  cat > /opt/lib/psiphon/.transaction <<EOF
  version=2
  op=update
  phase=activating
  from=$CUR
  to=$CUR
  backup=
  was_running=1
  running_instances=
  fresh=0
  settings_existed=1
  data_existed=1
  settings_snapshot=0
  EOF
  rm -f /opt/sbin/psiphon-ndm
  psiphon update --check ; echo "check_rc=$?"
  ls -la /opt/lib/psiphon/.transaction
  /opt/etc/init.d/S99psiphon start
  ls -la /opt/sbin/psiphon-ndm
  test ! -e /opt/lib/psiphon/.transaction && echo "recovered_ok"
  ```
- **Ожидаемый результат:** `update --check` предупреждает о незавершённой транзакции и **не** удаляет `.transaction`; `S99psiphon start` восстанавливает недостающую ссылку `/opt/sbin/psiphon-ndm` и удаляет `.transaction`.
- **Критерии успешности:** `recovered_ok`, все ссылки в `/opt/bin` и `/opt/sbin` указывают на `/opt/lib/psiphon/$CUR/...`, `psiphon doctor` чист.
- **Признаки неисправности:** `update --check` молча удалил `.transaction`, ссылка `psiphon-ndm` не восстановлена, настройки `default` повреждены.
- **Восстановление:** удалить тестовый `.transaction` и выполнить `sh "$D/install.sh" --non-interactive --force --version "$CUR"` с проверенным `install.sh`.

### T-04 · Многопрофильное обновление и откат (`A-02`, `A-06`, `A-08`, `A-09`, `A-36`)
- **Локально проверено:** `tests/test_audit_transactions.sh`, `tests/test_audit_upgrade_readiness.sh`, `tests/test_p2_multi_instance.sh`.
- **На роутере проверить:** реальный рестарт `default` + запущенного `test1` и сохранение остановленного `stopped1` при `psiphon update --force`, плюс проверку реального loopback SOCKS LISTEN каждого профиля.
- **Предварительные условия:** выполнен `T-01`, `default` запущен на `10810`.
- **Команды:**
  ```sh
  psiphon instance create test1 --socks-port 10821 --profile lite --gomemlimit 64MiB
  psiphon instance create stopped1 --socks-port 10822 --profile lite --autostart 0 --gomemlimit 64MiB
  psiphon -i test1 start
  psiphon instance list
  # Зафиксировать PID до обновления
  P_DEF=$(cat /tmp/psiphon/run/supervisor.pid)
  P_T1=$(cat /tmp/psiphon/instances/test1/run/supervisor.pid)
  psiphon update --force
  psiphon instance list
  echo "default: old=$P_DEF new=$(cat /tmp/psiphon/run/supervisor.pid)"
  echo "test1: old=$P_T1 new=$(cat /tmp/psiphon/instances/test1/run/supervisor.pid)"
  ```
- **Ожидаемый результат:** `default` и `test1` перезапущены (новые PID), оба слушают `127.0.0.1:10810` и `127.0.0.1:10821`, `stopped1` остаётся в состоянии `stopped`, настройки всех трёх профилей сохранены.
- **Критерии успешности:** оба активных профиля живы с новыми PID и реальными слушателями; `stopped1` не запущен; `psiphon doctor` и `psiphon -i test1 doctor` без `FAIL`.
- **Признаки неисправности:** `test1` не перезапустился (старый PID), `stopped1` самопроизвольно запустился, настройки `test1` перезаписаны настройками `default`.
- **Восстановление:** `psiphon instance delete test1 --yes; psiphon instance delete stopped1 --yes`.

### T-05 · Настройки со спецсимволами, пулами и конфликтующими профилями (`A-05`, `A-07`, `A-16`, `A-17`, `A-31`, `A-32`, `A-51`, `A-52`)
- **Локально проверено:** `tests/test_audit_config_safety.sh`, `tests/test_audit_instance_lifecycle.sh`, `tests/test_audit_ports_isolation.sh`.
- **На роутере проверить:** реальный BusyBox `awk` на `set_setting` с обратным слешем (`\`), отсутствие globbing в каталоге с файлами `DE`/`NL`.
- **Предварительные условия:** запущен `default`.
- **Команды:**
  ```sh
  # Проверка неизвестного профиля и переменной окружения
  psiphon -i ghost99 config set SOCKS_PORT 10899 ; echo "ghost_rc=$?"
  PSIPHON_INSTANCE='../bad' psiphon status ; echo "badenv_rc=$?"
  # Проверка конфликта SEEK_GL_RU=1 и WATCHDOG_PROFILE=ai
  psiphon config set WATCHDOG_PROFILE ai
  psiphon config set SEEK_GL_RU 1 ; echo "conflict_rc=$?"
  psiphon config set WATCHDOG_PROFILE lite
  # Проверка literal backslash в CUSTOM_CHECK_EXPECT_SUBSTR (BusyBox awk ENVIRON)
  psiphon config set CUSTOM_CHECK_EXPECT_SUBSTR 'a\nb'
  grep '^CUSTOM_CHECK_EXPECT_SUBSTR=' /opt/etc/psiphon/settings.conf
  psiphon config set CUSTOM_CHECK_EXPECT_SUBSTR ''
  ```
- **Ожидаемый результат:** `ghost_rc != 0` (каталог `/opt/etc/psiphon/instances/ghost99` не создан), `badenv_rc=2`, `conflict_rc != 0`, строка в `settings.conf` содержит буквально `a\nb` (без переноса строки).
- **Критерии успешности:** все 4 проверки соответствуют ожидаемому; `psiphon doctor` без ошибок.
- **Признаки неисправности:** перенос строки в `settings.conf`, создание `ghost99`, принятие `SEEK_GL_RU=1` при `WATCHDOG_PROFILE=ai`.
- **Восстановление:** `rm -rf /opt/etc/psiphon/instances/ghost99`; `psiphon config set WATCHDOG_PROFILE lite`.

### T-06 · Удаление профиля и пакетный `uninstall --keep-config` (`A-01`, `A-14`, `A-25`, `A-60`, `A-74`)
- **Локально проверено:** `tests/test_audit_p0_uninstall.sh`, `tests/test_audit_ndm_transactions.sh`.
- **На роутере проверить:** изоляцию `psiphon -i <name> uninstall`, архивацию `--keep-config` вне `/opt/etc/psiphon/instances`, сохранность `awg-manager` и `FIRC`.
- **Предварительные условия:** созданы `default` и `tmpdel` (`10823`).
- **Команды:**
  ```sh
  psiphon instance create tmpdel --socks-port 10823 --profile lite
  psiphon -i tmpdel uninstall --yes ; echo "scoped_uninstall_rc=$?"
  test -d /opt/etc/psiphon/instances/tmpdel && echo "tmpdel_intact"
  psiphon instance delete tmpdel --yes --keep-config
  test ! -d /opt/etc/psiphon/instances/tmpdel && echo "removed_from_registry"
  ls -la /opt/etc/psiphon/.saved-instances/tmpdel/settings.conf
  psiphon instance list
  ```
- **Ожидаемый результат:** `psiphon -i tmpdel uninstall` отказывает (нельзя глобально удалить пакет при `-i <name>`); `instance delete tmpdel --yes --keep-config` переносит настройки в `.saved-instances/tmpdel/` и убирает `tmpdel` из `instance list` и автозапуска; `default` продолжает работать.
- **Критерии успешности:** `scoped_uninstall_rc=2`, `tmpdel_intact`, `removed_from_registry`, `default` PID не изменился.
- **Признаки неисправности:** удаление `default`, оставление `tmpdel` в `instance list`, изменение процессов `awg-manager`/`FIRC`.
- **Восстановление:** `rm -rf /opt/etc/psiphon/.saved-instances/tmpdel /opt/var/lib/psiphon/.saved-instances/tmpdel`.

---

## Группа 2 · Процессы и интеграция с Entware (`T-07` — `T-12`)

### T-07 · Холодный старт `rc.unslung` и запуск из cron (`A-10`, `A-33`, `A-54`)
- **Локально проверено:** `tests/test_audit_upgrade_readiness.sh`, `tests/test_audit_routing_privacy.sh`.
- **На роутере проверить:** реальный порядок `S*` при перезагрузке NC-1812 с USB Samsung Fit Plus, независимый автозапуск именованного профиля при `default AUTOSTART_ENABLED=0`, и запуск `psiphon-watchdogd --once` с коротким cron `PATH=/bin:/usr/bin`.
- **Предварительные условия:** резервная копия готова; `default` установлен.
- **Команды:**
  ```sh
  # 1. Тест короткого cron PATH без перезагрузки
  env -i PATH=/bin:/usr/bin HOME=/root /opt/sbin/psiphon-watchdogd --once ; echo "cron_once_rc=$?"
  # 2. Тест независимого автозапуска при AUTOSTART_ENABLED=0 у default
  psiphon instance create boot1 --socks-port 10824 --autostart 1
  psiphon config set AUTOSTART_ENABLED 0
  /opt/etc/init.d/S99psiphon stop
  # Имитировать вызов Entware rc.unslung ($0=rc.unslung, sourcing S99psiphon)
  sh -c 'set -- start; . /opt/etc/init.d/S99psiphon' rc.unslung
  psiphon instance list
  # 3. Опционально: реальная перезагрузка роутера и повторная проверка psiphon instance list
  ```
- **Ожидаемый результат:** в коротком `PATH` находится `/opt/bin/curl` (нет ошибки `curl not found`); при `S99psiphon start rc.unslung` профиль `default` остаётся `stopped`, а `boot1` запускается и работает.
- **Критерии успешности:** `boot1` в состоянии `running`, `default` в `stopped`, `awg-manager` и `FIRC` работают штатно.
- **Признаки неисправности:** `boot1` не стартовал из-за `AUTOSTART_ENABLED=0` у `default`; `cron_once_rc=3` с `curl not found`.
- **Восстановление:** `psiphon config set AUTOSTART_ENABLED 1; psiphon instance delete boot1 --yes; psiphon start`.

### T-08 · Проверка личности процесса, гонки и орфаны (`A-11`, `A-27`, `A-37`, `A-38`, `A-75`, `A-76`)
- **Локально проверено:** `tests/test_audit_locks_pids.sh`, `tests/test_static.sh` (`dash` + Alpine `ash`).
- **На роутере проверить:** реальный `/proc/<pid>/cmdline`, `/proc/<pid>/environ`, `/proc/<pid>/stat` под ядром NetcrazeOS, отсутствие убийства чужого `psiphon-watchdog` при `stop` другого профиля.
- **Предварительные условия:** запущен `default` и создан `iso1` (`10825`).
- **Команды:**
  ```sh
  psiphon instance create iso1 --socks-port 10825
  psiphon -i iso1 start
  # Параллельный двойной прямой запуск supervisor не должен порождать 2-й клиент
  /opt/sbin/psiphon-supervisor >/dev/null 2>&1 &
  sleep 2
  ps w | grep -E 'psiphon-(supervisor|tunnel-core)' | grep -v grep
  # Запуск проверки в iso1 и одновременная остановка default
  psiphon -i iso1 check &
  P_CHK=$!
  psiphon stop
  wait "$P_CHK" ; echo "iso1_check_rc=$?"
  psiphon -i iso1 status --kv | grep -E '^(instance|state|service.running|client.running)='
  ```
- **Ожидаемый результат:** ровно по одному `supervisor` и `psiphon-tunnel-core` на профиль; остановка `default` не убивает `iso1` и не обрывает его `psiphon-watchdog`.
- **Критерии успешности:** `iso1` `service.running=1`, `client.running=1`; нет дубликатов `psiphon-tunnel-core`.
- **Признаки неисправности:** два `psiphon-tunnel-core` на одном порту, обрыв `iso1` при `psiphon stop`.
- **Восстановление:** `psiphon instance delete iso1 --yes; psiphon start`.

### T-09 · Сигналы, завершение и отсутствие zombie-процессов (`A-37`, `A-38`, `A-56`, `A-57`, `A-75`)
- **Локально проверено:** `tests/test_audit_signals_stop.sh` (`dash` + Alpine `ash`).
- **На роутере проверить:** `TERM`/`INT`/`HUP`/`USR1`/`USR2`, отсутствие накопления zombie (`Z`) и висячих `sleep`/`curl`.
- **Предварительные условия:** `default` запущен.
- **Команды:**
  ```sh
  # 1. Ротация по USR1 (через psiphon rotate)
  G1=$(cat /tmp/psiphon/run/generation)
  psiphon rotate
  G2=$(cat /tmp/psiphon/run/generation)
  echo "generation: $G1 -> $G2"
  # 2. Отмена psiphon-watchdogd --once сигналом TERM
  /opt/sbin/psiphon-watchdogd --once &
  P_WD=$!
  sleep 1
  kill -TERM "$P_WD" 2>/dev/null || true
  wait "$P_WD" ; echo "wd_term_rc=$?"
  # 3. Остановка и проверка отсутствия остатков/зомби
  psiphon stop
  ps w | grep -E 'psiphon-(supervisor|tunnel-core|watchdog|run|check-)' | grep -v grep || echo "clean_procs"
  sed 's/^.*) //' /proc/[0-9]*/stat 2>/dev/null | awk '$1 == "Z"' | wc -l
  ```
- **Ожидаемый результат:** `G2 = G1 + 1`, прерванный `watchdogd --once` возвращает ненулевой код сигнала (не `0`), после `psiphon stop` — `clean_procs` и нет новых зомби.
- **Критерии успешности:** `G2 > G1`, `clean_procs`, отсутствие зомби от `psiphon-*`.
- **Признаки неисправности:** оставшиеся `curl`/`sleep`/`psiphon-tunnel-core` после `psiphon stop`, `wd_term_rc=0`.
- **Восстановление:** `psiphon start`.

### T-10 · Монотонные часы и backoff при скачке системного времени (`A-37`, `A-39`, `A-56`)
- **Локально проверено:** `tests/test_audit_signals_stop.sh` (перевод `date` без влияния на `mono_now()` из `/proc/uptime`).
- **На роутере проверить:** читаемость и формат `/proc/uptime` в NetcrazeOS (целая часть секунд до точки) — **не меняйте реальное время рабочего роутера** (это нарушит TLS и `awg-manager`); проверьте чтение монотонных часов и штатный `psiphon restart`.
- **Предварительные условия:** `default` запущен.
- **Команды:**
  ```sh
  cat /proc/uptime
  awk '{ sub(/\..*/, "", $1); print $1 }' /proc/uptime
  T0=$(awk '{ sub(/\..*/, "", $1); print $1 }' /proc/uptime)
  psiphon restart
  T1=$(awk '{ sub(/\..*/, "", $1); print $1 }' /proc/uptime)
  echo "restart_elapsed_mono=$((T1 - T0))s"
  ```
- **Ожидаемый результат:** `/proc/uptime` отдаёт чистое целое число секунд, `psiphon restart` укладывается в несколько секунд.
- **Критерии успешности:** корректный парсинг `/proc/uptime`, быстрый чистый рестарт.
- **Признаки неисправности:** нечитаемый `/proc/uptime`, зависание остановки на десятки секунд.
- **Восстановление:** не требуется.

### T-11 · Ограничение tmpfs, ошибки записи и конкурентная ротация логов (`A-27`, `A-38`, `A-40`, `A-65`, `A-66`)
- **Локально проверено:** `tests/test_audit_locks_pids.sh`, `tests/test_audit_watchdog_scheduler.sh`, `tests/test_audit_resources.sh`.
- **На роутере проверить:** реальный объём `/tmp` и поведение ротации логов на tmpfs роутера.
- **Предварительные условия:** `default` запущен.
- **Команды:**
  ```sh
  df -h /tmp /opt
  ls -la /tmp/psiphon/log /tmp/psiphon/state /tmp/psiphon/run
  # Проверить права каталогов (700) и отсутствие зависших .rotate.lock
  stat -c '%a %n' /tmp/psiphon/run /tmp/psiphon/state /tmp/psiphon/log /opt/etc/psiphon/psiphon.config
  test ! -e /tmp/psiphon/log/.rotate.lock && echo "no_stale_rotate_lock"
  ```
- **Ожидаемый результат:** приватные каталоги имеют режим `700`, `psiphon.config` — `600`, нет зависших `.rotate.lock` или `*.tmp.*`.
- **Критерии успешности:** корректные права доступа и отсутствие временных хвостов.
- **Признаки неисправности:** права `755`/`644` на приватных файлах, незакрытые `.tmp.*` или `.rotate.lock`.
- **Восстановление:** не требуется.

### T-12 · Проверка системных утилит и прав на прошивке NC-1812 (`A-05`, `A-38`, `A-50`, `A-54`, `A-66`, `A-73`, `A-75`)
- **Локально проверено:** Alpine BusyBox v1.37.0 `ash` + `tests/test_v021_busybox.sh` + `tests/test_static.sh`.
- **На роутере проверить:** все реальные бинарники/апплеты на NC-1812 (`ps`, `mktemp -d`, `tail -c`, `tar -xzf`, `awk`, `sed`, `grep`, `cmp -s`, `stat -c`, `curl -q --proto '=https'`).
- **Предварительные условия:** SSH-доступ.
- **Команды:**
  ```sh
  D=$(mktemp -d /tmp/t12.XXXXXX)
  printf 'abc\n' > "$D/a"
  cp "$D/a" "$D/b"
  cmp -s "$D/a" "$D/b" && echo "cmp_ok"
  stat -c '%i:%a:%Y' "$D/a"
  tail -c 2 "$D/a" | wc -c
  ps -o pid=,stat=,args= 2>/dev/null | head -n 3 || ps w | head -n 3
  curl -q --version | head -n 3
  rm -rf "$D"
  # Проверка A-66: повторный restart при неизменных настройках не меняет inode psiphon.config!
  I1=$(stat -c '%i:%Y' /opt/etc/psiphon/psiphon.config)
  psiphon restart
  I2=$(stat -c '%i:%Y' /opt/etc/psiphon/psiphon.config)
  echo "psiphon.config inode:mtime before=$I1 after=$I2"
  ```
- **Ожидаемый результат:** `cmp_ok`, `stat -c` работает, `I1 == I2` (ни одной лишней записи на USB Samsung Fit Plus при рестарте без смены настроек!).
- **Критерии успешности:** `I1 = I2`, все утилиты отработали без ошибок флагов.
- **Признаки неисправности:** `stat: unrecognized option`, изменение inode/mtime `psiphon.config` при неизменных настройках.
- **Восстановление:** `rm -rf /tmp/t12.*`.

---

## Группа 3 · Прокси, маршрутизация и NDM (`T-13` — `T-19`)

### T-13 · Слушатели loopback и портовые конфликты (`A-12`, `A-13`, `A-22`, `A-36`)
- **Локально проверено:** `tests/test_audit_ports_isolation.sh`, `tests/test_audit_upgrade_readiness.sh`.
- **На роутере проверить:** реальные сокеты в `/proc/net/tcp` и `/proc/net/tcp6`, отсутствие `0.0.0.0`/`::` слушателей, реальный отказ при попытке назначить занятый порт (например, порт `awg-manager` или `default` 10810).
- **Предварительные условия:** `default` запущен на `10810`.
- **Команды:**
  ```sh
  psiphon status --kv | grep -E '^(state|listener\.port|listener\.state)='
  # Проверить /proc/net/tcp и tcp6 для порта 10810 (hex 2A3A)
  grep -i ':2A3A ' /proc/net/tcp /proc/net/tcp6 2>/dev/null || true
  # Проверка SOCKS5 handshake по loopback
  curl -q -sS --max-time 15 --socks5-hostname 127.0.0.1:10810 --noproxy '' https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc)='
  # Попытка создать экземпляр на занятом порту 10810 должна завершиться отказом
  psiphon instance create dup --socks-port 10810 ; echo "dup_rc=$?"
  ```
- **Ожидаемый результат:** `listener.state=loopback`, в `/proc/net/tcp` только `0100007F:2A3A` (нет `00000000:2A3A`), `dup_rc != 0`, `curl` через SOCKS5 возвращает выходной `ip` и `loc`.
- **Критерии успешности:** только `127.0.0.1` (нет открытого прокси на LAN/WAN), `dup_rc != 0`.
- **Признаки неисправности:** `00000000:2A3A` (wildcard!), отказ `curl --socks5-hostname`, создание `dup`.
- **Восстановление:** `psiphon instance delete dup --yes 2>/dev/null || true`.

### T-14 · Проверки через SOCKS5, обход `NO_PROXY` и приватность отчёта (`A-20`, `A-21`, `A-54`, `A-55`)
- **Локально проверено:** `tests/test_audit_routing_privacy.sh` (`dash` + Alpine `ash`).
- **На роутере проверить:** отсутствие обхода SOCKS5 при установленном `NO_PROXY='*'` и корректное маскирование `CUSTOM_CHECK_URL` в `psiphon report`.
- **Предварительные условия:** `default` запущен.
- **Команды:**
  ```sh
  # При заведомо недоступном SOCKS-порту 127.0.0.1:1 и NO_PROXY='*' проверка НЕ должна идти напрямую в WAN
  NO_PROXY='*' no_proxy='*' /opt/sbin/psiphon-check-custom --socks 127.0.0.1:1 \
      --url https://www.cloudflare.com/cdn-cgi/trace --expect-code 200 ; echo "noproxy_rc=$?"
  # Проверка маскирования CUSTOM_CHECK_URL в отчёте
  psiphon config set CUSTOM_CHECK_URL 'https://example.com/secret?token=TEST_MASK_123'
  psiphon report --output /tmp/t14-report.txt --force
  grep -n 'TEST_MASK_123' /tmp/t14-report.txt && echo "LEAK!" || echo "masked_ok"
  grep -E '^CUSTOM_CHECK_URL[[:space:]]+\[redacted\]' /tmp/t14-report.txt
  rm -f /tmp/t14-report.txt
  psiphon config set CUSTOM_CHECK_URL ''
  ```
- **Ожидаемый результат:** `noproxy_rc=2` (inconclusive/ошибка подключения к закрытому SOCKS, НЕ `0`!), `masked_ok`, в отчёте `CUSTOM_CHECK_URL [redacted]`.
- **Критерии успешности:** `noproxy_rc != 0`, нет утечки `TEST_MASK_123`.
- **Признаки неисправности:** `noproxy_rc=0` (прямой запрос в обход SOCKS!), наличие `TEST_MASK_123` в отчёте.
- **Восстановление:** `rm -f /tmp/t14-report.txt; psiphon config set CUSTOM_CHECK_URL ''`.

### T-15 · Потеря WAN, смена сети и восстановление канала (`A-29`, `A-36`, `A-39`, `A-40`, `A-55`)
- **Локально проверено:** `tests/test_p0_watchdog.sh`, `tests/test_p1_watchdog2.sh`, `tests/test_audit_watchdog_scheduler.sh`.
- **На роутере проверить:** временное отключение WAN (в удобное окно обслуживания) и восстановление; убедиться, что `UPSTREAM_DOWN` не раскручивает бесконечные ротации.
- **Предварительные условия:** `default` запущен (`CONNECTED`), записать текущие `generation` и `hour_rotations`.
- **Команды:**
  ```sh
  psiphon status --kv | grep -E '^(state|client\.generation|tunnel\.last_result)='
  cat /tmp/psiphon/state/watchdogd.state
  # Отключить WAN на 2-3 минуты (физически или через Web UI), затем дождаться 1-2 циклов watchdog:
  psiphon check ; echo "during_wan_down_rc=$?"
  psiphon status --kv | grep -E '^(state|tunnel\.error_class|client\.generation)='
  # Вернуть WAN, дождаться восстановления (до 90с):
  psiphon wait --timeout 120
  psiphon status --strict ; echo "after_wan_up_rc=$?"
  ```
- **Ожидаемый результат:** при отсутствии WAN: `state=UPSTREAM_DOWN`, `during_wan_down_rc=2`, `generation` **не** растёт в бесконечном цикле; после возврата WAN сервис восстанавливается до `CONNECTED` (`after_wan_up_rc=0`).
- **Критерии успешности:** отсутствие лишних ротаций на WAN outage и чистое авто-восстановление.
- **Признаки неисправности:** непрерывные рестарты/ротации при мёртвом WAN, залипание в `UPSTREAM_DOWN` после восстановления интернета.
- **Восстановление:** `psiphon restart` при необходимости.

### T-16 · NDM только чтение (`ndm status`, без записи) (`A-03`, `A-04`, `A-22`, `A-23`, `A-24`, `A-53`, `A-62`, `A-63`)
- **Локально проверено:** `tests/test_audit_ndm_ownership.sh`, `tests/test_audit_ndm_transactions.sh`, `tests/test_p2_ndm_proxy.sh` (на mock `ndmc`).
- **На роутере проверить:** реальный формат ответа `ndmc` на NetcrazeOS, наличие компонента `proxy`, обнаружение `awg-manager`/`FIRC`, отсутствие ошибок и зависаний.
- **Предварительные условия:** бэкап `ndm-running-before.cfg` снят; **НЕ запускайте `T-17`, пока `T-16` полностью не пройден!**
- **Команды:**
  ```sh
  psiphon ndm status ; echo "ndm_status_rc=$?"
  /opt/sbin/psiphon-ndm ; echo "bare_rc=$?"
  ndmc -c "show running-config" > /tmp/ndm-after-t16.cfg
  diff -u /opt/root/psiphon-field-backup/ndm-running-before.cfg /tmp/ndm-after-t16.cfg && echo "ndm_unchanged"
  rm -f /tmp/ndm-after-t16.cfg
  ```
- **Ожидаемый результат:** `ndm_status_rc=0`, `bare_rc=0`, вывод содержит `experimental=1`, `ndmc=available`, реальную `os_version`, `proxy_component=1` (если компонент Proxy Client установлен), `coexisting=...` включает `awg-manager` и `firc`; `ndm_unchanged`.
- **Критерии успешности:** достоверное определение статуса, `diff` пустой, команда завершается быстро (не упирается в таймаут).
- **Признаки неисправности:** `proxy_component=0` при установленном компоненте (указать вывод `ndmc -c "show version"` и `ndmc -c "show components"`), зависание, изменение `running-config`.
- **Восстановление:** не требуется (операция только чтения).

### T-17 · NDM с записью (`setup`, идемпотентность, `remove`) (`A-03`, `A-04`, `A-22`–`A-25`, `A-53`, `A-63`)
- **Локально проверено:** `tests/test_audit_ndm_ownership.sh`, `tests/test_audit_ndm_transactions.sh`, `tests/test_p2_ndm_proxy.sh`.
- **На роутере проверить:** реальную работу `psiphon ndm setup --yes`, `system configuration save`, нетронутость чужих `Proxy<N>` / `ip policy` / `ip global`, идемпотентность и чистое удаление `psiphon ndm remove --yes`.
- **Предварительные условия:** успешно пройден `T-16` с `capable=1`; есть резервная копия `startup-config` через Web UI; независимый SSH-доступ.
- **Команды:**
  ```sh
  ndmc -c "show running-config" > /tmp/ndm-t17-before.cfg
  psiphon ndm setup --yes ; echo "setup1_rc=$?"
  psiphon ndm status
  # Повторный setup должен быть строго идемпотентным (не создавать второй Proxy<N+1>)
  psiphon ndm setup --yes ; echo "setup2_rc=$?"
  ndmc -c "show running-config" > /tmp/ndm-t17-after.cfg
  diff -u /tmp/ndm-t17-before.cfg /tmp/ndm-t17-after.cfg || true
  # Убедиться, что добавлен ровно один интерфейс Proxy<N> с description "psiphon-keenetic (default)",
  # proxy protocol socks5, proxy upstream 127.0.0.1 10810, БЕЗ изменений в ip policy / ip global!
  # Очистка (если не переходите сразу к T-18):
  psiphon ndm remove --yes ; echo "remove1_rc=$?"
  psiphon ndm remove --yes ; echo "remove2_rc=$?"
  ndmc -c "show running-config" > /tmp/ndm-t17-removed.cfg
  diff -u /tmp/ndm-t17-before.cfg /tmp/ndm-t17-removed.cfg && echo "ndm_restored_clean"
  rm -f /tmp/ndm-t17-before.cfg /tmp/ndm-t17-after.cfg /tmp/ndm-t17-removed.cfg
  ```
- **Ожидаемый результат:** `setup1_rc=0`, `setup2_rc=0`, в `diff` ровно один новый `interface Proxy<N>` с `socks5` на `127.0.0.1 10810` и нулём правок в `ip policy`/`ip global`/чужих `Proxy*`; после `remove` конфиг возвращается в исходное состояние (`ndm_restored_clean`), повторный `remove` даёт `0`.
- **Критерии успешности:** идемпотентный `setup` и `remove`, ноль побочных изменений в `running-config`, сохранность через `system configuration save`.
- **Признаки неисправности:** дубликат `Proxy<N+1>`, задет чужой `Proxy*`, правки `ip policy`, ошибка `save` с `rc=0`.
- **Восстановление:** `psiphon ndm remove --yes`; в крайнем случае — восстановление `startup-config` через Web UI.

### T-18 · Тестовая политика LAN и проверка отсутствия петли маршрутизации (`A-20`, `A-22`, `A-25`)
- **Локально проверено:** запрет на автоматическое изменение политик проверен на mock `ndmc`.
- **На роутере проверить:** реальный трафик одного выделенного LAN-устройства через созданную вручную в Web UI политику с `Proxy<N>`, и отсутствие петли для собственного исходящего трафика `psiphon-tunnel-core`.
- **Предварительные условия:** выполнен `T-17` (`setup --yes`), есть отдельное тестовое LAN-устройство (например, смартфон), отличное от машины с SSH.
- **Команды и действия:**
  1. Снять снимок таблиц до добавления политики: `ip rule show > /tmp/t18-rule-before; ip route show table all > /tmp/t18-route-before`.
  2. В Web UI Netcraze (`Интернет -> Приоритеты подключений`) создать отдельную политику `PsiphonTest`, включить в неё **только** `Proxy<N>` и назначить на неё **только одно тестовое LAN-устройство** (не роутер!).
  3. С тестового LAN-устройства открыть `https://www.cloudflare.com/cdn-cgi/trace` и сравнить `ip=` с `psiphon status` `exit_ip`.
  4. На роутере выполнить `psiphon rotate`, дождаться `CONNECTED`, повторно проверить `ip=` на тестовом LAN-устройстве.
  5. Отдельно зафиксировать поведение TCP, UDP (например, QUIC/DNS) и IPv6 на тестовом устройстве (SOCKS5 в Psiphon — только TCP; отсутствие поддержки UDP не равно fail-closed блокировке).
  6. Удалить тестовое устройство из политики `PsiphonTest`, удалить `PsiphonTest` в Web UI, затем выполнить `psiphon ndm remove --yes`.
- **Ожидаемый результат:** TCP-трафик тестового устройства выходит через `exit_ip` Psiphon; после `psiphon rotate` выходной IP обновляется без пересоздания `Proxy<N>`; сам роутер не теряет WAN и не зацикливает `psiphon-tunnel-core` на собственный `Proxy<N>`.
- **Критерии успешности:** совпадение `exit_ip`, стабильный CPU/RAM, отсутствие routing loop.
- **Признаки неисправности:** рост CPU до 100%, обрыв туннеля при включении политики, попадание трафика роутера в `Proxy<N>`.
- **Восстановление:** удалить устройство из политики `PsiphonTest` в Web UI, удалить политику `PsiphonTest`, выполнить `psiphon ndm remove --yes`.

### T-19 · Сосуществование с `awg-manager` и `FIRC` (`A-11`, `A-15`, `A-25`, `A-37`)
- **Локально проверено:** изоляция процессов и ownership-проверки NDM проверены в тестах.
- **На роутере проверить:** отсутствие какого-либо влияния `psiphon` (`start`/`rotate`/`stop`/`ndm setup`/`ndm remove`) на работающие `awg-manager` и `FIRC`.
- **Предварительные условия:** `awg-manager` и `FIRC` активны на роутере.
- **Команды:**
  ```sh
  # Зафиксировать PID и интерфейсы awg-manager / FIRC до и после цикла psiphon
  ps w | grep -Ei 'awg|firc|wireguard|amnezia' | grep -v grep > /tmp/t19-before.txt
  ip link show > /tmp/t19-links-before.txt
  psiphon restart
  psiphon rotate
  psiphon stop
  psiphon start
  ps w | grep -Ei 'awg|firc|wireguard|amnezia' | grep -v grep > /tmp/t19-after.txt
  ip link show > /tmp/t19-links-after.txt
  diff -u /tmp/t19-before.txt /tmp/t19-after.txt && echo "neighbor_procs_untouched"
  diff -u /tmp/t19-links-before.txt /tmp/t19-links-after.txt && echo "neighbor_links_untouched"
  rm -f /tmp/t19-before.txt /tmp/t19-after.txt /tmp/t19-links-before.txt /tmp/t19-links-after.txt
  ```
- **Ожидаемый результат:** PID, интерфейсы и таблицы маршрутизации `awg-manager` и `FIRC` полностью неизменны.
- **Критерии успешности:** `neighbor_procs_untouched` и `neighbor_links_untouched`.
- **Признаки неисправности:** перезапуск или исчезновение процесса/интерфейса `awg-manager` или `FIRC`.
- **Восстановление:** перезапустить затронутый сервис штатным init-скриптом и зафиксировать инцидент.

---

## Группа 4 · Watchdog, память и качество результатов (`T-20` — `T-25`)

### T-20 · Сериализация планировщиков `watchdogd` и `--once` (`A-26`, `A-27`, `A-28`, `A-40`, `A-57`)
- **Локально проверено:** `tests/test_audit_watchdog_scheduler.sh`, `tests/test_audit_locks_pids.sh`, `tests/test_watchdogd.sh`.
- **На роутере проверить:** одновременный вызов `psiphon watchdog once` при работающем демоне `psiphon-watchdogd` и поведение при `WATCHDOG_ENABLED=0`.
- **Предварительные условия:** `default` запущен с `WATCHDOG_ENABLED=1`, `WATCHDOG_MODE=daemon`.
- **Команды:**
  ```sh
  cp /tmp/psiphon/state/watchdogd.state /tmp/t20-before.state
  /opt/sbin/psiphon-watchdogd --once ; echo "contender_rc=$?"
  diff -u /tmp/t20-before.state /tmp/psiphon/state/watchdogd.state && echo "dstate_preserved"
  # Отключение watchdog останавливает фоновый демон
  psiphon watchdog off
  sleep 2
  ps w | grep psiphon-watchdogd | grep -v grep && echo "STILL_RUNNING" || echo "daemon_stopped_ok"
  psiphon watchdog on
  rm -f /tmp/t20-before.state
  ```
- **Ожидаемый результат:** при запущенном демоне `--once` завершается с `75` и не перезаписывает `watchdogd.state`; `psiphon watchdog off` останавливает демон.
- **Критерии успешности:** `contender_rc=75`, `dstate_preserved`, `daemon_stopped_ok`.
- **Признаки неисправности:** `contender_rc=0`, затирание счётчиков `watchdogd.state`, работающий демон при `WATCHDOG_ENABLED=0`.
- **Восстановление:** `psiphon watchdog on`.

### T-21 · Свежесть сервисных проверок, `STABLE_CHECK_INTERVAL_SEC` и смена поколения (`A-29`, `A-41`–`A-43`, `A-61`, `A-78`)
- **Локально проверено:** `tests/test_audit_watchdog_scheduler.sh`, `tests/test_audit_service_freshness.sh`.
- **На роутере проверить:** согласованность `psiphon status`, `psiphon status --kv`, `psiphon status --json` и `psiphon status --strict` на живом туннеле, отсутствие старых вердиктов после отключения профиля и отсутствие ложного `UNKNOWN` при адаптивном стабильном интервале.
- **Предварительные условия:** `default` в состоянии `CONNECTED`.
- **Команды:**
  ```sh
  psiphon config set WATCHDOG_PROFILE youtube
  psiphon check
  psiphon status --kv | grep -E '^(state|strict_ok|services\.)='
  # Переключить на lite — services.youtube должен исчезнуть из вывода (отключённая проверка не выдаётся)
  psiphon config set WATCHDOG_PROFILE lite
  psiphon status --kv | grep -E '^services\.'
  # Проверка A-43: профиль custom без CUSTOM_CHECK_URL обязан дать LOCAL_ERROR (rc=3)
  psiphon config set WATCHDOG_PROFILE custom
  psiphon check ; echo "empty_custom_rc=$?"
  psiphon config set WATCHDOG_PROFILE lite
  ```
- **Ожидаемый результат:** при `youtube` показан свежий `services.youtube=...`; при переключении на `lite` все `services.*` пустые; при `custom` с пустым URL — `empty_custom_rc=3` (`LOCAL_ERROR`).
- **Критерии успешности:** точное соответствие KV/JSON/TUI и `empty_custom_rc=3`.
- **Признаки неисправности:** отображение `services.youtube=ok` при `WATCHDOG_PROFILE=lite`, тихий `rc=0` при пустом `CUSTOM_CHECK_URL`.
- **Восстановление:** `psiphon config set WATCHDOG_PROFILE lite`.

### T-22 · Паритет `curl` и `psiphon-probe` на реальных сервисах (`A-43`–`A-47`, `A-58`, `A-59`, `A-71`, `A-72`, `A-79`)
- **Локально проверено:** `cmd/psiphon-probe/audit_test.go` (`go test -race`), `tests/test_audit_probe_parity.sh`, `tests/test_p2_probe.sh`.
- **На роутере проверить:** сравнение живых ответов `youtube`, `gemini`, `aistudio` между `PROBE_ENGINE=curl` и `PROBE_ENGINE=utls` (если установлен `psiphon-probe` из `T-02`).
- **Предварительные условия:** `default` в `CONNECTED`, установлен `/opt/sbin/psiphon-probe`.
- **Команды:**
  ```sh
  psiphon config set PROBE_ENGINE curl
  psiphon check --service all
  psiphon config set PROBE_ENGINE utls
  psiphon check --service all
  # Проверить, что при отсутствии psiphon-probe предупреждение пишется 1 раз за прогон watchdog
  mv /opt/sbin/psiphon-probe /opt/sbin/psiphon-probe.bak
  psiphon config set WATCHDOG_PROFILE ai
  : > /tmp/psiphon/log/watchdog.log
  psiphon check
  grep -c 'psiphon-probe binary not found' /tmp/psiphon/log/watchdog.log
  mv /opt/sbin/psiphon-probe.bak /opt/sbin/psiphon-probe
  psiphon config set WATCHDOG_PROFILE lite
  psiphon config set PROBE_ENGINE curl
  ```
- **Ожидаемый результат:** сопоставимые вердикты между `curl` и `utls`, отсутствие ложного `ok` на пустых/403 ответах, при отсутствии бинарника — ровно `1` строка предупреждения за запуск `psiphon check`.
- **Критерии успешности:** совпадение класса вердиктов и ровно `1` fallback-предупреждение.
- **Признаки неисправности:** 3 предупреждения вместо 1, падение `psiphon-probe` по SIGSEGV/SIGILL, ложный `ok` при геоблоке.
- **Восстановление:** вернуть `/opt/sbin/psiphon-probe`, выставить `WATCHDOG_PROFILE=lite`, `PROBE_ENGINE=curl`.

### T-23 · Пул регионов, `DENY_REGIONS` и изоляция datastore (`A-15`, `A-18`, `A-19`, `A-31`, `A-32`)
- **Локально проверено:** `tests/test_audit_ports_isolation.sh`, `tests/test_p1_region_pool.sh`.
- **На роутере проверить:** реальную работу `REGION_POOL`, отказ при полностью запрещённом пуле и очистку datastore именованного профиля при `rotate`.
- **Предварительные условия:** запущен `default`.
- **Команды:**
  ```sh
  psiphon instance create reg1 --socks-port 10826 --region DE,NL
  psiphon -i reg1 start
  touch /opt/var/lib/psiphon/data/.sentinel_default
  touch /opt/var/lib/psiphon/instances/reg1/data/.sentinel_reg1
  psiphon -i reg1 rotate
  test -f /opt/var/lib/psiphon/data/.sentinel_default && echo "default_data_intact"
  test ! -f /opt/var/lib/psiphon/instances/reg1/data/.sentinel_reg1 && echo "reg1_data_wiped"
  # Попытка задать REGION_POOL полностью из DENY_REGIONS должна быть отклонена
  psiphon -i reg1 config set REGION_POOL "RU BY" ; echo "all_denied_rc=$?"
  rm -f /opt/var/lib/psiphon/data/.sentinel_default
  psiphon instance delete reg1 --yes
  ```
- **Ожидаемый результат:** `default_data_intact`, `reg1_data_wiped`, `all_denied_rc != 0`.
- **Критерии успешности:** полная изоляция datastore и отказ пустого эффективного пула.
- **Признаки неисправности:** не очистился datastore `reg1`, затронут datastore `default`, принят полностью запрещённый пул.
- **Восстановление:** `rm -f /opt/var/lib/psiphon/data/.sentinel_default; psiphon instance delete reg1 --yes 2>/dev/null || true`.

### T-24 · Внешний `psiphon-tunnel-core`: холодный bootstrap и CA (`A-36`, `A-48`, `A-50`)
- **Локально проверено:** `psiphon-run` проверяет наличие CA и экспортирует `SSL_CERT_FILE`/`SSL_CERT_DIR`.
- **На роутере проверить:** чистый запуск `psiphon-tunnel-core` с пустым datastore на живой сети провайдера и проверку того, что клиент подключается и выдаёт `NoticeConnectedServerRegion` + `NoticeTunnels`.
- **Предварительные условия:** `default` запущен.
- **Команды:**
  ```sh
  psiphon rotate
  psiphon wait --timeout 120
  psiphon status --kv | grep -E '^(state|client\.active_tunnels|tunnel\.server_region|tunnel\.country|tunnel\.exit_ip)='
  psiphon regions
  ```
- **Ожидаемый результат:** `state=CONNECTED`, `client.active_tunnels >= 1`, `tunnel.server_region` и `tunnel.country` заполнены, `psiphon regions` показывает подтверждённый список доступных стран.
- **Критерии успешности:** `CONNECTED` в пределах 120с с живым `NoticeTunnels` и `NoticeConnectedServerRegion`.
- **Признаки неисправности:** ошибки TLS/CA в `psiphon logs`, зависание в `CONNECTING` > 120с.
- **Восстановление:** `psiphon logs 50` для диагностики, при необходимости `psiphon restart`.

### T-25 · Суточное наблюдение (24 ч): RSS, FD, зомби, логи и износ USB (`A-38`, `A-55`, `A-64`, `A-65`, `A-66`)
- **Локально проверено:** `tests/test_audit_resources.sh`, `tests/test_logs.sh`, `tests/test_v013_logs.sh`.
- **На роутере проверить:** реальное потребление `VmRSS`/`VmHWM`, число открытых FD, отсутствие зомби, стабильность размера логов и отсутствие лишних замен `/opt/etc/psiphon/psiphon.config` на USB Samsung Fit Plus в течение 24 часов (сначала 1 экземпляр, затем опционально 2 экземпляра с учётом 1 ГБ RAM NC-1812).
- **Предварительные условия:** `default` стабильно работает (`CONNECTED`).
- **Команды (запустить сбор метрик в `/tmp/t25-soak.log` на 24 часа, 1 замер в 5 минут):**
  ```sh
  # Зафиксировать исходный inode/mtime psiphon.config
  stat -c '%i:%Y' /opt/etc/psiphon/psiphon.config > /tmp/t25-cfg-start.txt
  # Фоновый одноразовый сборщик на 288 циклов (24 ч * 12 замеров/ч)
  (
      i=0
      while [ "$i" -lt 288 ]; do
          cpid=$(cat /tmp/psiphon/run/client.pid 2>/dev/null || true)
          spid=$(cat /tmp/psiphon/run/supervisor.pid 2>/dev/null || true)
          rss=$(awk '/^VmRSS:/ {print $2}' "/proc/${cpid:-0}/status" 2>/dev/null || echo 0)
          hwm=$(awk '/^VmHWM:/ {print $2}' "/proc/${cpid:-0}/status" 2>/dev/null || echo 0)
          fds=$(ls "/proc/${cpid:-0}/fd" 2>/dev/null | wc -l)
          z=$(sed 's/^.*) //' /proc/[0-9]*/stat 2>/dev/null | awk '$1 == "Z"' | wc -l)
          memavail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
          cfg=$(stat -c '%i:%Y' /opt/etc/psiphon/psiphon.config 2>/dev/null || echo "-")
          lsz=$(du -sk /tmp/psiphon/log 2>/dev/null | awk '{print $1}')
          printf '%s rss=%s hwm=%s fds=%s z=%s avail=%s log_kb=%s cfg=%s\n' \
              "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$rss" "$hwm" "$fds" "$z" "$memavail" "$lsz" "$cfg" \
              >> /tmp/t25-soak.log
          i=$((i + 1))
          sleep 300
      done
  ) </dev/null >/dev/null 2>&1 &
  echo "soak_collector_pid=$!"
  ```
- **Ожидаемый результат:** после прогрева `VmRSS` стабилизируется (в районе заданного `GOMEMLIMIT=64MiB` + накладные расходы), число `fds` стабильно, `z=0`, `log_kb` ограничен `LOG_MAX_KB` + `LOG_KEEP_KB` (x3 журнала), `cfg` inode:mtime **не меняется** без изменения настроек.
- **Критерии успешности:** нет монотонного роста RSS/FD/Z, журналы не растут бесконечно, нет лишних перезаписей `psiphon.config` на USB.
- **Признаки неисправности:** непрерывный рост `rss`/`fds`, накопление `z`, рост `log_kb` выше лимитов, регулярная смена inode `psiphon.config`.
- **Восстановление:** остановить сборщик `kill <soak_collector_pid>` и удалить `/tmp/t25-soak.log`, `/tmp/t25-cfg-start.txt`.

### T-26 · Обновление v0.4.0/v0.4.1 → v0.4.2 и экспериментальная DPI-защита (`v0.4.2`)
- **Локально проверено:** `tests/test_v042_update_compat.sh` (BusyBox `od`/`-b`, SOCKS5 handshake, `v0.4.0`/`v0.4.1 → v0.4.2`, legacy/stuck transactions, corrupt archive, interrupted download, rollback, MIPS endian), `tests/test_v042_dpi.sh` (config/CLI/TUI/status/doctor/installer flag), Alpine BusyBox jobs.
- **На роутере проверить:**
  1. Штатное обновление `psiphon update --version 0.4.2` (или `psiphon update`); убедиться, что нет `od: invalid option -- 'A'`, транзакция завершена, `settings.conf`/data/`AUTOSTART_ENABLED` сохранены, сервис работает.
  2. При необходимости — bootstrap из `docs/dpi-protection.md` (проверенный `install.sh --update --version 0.4.2`).
  3. Включить `psiphon config set DPI_PROTECTION experimental`, `psiphon restart`, зафиксировать `psiphon status --json` и 3–5 циклов `psiphon restart; time psiphon wait --timeout 180`.
  4. Сравнить с `default` по `protocol.transport`, `establish_sec`, `dial_attempts`, `dial_failures`, `fragmentor_events`, `last_connect_error`; проверить реальный трафик через SOCKS5.
  5. Вернуть `DPI_PROTECTION=default`, перезапустить, убедиться, что экспериментальные поля исчезли из `psiphon.config`, а поведение вернулось к штатному.
- **Предварительные условия:** для сценария обновления — сохранённый бэкап/известная версия v0.4.0 или v0.4.1; для DPI — живая сеть провайдера с предполагаемой фильтрацией.
- **Ожидаемый результат:** обновление/восстановление завершается без ошибок BusyBox `od`; переключение режима требует перезапуска и отражается в `status`/`doctor`; в экспериментальном режиме видны счётчики/протокол/время установления, но нет сырых сообщений, IP и токенов.
- **Критерии успешности:** `v0.4.0 → v0.4.2` и `v0.4.1 → v0.4.2` без ручного вмешательства; `DPI_PROTECTION=default` возвращает штатный конфиг; `DPI_PROTECTION=experimental` не ломает подключение (или фиксирует объективные ошибки/ухудшение без ложного вывода «DPI побеждён»).
- **Признаки неисправности:** повторный `od: invalid option`, застрявший `.transaction`, потеря настроек/data, бесконечный повтор обновления, отсутствие переключения после `restart`, утечка сырых логов/IP в `status`.
- **Ограничение:** режим экспериментальный; улучшенная фрагментация не гарантирует обход ТСПУ/DPI и не помогает при блокировке по IP. Подробная таблица параметров и процедура — в [docs/dpi-protection.md](dpi-protection.md).

### T-27 · Обновление на v0.4.3, Go-helper readiness и восстановление stuck-транзакции (`v0.4.3`)

- **Локально/CI проверено (эмуляция, не аппаратная проверка):**
  `tests/test_v043_keenetic_compat.sh` (ограниченный PATH: `nc` только IP/PORT,
  нет `timeout`, BusyBox `od` без `-A/-t/-j/-N`, без GNU coreutils;
  воспроизведение ошибок v0.4.1/v0.4.2; чистая установка v0.4.3; переходы
  `v0.4.0`/`v0.4.1`/`v0.4.2 → v0.4.3`; stuck `0.4.0 → 0.4.2`; откат после
  неудачной активации; медленный старт; зависший/некорректный SOCKS5;
  multi-instance и сохранение данных/DPI), `tests/compat_gate.sh`,
  `tests/test_v042_update_compat.sh`, Go `-race` тесты `cmd/psiphon-probe`,
  минимальный Alpine BusyBox CI job `compat-keenetic`.
- **На роутере проверить:**
  1. Текущее состояние до bootstrap: `cat /opt/lib/psiphon/.transaction`,
     `psiphon version`, `psiphon status`.
  2. Выполнить bootstrap-команду из `docs/upgrading-and-recovery.md` с
     SHA-256 `install.sh` из релиза v0.4.3 (`--update --version 0.4.3`).
     Ожидается восстановление `0.4.0` (с явным предупреждением, что legacy
     readiness не проверен helper) и затем успешное обновление до `0.4.3`.
  3. Проверить отсутствие `.transaction`, `current=0.4.3`, работу сервиса,
     сохранность `settings.conf`, `data/`, `AUTOSTART_ENABLED`, а затем
     `psiphon doctor` и `psiphon status`.
  4. Отдельно проверить обновление с рабочего `0.4.2` (включая
     `DPI_PROTECTION=experimental`) и при необходимости `psiphon rollback`.
- **Признаки неисправности:** снова используются `nc -w`/`timeout`/GNU `od`,
  остаётся `.transaction`, появляется `legacy ... readiness unverified` при
  активации новой версии, отсутствует `/opt/sbin/psiphon-probe` или его
  capability `socks5-check-v1`, потеряны настройки/datastore/autostart/
  экземпляры, ложный успех при отсутствующем helper.
- **Ограничение:** результаты CI/эмуляции не подтверждают аппаратную
  совместимость; заполните протокол ниже после физического прогона.

---

## Шаблон протокола фиксации результата (для каждого `T-xx`)

```text
Test ID     : T-xx (Audit IDs: A-...)
Router / OS : Netcraze Ultra NC-1812 (aarch64), NetcrazeOS <version>, Entware USB Samsung Fit Plus 64GB
Package     : psiphon-keenetic <version> (commit <sha>), core <ver>, probe <ver|absent>
Before      : active instances=..., ports=..., PIDs/gen=..., RAM avail=..., NDM Proxy*=...
Action      : <exact command / fault condition>
Observed    : rc=..., elapsed_mono=...s, status=..., diff=...
After       : repeatable=yes|no, restored=yes|no
Verdict     : PASS | REPRODUCED | BLOCKED | NOT_RUN
```
