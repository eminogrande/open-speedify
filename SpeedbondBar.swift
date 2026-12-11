import Cocoa
import CoreWLAN
import Foundation

struct ReassemblerStats: Decodable {
    let delivered: UInt64
    let reordered: UInt64
    let gaps_skipped: UInt64
    let duplicates: UInt64
    let pending: Int
}

struct LinkStatus: Decodable {
    let id: Int
    let name: String
    let spec: String
    let interface: String?
    let endpoint: String?
    let state: String
    let paused: Bool
    let standby: Bool?
    let last_error: String?
    let weight: Int
    let weight_pct: Double
    let rtt_ms: Double
    let min_rtt_ms: Double
    let loss_pct: Double
    let tx_mbps: Double
    let rx_mbps: Double
    let sent_packets: UInt64
    let recv_packets: UInt64
}

struct ClientStatus: Decodable {
    let running: Bool
    let server: String
    let relay_name: String?
    let tunnel: String
    let tunnel_ip: String
    let mtu: Int
    let routing: Bool
    let uptime_sec: Int64
    let active_links: Int
    let total_links: Int
    let total_tx_mbps: Double
    let total_rx_mbps: Double
    let reassembler: ReassemblerStats
    let links: [LinkStatus]
    let switching: Bool?
    let switch_error: String?
    let events: [String]?
}

struct RelayEntry: Codable {
    let name: String
    let server: String
    let pin: String
    let token: String?
    let token_keychain: String?
}

struct RelayConfig: Codable {
    var selected: String?
    var relays: [RelayEntry]
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let baseDir: String = {
        if let env = ProcessInfo.processInfo.environment["SPEEDBOND_DIR"], !env.isEmpty { return env }
        let appParent = URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: appParent + "/start-bond.sh") { return appParent }
        return NSHomeDirectory() + "/Developer/open-speedify"
    }()
    private let alfaDir: String = {
        if let env = ProcessInfo.processInfo.environment["ALFA_DIR"], !env.isEmpty { return env }
        return NSHomeDirectory() + "/Developer/alfa-vm"
    }()
    private let ctrlURL = "http://127.0.0.1:19454"

    private var statusItem: NSStatusItem!
    private var menu = NSMenu()
    private var timer: Timer?
    private var tickCount = 0

    private var currentStatus: ClientStatus?
    private var busyText: String?
    private var proofLines: [String] = []
    private var benchRunning = false
    private var lastNote: String?
    private var lastNoteTime: Date = .distantPast
    private var autopilotBusy = false
    private var lastAlfaTry: Date = .distantPast
    private var lastAlfaHeal: Date = .distantPast
    private var lastPhoneHeal: Date = .distantPast
    private var routeFailures: [String: Int] = [:]
    private var routeDropped = Set<String>()

    // Fastest-only mode keeps standby links connected and measured, but schedules
    // tunnel packets on exactly one active link. It switches automatically.
    private let fastestOnlyKey = "speedbond.fastestOnly"
    private let fastestLinkKey = "speedbond.fastestLink"
    private let fastestRecheckInterval = 15.0
    private var lastFastestCheck: Date = .distantPast
    private var fastestOnly: Bool {
        get { UserDefaults.standard.bool(forKey: fastestOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: fastestOnlyKey) }
    }
    private var fastestLinkName: String? {
        get { UserDefaults.standard.string(forKey: fastestLinkKey) }
        set { UserDefaults.standard.set(newValue, forKey: fastestLinkKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        updateTitle("⚪ 🚀")
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    private func updateTitle(_ text: String) {
        DispatchQueue.main.async {
            self.statusItem.button?.title = text
        }
    }

    private func setNote(_ text: String?) {
        lastNote = text
        lastNoteTime = Date()
    }

    // MARK: - Relay Config (relays.json)

    private func relayConfigPath() -> String {
        if let env = ProcessInfo.processInfo.environment["SPEEDBOND_CONFIG"], !env.isEmpty { return env }
        let local = baseDir + "/relays.json"
        if FileManager.default.fileExists(atPath: local) { return local }
        return NSHomeDirectory() + "/.config/open-speedify/relays.json"
    }

    private func loadRelayConfig() -> RelayConfig? {
        guard let data = FileManager.default.contents(atPath: relayConfigPath()) else { return nil }
        return try? JSONDecoder().decode(RelayConfig.self, from: data)
    }

    private func saveSelectedRelay(_ selection: String) {
        let path = relayConfigPath()
        guard var cfg = loadRelayConfig() else { return }
        cfg.selected = selection
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(cfg) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: - Friendly Emoji Labels

    private func friendlyLabel(_ name: String) -> String {
        switch name {
        case "en0": return "📶 Mac Wi-Fi"
        case "alfa": return "📡 Alfa Antenna"
        case "feth50": return "🤖 Android (USB)"
        default:
            if name.hasPrefix("en"), let num = Int(name.dropFirst(2)) {
                return num >= 7 ? "📱 iPhone (USB)" : "🔌 Ethernet (\(name))"
            }
            return "🌐 \(name)"
        }
    }

    private func qualityLabel(_ link: LinkStatus) -> String {
        if link.rtt_ms <= 0 { return "ready" }
        if link.loss_pct >= 10 { return "weak" }
        if link.rtt_ms < 250 { return "fast" }
        if link.rtt_ms < 450 { return "good" }
        return "slow"
    }

    private func friendlyProofLine(_ raw: String) -> String {
        if raw.hasPrefix("SOLO ") {
            let parts = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts.count >= 4 {
                let name = friendlyLabel(parts[1])
                return raw.contains("err:") ? "\(name): no internet" : "\(name): \(parts[2]) Mbps"
            }
        }
        if raw.hasPrefix("BONDED ") {
            let parts = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts.count >= 4 { return "🚀 Combined: \(parts[2]) Mbps" }
        }
        if raw.hasPrefix("PROOF:") {
            if let open = raw.firstIndex(of: "("), let close = raw.firstIndex(of: ")") {
                return "✅ \(raw[raw.index(after: open)..<close])"
            }
            return "✅ \(raw.replacingOccurrences(of: "PROOF: ", with: ""))"
        }
        return raw
    }

    // MARK: - Polling + Automatic Link Discovery

    private func poll() {
        tickCount += 1
        let runAutopilot = (tickCount == 1 || tickCount % 4 == 0)

        let url = URL(string: ctrlURL + "/status")!
        let req = URLRequest(url: url, timeoutInterval: 1.0)
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { return }
            var decoded: ClientStatus? = nil
            if let data = data, let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                decoded = try? JSONDecoder().decode(ClientStatus.self, from: data)
            }
            DispatchQueue.main.async {
                self.currentStatus = decoded
                if self.lastNote != nil && Date().timeIntervalSince(self.lastNoteTime) > 12 {
                    self.lastNote = nil
                }
                self.render()
            }
            if runAutopilot, let st = decoded, !self.benchRunning {
                self.autopilotCheck(status: st)
            }
        }.resume()
    }

    private func autopilotCheck(status st: ClientStatus) {
        guard !autopilotBusy else { return }
        autopilotBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { self?.autopilotBusy = false }
            guard let self = self else { return }

            // 1. Keep system SOCKS5 off while bonded (never touch /tmp/alfa-mode)
            self.clearMacOSSocksIfEnabled()

            let existing = Dictionary(uniqueKeysWithValues: st.links.map { ($0.name, $0) })

            // 2. Auto-connect Android USB tether if plugged in without feth50 IP.
            // A plain connect cannot recover a stalled DHCP lease after USB/network changes.
            let hasAndroidUSB = self.runShell("ioreg -p IOUSB -w0 2>/dev/null | grep -qiE 'SAMSUNG_Android|Android'").code == 0
            if hasAndroidUSB && self.runShell("ipconfig getifaddr feth50").out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if Date().timeIntervalSince(self.lastPhoneHeal) > 25 {
                    self.lastPhoneHeal = Date()
                    // Samsung can silently fall back to MTP even when USB tethering shows ON.
                    // With user-authorized ADB, restore RNDIS as the persistent unlocked mode.
                    if self.runShell("command -v adb >/dev/null && adb get-state >/dev/null 2>&1").code == 0,
                       !self.runShell("adb shell getprop sys.usb.config 2>/dev/null").out.contains("rndis") {
                        _ = self.runShell("adb shell svc usb setScreenUnlockedFunctions rndis >/dev/null 2>&1 || true")
                        _ = self.runShell("adb shell svc usb setFunctions rndis >/dev/null 2>&1 || true")
                        Thread.sleep(forTimeInterval: 2.0)
                    }
                    _ = self.runShell("rndis-tether disconnect >/dev/null 2>&1 || true; sleep 0.3; rndis-tether connect >/dev/null 2>&1 || true")
                }
            }

            // 3. Discover ALL active physical IPv4 interfaces
            let ifacesOut = self.runShell("\(self.baseDir)/speedbond interfaces | awk '$2 !~ /^(utun|awdl|llw|bridge|ap|lo|anpi|anri)/ && $0 ~ /[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+\\// && $0 !~ /169\\.254\\./ { print $2 }'").out
            var liveIfaces = Set<String>()
            for line in ifacesOut.split(separator: "\n") {
                let dev = String(line).trimmingCharacters(in: .whitespaces)
                if !dev.isEmpty { liveIfaces.insert(dev) }
            }

            for dev in liveIfaces.sorted() where existing[dev] == nil {
                guard !self.routeDropped.contains(dev), self.hasGateway(dev) else { continue }
                self.postControlSync("/links/add?spec=\(dev)")
                DispatchQueue.main.async {
                    self.setNote("Added \(self.friendlyLabel(dev))")
                }
            }

            // Prune unplugged physical USB interfaces that disappeared and are DOWN
            for link in st.links where link.interface != nil && link.name != "en0" {
                if !link.paused && link.state != "UP" && link.state != "STANDBY" && !liveIfaces.contains(link.name) {
                    let exists = self.runShell("ifconfig \(link.name) >/dev/null 2>&1").code == 0
                    if !exists {
                        self.postControlSync("/links/remove?name=\(link.name)")
                    }
                }
                // A link that can never reach the relay (no gateway) only produces
                // reconnect noise, so drop it after repeated route failures.
                if link.state == "DOWN", (link.last_error ?? "").hasPrefix("route:") {
                    let count = (self.routeFailures[link.name] ?? 0) + 1
                    self.routeFailures[link.name] = count
                    if count >= 3 {
                        self.postControlSync("/links/remove?name=\(link.name)")
                        self.routeFailures[link.name] = nil
                        self.routeDropped.insert(link.name)
                        DispatchQueue.main.async {
                            self.setNote("Dropped \(self.friendlyLabel(link.name)) · no gateway")
                        }
                    }
                } else {
                    self.routeFailures[link.name] = nil
                    if link.state == "UP" {
                        self.routeDropped.remove(link.name)
                    }
                }
            }

            // 4. Auto-join & auto-heal Alfa USB Antenna whenever plugged in & VM is running
            let hasAlfaUSB = self.runShell("ioreg -p IOUSB -w0 2>/dev/null | grep -q '802\\.11ac'").code == 0
            let hasAlfaVM = FileManager.default.fileExists(atPath: "\(self.alfaDir)/monitor.sock")
            let alfaLink = existing["alfa"]

            if hasAlfaUSB && hasAlfaVM {
                if alfaLink == nil {
                    if Date().timeIntervalSince(self.lastAlfaTry) > 8 {
                        self.lastAlfaTry = Date()
                        let prep = self.runShell("\(self.baseDir)/start-bond.sh --setup-alfa")
                        if prep.code == 0 {
                            self.postControlSync("/links/add?spec=alfa=127.0.0.1:4546")
                            DispatchQueue.main.async {
                                self.setNote("Added 📡 Alfa Antenna")
                            }
                        }
                    }
                } else if alfaLink!.state != "UP" && alfaLink!.state != "STANDBY" && !alfaLink!.paused {
                    if Date().timeIntervalSince(self.lastAlfaHeal) > 20 {
                        self.lastAlfaHeal = Date()
                        _ = self.runShell("\(self.baseDir)/start-bond.sh --setup-alfa --force")
                    }
                }
            } else if let al = alfaLink, al.state != "UP" && !al.paused {
                self.postControlSync("/links/remove?name=alfa")
            }

            self.applyConnectionMode(status: st)
        }
    }

    private func fastestScore(_ link: LinkStatus) -> Double {
        let rtt = max(link.rtt_ms, 1.0)
        return rtt * (1.0 + max(link.loss_pct, 0.0) / 15.0)
    }

    private func applyConnectionMode(status st: ClientStatus) {
        if !fastestOnly {
            // Restore every connected standby link when returning to Bond All + Failsafe.
            for link in st.links where link.standby == true {
                self.setStandby(link.name, standby: false)
            }
            return
        }

        let healthy = st.links.filter {
            ($0.state == "UP" || $0.state == "STANDBY") && !$0.paused && $0.rtt_ms > 0
        }
        guard !healthy.isEmpty else { return }

        let now = Date()
        let current = st.links.first(where: { $0.name == fastestLinkName })
        let mustSwitch = current == nil || current!.state != "UP" || current!.paused ||
            now.timeIntervalSince(lastFastestCheck) >= fastestRecheckInterval
        if mustSwitch {
            guard let best = healthy.min(by: { fastestScore($0) < fastestScore($1) }) else { return }
            fastestLinkName = best.name
            lastFastestCheck = now
        }
        guard let selectedName = fastestLinkName else { return }

        // Standby links remain connected and measured, but neither endpoint schedules packets on them.
        for link in st.links where !link.paused {
            let desiredStandby = link.name != selectedName
            if (link.standby == true) != desiredStandby {
                self.setStandby(link.name, standby: desiredStandby)
            }
        }
    }

    private func setStandby(_ linkName: String, standby: Bool) {
        let name = linkName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? linkName
        self.postControlSync("/links/standby?name=\(name)&value=\(standby)")
    }

    // MARK: - Minimal Emoji-First UI

    private func render() {
        if busyText != nil {
            updateTitle("⏳ 🚀")
        } else if currentStatus?.switching == true {
            updateTitle("🔄 🚀")
        } else if benchRunning {
            updateTitle("⚡ 🚀 …")
        } else if let st = currentStatus {
            let speed = st.total_rx_mbps + st.total_tx_mbps
            if st.active_links >= 2 {
                updateTitle(speed >= 0.5
                    ? String(format: "🟢 🚀 %dx ↓%.1fM", st.active_links, st.total_rx_mbps)
                    : "🟢 🚀 \(st.active_links)x")
            } else if st.active_links == 1 {
                updateTitle(speed >= 0.5
                    ? String(format: "🟡 🚀 1x ↓%.1fM", st.total_rx_mbps)
                    : "🟡 🚀 1x")
            } else {
                updateTitle("🔴 🚀 …")
            }
        } else {
            updateTitle("⚪ 🚀")
        }

        menu.removeAllItems()

        if let busy = busyText {
            addLabel("⏳ \(busy)", bold: true)
        } else if currentStatus?.switching == true {
            addLabel("🔄 Switching server…", bold: true)
        } else if let st = currentStatus {
            if st.active_links >= 2 {
                addLabel("🟢 Combined · \(st.active_links) connections", bold: true)
            } else if st.active_links == 1 {
                addLabel("🟡 Active · 1 connection", bold: true)
            } else {
                addLabel("🔴 Reconnecting…", bold: true)
            }
            let relayLabel = (st.relay_name?.isEmpty == false) ? st.relay_name! : "🌐 \(st.server)"
            addLabel(String(format: "   ↓ %.1f Mbps  ↑ %.1f Mbps  ·  %@",
                            st.total_rx_mbps, st.total_tx_mbps, relayLabel), dim: true)

            for link in st.links {
                let label = friendlyLabel(link.name)
                if link.state == "UP" {
                    let q = qualityLabel(link)
                    let spd = (link.rx_mbps + link.tx_mbps) >= 0.2
                        ? String(format: " · ↓%.1fM", link.rx_mbps)
                        : ""
                    addLabel("   🟢 \(label) · \(q)\(spd)")
                } else if link.standby == true {
                    addLabel("   💤 \(label) · standby", dim: true)
                } else if link.paused {
                    addLabel("   ⏸ \(label) · paused", dim: true)
                } else {
                    addLabel("   🟡 \(label) · connecting…", dim: true)
                }
            }
        } else {
            addLabel("⚪ Open Speedify OFF", bold: true)
            addLabel("   Combines Alfa, Wi-Fi & phones automatically", dim: true)
        }

        if let note = lastNote {
            addLabel("   ℹ️ \(note)", dim: true)
        }

        if !proofLines.isEmpty {
            menu.addItem(.separator())
            addLabel(benchRunning ? "⚡ Testing…" : "📊 Result", bold: true)
            for line in proofLines {
                addLabel("   \(friendlyProofLine(line))")
            }
        }

        menu.addItem(.separator())

        if currentStatus != nil {
            let stopItem = NSMenuItem(title: "🔴 Turn OFF", action: #selector(stopBonding), keyEquivalent: "s")
            stopItem.target = self
            stopItem.isEnabled = (busyText == nil)
            menu.addItem(stopItem)

            let benchItem = NSMenuItem(
                title: benchRunning ? "⚡ Testing…" : "⚡ Speed Test",
                action: benchRunning ? nil : #selector(runSpeedProof),
                keyEquivalent: "b"
            )
            benchItem.target = self
            menu.addItem(benchItem)
        } else {
            let startItem = NSMenuItem(title: "🟢 Turn ON (Combine All)", action: #selector(startBonding), keyEquivalent: "s")
            startItem.target = self
            startItem.isEnabled = (busyText == nil)
            menu.addItem(startItem)
        }

        menu.addItem(.separator())
        let moreRoot = NSMenuItem(title: "🔧 More", action: nil, keyEquivalent: "")
        let more = NSMenu()

        // Multi-relay server picker (Auto Fastest or explicit relay)
        let srvRoot = NSMenuItem(title: "🌍 Server", action: nil, keyEquivalent: "")
        let srvMenu = NSMenu()
        let cfg = loadRelayConfig()
        let curSel = cfg?.selected ?? "auto"
        let autoItem = NSMenuItem(title: "⚡ Auto (Fastest)", action: #selector(selectRelay(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = "auto"
        autoItem.state = (curSel == "auto") ? .on : .off
        srvMenu.addItem(autoItem)
        if let relays = cfg?.relays, !relays.isEmpty {
            srvMenu.addItem(.separator())
            for r in relays {
                let it = NSMenuItem(title: "\(r.name)  (\(r.server))", action: #selector(selectRelay(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = r.name
                it.state = (curSel == r.name || curSel == r.server) ? .on : .off
                srvMenu.addItem(it)
            }
        }
        srvMenu.addItem(.separator())
        let checkItem = NSMenuItem(title: "🔍 Check Server Speeds", action: #selector(checkRelays), keyEquivalent: "")
        checkItem.target = self
        srvMenu.addItem(checkItem)
        srvRoot.submenu = srvMenu
        more.addItem(srvRoot)

        let wifiItem = NSMenuItem(title: "📶 Join Another Wi-Fi…", action: #selector(joinAnotherWiFi), keyEquivalent: "w")
        wifiItem.target = self
        more.addItem(wifiItem)

        if let st = currentStatus {
            more.addItem(.separator())
            let info = NSMenuItem(title: "🌐 \(st.tunnel) (\(st.tunnel_ip)) · \(st.server)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            more.addItem(info)
            let bondModeItem = NSMenuItem(title: "🚀 Bond All + Failsafe",
                                          action: #selector(setConnectionMode(_:)), keyEquivalent: "")
            bondModeItem.target = self
            bondModeItem.representedObject = "bond"
            bondModeItem.state = fastestOnly ? .off : .on
            more.addItem(bondModeItem)

            let fastestItem = NSMenuItem(title: "⚡ Fastest Only (Auto Switch)",
                                         action: #selector(setConnectionMode(_:)), keyEquivalent: "")
            fastestItem.target = self
            fastestItem.representedObject = "fastest"
            fastestItem.state = fastestOnly ? .on : .off
            more.addItem(fastestItem)
            if fastestOnly {
                let selected = fastestLinkName.map { friendlyLabel($0) } ?? "selecting…"
                let detail = NSMenuItem(title: "   Using \(selected)", action: nil, keyEquivalent: "")
                detail.isEnabled = false
                more.addItem(detail)
            }
            more.addItem(.separator())
            for link in st.links {
                let act = link.paused ? "▶ Resume" : "⏸ Pause"
                let item = NSMenuItem(title: "\(act) \(friendlyLabel(link.name))",
                                      action: #selector(toggleLink(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [link.name, link.paused ? "resume" : "pause"]
                more.addItem(item)
            }
        }
        more.addItem(.separator())
        if let events = currentStatus?.events, !events.isEmpty {
            let eventsRoot = NSMenuItem(title: "📜 Recent Events", action: nil, keyEquivalent: "")
            let eventsMenu = NSMenu()
            for line in events.suffix(12) {
                let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                item.isEnabled = false
                eventsMenu.addItem(item)
            }
            eventsRoot.submenu = eventsMenu
            more.addItem(eventsRoot)
        }
        let logItem = NSMenuItem(title: "📂 Open Log File", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        more.addItem(logItem)

        let repairPhone = NSMenuItem(title: "🤖 Repair Android USB", action: #selector(connectPhone), keyEquivalent: "")
        repairPhone.target = self
        more.addItem(repairPhone)

        let tuiItem = NSMenuItem(title: "💻 Terminal Monitor (bond)", action: #selector(openTUI), keyEquivalent: "")
        tuiItem.target = self
        more.addItem(tuiItem)

        moreRoot.submenu = more
        menu.addItem(moreRoot)

        let quitItem = NSMenuItem(title: "🚪 Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func addLabel(_ text: String, bold: Bool = false, dim: Bool = false) {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        var attrs: [NSAttributedString.Key: Any] = [
            .font: bold ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: 12)
        ]
        if dim {
            attrs[.foregroundColor] = NSColor.secondaryLabelColor
        }
        item.attributedTitle = NSAttributedString(string: text, attributes: attrs)
        menu.addItem(item)
    }

    // MARK: - Core Actions

    @objc private func startBonding() {
        busyText = "Picking fastest server…"
        proofLines = []
        lastNote = nil
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.runShell("rndis-tether connect 2>/dev/null || true")

            let prep = self.runShell("\(self.baseDir)/start-bond.sh --prepare")
            guard prep.code == 0 else {
                DispatchQueue.main.async {
                    self.busyText = nil
                    self.setNote("No reachable server or internet — check relays.json")
                    self.render()
                }
                return
            }

            // Clear macOS SOCKS5 proxy while bonded (never touch /tmp/alfa-mode)
            self.clearMacOSSocksIfEnabled()
            self.rotateLogFile()

            let launchCmd = """
            /usr/bin/python3 -c 'import subprocess; subprocess.Popen(["/bin/bash","-c","set -a; source /tmp/speedbond-launch.env; rm -f /tmp/speedbond-launch.env; exec \(self.baseDir)/speedbond client -server \\"$SPEEDBOND_SERVER\\" -relay-name \\"$SPEEDBOND_RELAY_NAME\\" -links \\"$SPEEDBOND_LINKS\\" -pin \\"$SPEEDBOND_PIN\\""], stdin=subprocess.DEVNULL, stdout=open("/tmp/open-speedify-client.log","ab"), stderr=subprocess.STDOUT, start_new_session=True)'
            """
            let ok = self.runAdminShell(launchCmd)
            if ok.code == 0 {
                for _ in 0..<14 {
                    if self.runShell("curl -sf --max-time 1 \(self.ctrlURL)/status >/dev/null").code == 0 {
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.4)
                }
                _ = self.runShell("rndis-tether disconnect 2>/dev/null || true; sleep 0.3; rndis-tether connect 2>/dev/null || true")
            }
            DispatchQueue.main.async {
                self.busyText = nil
                if ok.code != 0 {
                    _ = self.runShell("rm -f /tmp/speedbond-launch.env")
                    self.setNote("Cancelled")
                }
                self.poll()
            }
        }
    }

    @objc private func stopBonding() {
        busyText = "Stopping…"
        render()
        postControl("/stop") { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                for _ in 0..<10 {
                    if self.runShell("nc -z 127.0.0.1 19454 2>/dev/null").code != 0 {
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                let mode = self.runShell("cat /tmp/alfa-mode 2>/dev/null || echo on").out.trimmingCharacters(in: .whitespacesAndNewlines)
                if mode != "off" && FileManager.default.fileExists(atPath: "\(self.alfaDir)/monitor.sock") {
                    _ = self.runShell("\(self.alfaDir)/alfa.sh proxy on >/dev/null 2>&1 || true")
                }
                DispatchQueue.main.async {
                    self.busyText = nil
                    self.proofLines = []
                    self.lastNote = nil
                    // The client and its managed links are gone; select afresh on next start.
                    self.fastestLinkName = nil
                    self.lastFastestCheck = .distantPast
                    self.poll()
                }
            }
        }
    }

    @objc private func selectRelay(_ sender: NSMenuItem) {
        guard let sel = sender.representedObject as? String else { return }
        saveSelectedRelay(sel)
        let label = sel == "auto" ? "Auto (Fastest)" : sel
        guard currentStatus != nil else {
            setNote("Server → \(label)")
            render()
            return
        }
        setNote("Switching server…")
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let body = self.resolveRelayRequest(sel) else {
                DispatchQueue.main.async {
                    self.setNote("No token or reachable server for \(label)")
                    self.render()
                }
                return
            }
            self.postControlJSON("/relay", body: body) { [weak self] err in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    if let err = err {
                        self.setNote("Switch failed: \(err)")
                        self.render()
                        return
                    }
                    self.setNote("Server → \(label)")
                    self.render()
                }
                // The Alfa UDP bridge targets one relay, so re-point it after a switch.
                DispatchQueue.global(qos: .userInitiated).async {
                    if self.currentStatus?.links.contains(where: { $0.name == "alfa" }) == true {
                        _ = self.runShell("\(self.baseDir)/start-bond.sh --setup-alfa")
                    }
                    DispatchQueue.main.async { self.poll() }
                }
            }
        }
    }

    /// Resolve a relay selection to a concrete relay without restarting the client.
    /// "auto" runs the same QUIC picker used at startup and returns the fastest healthy relay.
    private func resolveRelay(_ selection: String) -> RelayEntry? {
        guard let cfg = loadRelayConfig() else { return nil }
        if selection != "auto" {
            return cfg.relays.first { $0.name == selection || $0.server == selection }
        }
        let res = runShell("\(baseDir)/speedbond pick -json")
        guard res.code == 0,
              let data = res.out.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let best = json["best"] as? [String: Any],
              let server = best["server"] as? String,
              let pin = best["pin"] as? String else {
            return cfg.relays.first
        }
        let name = (best["name"] as? String) ?? server
        return RelayEntry(name: name, server: server, pin: pin, token: best["token"] as? String, token_keychain: nil)
    }

    /// Resolve a relay completely in the user session. The client runs as root and
    /// cannot read the login Keychain, so the token is read here and posted in the
    /// request body instead of the URL.
    private func resolveRelayRequest(_ selection: String) -> [String: String]? {
        guard let entry = resolveRelay(selection) else { return nil }
        var token = entry.token ?? ""
        if token.isEmpty, let keychain = entry.token_keychain, !keychain.isEmpty {
            let user = NSUserName()
            let res = runShell("security find-generic-password -a \(user) -s \(keychain) -w 2>/dev/null || security find-generic-password -s \(keychain) -w 2>/dev/null")
            token = res.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !token.isEmpty else { return nil }
        return ["name": entry.name, "server": entry.server, "pin": entry.pin, "token": token]
    }

    /// Only interfaces that can actually reach the relay are worth adding: an
    /// address without a gateway (self-assigned USB Ethernet, dead tether) would
    /// otherwise loop forever on "no gateway for relay" and flood the log.
    private func hasGateway(_ dev: String) -> Bool {
        if runShell("route -n get -ifscope \(dev) default >/dev/null 2>&1").code == 0 { return true }
        return runShell("ipconfig getsummary \(dev) 2>/dev/null | grep -q 'Router : '").code == 0
    }

    private func openLogFile() {
        _ = runShell("open -a TextEdit /tmp/open-speedify-client.log >/dev/null 2>&1 || open /tmp/open-speedify-client.log")
    }

    /// Keep reconnect history across restarts: append to the log and roll it over
    /// once it grows past 5 MB so it never fills the disk.
    private func rotateLogFile() {
        _ = runShell("""
        LOG=/tmp/open-speedify-client.log
        if [ -f "$LOG" ] && [ "$(stat -f%z "$LOG")" -gt 5242880 ]; then
          mv -f "$LOG" "$LOG.1"
        fi
        """)
    }

    @objc private func checkRelays() {
        guard !benchRunning else { return }
        benchRunning = true
        proofLines = ["Checking all servers in relays.json…"]
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            let res = self.runShell("\(self.baseDir)/speedbond pick")
            let lines = res.out
                .split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            DispatchQueue.main.async {
                self.benchRunning = false
                self.proofLines = lines.isEmpty ? ["No servers configured in relays.json"] : lines
                self.render()
            }
        }
    }

    @objc private func runSpeedProof() {
        guard !benchRunning else { return }
        benchRunning = true
        proofLines = ["Measuring each connection, then combined (~25s)…"]
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            let res = self.runShell("\(self.baseDir)/speedbond bench -seconds 8 -streams 3")
            let lines = res.out
                .split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            DispatchQueue.main.async {
                self.benchRunning = false
                self.proofLines = lines.isEmpty ? ["Speed test could not run right now"] : lines
                self.render()
                if let summary = lines.first(where: { $0.hasPrefix("PROOF:") }) ?? lines.last {
                    self.notify("⚡ Speed Test Done", self.friendlyProofLine(summary))
                }
            }
        }
    }

    @objc private func joinAnotherWiFi() {
        busyText = "Scanning Wi-Fi…"
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            var ssids: [String] = []
            if let iface = CWWiFiClient.shared().interface(),
               let nets = try? iface.scanForNetworks(withName: nil) {
                let sorted = nets
                    .compactMap { n -> (String, Int)? in
                        guard let s = n.ssid, !s.isEmpty else { return nil }
                        return (s, n.rssiValue)
                    }
                    .sorted { $0.1 > $1.1 }
                for (name, _) in sorted where !ssids.contains(name) {
                    ssids.append(name)
                }
            }
            let pref = self.runShell("networksetup -listpreferredwirelessnetworks en0 | tail -n +2")
            for line in pref.out.split(separator: "\n") {
                let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty && !ssids.contains(s) { ssids.append(s) }
            }

            let hasAlfa = FileManager.default.fileExists(atPath: "\(self.alfaDir)/monitor.sock")
                && self.runShell("ioreg -p IOUSB -w0 2>/dev/null | grep -q '802\\.11ac'").code == 0

            DispatchQueue.main.async {
                self.busyText = nil
                self.render()
                NSApp.activate(ignoringOtherApps: true)

                let alert = NSAlert()
                alert.messageText = "📶 Join Another Wi-Fi"
                alert.informativeText = "Pick a network. Leave password blank if already saved."

                let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: hasAlfa ? 96 : 64))
                let netCombo = NSComboBox(frame: NSRect(x: 0, y: hasAlfa ? 66 : 34, width: 320, height: 26))
                netCombo.isEditable = true
                netCombo.addItems(withObjectValues: ssids)
                if let first = ssids.first { netCombo.stringValue = first }
                netCombo.placeholderString = "Wi-Fi name"
                container.addSubview(netCombo)

                let passField = NSSecureTextField(frame: NSRect(x: 0, y: hasAlfa ? 34 : 2, width: 320, height: 24))
                passField.placeholderString = "Password (blank if saved)"
                container.addSubview(passField)

                let targetPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
                if hasAlfa {
                    targetPopup.addItems(withTitles: [
                        "📶 Mac Wi-Fi",
                        "📡 Alfa Antenna"
                    ])
                    container.addSubview(targetPopup)
                }

                alert.accessoryView = container
                alert.addButton(withTitle: "Connect")
                alert.addButton(withTitle: "Cancel")

                guard alert.runModal() == .alertFirstButtonReturn else { return }
                let ssid = netCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let pass = passField.stringValue
                guard !ssid.isEmpty else { return }
                let useAlfa = hasAlfa && targetPopup.indexOfSelectedItem == 1

                self.busyText = "Joining \(ssid)…"
                self.render()
                DispatchQueue.global(qos: .userInitiated).async {
                    let res: (code: Int32, out: String)
                    if useAlfa {
                        res = self.runExec("/bin/bash", ["\(self.alfaDir)/alfa.sh", "wifi", ssid, pass])
                        if res.code == 0 {
                            _ = self.runShell("\(self.baseDir)/start-bond.sh --setup-alfa --force")
                            self.postControlSync("/links/add?spec=alfa=127.0.0.1:4546")
                        }
                    } else {
                        var args = ["-setairportnetwork", "en0", ssid]
                        if !pass.isEmpty { args.append(pass) }
                        res = self.runExec("/usr/sbin/networksetup", args)
                        if res.code == 0 {
                            self.postControlSync("/links/add?spec=en0")
                        }
                    }
                    DispatchQueue.main.async {
                        self.busyText = nil
                        self.setNote(res.code == 0
                            ? "Joined \(ssid) on \(useAlfa ? "📡 Alfa" : "📶 Mac Wi-Fi")"
                            : "Could not join \(ssid)")
                        self.poll()
                    }
                }
            }
        }
    }

    // MARK: - More Actions

    @objc private func toggleLink(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        let name = pair[0].addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pair[0]
        let action = pair[1]
        postControl("/links/\(action)?name=\(name)") { [weak self] _ in
            DispatchQueue.main.async { self?.poll() }
        }
    }

    @objc private func setConnectionMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        let enableFastest = mode == "fastest"
        if enableFastest == fastestOnly { return }
        fastestOnly = enableFastest

        if enableFastest {
            setNote("Fastest only · automatic switching")
        } else {
            fastestLinkName = nil
            lastFastestCheck = .distantPast
            setNote("Bond all · failsafe enabled")
        }
        render()
        guard let st = currentStatus else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            self.applyConnectionMode(status: st)
            DispatchQueue.main.async { self.poll() }
        }
    }

    @objc private func connectPhone() {
        busyText = "Repairing Android…"
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            let cmd = "rndis-tether install && rndis-tether config prefer-phone no && rndis-tether config tx-batch 1"
            let res = self.runAdminShell(cmd)
            if res.code == 0 {
                // Run ADB as the logged-in user, not root, so the existing authorization is reused.
                if self.runShell("command -v adb >/dev/null && adb get-state >/dev/null 2>&1").code == 0 {
                    _ = self.runShell("adb shell svc usb setScreenUnlockedFunctions rndis >/dev/null 2>&1 || true")
                    _ = self.runShell("adb shell svc usb setFunctions rndis >/dev/null 2>&1 || true")
                }
                _ = self.runShell("rndis-tether disconnect >/dev/null 2>&1 || true; sleep 0.5; rndis-tether connect >/dev/null 2>&1 || true")
                Thread.sleep(forTimeInterval: 5.0)
                let ready = !self.runShell("ipconfig getifaddr feth50").out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if ready {
                    self.postControlSync("/links/add?spec=feth50")
                }
                DispatchQueue.main.async {
                    self.busyText = nil
                    self.setNote(ready ? "🤖 Android USB ready" : "Enable USB Tethering on Android, then retry")
                    self.poll()
                }
            } else {
                DispatchQueue.main.async {
                    self.busyText = nil
                    self.setNote("Android repair cancelled")
                    self.poll()
                }
            }
        }
    }

    @objc private func openLog() {
        openLogFile()
    }

    @objc private func openTUI() {
        _ = runShell("osascript -e 'tell application \"Terminal\" to do script \"bond\"' -e 'tell application \"Terminal\" to activate'")
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func clearMacOSSocksIfEnabled() {
        let check = runShell("scutil --proxy | grep -q 'SOCKSEnable : 1'")
        if check.code == 0 {
            _ = runShell("""
            networksetup -listnetworkserviceorder 2>/dev/null | awk '
              /^\\([0-9]+\\) / { name=$0; sub(/^\\([0-9]+\\) /, "", name); next }
              /\\(Hardware Port:.*Device: en[0-9]+\\)/ && name != "" { print name; name="" }
            ' | while IFS= read -r svc; do
              networksetup -setsocksfirewallproxystate "$svc" off 2>/dev/null || true
            done
            """)
        }
    }

    private func postControl(_ path: String, done: @escaping (String?) -> Void) {
        guard let url = URL(string: ctrlURL + path) else { done("bad url"); return }
        var req = URLRequest(url: url, timeoutInterval: 3.0)
        req.httpMethod = "POST"
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err { done(err.localizedDescription); return }
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? "error \(http.statusCode)"
                done(body.trimmingCharacters(in: .whitespacesAndNewlines))
                return
            }
            done(nil)
        }.resume()
    }

    private func postControlJSON(_ path: String, body: [String: String], done: @escaping (String?) -> Void) {
        guard let url = URL(string: ctrlURL + path),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { done("bad request"); return }
        var req = URLRequest(url: url, timeoutInterval: 5.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err { done(err.localizedDescription); return }
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "error \(http.statusCode)"
                done(text.trimmingCharacters(in: .whitespacesAndNewlines))
                return
            }
            done(nil)
        }.resume()
    }

    private func postControlSync(_ path: String) {
        let sem = DispatchSemaphore(value: 0)
        postControl(path) { _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 3.0)
    }

    private func notify(_ title: String, _ body: String) {
        let safeTitle = title.replacingOccurrences(of: "\"", with: "'")
        let safeBody = body.replacingOccurrences(of: "\"", with: "'")
        _ = runShell("osascript -e 'display notification \"\(safeBody)\" with title \"\(safeTitle)\"'")
    }

    private func runAdminShell(_ cmd: String) -> (code: Int32, out: String) {
        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return runExec("/usr/bin/osascript", ["-e", script])
    }

    private func runShell(_ cmd: String) -> (code: Int32, out: String) {
        return runExec("/bin/bash", ["-c", "export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; " + cmd])
    }

    private func runExec(_ path: String, _ args: [String]) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (1, error.localizedDescription)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
