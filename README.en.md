<p align="center">
  <img src="docs/images/icon.png" width="88" alt="">
</p>
<h1 align="center">RelayDesk</h1>
<p align="center">
  <strong>Separate routes for Claude, Antigravity and BB on your Mac</strong><br>
  Your own VPS over SSH or an existing proxy · macOS 13+ · Apple Silicon and Intel
</p>
<p align="center">
  <a href="https://github.com/mitfleg/RelayDesk/releases/latest"><strong>Download for macOS</strong></a> ·
  <a href="#whats-new-in-257">New in 2.5.7</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="docs/guide.md">Guide (RU)</a> ·
  <a href="https://youtu.be/KtvxrBrWI4o">Video (RU)</a> ·
  <a href="README.md">Русский</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero.png">
  <img width="100%" src="docs/images/overview-light.png" alt="RelayDesk overview with a server, response time chart and launch button for each app, followed by recent events">
</picture>

Switch Claude to another server from the menu bar while Antigravity and BB keep their current routes. RelayDesk checks the new route’s public IP before switching. Each app can have its own backup server.

The interface is in Russian. The setup steps below include the labels you’ll see on your Mac.

## What's new in 2.5.7

Paste `IP:port:username:password` into **Готовый прокси / VLESS**. RelayDesk fills in the fields and selects SOCKS5. For an HTTP proxy, change the protocol before checking the connection.

Each Mihomo process now has its own cache. This fixes an IP check failure when another tunnel is already running.

Check for signed updates from GitHub under **О приложении**. RelayDesk asks before installing an update. To upgrade from 2.5.3, download `RelayDesk-2.5.7-macOS-universal.zip`.

### In 2.5.3

RelayDesk, the Claude, Antigravity and BB launchers, and the Companion extension now share a blue icon with three connected dots. Your server and route settings stay the same.

### In 2.5.2

- **VLESS with an active VPN.** If the IP check times out, select Wi-Fi or Ethernet for the [connection to the VLESS server](docs/images/setup-vless-direct.png). This choice applies to one profile. New profiles follow the macOS route by default.
- **Link import and IP checks.** RelayDesk accepts Markdown links with an escaped colon. If ipify returns no IPv4 address, RelayDesk retries through the same proxy using Cloudflare. An unexpected address still fails the check.
- **RelayDesk Companion.** The extension now supports light and dark mode. Check the current tab and add its hostname to the list in one click. The Claude indicator turns amber when requests pause. You can retry from the affected tab.

### Menu bar and browser extension

<table>
  <tr>
    <th width="33%">Menu bar</th>
    <th width="33%">Route verified</th>
    <th width="33%">Requests paused</th>
  </tr>
  <tr>
    <td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png"><img src="docs/images/dashboard-light.png" alt="Menu bar panel with server selection and app launch buttons"></picture></td>
    <td valign="top"><img src="docs/images/companion-dark.png" alt="Companion in dark mode with automatic pausing enabled for the current site"></td>
    <td valign="top"><img src="docs/images/companion-paused.png" alt="Companion in light mode with Claude paused while Antigravity stays connected"></td>
  </tr>
</table>

To use **Companion** in Chrome, Brave or Edge, open **Защита → Профиль Claude**, enable **Локальный мост** and click **Открыть папку расширения**. In the browser’s extensions manager, enable developer mode, choose **Load unpacked** and select that folder. [Site list and WebRTC settings (RU)](docs/guide.md#relaydesk-companion)

## Quick start

1. Download the universal ZIP from [Releases](https://github.com/mitfleg/RelayDesk/releases). Unzip it and move all four apps into the same Applications folder. Open **RelayDesk**.
2. Click the menu bar icon and choose **Серверы → Добавить сервер**. Select the apps to route and choose a connection type.

   - [Готовый прокси / VLESS](docs/images/setup-vless-direct.png) — paste an existing proxy URL and check the host and port. RelayDesk accepts VLESS with REALITY or TLS, Trojan, Shadowsocks, SOCKS5, HTTP and HTTPS.
   - [Свой VPS по SSH](docs/images/setup-light.png) — enter your VPS host, user and password or SSH key. Verify the host fingerprint against your provider’s console. RelayDesk sets up Tinyproxy and creates a dedicated key.

3. Click **Продолжить** and wait for IP verification. In **Обзор**, click **Открыть** next to the app you want to launch. Quit any running copy of that app first.
4. To protect Claude in Chrome, Safari and Claude Desktop on macOS 14+, open [Защита → Профиль Claude](docs/images/settings-protection.png), choose **Установить только защиту** and approve the profile in macOS. Then click **Проверить Chrome и Safari**.

> **Direct mode (Напрямую)** sends the connection to the VLESS server outside the VPN. The server will see your network’s public IP. Select **Как в macOS** to restore the default route. [Connection settings (RU)](docs/guide.md#подключение-vless-при-работающем-vpn)

Automatic VPS setup requires Ubuntu 22.04, 24.04, 26.04 or Debian 12 with systemd and root or sudo access. An existing proxy requires no SSH access.

<details>
<summary><strong>Installation, updates and building from source</strong></summary>

The ZIP contains `RelayDesk.app`, `Claude via RelayDesk.app`, `Antigravity via RelayDesk.app` and `BB via RelayDesk.app`. When updating, quit RelayDesk with ⌘Q and replace all four apps. This temporarily stops active tunnels.

The build is ad hoc signed. On first launch, macOS may ask for approval in System Settings → Privacy & Security.

To build from source, install Xcode Command Line Tools and Rust with Cargo. The installer places the apps in `~/Applications`.

```sh
git clone https://github.com/mitfleg/RelayDesk.git
cd RelayDesk
./install.command
```

[Build, test and sign (RU)](docs/development.md) · [Migration (RU)](docs/guide.md#установка-и-обновление) · [Uninstall (RU)](docs/guide.md#удаление)

</details>

## Changes since 2.2.0

The menu bar panel and main window now share a Liquid Glass design. Pick a backup for each app under **Серверы**. When a connection drops, open its route to see which check failed.

<table>
  <tr><th width="50%">Primary and backup servers</th><th width="50%">Route diagnostics</th></tr>
  <tr>
    <td><img src="docs/images/servers.png" alt="Server list and individual backup selectors for each app"></td>
    <td><img src="docs/images/dashboard-diagnostics.png" alt="Antigravity diagnostics showing a working SSH tunnel and a closed local port 18890"></td>
  </tr>
</table>

| Task | Where to find it |
| --- | --- |
| Connect an existing proxy | [Серверы → Добавить сервер](#quick-start) |
| Pause apps when a route fails, restrict by IP, CIDR range or country | [Защита → Приложения](docs/guide.md#правила-для-приложений) |
| Check six web and API endpoints, IP reputation, DNS, IPv6 and WebRTC | [Защита → Диагностика](docs/guide.md#диагностика-утечек) |
| Run a command through a verified route or get JSON status | [relaydesk run and relaydesk status](docs/guide.md#командная-строка) |
| Run a Linux agent in Docker with an optional project folder | [Защита → Изоляция](docs/guide.md#агенты-в-linux-бета) |
| Back up settings, skills and recent conversations locally | [Защита → Копии](docs/guide.md#локальные-копии) |
| Hide IPs and server addresses while sharing your screen | [Eye icon in the menu bar panel or overview](docs/guide.md#демонстрация-экрана) |

## How protection works

**The Claude profile** routes selected domains through a local gateway. The gateway closes connections on an IP mismatch, tunnel loss or verification expiry. If you quit RelayDesk while the profile is installed, those domains remain pointed at an unavailable gateway. [Restore access (RU)](docs/guide.md#kill-switch)

**App rules** pause processes after a failure is detected. Starting an app from Finder does not change its route. Launch it through RelayDesk and keep in mind that some clients ignore proxy settings. [How automatic pausing works (RU)](docs/guide.md#как-работает-пауза)

**Companion** pauses requests to listed sites if the Claude route loses verification. Other sites continue to work. The WebRTC restriction applies to the whole browser profile.

RelayDesk does not decrypt HTTPS or install a root certificate. Proxy credentials and keys stay on your Mac. Remove personal data before sharing diagnostics. [Report vulnerabilities privately](SECURITY.md).

## Resources

- [14-minute video walkthrough in Russian](https://youtu.be/KtvxrBrWI4o) covering VPS setup, backup servers and a Kill Switch test in an earlier version.
- [User guide (RU)](docs/guide.md) · [Claude Code](docs/guide.md#claude-code) · [Antigravity and BB](docs/guide.md#antigravity-и-bb) · [Contributing](CONTRIBUTING.md) · [CI](https://github.com/mitfleg/RelayDesk/actions/workflows/ci.yml)
- RelayDesk bundles [Mihomo](https://github.com/MetaCubeX/mihomo) under GPLv3 with its license and source link. VPS setup installs [Tinyproxy](https://tinyproxy.github.io/) from the distribution’s repositories. The `client-relay` helper uses Tokio, Hyper and rustls.

[MIT](LICENSE) © mitfleg
