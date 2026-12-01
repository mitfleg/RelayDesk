# Разработка RelayDesk

## Структура

| Путь | Что внутри |
|---|---|
| `Sources/RelayCore` | Импорт профилей, SSH, настройка прокси, восстановление туннеля, шлюз защиты Claude |
| `Sources/RelayApp` | Интерфейс SwiftUI и интеграция с меню macOS через AppKit |
| `Helpers/client-relay` | HTTP/2-релей на Rust (tokio, hyper, rustls) |
| `scripts/` | Сборка, упаковка Mihomo и `client-relay`, генерация иконки |
| `Tests/` | Тесты XCTest и стенды: Debian в контейнере, локальный SSH-сервер, профиль macOS |

Приложение использует системные OpenSSH и curl.

## Сборка

Нужны Xcode Command Line Tools, Cargo и цели Rust для выбранных архитектур. Для универсального приложения:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./scripts/build.zsh --universal
```

`--native` собирает приложение только для архитектуры текущего Mac. Скрипт сборки проверяет SHA-256 Mihomo и включает его в `RelayDesk.app` вместе с лицензией. Готовое приложение содержит Mihomo и HTTP/2-релей для обеих архитектур. Пользователю устанавливать инструменты разработки не требуется.

Результат: `dist/RelayDesk.app`, `dist/RelayDesk-macOS.zip` и для универсальной сборки `dist/RelayDesk-<версия>-macOS-universal.zip`.

## Тесты

```sh
swift test
```

Интеграционные проверки запускаются отдельно. Go нужен только для тестового SSH-сервера, Docker — для стенда Debian.

```sh
RELAYDESK_RUN_LOCAL_SSH_TEST=1 swift test --filter LocalSSHTests
Tests/Fixtures/DebianVPS/check.zsh
```

Что уже проверено:

- сборка для `arm64` и `x86_64`, локальная подпись и целостность ZIP;
- форма добавления сервера: фокус, Tab и Shift+Tab, вставка IP и скрытого пароля, показ пароля, сообщение у неверного IP, Cmd+C/X/V/A;
- импорт и сохранение профилей, сверка ключа SSH, проверка CONNECT и исходящего IP, переключение, удаление и восстановление после сбоя;
- вход по ключу и отказ при подмене ключа с локальным OpenSSH, вход по паролю через системный OpenSSH и Связку ключей;
- установка и повторная настройка Tinyproxy в контейнерах Debian 12: привязка к `127.0.0.1:8888`, SSH-ключ для туннеля, исходящий IP;
- переключение, перезапуск и откат после имитации сбоя между двумя контейнерами с настоящим launchd на Mac.

Ещё не проверены установка и восстановление после перезагрузки на VPS с полноценным systemd.

## Подпись и notarization

Для распространения без предупреждений Gatekeeper подпишите приложение сертификатом Developer ID Application и отправьте на проверку Apple:

```sh
RELAY_SIGN_IDENTITY='Developer ID Application: Your Company (TEAMID)' ./scripts/build.zsh --universal
xcrun notarytool submit dist/RelayDesk-macOS.zip --keychain-profile relaydesk-notary --wait
xcrun stapler staple dist/RelayDesk.app
ditto -c -k --sequesterRsrc --keepParent dist/RelayDesk.app dist/RelayDesk-macOS.zip
```

После подтверждения Apple проверьте финальный архив на Mac с включённым Gatekeeper. См. [Developer ID](https://developer.apple.com/developer-id/) и [процесс notarization](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
