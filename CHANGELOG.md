# Changelog

All notable changes to this project are documented here. Dates use ISO format.

## [Unreleased]

### Fixed

- **Relay reinstall keeps its UDP port (`install.sh`):** a reinstall no longer moves an already-running speedbond relay from 4545 to 443 just because 443 is free. `deploy-relay.sh` now calls the same `install.sh relay` path, so it no longer needs a local Go toolchain.
- **User-local client install (`install.sh`):** if `PREFIX` is writable, the client installer no longer insists on sudo. That lets a laptop install into `~/.local` without a password prompt.

## [0.7.0] - 2027-01-01

### Added

- **One-line installer (`install.sh`):** `install.sh relay` turns a fresh Ubuntu/Debian VPS into a relay (release binary, cert, token, systemd unit, UDP 443 → 4545 fallback, ufw, sysctl) and prints one join code. `install.sh` with no argument installs the client binary, the TUI and a `speedbond` launcher into `/usr/local`, with a Go build fallback when no release asset matches. `PREFIX` and `SPEEDBOND_FROM_SOURCE` override the install root and the download path.
- **`speedbond join <code>` (`join.go`):** decodes `speedbond:<base64url(server|pin|token)>`, validates server, pin and token, replaces the same server in `relays.json`, and writes the file at mode `0600`. Flags may come before or after the code.

### Fixed

- **Linux test run (`transport_test.go`):** the QUIC transport tests hardcoded the macOS loopback name `lo0` and failed on Linux; they now bind `lo` on Linux and `lo0` on macOS.

## [0.6.0] - 2026-12-12

### Added

- **Live relay switching (`client.go`, `pick.go`, `SpeedbondBar.swift`):** `🔧 More ▸ 🌍 Server` now moves every managed link to the chosen relay through `POST /relay` without restarting the client or dropping the tunnel. The menu bar app resolves relay, pin, and token in the user session and posts them as JSON, because the root-owned client cannot read the login Keychain and would otherwise reuse the previous relay's token and reconnect forever. `auto` probes every relay and switches to the fastest healthy one. The Alfa UDP bridge is re-pointed after each switch.
- **Persistent connection logs (`client.go`, `SpeedbondBar.swift`, `start-bond.sh`):** the client log appends across restarts and rolls over at 5 MB. The status API exposes the last 200 connection events under `🔧 More ▸ 📜 Recent Events`, and `🔧 More ▸ 📂 Open Log File` opens the full log.
- **Gateway-less link pruning (`SpeedbondBar.swift`):** interfaces that repeatedly fail with `route: no gateway for relay` are removed after three failures and stay dropped until they report a healthy link.

### Fixed

- **Relay switch reconnect loop:** switching to a relay whose token lives in the macOS Keychain failed because the root client fell back to the previous relay's token; the app now passes the resolved token in the request body.
- **Standby control against older relays:** the link-mode control stream is only sent when a link is actually placed in standby, and a relay that rejects it no longer takes the link down.

- **Switchable connection modes (`SpeedbondBar.swift`, `client.go`, `pool.go`, `protocol.go`, `relay.go`):** `🔧 More` exposes explicit `🚀 Bond All + Failsafe` and `⚡ Fastest Only (Auto Switch)` choices. Bond All keeps every managed link available for bundling and failover. Fastest Only schedules packets on the healthy link with the lowest loss-adjusted RTT while every other link remains connected and measured in standby. A failed active link switches immediately to the next fastest healthy link, and all links are re-evaluated every 15 seconds. A new authenticated link-mode control message disables scheduling at both client and relay, preventing standby links from carrying return traffic. Switching back activates every connected link. Both modes still use the remote relay and do not become direct internet routing.

### Documentation

- Added a full bonding architecture explanation to `README.md`: local QUIC links, sequence-number bundling, scheduler behavior, link failover, relay/VPS responsibilities, why local routers cannot replace the relay, and the exact semantics of Fastest Only mode.

- Added `docs/raspberry-pi-gateway.md`, a reference design for running the Linux client on a Raspberry Pi 5 as an always-on local gateway with the Mac connected over static Ethernet. It covers ARM64 installation, systemd, per-link routes, IPv4 forwarding, LAN-to-tunnel NAT, MSS clamping, Android/iPhone USB notes, verification, and operational limitations.
- Added `speedbond-client.service.example` for a systemd-managed Linux client using a root-only environment file.
- Clarified in `README.md` that a Pi or GL.iNet router next to the client can provide local gateway/failover functions but cannot replace the remote relay required for true packet bonding.

### Known limitation

- The complete Raspberry Pi gateway topology is documented but has not yet been validated end to end on physical hardware. The Linux client and TUN routing paths are implemented; phone interface behavior and firewall integration still require a real-device test.

## [0.5.2] - 2026-12-08

### Fixed

- **Android stuck on “connecting” after USB/network changes (`SpeedbondBar.swift`):** Autopilot now restarts the RNDIS connection to request fresh DHCP instead of repeatedly issuing a no-op `connect`. If user-authorized ADB detects that Samsung silently returned to MTP mode, it restores RNDIS as the persistent screen-unlocked USB mode before reconnecting.
- **Reliable manual Android repair (`SpeedbondBar.swift`):** `🤖 Repair Android USB` now works on both Homebrew installation paths, runs ADB as the logged-in user rather than root, forces a clean RNDIS/DHCP reconnect, and reports success only after `feth50` receives an IPv4 address.
- **Missing phone gateway routes (`tun_darwin.go`):** Relay host-route setup now falls back to the interface's DHCP `Router` value when macOS hides a secondary phone interface's scoped default route. This fixes persistent `no gateway for relay on en9/feth50` failures while preserving per-interface routing.

### Documentation

- Added Android RNDIS/MTP recovery commands and iPhone USB `hardware connection lost` diagnostics to `README.md`. Repeated iPhone hardware disconnects require a cable, port, or hub fix; software cannot stabilize a physically dropping USB link.

### Verified

- `go test -count=1 -race ./...` passes, including DHCP summary gateway parsing coverage.
- Live macOS recovery restored Mac Wi-Fi + iPhone USB + Samsung Android USB to `3/3 UP`; Android was recovered from `mtp,conn_gadget,adb` to `rndis,adb` using the documented ADB flow. iPhone USB remained physically prone to hub disconnects.

## [0.5.1] - 2026-11-26

### Added

- **One-command build & simplified README (`build-speedbondbar.sh`, `README.md`):** `build-speedbondbar.sh` now builds `speedbond` and `speedbond-arm64` automatically before compiling and launching `SpeedbondBar.app`; trimmed `README.md` to a 2-command Quick Start at the top.
- **LLM / Agent Playbook (`AGENTS.md`):** Drop-in guide for any AI coding agent to deploy and verify new VPS relays cleanly without touching app code or committing secrets.
- **Smart `deploy-relay.sh`:** Automatically checks if UDP `:443` is already in use (e.g. Caddy/Nginx HTTP/3) and falls back to UDP `:4545`, resolves hostnames to IPv4 for sleep-proof reconnects, and supports `SSH_OPTS` for custom SSH keys/ports.

### Fixed

- **`speedbond pick` while already bonded (`pick.go`):** Iterates through all active physical interfaces plus unbound fallback instead of stopping on an unscoped `en0` route error, so `speedbond pick` and `🔍 Check Server Speeds` accurately measure all relays even while `utun` is active.

## [0.5.0] - 2026-11-26

### Added

- **Multi-relay auto-fastest selection (`pick.go`, `relays.example.json`):** Add as many VPS relays as you want in gitignored `relays.json` (chmod `600`). `speedbond pick` probes all configured relays in parallel over QUIC (binding to your physical interface so it even works accurately while bonded) and automatically selects the lowest-latency healthy server.
- **One-command VPS relay deployer (`deploy-relay.sh`):** Cross-compiles for the VPS architecture (`amd64`/`arm64`), installs `/usr/local/sbin/speedbond` + `speedbond-relay.service`, generates a unique TLS cert pin + random `SPEEDBOND_TOKEN`, tunes kernel UDP buffers (`26 MB`), opens UFW UDP `443`, and appends the relay to your local gitignored `relays.json`.
- **Dynamic relay switcher in `SpeedbondBar.swift`:** Displays active relay name (`st.relay_name`) dynamically and adds `🔧 More ▸ 🌍 Server ▸` (`⚡ Auto (Fastest)`, per-relay selector, and `🔍 Check Server Speeds`).

### Changed

- **100% open-source portable config:** Removed all hardcoded relay IPs, cert pins, and personal `/Users/...` paths from `start-bond.sh`, `SpeedbondBar.swift`, and `speedbond-tui.py`, and deleted obsolete day-1 PoC scripts (`start-poc.sh`, `run-e2e.sh`).

### Verified

- `git grep` confirms zero personal IPs, cert pins, or home paths remain in tracked files.
- `go test -count=1 -race ./...` passes (including new `TestPickFastestRelay`).
- Live `./speedbond pick` and `./start-bond.sh --prepare` succeed even while bonded on `utun5`.

## [0.4.0] - 2026-11-26

### Fixed

- **Alfa bridge SSH authentication failure (`start-bond.sh`):** Added `-o IdentitiesOnly=yes -o PreferredAuthentications=publickey -o PasswordAuthentication=no` to `ssh` and `scp` so `ssh-agent`/smartcard keys never cause `Too many authentication failures`, and verified SSH reachability before running any Wi-Fi/USB recovery.
- **Post-sleep / relay-restart tunnel IP blackhole (`client.go`, `tun_darwin.go`, `tun_linux.go`):** When a session expires during Mac sleep (>2 min) and the relay assigns a new `10.77.x.y` tunnel IP on reconnect, the client now detects the IP change via `syncTunnelIP` and updates `utun`/routes live instead of sending packets with the stale IP (`recv=0`).
- **Stopped breaking Alfa mode (`SpeedbondBar.swift`, `start-bond.sh`):** Open Speedify no longer overwrites `/tmp/alfa-mode` with `off`. It clears macOS system SOCKS5 across physical services while bonded and immediately restores Alfa proxy on Turn OFF if Alfa is ON.

### Changed

- **Ultra-simplified emoji menu bar (`SpeedbondBar.swift`, `build-speedbondbar.sh`):** Compact `⚪ 🚀` / `🟡 🚀 1x` / `🟢 🚀 3x` status bar with single `🟢 Turn ON (Combine All)` / `🔴 Turn OFF` toggle, emoji link list (`📡 Alfa`, `📶 Mac Wi-Fi`, `📱 iPhone`, `🤖 Android`, `🔌 Ethernet`), collapsed `🔧 More ▸` submenu, and login LaunchAgent (`com.speedbondbar.plist`).
- **Faster idempotent Alfa auto-join & stale link pruning:** Added `start-bond.sh --setup-alfa [--force]` (no Keychain prompt or launch-env clobber), auto-joins Alfa within seconds when plugged in & running, and auto-prunes unplugged USB interfaces.

### Verified

- `go test -count=1 -race ./...` passes (including new `TestClientSyncTunnelIP`).
- Live 3-link QUIC probe (`speedbond probe`): `alfa=127.0.0.1:4546` (`220ms`), `en0` Mac Wi-Fi (`182ms`), and `en9` iPhone USB (`219ms`) all `OK` on the same relay session (`10.77.0.48`), auto-discovered by `./start-bond.sh --prepare`.

## [0.3.0] - 2026-11-23

### Added

- **Non-technical autopilot macOS menu bar app (`SpeedbondBar.swift` → `SpeedbondBar.app`):**
  - Plain-English status (`⚪ Bond OFF` → `🟢 Combined 2x/3x/4x`), human device names (`Mac Wi-Fi`, `Alfa Antenna`, `Android Phone (USB)`, `iPhone (USB)`), and `Advanced ▸` submenu for technical details.
  - Background autopilot: automatically discovers and hot-joins newly plugged phones (iPhone USB, Android `feth50`), Ethernet, or Wi-Fi interfaces; auto-heals Alfa USB passthrough + DHCP after Mac sleep; skips Apple link-local `169.254.x.x` sync interfaces; and pauses `alfa-autoswitch` SOCKS5 while bonded so browsers always exit through the VPS VPN.
  - Built-in **📶 Join Another Wi-Fi…** picker using macOS `CoreWLAN` so users can connect Mac Wi-Fi or Alfa Antenna to a 2nd Wi-Fi network without touching the terminal.
- **Zero-HOL flow-sticky + MinRTT backpressure spillover scheduler (`pool.go`):**
  - Replaced blocking synchronous `SendDatagram` calls with per-link non-blocking send queues (`64` slots, spill threshold `8`) and 5-tuple TCP/UDP flow pinning + spillover so slow/high-RTT links can never block fast links.
  - Default `-reorder-wait 0` direct delivery eliminates cross-flow head-of-line stalls while preserving optional ordered reassembly with late-packet delivery (`skipped` tracking in `reorder.go`).
- **Relay TCP MSS clamping (`tun_linux.go`):** Added `iptables -t mangle` `--clamp-mss-to-pmtu` rules in both directions for `speedbond0`.
- **Reliable benchmark DNS & HTTP (`main.go`):** Added pure-Go `1.1.1.1:53` DNS fallback in `speedbond bench`, resilient solo-link error handling, and Hetzner FSN1 speedtest default.

### Fixed

- **Stale gateway route on Wi-Fi or subnet switch (`client.go`, `tun_darwin.go`):** Look up each interface's current DHCP default gateway (`route -n get -ifscope <iface> default`) and clear cached host routes on disconnect/failure so switching Wi-Fi networks or phone subnets reconnects automatically.
- **Alfa VM sleep recovery & atomic bridge upload (`start-bond.sh`):** Automatic `usb-off`/`usb-on` + saved Wi-Fi reconnect when Alfa loses IPv4 after macOS sleep, plus atomic `mv` upload to avoid `ETXTBSY`.
- **macOS `osascript` detach bug (`SpeedbondBar.swift`):** Replaced `nohup` (which fails under console-less `osascript`) with Python `start_new_session=True`.
- **Browser VPN bypass:** Automatically pauses `alfa-autoswitch` (`/tmp/alfa-mode = off`) and disables macOS system SOCKS5 proxy while bonded, restoring on stop.

### Verified

- `go test -count=1 -race ./...` passes across all unit and integration tests.
- **Live Solo vs. Combined Speed Proof (`speedbond bench`):** `alfa` solo `0.59 Mbps` + `en0` solo `0.75 Mbps` → **bonded `1.34 Mbps` (+78.3% vs best solo, 100% of combined sum; peak `1.51 Mbps`)**, `Reordered: 0`, `Gaps: 0`.
- **Live 4-Link Simultaneous Bonding (`4/4 UP`):** Mac Wi-Fi (`en0`) + Alfa Antenna (`alfa`) + Samsung Android USB (`feth50`) + iPhone SE USB (`en9`) bonded together (`4.64 Mbps` active, `0%` loss, `0` gaps).
- **Live Alfa + iPhone USB Bonding:** **`7.18 Mbps` TX** (`alfa` `5.79 Mbps` + `iPhone en9` `1.39 Mbps`, `731,298` packets delivered, `0` gaps).
- **Live 3-Link Peak Upload:** **`9.97 Mbps` TX** (`alfa` `6.88` + `en0` `2.83` + `feth50` `0.26`).
- **Live Mid-Stream Failover:** Killing primary link (`alfa`) mid-ping yielded **`12/12` packets (`0.0%` loss)** while maintaining VPS VPN exit IP.

## [0.2.0] - 2026-11-22

### Fixed

- **Critical relay upload reassembly bug:** Moved `reassembler` from per-link goroutine onto shared `relaySession` in `relay.go`.
- **QUIC datagram MTU drops:** Lowered `tunnelMTU` from `1200` to `1150` so `1150 + 8B seq` safely fits inside QUIC's initial 1200-byte UDP payload.
- **UDP socket leak:** Closing or reconnecting a link now closes its underlying `net.UDPConn`.
- **Multi-link macOS routing:** Installed per-interface `-ifscope <iface>` relay host routes lazily per physical link.

### Added

- `speedbond bridge` UDP forwarder (`bridge.go`) + `name=host:port` link specs for QEMU-hosted Alfa Wi-Fi adapters.
- Loopback HTTP control API (`127.0.0.1:19454`), `speedbond status`, `speedbond ctl`, `speedbond probe`, `speedbond bench`, and `speedbond-tui.py` (`bond`).
- Regression tests `TestRelaySharedSessionReassemblyAndBridge` and `TestSmoothWeightedRoundRobin`.

## [0.1.0] - 2026-11-22

### Added

- Initial minimal Go macOS client and Ubuntu relay PoC using QUIC DATAGRAM, cert pinning, token auth, native TUN/utun, and Android `rndis-tether` scripts.
