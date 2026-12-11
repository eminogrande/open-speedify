# Raspberry Pi 5 as an Open Speedify gateway

This guide describes a reference design for using a Raspberry Pi 5 as an always-on local bonding gateway. The Mac connects to the Pi over Ethernet, while Wi-Fi and USB-tethered phones connect to the Pi as WAN links.

> **Status:** the Linux client and TUN routing code exist, but this complete Pi gateway layout has not yet been validated end to end on physical hardware. Treat it as a documented starting point, not a proven appliance setup.

## What the Pi does

```text
Mac ── Ethernet ── Pi 5 ──┬── Wi-Fi ───────────────┐
                           ├── Android USB tether ──┼── Remote relay ── Internet
                           └── iPhone USB tether ───┘
```

The Pi can:

- run the Open Speedify client continuously;
- bond several local WAN interfaces toward a remote relay;
- route forwarded traffic from the Mac through the tunnel;
- keep the Mac off the tunnel process, TUN device, and phone recovery work;
- provide one Ethernet gateway for the Mac.

## What the Pi does not do

A Pi next to the Mac is still a **local endpoint**. It does not replace the remote relay required for true packet bonding.

A GL.iNet router next to the Mac has the same limitation. It can provide multi-WAN failover, policy routing, WireGuard, and ordinary load balancing, but it cannot recombine packets from different public source IPs without a remote endpoint.

A Pi can replace the VPS only if it is moved to a different location with:

- a public static IPv4 address;
- reliable power and bandwidth;
- inbound UDP 443 or 4545;
- TUN support;
- a route that is fast from every WAN used by the client.

## Requirements

- Raspberry Pi 5 with 64-bit Raspberry Pi OS or Debian;
- remote Open Speedify relay;
- one Ethernet interface reserved for the Mac/LAN;
- each WAN interface must have an IPv4 address and an interface-scoped default route;
- root access for TUN, routes, forwarding, and firewall rules.

Useful inspection commands:

```bash
ip -br -4 addr
ip route show
ip -o -4 route show default
```

Typical link names include `wlan0`, `eth0`, `usb0`, and `enx...` USB Ethernet names. Do not assume names; use the names shown on your Pi.

Each link used by Open Speedify must show a default route for its own interface. For example:

```text
default via 192.168.1.1 dev wlan0
default via 192.168.42.129 dev usb0
```

The current Linux relay-route code requires this per-interface default route. A link with only an address and no default route will remain down.

## Build and install the binary

The project already builds a Linux ARM64 binary:

```bash
GOOS=linux GOARCH=arm64 go build -o speedbond-arm64 .
scp speedbond-arm64 pi@PI_ADDRESS:/tmp/speedbond
```

On the Pi:

```bash
sudo install -m 0755 /tmp/speedbond /usr/local/sbin/speedbond
speedbond --help
```

Do not commit relay pins, tokens, or `relays.json` to Git.

## Configure the client

Create a root-only environment file:

```bash
sudo install -d -m 0700 /etc/speedbond
sudo install -m 0600 /dev/null /etc/speedbond/client.env
sudoedit /etc/speedbond/client.env
```

Example contents:

```text
SPEEDBOND_TOKEN=replace-with-relay-token
SPEEDBOND_SERVER=203.0.113.10:443
SPEEDBOND_PIN=replace-with-certificate-pin
SPEEDBOND_RELAY_NAME="Example Relay"
SPEEDBOND_LINKS=wlan0,usb0,enx001122334455
```

Use the actual Linux interface names from `ip -br -4 addr`. Keep the token and pin out of shell history and tracked files.

Install the example service:

```bash
sudo cp speedbond-client.service.example /etc/systemd/system/speedbond-client.service
sudo systemctl daemon-reload
```

Do not enable it until LAN forwarding and the physical links are ready.

## Reserve Ethernet for the Mac

This example reserves `eth0` for a direct Ethernet connection to the Mac and assigns the Pi `192.168.50.1/24`. Adjust the interface name if your Pi differs.

For NetworkManager-based Raspberry Pi OS:

```bash
sudo nmcli connection add type ethernet ifname eth0 con-name speedbond-lan \
  ipv4.method manual ipv4.addresses 192.168.50.1/24 \
  ipv4.never-default yes ipv6.method disabled
sudo nmcli connection up speedbond-lan
```

If `eth0` already has a managed connection, modify that connection instead of creating a duplicate.

Configure the Mac Ethernet manually:

```text
IP address:      192.168.50.2
Subnet mask:     255.255.255.0
Router:          192.168.50.1
DNS:             1.1.1.1, 9.9.9.9
```

A direct cable does not need a switch. Use a crossover-capable Ethernet port; modern Macs and Pi 5 auto-negotiate it.

## Enable forwarding

The Linux client installs tunnel routes but does not enable LAN forwarding. Enable it explicitly:

```bash
printf 'net.ipv4.ip_forward=1\n' | sudo tee /etc/sysctl.d/99-speedbond-gateway.conf
sudo sysctl --system
```

Allow forwarding between the Mac Ethernet and the tunnel interface. The Linux TUN name defaults to `speedbond0`; `speedbond+` matches that and any numbered variant.

```bash
sudo iptables -I FORWARD 1 -i eth0 -o speedbond+ -j ACCEPT
sudo iptables -I FORWARD 1 -i speedbond+ -o eth0 \
  -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
sudo iptables -t nat -I POSTROUTING 1 \
  -s 192.168.50.0/24 -o speedbond+ -j MASQUERADE
sudo iptables -t mangle -I FORWARD 1 -p tcp \
  --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
```

The source NAT is required because the relay only masquerades its `10.77.0.0/16` tunnel subnet toward the public internet. Without Pi-side NAT, packets retaining the Mac’s `192.168.50.2` source address are not valid on the relay’s public WAN. The MSS rule prevents oversized TCP segments when the Mac’s 1500-byte Ethernet traffic enters the 1150-byte tunnel.

To persist the rules on Debian:

```bash
sudo apt-get install iptables-persistent
sudo netfilter-persistent save
```

Review existing Pi firewall rules before adding these. Do not blindly mix `iptables` and `nftables` policies.

## Connect the WAN links

### Wi-Fi

```bash
nmcli device wifi list
sudo nmcli device wifi connect "SSID" password "PASSWORD" ifname wlan0
```

Verify that the Pi has a default route on `wlan0`.

### Android USB

1. Enable USB tethering on the phone.
2. Connect the phone to the Pi.
3. Run `ip -br -4 addr` and `ip route show`.
4. Add the resulting interface name to `SPEEDBOND_LINKS`.

The macOS `rndis-tether` helper is not used on the Pi. Linux normally exposes Android RNDIS directly as a network interface.

### iPhone USB

iPhone USB tethering on Linux depends on the `ipheth` driver and device trust:

```bash
sudo modprobe ipheth
sudo apt-get install libimobiledevice-utils
```

Unlock the iPhone, trust the Pi, enable Personal Hotspot, then inspect interfaces and routes. USB tethering support varies by kernel and phone state; test it before relying on it.

## Start and verify

```bash
sudo systemctl enable --now speedbond-client
sudo systemctl status speedbond-client
journalctl -u speedbond-client -f
speedbond status
```

On the Pi, verify each physical WAN independently:

```bash
ping -I wlan0 -c 5 1.1.1.1
ping -I usb0 -c 5 1.1.1.1
```

On the Mac, verify that traffic exits through the relay:

```bash
curl https://api.ipify.org
```

The result should be the relay’s public IP, not the Mac or Pi WAN address.

The control API listens on the Pi’s loopback address. To use the TUI from the Mac, forward it over SSH:

```bash
ssh -L 19454:127.0.0.1:19454 pi@192.168.50.1
SPEEDBOND_CONTROL=127.0.0.1:19454 ./speedbond-tui.py
```

## Failover without a remote relay

If no remote relay is available, the Pi can still route the Mac through its best WAN and fail over with tools such as NetworkManager dispatcher scripts, `mwan3`, or policy routing. That provides:

- internet failover;
- per-device or per-destination routing;
- optional session-based load balancing.

It does not provide:

- packet-level bonding;
- one stable public IP;
- seamless mid-flow packet failover;
- combined throughput for one flow.

## Operational limitations

- Link names are fixed in `SPEEDBOND_LINKS`; restart the service after changing them.
- The macOS menu-bar autopilot and Android repair flow do not run on the Pi.
- The Pi gateway does not reduce latency to the remote relay.
- Every WAN must retain its own default route for the Linux relay-route setup.
- A direct Mac-to-Pi Ethernet link needs static addressing unless you add a DHCP server.
- Test power loss, phone reconnect, interface renumbering, and relay failure before depending on it.

## GL.iNet routers

A local GL.iNet router can replace the Pi for basic routing, WireGuard, and multi-WAN failover. It still needs a remote VPN or relay endpoint for a stable bonded exit. The current Open Speedify client is not packaged as a GL.iNet/OpenWrt app, so the Pi is the more flexible Linux gateway for this project.
