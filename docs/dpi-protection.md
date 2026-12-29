# Экспериментальная DPI-защита (`DPI_PROTECTION=experimental`)

Документ описывает опциональный режим усиленной фрагментации/обфускации
средствами **самого `psiphon-tunnel-core`**, закреплённого в проекте на
`v2.0.44` (коммит `97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21`). Режим
включается только явно, не требует WARP/Zapret/tpws/nfqws, не добавляет
демонов и внешних зависимостей и оставляет поведение по умолчанию
(`DPI_PROTECTION=default`) полностью неизменным.

> **Важно:** экспериментальный режим не гарантирует обход ТСПУ/DPI и не
> помогает при блокировке по IP-адресу. Причины неудачных подключений могут
> быть разными (блокировка IP/порта, фильтрация протокола, недоступность
> серверов, потери пакетов, локальный сбой). Диагностика показывает только
> наблюдаемые факты/классы ошибок, а не «диагноз DPI».

## Как включить, проверить и выключить

Через CLI (изменение требует перезапуска сервиса; `config set` печатает
`effect=restart-service` и `restart_required=1`):

```sh
psiphon config set DPI_PROTECTION experimental
psiphon restart
psiphon status
```

Вернуться к штатному режиму:

```sh
psiphon config set DPI_PROTECTION default
psiphon restart
psiphon status
```

Через TUI: `Settings → Proxy settings → DPI protection` (значения
`Default` / `Experimental`; после сохранения TUI предложит перезапустить
сервис).

Через установщик (только чистая установка/переустановка, не `--update`):

```sh
sh install.sh --dpi-protection experimental
```

Настройка хранится в `/opt/etc/psiphon/settings.conf` как
`DPI_PROTECTION="default"|"experimental"` и сохраняется между перезапусками и
обновлениями. В старых `settings.conf` (v0.4.0/v0.4.1) ключа нет — он
читается как `default`, файл при обновлении не переписывается. В
`psiphon.config.in` параметры не добавлены: экспериментальные поля
подставляются в сгенерированный `psiphon.config` только при
`DPI_PROTECTION=experimental`; при возврате к `default` они исчезают.

Проверить, применён ли режим к работающему сервису:

```sh
psiphon status
# строка dpi: protection=experimental active=experimental restart_required=0 ...
psiphon status --kv | grep '^protocol\.'
psiphon status --json
```

`restart_required=1` означает, что `settings.conf` уже изменён, но текущий
`psiphon.config`/клиент ещё работают в другом режиме — выполните `psiphon restart`.

## Что именно делает экспериментальный профиль

Все значения централизованы в одном блоке `EFF_DPI_FIELDS` в
`sbin/psiphon-run` (и продублированы в таблице ниже только как документация).
Параметры проверяются ядром при загрузке `psiphon.config`; фиксированные
значения не принимаются из пользовательского ввода. Профиль не меняет
`LimitTunnelProtocols`, `InitialLimitTunnelProtocols`, `DisableTactics`,
`DisableReplay` и не отключает автоматический выбор серверов/транспортов.

| Параметр конфигурации ядра | Значение | Смысл и обоснование |
| --- | --- | --- |
| `FragmentorProbability` | `1.0` | Детерминированно включать фрагментацию для каждого нового подключения (по умолчанию `0.5`, но сам фрагментатор по умолчанию выключен, т.к. `FragmentorMaxTotalBytes=0`). |
| `FragmentorMinTotalBytes` / `FragmentorMaxTotalBytes` | `1024` / `2048` | Фрагментируется только начальный участок потока (≈1–2 КиБ), а не весь трафик. Достаточно для покрытия преамбулы OSSH/начала TLS/SSH-рукопожатия; дальнейшие данные идут без задержек. |
| `FragmentorMinWriteBytes` / `FragmentorMaxWriteBytes` | `64` / `192` | Начальный участок режется на TCP-записи по 64–192 байта (компромисс между числом сегментов и CPU/латентностью на слабых роутерах). |
| `FragmentorMinDelayMicroseconds` / `FragmentorMaxDelayMicroseconds` | `1000` / `5000` | Задержка 1–5 мс между записями начального участка; не даёт ядру склеить сегменты в один TCP-пакет. Суммарная добавка к холодному старту — десятки миллисекунд, не секунды. |
| `FragmentorLimitProtocols` | не задан (пусто) | Пустой список в ядре означает «все протоколы, совместимые с фрагментатором» (`TunnelProtocolIsCompatibleWithFragmentor`). Это SSH, OSSH, TLS-OSSH, unfronted/fronted meek, Shadowsocks-OSSH, Conjure-OSSH и их in-proxy варианты; QUIC-OSSH/FRONTED-MEEK-QUIC/TAPDANCE не фрагментируются ядром. Пустой список не ограничивает выбор транспортов. |
| `TLSFragmentClientHelloProbability` | `1.0` | Разрезать TLS ClientHello на две TLS-записи в точке начала SNI-расширения (для TLS-OSSH и meek HTTPS при наличии доменного SNI). По умолчанию `0.0`. |
| `TLSFragmentClientHelloLimitProtocols` | не задан (пусто) | Применять ко всем TLS-протоколам с SNI; при отсутствии SNI (IP/пустой SNI) ядро автоматически отправляет ClientHello без фрагментации. |
| `TLSTunnelTrafficShapingProbability` | `1.0` | Явно закрепить включение TLS traffic shaping для TLS-OSSH (в upstream уже `1.0`). |
| `TLSTunnelMinTLSPadding` / `TLSTunnelMaxTLSPadding` | `128` / `512` | Случайный TLS padding extension в ClientHello TLS-OSSH (128–512 байт, RFC 7685) для ухода от фиксированной длины/сигнатуры ClientHello. Не превышает лимит 65535; сервер игнорирует padding. |
| `MeekTrafficShapingProbability` | `1.0` | Явно закрепить shaping для meek (upstream default `1.0`). |
| `MeekMinTLSPadding` / `MeekMaxTLSPadding` | `128` / `512` | Аналогичный TLS padding extension для meek HTTPS ClientHello. |
| `ObfuscatedSSHMinPadding` / `ObfuscatedSSHMaxPadding` | `512` / `8192` | Минимальная/максимальная длина padding в начальном OSSH seed-сообщении (для всех OSSH-протоколов, кроме чистого SSH). Верхняя граница оставлена серверным максимумом `OBFUSCATE_MAX_PADDING=8192`; нижняя 512 исключает слишком короткие преамбулы, не раздувая handshake. |
| `EmitDiagnosticNotices` | `true` | Включает локальные диагностические notices ядра (`ConnectingServer`, `ConnectedServer`, `ActiveTunnel`, `Fragmentor`, предупреждения/ошибки) для оценки режима. `EmitDiagnosticNetworkParameters` **не** включается (SNI/хосты/сетевые параметры не логируются; IP-адреса в notices редактируются ядром). |

### Параметры, которые исследованы, но намеренно не включены

- **`FragmentorDownstream*`** — `serverSideOnly` в `common/parameters`; клиент
  не может их задать, они приходят только серверными Tactics.
- **`MeekPayloadPadding*`** — по умолчанию `MeekPayloadPaddingProbability=0`.
  Механизм добавляет padding к каждому пустому/полезному meek-запросу на
  протяжении всей сессии, требует поддержки на стороне сервера (сигнал через
  meek cookie; часть серверных параметров `serverSideOnly`) и заметно меняет
  постоянный трафик/расход. Для осторожного экспериментального профиля не
  включён.
- **`MeekMinLimitRequestPayloadLength` / `MeekMaxLimitRequestPayloadLength`**
  (по умолчанию `65536`) — ограничение размера каждого meek-запроса на всей
  сессии, а не только на старте; не меняется.
- **`OSSHPrefix*`** (`OSSHPrefixProbability=0`, `OSSHPrefixSpecs={}` по
  умолчанию) — требует трансформаций, согласованных серверными Tactics;
  клиент не должен придумывать спецификации. Не включается.
- **`LimitTunnelProtocols` / `InitialLimitTunnelProtocols`** — по умолчанию
  пусты; ограничение протоколов уменьшает автоматический выбор транспортов и
  может ухудшить устойчивость. Профиль их не задаёт. Существующая настройка
  `PROTOCOL_POLICY` (`no-inproxy`/`direct-tcp`) продолжает работать как раньше.
  `InitialLimitTunnelProtocols` дополнительно требует
  `InitialLimitTunnelProtocolsCandidateCount > 0` (в конфиге проекта не
  задаётся). `*Probability`-версии этих параметров доступны через Tactics.
- **`TLSFragmentClientHello*` / `Fragmentor*` и серверные Tactics** — порядок
  применения в ядре: `defaults → psiphon.config → tactics` (`Config.SetParameters`).
  Если сервер пришлёт в Tactics свои значения этих параметров, они имеют
  приоритет над локальным профилем. `DisableTactics=true` (через
  `DISABLE_TACTICS=1` или `PROTOCOL_POLICY` ≠ `dpi-auto`) отключает Tactics и
  оставляет локальные значения, но одновременно лишает клиента серверных
  адаптаций — `doctor` предупреждает об этом.
- **Replay** — уже включён по умолчанию (`DisableReplay=false`), хранит
  успешные `DialParameters` (включая seed фрагментатора, TLS-профиль,
  padding/prefix и выбранный протокол) в datastore по паре «IP сервера + network
  ID» на `ReplayDialParametersTTL=24h` после успешного удержания туннеля
  (`ReplayTargetTunnelDuration=1s`). `ReplayCandidateCount=10`,
  `ReplayRetainFailedProbability=0.5`. Экспериментальный профиль не отключает
  и не переопределяет Replay; смена профиля меняет hash конфигурации
  (`getDialStateHashes`), поэтому старые записи replay автоматически перестают
  использоваться. Флаг `isReplay` виден в диагностике.

## Ограничения

- Только клиентская часть: серверные `FragmentorDownstream*`, выбор
  серверных Tactics и поведение CDN/сервера от проекта не зависят.
- `TLSFragmentClientHello` не срабатывает без SNI (например, TLS-OSSH без
  `TransformHostNameProbability`-трансформации или при SNI=IP).
- `Fragmentor` не поддерживает `QUIC-OSSH`/`FRONTED-MEEK-QUIC-OSSH` и
  `TAPDANCE-OSSH` (список задан в ядре).
- Фрагментация и padding не помогают при блокировке по IP-адресу/подсети,
  полном отключении портов или фильтрации на уровне, не зависящем от сигнатуры
  начала соединения. Эффективность необходимо проверять на конкретной сети.
- Режим экспериментальный: возможны сети/серверы, где дополнительная
  фрагментация или padding замедлит установление соединения; переключение
  обратно на `default` и перезапуск сервиса возвращают штатное поведение.
- `EmitDiagnosticNotices` увеличивает объём локального лога `client.log`
  (ротация уже ограничена `LOG_MAX_KB`/`LOG_KEEP_KB`); сырые сообщения notices
  не выводятся в `status`, а наружу отдаются только whitelisted поля.

## Диагностика

После включения режима и перезапуска:

```sh
psiphon status
psiphon status --json
psiphon doctor
```

В `status --json` поля объекта `protocol` (аддитивно к `schema_version=1`):

- `dpi_protection` — настроенный режим (`default`/`experimental`);
- `dpi_protection_active` — режим, записанный в текущий `psiphon.config`
  (`default`/`experimental`/`null`, если файла нет);
- `dpi_restart_required` — `true`, если сервис запущен и режимы различаются;
- `transport` — последний успешно установленный протокол (`ConnectedServer`/
  `ActiveTunnel`) или `null`;
- `is_replay` — был ли последний `ConnectedServer` replay-подключением;
- `establish_sec` — приблизительное время от старта процесса клиента до
  первого `ConnectedServer` текущего поколения (секунды, `null` если нет данных);
- `dial_attempts`, `dial_successes`, `dial_failures` — счётчики
  `ConnectingServer` / `ConnectedServer` / сообщений о неудачном
  подключении/активации в текущем поколении;
- `reconnects` — число повторных циклов установления (`start establishing`
  после первого) в текущем поколении;
- `fragmentor_events` — число notices `Fragmentor` (подтверждение фактического
  применения фрагментатора ядром);
- `last_connect_error` — грубый класс последней ошибки (`timeout`, `refused`,
  `reset`, `eof`, `dns`, `tls`, `network`, `canceled`, `other`, `none`).

В `default`-режиме ядро не генерирует диагностические notices, поэтому поля
транспорта/счётчиков равны `null`/пусто. В `experimental`-режиме `status`
показывает счётчики (в том числе нулевые до первой попытки). Сырые строки
ошибок, `diagnosticID`, IP-адреса и содержимое логов в `status` не выводятся.
`psiphon report` дополнительно маскирует IP/MAC/токены существующим механизмом.

## Обновление с v0.4.0/v0.4.1/v0.4.2 и восстановление

Ошибка `od: invalid option -- 'A'` в v0.4.1 возникала из-за GNU-опций
`od -An -tx1`/`od -An -tu1 -j5 -N1`, которых нет в штатном BusyBox `od`
(Keenetic BusyBox 1.38 поддерживает только legacy-форматы, включая `-b`).
В v0.4.2 проверка была переведена на `dd` + `od -b`, но всё ещё использовала
`nc -w 2` и `timeout`, которых нет на Keenetic (`nc` принимает только
`IPADDR PORT`, `timeout` отсутствует), что давало ложный отрицательный
результат readiness и ломало активацию/rollback.

В v0.4.3 RFC 1928 handshake выполняет единый Go-helper
`psiphon-probe --mode socks5` (capability `ops=socks5-check-v1`) с жёстким
deadline и структурированной диагностикой; helper входит в основной архив,
проверяется по manifest SHA-256, копируется в staging для активации и
rollback. Зависимость от `nc`, `timeout`, `od`, `dd` и разбора логов
устранена; отсутствие/несовместимость helper завершает проверку ошибкой.

Штатное обновление:

```sh
psiphon update
# или явно:
psiphon update --version 0.4.3
psiphon status
```

Переход `v0.4.0 → v0.4.3`, `v0.4.1 → v0.4.3`, `v0.4.2 → v0.4.3`: старый
CLI скачивает `install.sh` из целевого релиза и запускает уже исправленный
установщик; настройки, datastore, состояние сервиса (`was_running`),
`AUTOSTART_ENABLED` и `DPI_PROTECTION=experimental` сохраняются. Незавершённые
транзакции (включая `version=1` и stuck `0.4.0 → 0.4.2`) восстанавливаются
новым `install.sh`.

Если старый CLI не может завершить восстановление (например, застрявшая
активация), выполните bootstrap напрямую проверенным `install.sh` v0.4.3 — он
сначала восстановит прежнюю версию, затем установит 0.4.3. Полная команда и
процедура восстановления повреждённых транзакций приведены в
[docs/upgrading-and-recovery.md](upgrading-and-recovery.md); минимальный
контракт окружения и compat matrix — в
[docs/compatibility.md](compatibility.md).

Проверка после восстановления: `psiphon version`, `psiphon status`,
`psiphon doctor`, отсутствие `/opt/lib/psiphon/.transaction`, наличие
`/opt/etc/psiphon/settings.conf` и `/opt/var/lib/psiphon/data`. Если новая
версия не проходит активацию, установщик автоматически откатывается на
предыдущую; повторный запуск не зацикливается на уже восстановленной
транзакции. Ручной откат: `psiphon rollback`.

## План проверки на физическом Keenetic

1. До включения зафиксируйте базовую линию: `psiphon version`,
   `psiphon status --json > /tmp/before.json`, время холодного старта
   (`psiphon restart; time psiphon wait --timeout 180`), при необходимости
   несколько попыток `psiphon rotate`/`check`.
2. Включите `DPI_PROTECTION=experimental`, перезапустите сервис, убедитесь в
   `status --kv`: `protocol.dpi_protection=experimental`,
   `protocol.dpi_protection_active=experimental`,
   `protocol.dpi_restart_required=0`.
3. Сделайте 3–5 циклов `psiphon restart`/`psiphon wait --timeout 180` и
   сравните `establish_sec`, `dial_attempts`, `dial_failures`, `transport`,
   `fragmentor_events`, `last_connect_error`. Учтите, что серверные Tactics
   могут переопределять часть параметров, а `fragmentor_events` подтверждает
   фактическое применение фрагментатора.
4. Проверьте реальный трафик через SOCKS5 (например, `psiphon check`,
   `curl --socks5-hostname 127.0.0.1:<port> ...`), стабильность и скорость;
   сравните с `default`.
5. Верните `DPI_PROTECTION=default`, перезапустите и убедитесь, что
   `psiphon.config` больше не содержит экспериментальных полей, а сервис
   работает как раньше.
6. Зафиксируйте для отчёта вывод `psiphon status --json`,
   `psiphon doctor`, `psiphon report --output /tmp/report.txt` (отчёт не
   содержит сырых ключей/токенов; не публикуйте приватные данные).
