---
name: open-speedify-linux
description: Install and run the Open Speedify (speedbond) multi-link QUIC bonding VPN client and interactive Linux TUI (`speedbond` command) to combine Alfa USB Wi-Fi, built-in laptop Wi-Fi, Android/iPhone USB tethering, and Ethernet via a self-hosted VPS relay.
metadata:
  created: "2026-12-15"
  verified: "2026-12-15; Debian 13 trixie; Linux 6.12.121+deb13-amd64; open-speedify v0.6.0"
---

# Open Speedify (`speedbond`) on Native Linux

Agent runbook for installing the Linux `speedbond` client + interactive TUI so a
user can type `speedbond` from any terminal to bond multiple WAN links (Alfa USB
Wi-Fi, built-in Wi-Fi, Android/iPhone USB tethering, Ethernet) through their
self-hosted VPS relay.

## Rules

1. **Never commit or print secrets.** `relays.json` (server IPs, TLS SHA-256 pins,
   `SPEEDBOND_TOKEN`) must stay out of Git, chat logs, and command-line URLs, with
   permissions `0600` at `/etc/speedbond/relays.json`.
2. **Do not assume a VPS is bundled.** `open-speedify` is self-hosted. Reuse the
   user's existing `relays.json` (or read `/etc/speedbond/relay.crt` and
   `/etc/speedbond/environment` from their existing VPS) before offering to deploy
   a new VPS with `deploy-relay.sh`.
3. **Prefer the prebuilt release binary on slow links.** Downloading
   `speedbond-linux-amd64` (or `arm64`) from GitHub Releases (~12 MB) is much
   faster than installing the Go toolchain (~50 MB + modules).
4. **Cooperate with Alfa auto-switch scripts.** If `/usr/local/sbin/alfa-wifi-switch`
   is installed, make it exit early when `speedbond-bin` is running so both Alfa
   and built-in laptop Wi-Fi can stay connected simultaneously for bonding.

## 1. Install the Linux client binary

Install `/usr/local/libexec/speedbond-bin` from the latest GitHub release (or build
from source with Go 1.24+):

```sh
sudo mkdir -p /usr/local/libexec /etc/speedbond
sudo curl -fL -o /usr/local/libexec/speedbond-bin \
  https://github.com/eminogrande/open-speedify/releases/latest/download/speedbond-linux-amd64
sudo chmod 755 /usr/local/libexec/speedbond-bin
/usr/local/libexec/speedbond-bin interfaces
```

Verify kernel USB phone tethering modules are present (no extra driver install
needed on standard Debian/Ubuntu kernels):

```sh
modinfo ipheth rndis_host cdc_ether | grep '^filename:'
```

## 2. Install the `speedbond` TUI & CLI launcher

Install a zero-dependency Python 3 (`curses`) wrapper at `/usr/local/bin/speedbond`
(`chmod 755`) that:

- Auto-elevates with `sudo -E` when starting/stopping the TUN interface.
- Reads `/etc/speedbond/relays.json` (falling back to `~/.config/open-speedify/relays.json`).
- Classifies Linux interfaces via `/sys/class/net/<if>/device`:
  - `0bda:8813` → `Alfa AWUS1900`
  - PCI wireless → `Laptop Wi-Fi`
  - `ipheth` → `iPhone USB`
  - `rndis_host` / `cdc_ether` / `cdc_ncm` → `Android/Phone USB`
  - PCI wired → `Ethernet`
- Detects bondable links by checking for both an IPv4 address and an IPv4 default
  route (`ip -o -4 route show default`).
- Exposes interactive TUI controls:
  - `[s]` Start / Stop bonding (`speedbond-bin pick` → `speedbond-bin client -route=true`)
  - `[m]` Toggle **Bond All + Failsafe** ↔ **Fastest Only (Auto Switch)** via `POST /links/standby`
  - `[r]` Live VPS relay switch via `POST /relay` (JSON body, never token in URL)
  - `[a]` Add link (`POST /links/add`), `[space]` Pause/Resume, `[x]` Remove
  - `[b]` Run solo vs. bonded speed proof (`speedbond-bin bench`)
  - `[c]` Interactive relay setup wizard (hidden token input, saves `chmod 600`)
  - `[l]` View `/var/log/speedbond.log`
- Auto-joins newly plugged-in ready WAN links (e.g., USB-tethered phone or second
  Wi-Fi) while bonding is active.

## 3. Configure VPS relay (`relays.json`)

Copy an existing `relays.json` to `/etc/speedbond/relays.json` (`chmod 600`), press
`[c]` inside `speedbond`, or deploy a new VPS:

```sh
speedbond deploy root@YOUR_VPS_IP "Label"
```

Format:

```json
{
  "selected": "auto",
  "relays": [
    {
      "name": "Example VPS",
      "server": "YOUR_VPS_IP:443",
      "pin": "SHA256_CERT_FINGERPRINT",
      "token": "SHARED_SECRET_MIN_16_CHARS"
    }
  ]
}
```

## 4. Combining two Wi-Fi cards (Alfa + built-in Wi-Fi)

- **Best speed gain:** connect the Alfa and built-in Wi-Fi to **different** Wi-Fi
  networks (e.g., home router + phone hotspot / second ISP).
- **NetworkManager note:** a single saved Wi-Fi profile can only be active on one
  interface at a time. Start `speedbond` first (so any Alfa auto-switch script
  pauses), then connect the second Wi-Fi interface to a second SSID; `speedbond`
  will auto-join it within ~2 seconds.

## 5. Verify

```sh
speedbond pick
speedbond status
speedbond bench
```

## Evidence boundary

Verified on **2026-12-15** (Debian 13 trixie, Linux `6.12.121+deb13-amd64`,
`open-speedify v0.6.0` prebuilt `speedbond-linux-amd64`): binary installation,
interface detection (`Alfa AWUS1900`, `Laptop Wi-Fi`, `Ethernet`), kernel phone
tethering modules (`ipheth`, `rndis_host`, `cdc_ether`), and `alfa-wifi-switch`
cooperation. End-to-end live tunnel throughput against a remote VPS was not run on
this host because no `relays.json` credentials were present yet.
