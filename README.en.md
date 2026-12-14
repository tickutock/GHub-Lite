# GHub Lite

[中文](README.md) | **English**

A lightweight macOS menu bar app for viewing and configuring a paired Logitech G703 LIGHTSPEED mouse. All settings are written directly to the mouse's onboard memory without requiring a Logitech account or background daemon.

## Why GHub Lite

- **Tiny & Native**: Built purely with Swift and SwiftUI — the release bundle archive is ~550 KB with no heavy runtime or background services.
- **Local-First, No Account**: No Logitech login, no cloud sync, no telemetry. Changes are stored directly in onboard profiles and work without official G HUB running.
- **Focused on Logitech G Onboard Profiles**: Supports switching between 5 onboard profiles, 4 DPI stages, polling rate, dual-zone lighting (primary & logo), and Base + G-Shift button remapping.
- **Load-Aware Battery Estimation**: Estimates remaining runtime from discharge voltage alongside polling rate and lighting load, and preserves pre-plug charge percentage when charging to avoid voltage-spike jumps.
- **Unobtrusive Menu Bar Presence**: Display battery percentage, current DPI, or hide the menu bar icon completely while running quietly in the background.

## Preview

| Performance (DPI & Polling Rate) | Lighting | Button Mapping |
| :---: | :---: | :---: |
| <img src="docs/screenshots/001.png" width="250" alt="Performance Settings" /> | <img src="docs/screenshots/002.png" width="250" alt="Lighting Settings" /> | <img src="docs/screenshots/003.png" width="250" alt="Button Mapping" /> |

## Compatibility & Prerequisites

> [!IMPORTANT]
> - **Supported OS & Hardware**: Requires **macOS 14 or later**. Currently tailored for **Logitech G703 LIGHTSPEED** connected via a **Logitech USB receiver**. Other Logitech models or direct Bluetooth connections are not guaranteed to work.
> - **Software Conflicts**: Quit the official **Logitech G HUB** (and any other tool that claims Logitech HID interfaces) before using GHub Lite, otherwise exclusive HID access will prevent reading or writing settings.
> - **Permissions**: macOS requires **Input Monitoring** permission (`System Settings → Privacy & Security → Input Monitoring`) to communicate with the HID receiver and record key combinations.

## Features

From top to bottom, the panel shows battery status, menu bar display options, and the active onboard profile. Switching profiles updates the four configuration sections below; battery and menu bar display settings are global.

- **Battery**: Estimates percentage from discharge voltage and displays voltage, charging state, and approximate remaining runtime (calculated from the mouse's rated battery life under current polling rate and lighting load). Retains the pre-plug percentage while charging.
- **Menu Bar Display**: Show battery percentage, current DPI, or hide the icon. Launching the app again while hidden temporarily reveals the icon and opens the panel; clicking outside hides both again while the app stays running.
- **Profiles**: Read onboard profiles stored on the mouse and switch between them.
- **DPI**: Edit 4 DPI stages (rounded to steps of 50, range 100–25600) and click **Use** on any stage to activate it.
- **Polling Rate**: Switch between rates reported by the mouse (e.g. 125 Hz, 500 Hz, 1000 Hz).
- **Lighting**: Independently configure the primary zone and logo zone with Off, Fixed, Cycle, or Breathing effects, custom colors, and brightness (applied on slider release).
- **Buttons**: Configure Left, Right, Middle, Back, Forward, and DPI buttons across both Base and G-Shift layers — assign mouse buttons, scroll actions, DPI actions, media keys, common system shortcuts, or record a custom key combination (macros are not supported).

## Download & Gatekeeper Note

Prebuilt archives (`.zip` / `.dmg`) on GitHub Releases are **ad-hoc signed** (`codesign --force --sign -`) without an Apple Developer ID signature or notarization. On first launch, macOS Gatekeeper may block the app.

To allow launching:
1. Remove the quarantine attribute in Terminal and open the app:
   ```sh
   xattr -cr "GHub Lite.app"
   open "GHub Lite.app"
   ```
2. Or go to **System Settings → Privacy & Security** and click **Open Anyway** at the bottom.

> [!NOTE]
> Because ad-hoc signatures are not tied to a Developer ID certificate, macOS may reset **Input Monitoring** permission after replacing or rebuilding the app. If the device cannot be read after an update, remove the old entry in **System Settings → Privacy & Security → Input Monitoring** and re-enable it.

## Build from Source

Requires the Swift 6 toolchain included with Xcode:

```sh
scripts/build-app.sh
open "GHub Lite.app"
```

The script builds the release binary, assembles `GHub Lite.app`, and applies an ad-hoc signature. A CLI probe tool `GHubLiteProbe` is also included (`swift run GHubLiteProbe`).

Run unit tests:

```sh
swift test
```

## Community

Discussions and feedback are welcome on [LINUX DO](https://linux.do/).

## Disclaimer

This is an independent, unofficial open-source project licensed under the MIT License and is not affiliated with, endorsed by, or sponsored by Logitech. Logitech, G HUB, G703, and LIGHTSPEED are trademarks of their respective owners.
