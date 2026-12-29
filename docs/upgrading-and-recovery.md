# Обновление, bootstrap и восстановление транзакций

## Поддерживаемые переходы

Версия `v0.4.3` поддерживает штатное обновление с `v0.4.0`, `v0.4.1`,
`v0.4.2` и более поздних версий. Настройки (`/opt/etc/psiphon/settings.conf`),
datastore (`/opt/var/lib/psiphon/data`, а также данные именованных
экземпляров), `AUTOSTART_ENABLED`, `DPI_PROTECTION=experimental` и список
работающих экземпляров сохраняются.

```sh
psiphon update --version 0.4.3
psiphon version
psiphon status
psiphon doctor
```

Старый CLI скачивает `install.sh` из релиза и запускает уже новый установщик.
Новый установщик:

1. Восстанавливает незавершённую транзакцию (если она есть), используя
   совместимый helper из установленных версий/стадии.
2. Проверяет SHA-256 архива и `PSIPHON_PROBE_SHA256` встроенного в архив
   `sbin/psiphon-probe` (capability `ops=socks5-check-v1`).
3. Копирует проверенный helper в приватную staging-область для активации и
   возможного rollback.
4. Проверяет готовность локального SOCKS5 через RFC 1928 method negotiation
   (`--mode socks5`) — без `nc`, `timeout`, `od`, `dd` и без доступа в WAN.
5. При ошибке активации откатывается на предыдущую версию, используя
   helper из staging/старого каталога версии, с подробной диагностикой.

## Точная bootstrap-команда для зависшей транзакции

Для состояния `phase=activating`, `from=0.4.0`, `to=0.4.2` (или любой другой
незавершённой транзакции) безопаснее запустить проверенный `install.sh`
напрямую. Команда ниже скачивает только `install.sh`, сверяет SHA-256 с
независимо полученным значением из `SHA256SUMS` релиза `v0.4.3` и запускает
установщик в режиме `--update`:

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
    sh "$dir/install.sh" --update --version "$ver"
)
```

Значение `INSTALL_SHA256` берётся из опубликованного `SHA256SUMS` релиза
(не из непроверенного зеркала). Для роутера с уже установленной версией
`0.4.0` и незавершённой транзакцией `0.4.0 → 0.4.2` установщик сначала
восстановит `0.4.0`, а затем установит `0.4.3`. Для legacy-версии без
встроенного helper в выводе будет явное предупреждение
`legacy transaction recovery has no compatible SOCKS5 helper; SOCKS5 readiness
will not be reported as verified`; это не считается успешной проверкой
SOCKS5, и дальнейшая активация `0.4.3` уже проходит строгую проверку
встроенным helper.

После завершения:

```sh
psiphon version
psiphon status --json
psiphon doctor
ls -la /opt/lib/psiphon/.transaction 2>&1   # файл должен отсутствовать
cat /opt/lib/psiphon/current                # 0.4.3
```

## Восстановление повреждённой или застрявшей транзакции

Не удаляйте `/opt/lib/psiphon/.transaction` и не переустанавливайте Entware
целиком: файл содержит `from`, `to`, `backup`, `was_running`,
`running_instances` и признак снимка настроек.

1. **Сохраните копию метаданных и каталога версий** (на USB/в tmpfs):
   ```sh
   cat /opt/lib/psiphon/.transaction
   ls -la /opt/lib/psiphon
   cp -a /opt/lib/psiphon /tmp/psiphon-lib-backup
   ```
2. **Если метаданные валидны и сервис/файлы на месте** — запустите
   bootstrap-команду выше. Валидная транзакция будет восстановлена
   автоматически: незавершённая установка удаляется, backup возвращается,
   `current`/симлинки переустанавливаются, сервис перезапускается только если
   он был запущен до обновления. Если восстановление не проходит проверку
   готовности, транзакция остаётся на месте для повторной попытки, а не
   маскируется сообщением об успехе.
3. **Если установщик отказывает из-за некорректных метаданных**
   (`refusing invalid transaction ...`), сначала остановите сервис штатно:
   ```sh
   /opt/etc/init.d/S99psiphon stop
   ```
   Проверьте, что `current` указывает на существующий каталог с исполняемыми
   `bin/psiphon`, `sbin/psiphon-run`, `sbin/psiphon-supervisor`,
   `sbin/psiphon-tunnel-core`, `etc/init.d/S99psiphon` и непустым `manifest`.
   После этого перенесите повреждённый файл в сторону (не удаляйте без
   копии) и запустите проверенный `v0.4.3 install.sh --version 0.4.3 --force`
   — он восстановит указатель, симлинки и сервис, сохранив существующие
   `settings.conf` и datastore:
   ```sh
   mv /opt/lib/psiphon/.transaction /tmp/psiphon-lib-backup/transaction.bad
   sh /tmp/psiphon-bootstrap/install.sh --version 0.4.3 --force
   ```
4. **Если `current` отсутствует/повреждён**, но каталог рабочей версии
   существует, можно временно восстановить `current` атомарно:
   ```sh
   ver=0.4.0   # выберите реально существующий каталог /opt/lib/psiphon/<ver>
   test -d "/opt/lib/psiphon/$ver"
   printf '%s\n' "$ver" > /opt/lib/psiphon/.current.tmp
   sync
   mv -f /opt/lib/psiphon/.current.tmp /opt/lib/psiphon/current
   ```
   Затем запустите проверенный установщик `--update --version 0.4.3` (или
   `--version 0.4.3 --force`). Не редактируйте `settings.conf` и не удаляйте
   `/opt/var/lib/psiphon/data` при восстановлении.
5. **Если остался только `.settings.prev`** (снимок пользовательских
   настроек), валидная транзакция восстановит его автоматически. Вручную
   копировать снимок поверх `settings.conf` следует только после остановки
   сервиса и резервной копии текущего файла.
6. **Проверка результата:**
   ```sh
   psiphon doctor
   psiphon status --json
   cat /opt/lib/psiphon/current
   ```
   Ожидается отсутствие `.transaction`, работоспособный сервис, сохранённые
   настройки/datastore и отсутствие ошибок `nc`/`od`/`timeout` в логах.

## Ограничения и диагностика

- Сообщения `install.sh: readiness check failed: instance=... stage=...
  detail=... supervisor_pid=... client_pid=... state=... identity=...
  generation=... port=... socket_inode=... helper=... helper_error=...`
  позволяют локализовать стадию сбоя без сбора больших логов. Секреты,
  токены и ключи в диагностику не выводятся.
- Время ожидания готовности по умолчанию — 30 секунд
  (`PSIPHON_READINESS_TIMEOUT_SEC` можно задать вручную в диапазоне 5..300
  для отладки на очень медленном устройстве). Требуются три последовательных
  успешных сэмпла от одного PID/identity/generation с подтверждённым
  SOCKS5-ответом `05 00`.
- Физическая проверка на Netcraze NC-1812 после публикации обязательна:
  контейнерные/эмуляционные тесты не подтверждают аппаратную совместимость.
