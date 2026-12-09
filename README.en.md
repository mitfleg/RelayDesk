<p align="center">
  <img src="docs/images/icon.png" alt="RelayDesk" width="96">
</p>

<h1 align="center">RelayDesk</h1>

<p align="center">
  <b>Your own server for Claude on the Mac — with a kill switch.</b><br>
  <a href="https://github.com/mitfleg/RelayDesk/releases/latest">Download</a> ·
  <a href="README.md">Русский</a>
</p>

---

RelayDesk is a macOS menu bar app that provisions your own VPS, routes all Claude traffic through it over an SSH tunnel, and blocks Claude from reaching the network whenever the route can't be verified. The rest of your traffic is left alone.

> The app UI and the main documentation are in Russian.

## Video walkthrough

<a href="https://youtu.be/KtvxrBrWI4o"><img src="docs/images/video.jpg" alt="RelayDesk video walkthrough on YouTube" width="640"></a>

**[▶ Watch on YouTube](https://youtu.be/KtvxrBrWI4o)** (14 min, in Russian with Russian subtitles): setup, your own VPS, backup server, Claude protection and a live kill switch test.

## Features

- **One-click VPS setup.** Installs and configures Tinyproxy on Ubuntu 22.04/24.04/26.04 or Debian 12 — no Linux console needed.
- **Encrypted SSH tunnel.** The proxy listens on `127.0.0.1` only; a dedicated key can only forward that port (no shell).
- **Egress IP verification** through the tunnel itself, with automatic recovery and a same-city backup VPS.
- **Claude protection for Chrome, Safari, Claude Desktop and Claude Code** via a standard macOS configuration profile — no HTTPS interception, no root certificates, no TUN.
- **Fail-closed gateway.** The egress IP is re-checked every 5 seconds and each check grants a 28-second lease (tolerating a single transient probe timeout while the SSH tunnel stays up). On IP mismatch or tunnel drop, Claude connections are closed.
- **Independent routing for Antigravity and BB.** Assign each VPS to any combination of **Claude** (`18889`), **Antigravity** (`18890`), and **BB** (`18893`), and launch desktop Antigravity or BB through `Antigravity via RelayDesk.app` and `BB via RelayDesk.app` with startup egress IP verification.
- **Redacted diagnostics** you can paste into an issue.

## How it works

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
        chrome["Chrome"] --> gate
        safari["Safari"] --> gate
        desktop["Claude Desktop"] --> gate
        code["Claude Code"] --> gate
        gate{{"RelayDesk gateway<br/>egress IP verified?"}}
        other["Other sites"]
    end
    gate -- "SSH tunnel" --> vps["Your VPS<br/>Tinyproxy on 127.0.0.1"]
    vps --> claude(("Claude"))
    other -. "direct or via your VPN" .-> net(("Internet"))
```

## Requirements

- macOS 13+ (client protection needs macOS 14+), Apple Silicon or Intel
- A VPS running Ubuntu 22.04/24.04/26.04 or Debian 12 with systemd, password or SSH key access, root or sudo

## Install

Download the universal ZIP from the [latest release](https://github.com/mitfleg/RelayDesk/releases/latest) and move **RelayDesk.app**, **Antigravity via RelayDesk.app**, and **BB via RelayDesk.app** to the same Applications folder. The build is ad-hoc signed, so on first launch macOS may ask you to allow it in **System Settings → Privacy & Security**.

Or build from source (Xcode Command Line Tools and Rust required):

```sh
git clone https://github.com/mitfleg/RelayDesk.git
cd RelayDesk
./install.command
```

See [docs/development.md](docs/development.md) for build, test and notarization details.

## License

[MIT](LICENSE). Bundles [Mihomo](https://github.com/MetaCubeX/mihomo) (GPL-3.0) as a separate executable; its license and source link ship inside the app.

RelayDesk is an independent project and is not affiliated with or endorsed by Anthropic. Claude is a trademark of Anthropic.
