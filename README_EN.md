<div align="center">

<img src="docs/app.png" width="84" alt="WarpScout">
<h1>WarpScout for macOS</h1>
<p>A native Mac app for finding working WARP® endpoints on Apple Silicon and Intel.</p>
<p>
  <a href="https://github.com/HattabbI4/warpscout-gui-macos/releases/latest"><img src="https://img.shields.io/github/v/release/HattabbI4/warpscout-gui-macos?style=flat-square" alt="Release"></a>
  <a href="https://github.com/HattabbI4/warpscout-gui-macos/releases"><img src="https://img.shields.io/github/downloads/HattabbI4/warpscout-gui-macos/total?style=flat-square" alt="Downloads"></a>
  <a href="https://github.com/HattabbI4/warpscout-gui-macos/actions/workflows/release.yaml"><img src="https://img.shields.io/github/actions/workflow/status/HattabbI4/warpscout-gui-macos/release.yaml?style=flat-square&amp;label=CI" alt="CI"></a>
  <a href="#installation"><img src="https://img.shields.io/badge/macOS-14%2B-555555?style=flat-square" alt="macOS 14+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT"></a>
</p>
<p><a href="README.md">Русский</a> · <strong>English</strong></p>

</div>

**[Windows version](https://github.com/HattabbI4/warpscout-gui)**

## Installation

1. Download the ZIP for your Mac: **[Apple Silicon](https://github.com/HattabbI4/warpscout-gui-macos/releases/latest/download/WarpScout-macOS-arm64.zip)** or **[Intel](https://github.com/HattabbI4/warpscout-gui-macos/releases/latest/download/WarpScout-macOS-x86_64.zip)**. WarpScout 0.4.0 and later require macOS 14 Sonoma or later. Check your chip or processor under  → About This Mac.
2. Unzip it, drag **WarpScout.app** into Applications and open it from there.
3. If macOS cannot verify the developer, open **Первый запуск — Start Here.html** next to the app and select **English**. It links to the relevant System Settings pane and [Apple’s first-launch instructions](https://support.apple.com/en-us/102445). This build is ad-hoc signed and has not been notarized by Apple.

Choose the archive for your Mac on first install. WarpScout selects the matching architecture automatically for subsequent updates.

On first launch, the app automatically downloads the core for your processor from the [latest stable warpscout release](https://github.com/vernette/warpscout/releases/latest) and installs it at `~/Library/Application Support/WarpScout/warpscout`. If installation fails, open Settings and choose **Download core**, or select a local executable.
Subsequent launches use the installed copy. The core registers a WARP device on the first scan.

## Features

- **Scanner.** Test AmneziaWG, AmneziaWG 3.1, WireGuard, MASQUE (QUIC) and MASQUE H2 (TCP). Filter edge nodes, measure tunnel latency and packet loss, scan whole subnets and test download speed.
- **Advanced scanner.** Enter `warpscout scan` arguments and follow progress in the live log. AWG 3.1 supports padding and handshake settings.
- **Servers.** Results appear as the scan runs. Click an address to copy it, or start a local SOCKS5 proxy for that endpoint at `127.0.0.1:1080`. Proxy controls are also available in the menu bar.
- **Export.** Choose **Save configuration** for the server you want. The menu offers a native profile and compatible JSON formats for the selected address and port. Xray exports contain an array for `outbounds` (AWG and AWG 3.1 require 3x-ui, MASQUE requires Xray-core 26.10.21+). For sing-box, the file contains an array of WireGuard `endpoints`.
- **Settings.** Select or update the core, register a device or regenerate its key, and switch between Russian and English.

## Screenshots

| Scanner | Advanced scanner |
| :---: | :---: |
| [![Scanner](docs/screenshots/scanner-en.png)](docs/screenshots/scanner-en.png) | [![Advanced scanner](docs/screenshots/advanced-en.png)](docs/screenshots/advanced-en.png) |

| Working servers | Settings |
| :---: | :---: |
| [![Working servers](docs/screenshots/servers-en.png)](docs/screenshots/servers-en.png) | [![Settings](docs/screenshots/settings-en.png)](docs/screenshots/settings-en.png) |

The screenshots use example endpoints and measurements.

## Build and test

Use macOS 26 or later and Xcode or Command Line Tools with macOS SDK 26+. The release script tests use Python 3 and OpenSSL 3 or later on `PATH`. Building the arm64 and x86_64 archives does not require downloading the core.

```sh
git clone https://github.com/HattabbI4/warpscout-gui-macos.git
cd warpscout-gui-macos
./scripts/build.sh
open dist/WarpScout.app
```

```sh
./scripts/test.sh
python3 -m unittest discover -s Tests -p 'test_*.py'
```

Tests use a temporary source tree and a disposable signing key. The window test requires a graphical login session. To register a separate Cloudflare device and check all five protocols on your network, run `WARPSCOUT_LIVE_TEST=1 ./scripts/test.sh`. The local test account file is removed afterwards.

## Data and feedback

The account and last scan are stored in `~/Library/Application Support/WarpScout/`. Account files and exported profiles contain private keys. When reporting a bug, include the app, core and macOS versions and steps to reproduce with test data. [Issues](https://github.com/HattabbI4/warpscout-gui-macos/issues) · [Private security reports](SECURITY.md)

## Credits

- [vernette/warpscout](https://github.com/vernette/warpscout) provides the command-line WARP scanner, generates configuration files, and runs the local SOCKS5 proxy.

WarpScout is an independent project. Cloudflare and WARP are trademarks of Cloudflare, Inc.
