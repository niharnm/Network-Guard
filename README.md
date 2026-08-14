# Network Guard

Network Guard is a small macOS menu-bar utility for keeping local development services private on untrusted networks. It also provides a manual, temporary whole-Mac fallback through an iPhone connected over USB.

## What it does

- Keeps the macOS application firewall and stealth mode enabled.
- Blocks inbound LAN access to the configured Python, MariaDB, SSH forwarding, and SMB services while preserving localhost access.
- Provides a 60-minute developer-sharing mode that automatically returns to protected mode.
- Shows local protection, Cloudflare WARP, and underlying network status in the menu bar.
- Can make an active iPhone USB service primary for 60 minutes, then restore the exact prior network-service order.
- Restores the prior order early if the iPhone disconnects. A root watchdog continues if the menu app quits.

Network Guard does not disguise traffic, rotate tunnel protocols, inspect blocked destinations, or automatically switch networks because a particular service is blocked.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools
- Administrator approval when changing firewall or network-service state
- Cloudflare WARP is optional. When installed, Network Guard reports its status but does not change its configuration.
- The current protection profile targets Homebrew Python 3.14 and MariaDB installations used by the original development setup.

## Build

```sh
./scripts/check.sh
./scripts/build.sh
```

The ad hoc signed local build is written to `build/Network Guard.app`.

To install it for the current Mac:

```sh
ditto "build/Network Guard.app" "/Applications/Network Guard.app"
open "/Applications/Network Guard.app"
```

## iPhone USB fallback

1. Connect and trust the iPhone over USB.
2. Enable Personal Hotspot on the iPhone.
3. Open the Network Guard menu and choose **Use iPhone for 60 Minutes**.
4. Choose **Restore Wi-Fi Now** at any time, or wait for automatic restoration.

The fallback changes the whole Mac's network-service priority. It is not per-application or per-destination routing.

## Source layout

- `Sources/NetworkGuard.swift`: native AppKit menu-bar application
- `Resources/Network Guard.command`: firewall, status, USB fallback, and restoration commands
- `Info.plist`: app bundle metadata
- `scripts/`: local checks and reproducible app packaging
