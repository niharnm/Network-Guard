# Network Guard

Network Guard is a native macOS menu-bar utility for developers who connect a Mac to shared or untrusted networks. Its primary job is to prevent other devices on the local network from reaching development services running on the Mac, while keeping those services available through `localhost`.

It also reports Cloudflare WARP status and provides an optional, user-initiated 60-minute fallback through an iPhone connected over USB.

## In plain English

Some coding tools quietly open small servers on your Mac. Those servers let your browser, databases, containers, and test devices talk to your code. On a shared Wi-Fi network, another person on that network may also try to connect to those servers.

Think of those servers as doors:

- **Protect Now** closes the doors to other devices but keeps them open for programs running on your own Mac.
- **Share for 60 Minutes** temporarily opens selected doors when you intentionally need to test from another device.
- **Use iPhone for 60 Minutes** sends the whole Mac's internet connection through your iPhone's cellular data for one hour.
- **Restore Wi-Fi Now** stops that phone fallback and returns the Mac to its previous network order.

The simplest safe routine is:

1. Leave Network Guard on **Protected** most of the time.
2. Use **Share for 60 Minutes** only when you trust the network and need another device to reach your Mac.
3. Use the iPhone option only when you accept that all Mac applications may use cellular data.

Network Guard and WARP do different jobs:

| Tool | Plain-English job |
| --- | --- |
| **Network Guard** | Stops nearby devices from entering supported development services on your Mac. |
| **Cloudflare WARP** | Creates an encrypted internet connection between your Mac and Cloudflare when WARP can connect. |

Network Guard does not replace WARP. If WARP is blocked or disconnected, Network Guard can still close local doors, but it cannot create WARP's private internet tunnel.

## Purpose and limits

Network Guard protects local services by controlling the macOS application firewall and SMB sharing settings. It is designed for situations such as a school, hotel, airport, café, or shared office network where nearby devices should not be able to connect to development ports on your Mac.

Network Guard is not a VPN, proxy, DNS filter, antivirus product, or traffic-obfuscation tool. It does not encrypt ordinary outbound traffic, make blocked applications reachable, disguise destinations, rotate tunnel protocols, or bypass network policies. Cloudflare WARP remains responsible for its own encrypted tunnel when WARP is connected.

## What it protects

In **Protected** mode, Network Guard:

- Enables the macOS application firewall and stealth mode.
- Blocks inbound connections to the configured Homebrew Python, MariaDB, SSH forwarding, and SMB processes.
- Keeps those development services available locally through `localhost`.
- Disables guest access to the current user's Public-folder SMB share when one exists.
- Makes that SMB share read-only and requires encrypted SMB access.

The current profile targets the original development setup:

- Homebrew Python 3.14
- Homebrew MariaDB
- `/usr/bin/ssh`
- `/usr/sbin/smbd`

If your development tools use different binaries, update the paths near the top of `Resources/Network Guard.command` before relying on the status indicator.

## Menu modes

| Menu action | Behavior | Automatic end |
| --- | --- | --- |
| **Protect Now** | Stops other devices on the same network from connecting to the supported development tools on your Mac. | Remains active until another mode is selected. |
| **Share for 60 Minutes** | Lets another device connect to selected development tools for testing. File sharing remains blocked. | Protected mode returns after 60 minutes. |
| **Use iPhone for 60 Minutes** | Makes the iPhone's cellular connection the main internet connection for every Mac application. | Returns to the previous network order after 60 minutes or when the iPhone disconnects. |
| **Restore Wi-Fi Now** | Stops iPhone fallback and returns to the network order used before fallback started. | Immediate. |

Use **Share for 60 Minutes** only on a network where you intentionally want another device to reach your development services.

## Status indicators

The menu reports three independent states:

- **Protection**: Protected, Developer Sharing, or Needs Attention.
- **WARP**: Connected or Not Connected.
- **Connection**: Wi-Fi, iPhone USB, another active service, or Unavailable.

The menu-bar icon also changes:

- Solid shield: local protection is active and WARP is connected.
- Shield with an exclamation mark: local protection is active, but WARP is not connected.
- Open lock: Developer Sharing is active.
- Warning triangle: the firewall or sharing configuration needs attention.

Local protection and WARP are separate. A protected Mac can still show **WARP: Not Connected**, and Network Guard does not force WARP to connect.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools
- Administrator approval when changing firewall or network-service state
- Cloudflare WARP is optional
- An iPhone, USB cable, and Personal Hotspot are required only for iPhone fallback

The app is built and ad hoc signed locally. It is not Developer ID signed or notarized for public distribution.

## Build and install

Clone the repository and enter its directory:

```sh
git clone https://github.com/niharnm/Network-Guard.git
cd Network-Guard
```

Run the checks and build the app:

```sh
./scripts/check.sh
./scripts/build.sh
```

The app is written to `build/Network Guard.app`.

Quit any existing Network Guard process from its menu before replacing the installed copy. Then install and open the new build:

```sh
ditto "build/Network Guard.app" "/Applications/Network Guard.app"
open "/Applications/Network Guard.app"
```

The app runs only in the menu bar and does not appear in the Dock. Open the shield menu and select **Launch at Login** if it should start automatically after sign-in.

## Recommended first use

1. Build and install the app.
2. Open the shield menu.
3. Select **Protect Now**.
4. Approve the macOS administrator prompt.
5. Reopen the menu and confirm **Protection: Protected**.
6. Check the separate WARP and Connection status lines.

Administrator approval is requested only when Network Guard changes firewall or network-service settings. Reading status does not require administrator access.

## iPhone USB fallback

The Mac has one built-in Wi-Fi adapter, so it cannot remain connected to ordinary Wi-Fi and an iPhone Wi-Fi hotspot at the same time through that adapter. Network Guard therefore uses Wi-Fi for the normal connection and USB tethering for the temporary second connection.

To start fallback:

1. Connect the iPhone to the Mac with a USB cable.
2. Trust the Mac if the iPhone asks.
3. Enable **Personal Hotspot** on the iPhone.
4. Wait until macOS shows an active `iPhone USB` network service.
5. Open Network Guard and select **Use iPhone for 60 Minutes**.
6. Approve the administrator prompt.

During fallback:

- The iPhone becomes the primary connection for the whole Mac, not only one application or destination.
- WARP settings are left unchanged and WARP may reconnect over the iPhone connection.
- Cellular data can be used by every application and background process on the Mac.
- Selecting the action again resets the remaining time to 60 minutes without replacing the original saved service order.

Network Guard restores the exact prior order when the timer expires, when the iPhone disconnects, or when **Restore Wi-Fi Now** is selected. A privileged watchdog performs restoration even if the menu app quits. If stale fallback state is found after relaunch, Network Guard requests approval to restore it.

## Troubleshooting

### Use iPhone is unavailable

Confirm that the iPhone is connected by USB, trusted, Personal Hotspot is enabled, and the `iPhone USB` service is enabled in macOS Network settings. Network Guard refuses to change service order until that interface has an active IPv4 address.

### Protection says Needs Attention

Select **Protect Now** and approve the administrator prompt. If the warning remains, run the plain status command and inspect which entry is not blocked:

```sh
"Resources/Network Guard.command" --status-plain
```

### Check connection and fallback state

```sh
"Resources/Network Guard.command" --network-status-plain
```

This command reports the underlying primary service, whether Wi-Fi and iPhone USB are active, and whether fallback is inactive, active, or stale.

### Restore the prior network order

Use **Restore Wi-Fi Now** from the menu. The equivalent command is:

```sh
"Resources/Network Guard.command" --restore-network-quiet
```

### WARP is not connected

Open Cloudflare WARP from the Network Guard menu and inspect WARP's own status. Network Guard reports that state but does not alter WARP configuration or create another tunnel.

## Source layout

- `Sources/NetworkGuard.swift`: native AppKit menu-bar application
- `Resources/Network Guard.command`: firewall, status, USB fallback, watchdog, and restoration commands
- `Info.plist`: application bundle metadata
- `scripts/check.sh`: shell, property-list, privacy, and Swift type checks
- `scripts/build.sh`: local application packaging and ad hoc signing

## Small glossary

- **Local service**: a program running on your Mac that listens for connections, such as a development website or database.
- **Localhost**: your Mac talking to itself. Protected mode keeps this working.
- **Inbound connection**: another device trying to connect to a program on your Mac.
- **SMB**: the file-sharing system built into macOS.
- **Network-service order**: the priority macOS uses when more than one internet connection is available.
- **WARP tunnel**: the encrypted connection created by Cloudflare WARP when WARP is connected.
