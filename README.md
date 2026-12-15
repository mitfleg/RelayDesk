<p align="center">
  <img src="docs/images/hero.png" alt="RelayDesk — свой сервер для Claude на Mac" width="100%">
</p>

<p align="center">
  <a href="https://github.com/mitfleg/RelayDesk/releases/latest"><img alt="Последний релиз" src="https://img.shields.io/github/v/release/mitfleg/RelayDesk?style=flat-square&color=3DBA75&label=%D1%80%D0%B5%D0%BB%D0%B8%D0%B7"></a>
  <a href="https://github.com/mitfleg/RelayDesk/actions/workflows/ci.yml"><img alt="Тесты" src="https://img.shields.io/github/actions/workflow/status/mitfleg/RelayDesk/ci.yml?branch=main&style=flat-square&label=%D1%82%D0%B5%D1%81%D1%82%D1%8B"></a>
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-6F9BEF?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="Rust" src="https://img.shields.io/badge/Rust-helper-000000?style=flat-square&logo=rust&logoColor=white">
  <a href="LICENSE"><img alt="Лицензия MIT" src="https://img.shields.io/badge/%D0%BB%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F-MIT-A4BEEC?style=flat-square"></a>
</p>

<p align="center">
  <b><a href="https://github.com/mitfleg/RelayDesk/releases/latest">Скачать</a></b> ·
  <a href="#видеообзор">Видео</a> ·
  <a href="#быстрый-старт">Быстрый старт</a> ·
  <a href="docs/guide.md">Подробное руководство</a> ·
  <a href="docs/development.md">Сборка</a> ·
  <a href="README.en.md">English</a>
</p>

---

**RelayDesk** — приложение в строке меню macOS, которое само настраивает ваш собственный VPS, пускает через него весь трафик Claude и закрывает Claude выход в сеть при любом сбое, пока маршрут снова не проверен.

Обычный VPN или прокси-расширение держат Claude ровно до первого сбоя. Туннель моргнул, сменился Wi-Fi, Mac проснулся после сна — и запрос уходит напрямую, с вашего домашнего IP. RelayDesk работает по принципу **«лучше закрыто, чем утечка»**.

## Видеообзор

<a href="https://youtu.be/KtvxrBrWI4o"><img src="docs/images/video.jpg" alt="Видеообзор RelayDesk на YouTube" width="640"></a>

**[▶ Смотреть на YouTube](https://youtu.be/KtvxrBrWI4o)** (14 минут): установка, свой VPS, резервный сервер, защита Claude и живой тест Kill Switch.

## Возможности

- **Свой VPS за пару минут.** RelayDesk сам ставит и настраивает Tinyproxy на Ubuntu или Debian. Консоль Linux не нужна.
- **Зашифрованный SSH-туннель.** Прокси на сервере слушает только `127.0.0.1`, снаружи к нему не подключиться.
- **Отдельный ограниченный ключ.** Ключ RelayDesk на сервере умеет только пробрасывать порт прокси: без консоли и без команд.
- **Проверка исходящего IP.** Адрес проверяется через сам туннель и сверяется с ожидаемым.
- **Автовосстановление и резерв.** Туннель поднимается сам. При долгом сбое RelayDesk переключается на резервный VPS, если его IP совпадает с ожидаемым.
- **Защита Claude для четырёх клиентов:** Chrome, Safari, Claude Desktop и Claude Code в терминале. Работает через штатный профиль macOS, без перехвата HTTPS и без корневых сертификатов.
- **Kill Switch.** Шлюз пускает Claude, только пока IP подтверждён: проверка каждые 5 секунд, допуск на 28 секунд с защитой от единичного сетевого сбоя. Несовпадение IP или падение туннеля — и соединения Claude закрываются.
- **Остальной интернет не трогается.** YouTube, Git, обновления и ваш VPN работают как раньше.
- **Диагностика без секретов.** Отчёт копируется одной кнопкой, пароли, ключи и IP из него вырезаются.

## Скриншоты

<img src="docs/images/overview-light.png" alt="Обзор маршрутов Antigravity, Claude и BB в RelayDesk" width="900">

<table>
  <tr>
    <td align="center"><img src="docs/images/dashboard-dark.png" alt="Панель в строке меню" width="260"><br><sub>Панель в строке меню</sub></td>
    <td align="center"><img src="docs/images/servers.png" alt="Серверы и резерв" width="340"><br><sub>Серверы и резервный VPS</sub></td>
    <td align="center"><img src="docs/images/settings-protection.png" alt="Защита Claude" width="340"><br><sub>Защита Claude и проверка клиентов</sub></td>
  </tr>
</table>

## Как это работает

```mermaid
flowchart LR
    subgraph mac["Ваш Mac"]
        chrome["Chrome"] --> gate
        safari["Safari"] --> gate
        desktop["Claude Desktop"] --> gate
        code["Claude Code"] --> gate
        gate{{"Шлюз допуска RelayDesk<br/>IP подтверждён?"}}
        other["Остальные сайты"]
    end
    gate -- "SSH-туннель" --> vps["Ваш VPS<br/>Tinyproxy на 127.0.0.1"]
    vps --> claude(("Claude"))
    other -. "напрямую или через ваш VPN" .-> net(("Интернет"))
```

- **Chrome** получает обязательный PAC только для доменов Claude. Политика Chrome сильнее прокси-расширений.
- **Safari** использует встроенный в macOS сетевой релей. **Claude Desktop** получает управляемый прокси.
- **Claude Code** настраивается кнопкой в RelayDesk. В режиме защищённого запуска он работает внутри системной песочницы macOS и может выйти в сеть только через шлюз.
- Шифрование не вскрывается: RelayDesk не видит содержимое запросов.

Подробности — в [руководстве](docs/guide.md).

## Требования

- **Mac:** macOS 13 или новее, Apple Silicon или Intel. Для защиты Chrome, Safari и Claude Desktop нужна macOS 14 или новее.
- **Сервер:** Ubuntu 22.04, 24.04, 26.04 или Debian 12 с systemd. Подойдёт самый дешёвый тариф.
- **Доступ к серверу:** вход по паролю или SSH-ключу, права root или sudo.

## Установка

### Готовая сборка

1. Скачайте `RelayDesk-…-macOS-universal.zip` со страницы [последнего релиза](https://github.com/mitfleg/RelayDesk/releases/latest).
2. Распакуйте архив и перенесите **RelayDesk.app**, **Claude via RelayDesk.app**, **Antigravity via RelayDesk.app** и **BB via RelayDesk.app** в одну папку «Программы».
3. Откройте приложение.

> [!NOTE]
> Сборка подписана локально (ad hoc), без платного сертификата Apple Developer. При первом запуске macOS может попросить разрешение: **Системные настройки → Конфиденциальность и безопасность → «Всё равно открыть»**. Если не хотите доверять готовой сборке, соберите приложение сами — это одна команда.

### Из исходников

```sh
git clone https://github.com/mitfleg/RelayDesk.git
cd RelayDesk
./install.command
```

Скрипт соберёт все четыре приложения под ваш Mac и установит их в `~/Applications`. Для сборки нужны Xcode Command Line Tools и Rust (`cargo`). Подробнее — в [docs/development.md](docs/development.md).

## Antigravity и BB

При добавлении или редактировании VPS отметьте нужные сервисы: **Claude**, **Antigravity** и/или **BB**. Один сервер может обслуживать сразу несколько сервисов, либо у каждого может быть свой активный и резервный VPS. RelayDesk проверяет исходящий IP до переключения и поднимает отдельные локальные порты: `18889` (Claude), `18890` (Antigravity) и `18893` (BB).

Для запуска настольных **Antigravity** и **BB** через прокси используйте **Antigravity via RelayDesk.app** и **BB via RelayDesk.app** (или кнопки **«Открыть»** в панели RelayDesk), предварительно закрыв обычные окна этих приложений. Лаунчеры проверяют исходящий IP на старте и передают параметры прокси (с исключением `localhost` / `127.0.0.1`) только процессу приложения, не изменяя его файлы.

Для отдельного CLI-провайдера `agy acp` в BB можно указать `command` как путь к `RelayDesk.app/Contents/Resources/agy-relaydesk` (кнопка копирования есть в «Настройки» → «Приложения») и `args` как `["acp"]`. Обновление RelayDesk само по себе настройки BB не меняет. Видимость модели в BB не подтверждает успешный запрос: проверьте новый диалог.

## Быстрый старт

1. Нажмите значок RelayDesk в строке меню → **«Серверы» → «Добавить сервер»**.
2. Введите адрес VPS, пользователя и пароль или ключ. Сверьте отпечаток сервера с панелью хостинга.
3. Дождитесь окончания настройки: RelayDesk установит Tinyproxy, создаст отдельный ключ и проверит исходящий IP.
4. Выберите приложения для сервера. Нажмите **«Развернуть»**, чтобы проверить состояние маршрутов в обзоре.
5. Откройте **«Защита»**, установите профиль macOS и нажмите **«Проверить Chrome и Safari»**.

Резервный сервер, Claude Code и защищённый запуск описаны в [руководстве](docs/guide.md).

## Безопасность и приватность

- Пароль SSH нужен только при настройке и хранится в Связке ключей лишь на время вызова OpenSSH.
- Для постоянной работы создаётся отдельный ключ в `~/Library/Application Support/RelayDesk/Keys` с правами `0600`.
- Запись в `authorized_keys` на сервере разрешает только проброс к `127.0.0.1:8888` и запрещает оболочку.
- RelayDesk не расшифровывает HTTPS, не ставит корневые сертификаты и не использует TUN-интерфейс.
- Профиль macOS меняет маршрут только для доменов Claude и Anthropic.

Нашли уязвимость? Пожалуйста, напишите по инструкции из [SECURITY.md](SECURITY.md), а не в открытый issue.

## Как всё убрать

1. В RelayDesk снимите галочку **«Блокировать Claude без проверенного VPS»** или удалите профиль «RelayDesk — защита Claude» в Системных настройках.
2. Чтобы отозвать доступ к серверу, удалите строку RelayDesk из `~/.ssh/authorized_keys` на VPS.
3. Выйдите из RelayDesk и запустите `./uninstall.command` или удалите приложение из «Программ».

## Частые вопросы

<details>
<summary><b>Почему пинг больше 1000 мс?</b></summary>

Это время полного HTTPS-запроса туда и обратно через туннель, а не ping до сервера. Для далёкого VPS 1–1,5 секунды — нормально. Чем ближе сервер, тем меньше задержка.
</details>

<details>
<summary><b>Будет ли работать мой обычный VPN?</b></summary>

Да. RelayDesk меняет маршрут только для Claude. Остальные сайты идут как раньше — напрямую или через ваш VPN.
</details>

<details>
<summary><b>Что будет, если закрыть RelayDesk?</b></summary>

Профиль продолжит направлять Claude на локальный шлюз, а шлюза нет. Поэтому Claude не откроется, а остальные сайты будут работать. Вернуть обычный доступ можно, сняв галочку защиты или удалив профиль.
</details>

<details>
<summary><b>Видит ли RelayDesk мои переписки с Claude?</b></summary>

Нет. Трафик идёт внутри TLS, RelayDesk его не расшифровывает и ничего не записывает.
</details>

## Сторонние компоненты

- [Mihomo](https://github.com/MetaCubeX/mihomo) — встроенный маршрутизатор, GNU GPL v3. Лицензия и ссылка на исходники лежат внутри приложения.
- [Tinyproxy](https://tinyproxy.github.io/) — ставится на ваш сервер из репозитория дистрибутива.
- Rust-помощник `client-relay` использует tokio, hyper и rustls.

## Лицензия

[MIT](LICENSE) © mitfleg

RelayDesk — независимый проект. Он не связан с Anthropic и не одобрен ею. Claude — товарный знак Anthropic.
