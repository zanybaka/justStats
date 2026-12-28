# justStats

[![CI](https://github.com/zanybaka/justStats/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zanybaka/justStats/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/zanybaka/justStats)](https://github.com/zanybaka/justStats/releases/latest)

See what's filling your disk, using your connection or taking up RAM from a single macOS menu bar icon. Click the icon to open justStats. It remembers your last tab until you quit.

**[Download justStats.zip](https://github.com/zanybaka/justStats/releases/latest/download/justStats.zip)** · Apple silicon · macOS 15 or later · [First launch](#install)

[Disks](#disks) · [Network](#network) · [Memory](#memory) · [Alerts](#memory-alerts) · [Release notes](CHANGELOG.md)

## Disks

Check free space on each volume and see how much storage goes to apps, media and other files. The menu bar icon changes shape and color as your startup disk fills up. Set your own thresholds in GB or percent in Settings.

<p align="center">
  <img src="docs/images/popover.png" width="46%" alt="Disks in light mode with two volumes, category bars and the largest files on Macintosh HD">
  &nbsp;
  <img src="docs/images/popover-dark.png" width="46%" alt="Disks in dark mode with two volumes and file sizes on disk">
</p>

Hover over a large file to reveal it in Finder, hide it from the list or move it to Trash after confirmation. The list uses space occupied on disk when available. Category totals and search results depend on Spotlight indexing.

## Network

Watch download and upload speeds and check totals since startup. **Reset** starts a new count in justStats. Network sampling stops when you switch tabs or close the panel.

<p align="center">
  <img src="docs/images/network.png" width="46%" alt="Network in light mode with live rates, Wi-Fi details and traffic by process">
  &nbsp;
  <img src="docs/images/network-dark.png" width="46%" alt="Network in dark mode with the throughput graph and both sections expanded">
</p>

Expand **Interfaces** for Wi-Fi signal, local IP, DNS and a latency check. macOS requires Location permission to show the Wi-Fi network name. Expand **Top processes** to find the apps transferring the most data.

## Memory

Start with **Memory pressure**. The chart covers the last 30 minutes. **Free RAM** counts unused memory. **Available RAM** includes that free memory and an estimate of what macOS could reclaim from file-backed pages.

<p align="center">
  <img src="docs/images/memory.png" width="46%" alt="Memory in light mode showing pressure, available RAM, swap rates and the fastest growing apps">
  &nbsp;
  <img src="docs/images/memory-dark.png" width="46%" alt="Memory in dark mode with a warning, swap activity and the largest memory consumers">
</p>

**Swap used** is the space already occupied on disk. **Swap activity** shows how fast pages move back into RAM (blue, above the line) and out to disk (orange, below). Hover over an interval to see both peak rates. Swap out can be zero while Swap used stays high.

**Fastest growing** compares each app with its earliest reading in the last five minutes. **Top consumers** ranks apps by memory footprint, including compressed and swapped pages. Use the **…** menu to show or quit an app. Force Quit asks for confirmation because you can lose unsaved work. justStats never closes apps automatically.

### Memory alerts

Click **Enable & test** to allow notifications and send a test without filling RAM. Use **Test alert** to repeat it. If you miss a banner, check Notification Center and Focus settings.

With the panel closed, justStats checks memory every 30 seconds and listens for pressure changes. A badge warns you about pressure or rapid growth. Notifications cover critical pressure and sustained growth of at least 2 GiB within five minutes. Click a notification to open Memory.

All screenshots use example data. Memory history stays on your Mac and clears when you quit.

## Install

1. Download [justStats.zip](https://github.com/zanybaka/justStats/releases/latest/download/justStats.zip) and unzip it.
2. In Finder, drag **justStats.app** into **Applications** before opening it. This lets the updater replace the app in place.
3. The app has no Apple Developer ID or notarization. If macOS blocks first launch, review [Apple's guidance](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac). Only if you trust the download, open **System Settings**, choose **Privacy & Security** and click **Open Anyway**.

Use the gear button or **⌘,** for Launch at Login, disk thresholds and update settings. **Check for Updates** uses Sparkle to verify signed updates.

## Development and license

See the [developer guide](README.Dev.md) for builds, tests, performance measurements and releases. justStats uses the [MIT license](LICENSE) and bundles [Sparkle](THIRD-PARTY-LICENSES.md).
