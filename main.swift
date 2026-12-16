import ServiceManagement
import SwiftUI

func ipv4(_ value: String?) -> String? {
    var address = in_addr()
    guard let value, !value.utf8.contains(0), inet_pton(AF_INET, value, &address) == 1,
          address.s_addr != 0 else { return nil }
    return value
}

/// "v1.2" from GitHub, newer than the running "1.1"? Returns "1.2" then.
func newer(_ tag: String, than version: String) -> String? {
    let tag = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    guard tag.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil,
          tag.compare(version, options: .numeric) == .orderedDescending else { return nil }
    return tag
}

struct Answer {
    var code: Int32 = -1
    var ip = "", uptime: Int?, up: Double?, down: Double?
    var router: String?, id = "", name: String?, renewable = true
    var sent: Double?, received: Double? // counters, in case the router gives no rates

    static func parse(_ text: String, code: Int32) -> Answer {
        guard code == 0 || code == 4 else { return Answer(code: code) }
        var fields: [Substring: String] = [:]
        for line in text.split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator]
            guard fields[key] == nil else { return Answer() }
            fields[key] = String(line[line.index(after: separator)...])
        }
        func counter(_ key: Substring) -> Double? {
            fields[key].flatMap { UInt64($0) }.map { Double($0) }
        }
        return Answer(code: code, ip: ipv4(fields["ip"]) ?? "",
                      uptime: fields["uptime"].flatMap { UInt32($0) }.map { Int($0) },
                      up: counter("up"), down: counter("down"), router: ipv4(fields["router"]),
                      id: fields["id"] ?? "", name: fields["name"], renewable: fields["renewable"] != "no",
                      sent: counter("sent"), received: counter("received"))
    }
}

/// Runs router.sh. A whole renewal is one call.
func ask(_ mode: String, locations: [String], id: String = "") async -> Answer {
    #if TEST
    // The UI test clicks Renew automatically. Never run router.sh in this build.
    try? await Task.sleep(for: .milliseconds(mode == "renew" ? 600 : 50))
    return Answer(code: mode == "renew" ? 4 : 0, ip: "203.0.113.1", uptime: 60, router: "192.0.2.1", id: "uuid:test")
    #else
    return await withCheckedContinuation { done in
        DispatchQueue.global().async {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            guard let script = Bundle.main.path(forResource: "router", ofType: "sh") else {
                return done.resume(returning: Answer())
            }
            p.arguments = [script]
            var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"] // inherit nothing, proxies included
            environment["mode"] = mode
            environment["known"] = id
            environment["locations"] = locations.joined(separator: " ")
            p.environment = environment
            p.standardOutput = pipe
            do { try p.run() } catch { return done.resume(returning: Answer()) }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            let code = p.terminationReason == .exit ? p.terminationStatus : -1
            done.resume(returning: Answer.parse(text, code: code))
        }
    }
    #endif
}

/// Asks all devices on the network via SSDP where their router description is. router.sh checks which one belongs to the router.
func findLocations() async -> [String] {
    await withCheckedContinuation { done in
        DispatchQueue.global().async {
            var locations: [String] = []
            let s = socket(AF_INET, SOCK_DGRAM, 0)
            guard s >= 0 else { return done.resume(returning: []) }
            defer { close(s); done.resume(returning: locations) }
            var target = sockaddr_in(), timeout = timeval(tv_sec: 0, tv_usec: 300_000)
            target.sin_family = sa_family_t(AF_INET)
            target.sin_port = in_port_t(1900).bigEndian
            target.sin_addr.s_addr = inet_addr("239.255.255.250")
            guard setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return }
            var sent = false
            for version in [1, 2, 1, 2] { // twice, because UDP may lose packets
                let request = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:\(version)\r\n\r\n".utf8)
                let count = withUnsafePointer(to: &target) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                if count == request.count { sent = true }
            }
            guard sent else { return }
            let end = ContinuousClock.now + .seconds(2)
            var buffer = [UInt8](repeating: 0, count: 2048)
            while ContinuousClock.now < end, locations.count < 8 {
                let n = recv(s, &buffer, buffer.count, 0)
                if n < 0 && errno != EAGAIN && errno != EINTR { break }
                if n > 0, n < buffer.count, let found = location(String(decoding: buffer[..<n], as: UTF8.self)), !locations.contains(found) { locations.append(found) }
            }
        }
    }
}

func location(_ answer: String) -> String? {
    let pattern = #"(?im)^location:[ \t]*http://[0-9.]+(:[0-9]{1,5})?/[A-Za-z0-9._~/?=&%+-]*[ \t]*$"#
    guard let range = answer.range(of: pattern, options: .regularExpression) else { return nil }
    let raw = answer[range].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
    guard let url = URL(string: raw), ipv4(url.host) != nil, (1...65535).contains(url.port ?? 80) else { return nil }
    return raw
}

/// The address this Mac would use to reach the target. connect() on UDP only picks the route and sends nothing.
func ownAddress(to target: String) -> String? {
    var h = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
    h.ai_flags = AI_NUMERICHOST
    h.ai_socktype = SOCK_DGRAM
    guard getaddrinfo(target, "9", &h, &list) == 0, let z = list?.pointee else { return nil }
    defer { freeaddrinfo(list) }
    let s = socket(z.ai_family, SOCK_DGRAM, 0)
    guard s >= 0 else { return nil }
    defer { close(s) }
    guard connect(s, z.ai_addr, z.ai_addrlen) == 0 else { return nil }
    var a = sockaddr_storage(), length = socklen_t(MemoryLayout<sockaddr_storage>.size), name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(s, $0, &length) == 0 && getnameinfo($0, length, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
    } }
    return ok ? String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
}

/// Keep global unicast addresses (2000::/3), excluding link-local and unique local addresses.
func publicOnly(_ v6: String?) -> String? {
    var address = in6_addr()
    guard let v6, !v6.utf8.contains(0), inet_pton(AF_INET6, v6, &address) == 1,
          address.__u6_addr.__u6_addr8.0 & 0xe0 == 0x20 else { return nil }
    return v6
}

// Numeric documentation addresses select the default routes without sending packets.
func localAddresses(router: String?) async -> (String?, String?) {
    (ipv4(ownAddress(to: router ?? "192.0.2.1")), publicOnly(ownAddress(to: "2001:db8::1")))
}

/// A renewal supersedes any refresh, even if its reply arrives after the renewal.
enum Activity: Equatable {
    case idle, refreshing(UUID), renewing
}

/// Borderless windows do not accept the keyboard otherwise; Esc closes.
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_: Any?) { resignKey() }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let m = Model()
    let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    #if TEST
    let pasteboard = NSPasteboard(name: .init("reroll-test"))
    #else
    let pasteboard = NSPasteboard.general
    #endif
    // Remembers the router from the first launch. On other networks, button and link stay locked.
    #if TEST
    var known: String?
    #else
    var known = UserDefaults.standard.string(forKey: "router") { didSet { UserDefaults.standard.set(known, forKey: "router") } }
    #endif
    let useRouter = NSMenuItem(title: tr("Use this router from now on"), action: #selector(rememberRouter), keyEquivalent: "")
    var id = "", isFritzbox = false, locations: [String] = []
    var refuser = "" // ID of the router that refused to disconnect
    var activity = Activity.idle
    var polling: Task<Void, Never>?
    var copyReset: Task<Void, Never>?
    var last: (time: TimeInterval, id: String, sent: Double, received: Double)?
    var note = "", warning = false, isOpen = false, closedAt = Date.distantPast

    func applicationDidFinishLaunching(_: Notification) {
        useRouter.target = self
        useRouter.isHidden = true
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        menu.addItem(withTitle: tr("Version %@", version), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: tr("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(useRouter)
        menu.addItem(withTitle: tr("Quit Reroll"), action: #selector(NSApplication.terminate), keyEquivalent: "")
        let content = NSHostingView(rootView: Bubble(m: m, renew: { [unowned self] in renew() }, copy: { [unowned self] in copy($0) }, openRouter: { [unowned self] in openRouter() }))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let button = item.button!
        button.target = self
        button.action = #selector(click)
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        // Handle the left click ourselves: the button would drop its highlight when the mouse is released.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [unowned self] e in
            guard e.window == item.button?.window, !e.modifierFlags.contains(.control) else { return e }
            click()
            return nil
        }
        #if !TEST
        // Only on the first launch, so that turning it off in System Settings lasts.
        if SMAppService.mainApp.status != .enabled, !UserDefaults.standard.bool(forKey: "loginItemAdded") {
            do {
                try SMAppService.mainApp.register()
                UserDefaults.standard.set(true, forKey: "loginItemAdded")
            } catch { NSLog("Login item: \(error)") }
        }
        #endif
        set(.loading, tr("Loading"))
        Task {
            await refresh()
            #if TEST
            await test()
            #endif
        }
    }

    func set(_ z: Status, _ text: String) {
        if item.button?.image == nil || m.status != z { item.button?.image = symbol(z) }
        m.status = z
        m.text = text
        item.button?.highlight(isOpen)
        item.button?.setAccessibilityLabel("Reroll, \(text)")
        #if TEST
        print(z, "|", m.ip, "|", text); fflush(stdout)
        if let prefix = ProcessInfo.processInfo.environment["L"] {
            let r = ImageRenderer(content: Bubble(m: m, renew: {}, copy: { _ in }, openRouter: {}).background(.teal))
            r.scale = 2
            try? r.nsImage?.tiffRepresentation?.write(to: URL(fileURLWithPath: prefix + ".\(z).tiff"))
        }
        #endif
    }

    @objc func click() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            close()
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil // otherwise the left click opens the menu too
        } else if isOpen {
            close()
        } else if closedAt.distance(to: .now) > 0.3 { // the same click has just closed the window
            open()
        }
    }

    func open() {
        guard let symbol = item.button?.window, let screen = symbol.screen ?? NSScreen.main else { return }
        let g = panel.frame.size, middle = symbol.frame.midX
        let x = min(max(middle - g.width / 2, screen.frame.minX + 8 - Bubble.margin), screen.frame.maxX - 8 + Bubble.margin - g.width)
        m.tip = min(max(middle - x - Bubble.margin, 50), Bubble.size.width - 50)
        panel.setFrameOrigin(NSPoint(x: x, y: symbol.frame.minY - 2 - g.height))
        isOpen = true
        item.button?.highlight(true)
        // The network may have changed while the panel was closed.
        m.router = nil
        m.home = false
        panel.makeKeyAndOrderFront(nil)
        polling = Task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        polling?.cancel()
        polling = nil
        note = "" // the result of the renewal has been seen
        warning = false
        closedAt = .now
        item.button?.highlight(false)
        panel.orderOut(nil)
    }

    #if !TEST // the test must survive clicks elsewhere
    func windowDidResignKey(_: Notification) { close() } // click elsewhere
    #endif

    func refresh(read: ([String]) async -> Answer = { await ask("show", locations: $0) }) async {
        guard activity == .idle else { return }
        let request = Activity.refreshing(UUID())
        activity = request
        var new = await read(locations)
        guard activity == request else { return }
        if Task.isCancelled { activity = .idle; return }
        if new.code == 3 {
            // Fixed order: on the Fritzbox igddesc must come before igd2desc.
            let discovered = await findLocations().sorted(by: >)
            guard activity == request else { return }
            if Task.isCancelled { activity = .idle; return }
            locations = discovered
            if !locations.isEmpty { new = await read(locations) }
        }
        let addresses = await localAddresses(router: new.router)
        guard activity == request else { return }
        activity = .idle
        guard !Task.isCancelled else { return }
        m.ip = new.ip
        (m.mac, m.v6) = addresses
        m.up = new.up
        m.down = new.down
        if let g = new.sent, let e = new.received {
            let now = ProcessInfo.processInfo.systemUptime
            // Use two recent readings only; when a counter overflows, the rate is missing once.
            if let old = last, !new.id.isEmpty, old.id == new.id, g >= old.sent, e >= old.received, case let s = old.time.distance(to: now), (1...20).contains(s) {
                m.up = (g - old.sent) / s
                m.down = (e - old.received) / s
            }
            last = (now, new.id, g, e)
        } else {
            last = nil
        }
        if new.code == 0 {
            m.name = new.name ?? tr("Router")
            isFritzbox = new.name != nil
        }
        m.renewable = new.renewable && (new.id.isEmpty || new.id != refuser)
        id = new.id
        if known == nil, !id.isEmpty { known = id }
        m.home = !id.isEmpty && id == known
        m.router = m.home ? new.router : nil
        useRouter.isHidden = m.home || id.isEmpty
        if new.ip.isEmpty {
            set(.failed, isFritzbox ? tr("%@ not reachable", m.name) : tr("Router not responding, is UPnP on?"))
        } else if !m.home {
            set(.failed, id.isEmpty ? tr("Router has no ID, renewal locked") : tr("Not your router, renewal locked"))
        } else {
            set(warning ? .failed : .online, note.isEmpty ? connected(since: new.uptime) : note)
        }
    }

    @objc func rememberRouter() {
        guard !id.isEmpty, activity != .renewing else { return }
        known = id
        note = ""
        warning = false
        Task { await refresh() }
    }

    /// Only on request: asks GitHub for the latest release.
    @objc func checkForUpdates() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        Task {
            struct Release: Decodable { let tag_name: String }
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/herrhofner/reroll/releases/latest")!, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let tag: String? = if let (data, response) = try? await URLSession.shared.data(for: request),
                                  (response as? HTTPURLResponse)?.statusCode == 200 {
                try? JSONDecoder().decode(Release.self, from: data).tag_name
            } else { nil }
            let alert = NSAlert()
            if tag == nil {
                alert.messageText = tr("Could not check for updates.")
            } else if let latest = newer(tag!, than: version) {
                alert.messageText = tr("Version %@ is available.", latest)
                if Bundle.main.bundlePath.contains("/Cellar/") { alert.informativeText = "brew upgrade reroll" }
                alert.addButton(withTitle: tr("Download"))
                alert.addButton(withTitle: tr("Later"))
            } else {
                alert.messageText = tr("Reroll is up to date.")
            }
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn, alert.buttons.count == 2 {
                NSWorkspace.shared.open(URL(string: "https://github.com/herrhofner/reroll/releases/latest")!)
            }
        }
    }

    func copy(_ address: String) {
        pasteboard.clearContents()
        pasteboard.setString(address, forType: .string)
        m.copied = address
        copyReset?.cancel()
        copyReset = Task {
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            m.copied = nil
        }
    }

    func openRouter() {
        guard let router = m.router, let url = URL(string: "http://\(router)") else { return }
        close()
        #if TEST
        print("opens", url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    func renew() {
        guard activity != .renewing, m.home, m.renewable, !m.ip.isEmpty, let known, known == id else { return }
        activity = .renewing
        last = nil
        let old = m.ip
        set(.working, tr("Reconnecting, briefly offline"))
        Task {
            let r = await ask("renew", locations: locations, id: known)
            warning = r.code != 0
            note = switch r.code {
            case 0: tr("Previously %@", old)
            case 3, 7: tr("%@ silent, nothing disconnected", m.name)
            case 5: tr("Not your router, nothing disconnected")
            case 6: tr("Router refused, nothing disconnected")
            case 4 where !r.ip.isEmpty: tr("Got the same IP again")
            default: tr("Renewal failed")
            }
            if r.code == 6 { refuser = known }
            activity = .idle
            await refresh()
        }
    }

    #if TEST
    /// Opens, closes and sends real mouse events to every control.
    func test() async {
        setvbuf(stdout, nil, _IONBF, 0)
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            if !ok { failed = true }
            print(ok ? "ok   " : "FAIL ", name)
        }
        click(); await pause(0.5); check("click opens", isOpen && panel.isVisible && panel.isKeyWindow)
        click(); check("click closes", !isOpen && !panel.isVisible)
        click(); check("no reopening by the same click", !isOpen); await pause(0.5)
        let symbol = item.button!.window!
        for wanted in [true, false, true] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: symbol.frame.width / 2, y: symbol.frame.height / 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: symbol.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                await pause(0.1)
            }
            await pause(0.5); check("mouse on symbol: open and highlighted \(wanted)", isOpen == wanted && item.button!.isHighlighted == wanted)
        }
        await refresh(); check("still highlighted after refresh", item.button!.isHighlighted)
        func press(_ x: CGFloat, _ y: CGFloat) async { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            await pause(0.05)
        } }
        let top = panel.frame.height, copied = { self.pasteboard.string(forType: .string) }
        await press(100, top - 66); await pause(0.2); check("copies IP", copied() == m.ip && m.copied == m.ip)
        await pause(1.6); check("check mark disappears", m.copied == nil)
        await press(160, Bubble.margin + 88); await pause(0.2); check("copies Mac address", m.mac != nil && copied() == m.mac)
        await press(160, Bubble.margin + 70); await pause(0.2); check("copies IPv6 or has none", m.v6 == nil || copied() == m.v6)
        await press(Bubble.margin + Bubble.size.width - 35, top - 41); await pause(0.2); check("link closes the window", !isOpen || m.router == nil); await pause(0.4)
        if !isOpen { click() }; await pause(0.5)
        print([nil, 5, 60, 976, 3600, 172_799, 172_800].map { connected(since: $0) })
        // Deliver an old status response after renewal and its follow-up refresh.
        polling?.cancel()
        while activity != .idle { await pause(0.01) }
        var delayed: CheckedContinuation<Answer, Never>?
        let pending = Task { await refresh { _ in await withCheckedContinuation { delayed = $0 } } }
        while delayed == nil { await Task.yield() }
        await press(160, Bubble.margin + 30); await press(160, Bubble.margin + 30)
        check("renewal started", activity == .renewing)
        await pause(1)
        delayed?.resume(returning: Answer(code: 0, ip: "203.0.113.99", id: "uuid:stale"))
        await pending.value
        check("late reply ignored after renewal", activity == .idle && m.ip == "203.0.113.1" && id == "uuid:test" && warning)
        check("still open and highlighted", isOpen && item.button!.isHighlighted)
        close(); check("highlight gone", !item.button!.isHighlighted)
        print("done")
        exit(failed ? 1 : 0)
    }
    #endif
}

#if CHECKS
let sample = Answer.parse("ip=203.0.113.1\nrouter=192.0.2.1\nuptime=42\nup=12\ndown=34\n", code: 0)
precondition(sample.ip == "203.0.113.1" && sample.uptime == 42 && sample.up == 12 && sample.down == 34)
let invalid = Answer.parse("ip=999.0.1.1\nrouter=0.0.0.0\nuptime=-1\nup=nan\ndown=inf\n", code: 0)
precondition(invalid.ip.isEmpty && invalid.router == nil && invalid.uptime == nil && invalid.up == nil && invalid.down == nil)
precondition(Answer.parse("id=x\nid=y", code: 0).id.isEmpty && Answer.parse("ip=192.0.2.1", code: 3).ip.isEmpty)
precondition(publicOnly("2abc::1") != nil && publicOnly("2bad") == nil && publicOnly("3::1") == nil)
precondition(publicOnly("fe80::1") == nil && publicOnly("fd00::1") == nil && publicOnly("::ffff:192.0.2.1") == nil)
precondition(location("HTTP/1.1 200 OK\r\nLocation: http://192.0.2.1:5000/r.xml\r\nST: x\r\n") == "http://192.0.2.1:5000/r.xml")
for bad in ["999.0.2.1", "192.0.2.1@b", "192.0.2.1:65536", "192.0.2.1/a b"] {
    precondition(location("LOCATION: http://\(bad)/x\r\n") == nil)
}
precondition(newer("v1.2", than: "1.1") == "1.2" && newer("v1.10", than: "1.9") == "1.10")
precondition(newer("v1.1", than: "1.1") == nil && newer("v1.0", than: "1.1") == nil && newer("v2-beta", than: "1.1") == nil)
print("ok    Swift response parsing, IPv4, IPv6, SSDP and version check")
#else
MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() } // NSApplication holds the delegate weakly
}
#endif
