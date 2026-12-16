import ServiceManagement
import SwiftUI

struct Answer {
    var code: Int32 = -1, ip = "", uptime: Int?, up: Double?, down: Double?, router: String?, id = "", name: String?, renewable = true
    var sent: Double?, received: Double? // counters, in case the router gives no rates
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
            p.arguments = [Bundle.main.path(forResource: "router", ofType: "sh") ?? ""]
            var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"] // inherit nothing, proxies included
            environment["mode"] = mode
            environment["known"] = id
            environment["locations"] = locations.joined(separator: " ")
            p.environment = environment
            p.standardOutput = pipe
            do { try p.run() } catch { return done.resume(returning: Answer()) }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            var w: [Substring: String] = [:]
            for line in text.split(separator: "\n") {
                let part = line.split(separator: "=", maxSplits: 1)
                if part.count == 2 { w[part[0]] = String(part[1]) }
            }
            let address = { (s: String?) in s != "0.0.0.0" && s?.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil ? s : nil }
            let a = Answer(code: p.terminationStatus, ip: address(w["ip"]) ?? "", uptime: w["uptime"].flatMap { Int($0) }, up: w["up"].flatMap { Double($0) },
                            down: w["down"].flatMap { Double($0) }, router: address(w["router"]), id: w["id"] ?? "", name: w["name"],
                            renewable: w["renewable"] != "no", sent: w["sent"].flatMap { Double($0) }, received: w["received"].flatMap { Double($0) })
            done.resume(returning: a)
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
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            for version in [1, 2, 1, 2] { // twice, because UDP may lose packets
                let request = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:\(version)\r\n\r\n".utf8)
                _ = withUnsafePointer(to: &target) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            }
            let end = Date.now + 2
            var buffer = [UInt8](repeating: 0, count: 2048)
            while .now < end, locations.count < 8 {
                let n = recv(s, &buffer, buffer.count, 0)
                if n > 0, let found = location(String(decoding: buffer[..<n], as: UTF8.self)), !locations.contains(found) { locations.append(found) }
            }
        }
    }
}

func location(_ answer: String) -> String? {
    answer.range(of: #"(?im)^location:[ \t]*http://[0-9.]+(:[0-9]+)?/[A-Za-z0-9._~/?=&%+-]*(?=\s*$)"#, options: .regularExpression)
        .map { answer[$0].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces) }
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
    return ok ? String(cString: name) : nil
}

/// Only 2000::/3 is reachable on the internet, fd… and fe80… are local.
func publicOnly(_ v6: String?) -> String? { v6.flatMap { $0.hasPrefix("2") || $0.hasPrefix("3") ? $0 : nil } }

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
    var id = "", isFritzbox = false, asking = false, locations: [String] = []
    var refuser = "" // ID of the router that refused to disconnect
    var last: (time: Date, id: String, sent: Double, received: Double)?
    var working = false, note = "", warning = false, isOpen = false, closedAt = Date.distantPast

    func applicationDidFinishLaunching(_: Notification) {
        useRouter.target = self
        useRouter.isHidden = true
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
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Task { @MainActor in if self.isOpen { await self.refresh() } } }
        Task {
            await refresh()
            #if TEST
            await test()
            #endif
        }
    }

    func set(_ z: Status, _ text: String) {
        m.status = z
        m.text = text
        item.button?.image = symbol(z)
        item.button?.highlight(isOpen)
        item.button?.setAccessibilityLabel("Reroll, \(text)")
        #if TEST
        print(z, "|", m.ip, "|", text); fflush(stdout)
        let r = ImageRenderer(content: Bubble(m: m, renew: {}, copy: { _ in }, openRouter: {}).background(.teal)); r.scale = 2
        if let prefix = ProcessInfo.processInfo.environment["L"] {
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
        panel.makeKeyAndOrderFront(nil)
        Task { await refresh() }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        note = "" // the result of the renewal has been seen
        warning = false
        closedAt = .now
        item.button?.highlight(false)
        panel.orderOut(nil)
    }

    #if !TEST // the test must survive clicks elsewhere
    func windowDidResignKey(_: Notification) { close() } // click elsewhere
    #endif

    func refresh() async {
        if working || asking { return }
        asking = true
        var new = await ask("show", locations: locations)
        if new.code == 3 { // neither at the known location nor at the one of the Fritzbox
            // Fixed order: every description has its own ID, on the Fritzbox igddesc must come before igd2desc.
            locations = await findLocations().sorted(by: >)
            if !locations.isEmpty { new = await ask("show", locations: locations) }
        }
        asking = false
        if working { return } // a renewal was started in the meantime
        m.ip = new.ip
        m.mac = ownAddress(to: new.router ?? "192.0.2.1") // fallback from the documentation range: takes the default route
        m.v6 = publicOnly(ownAddress(to: "2001:db8::1"))
        m.up = new.up
        m.down = new.down
        if let g = new.sent, let e = new.received {
            let now = Date.now
            // Use two recent readings only; when a counter overflows, the rate is missing once.
            if let old = last, old.id == new.id, g >= old.sent, e >= old.received, case let s = old.time.distance(to: now), (1...20).contains(s) {
                m.up = (g - old.sent) / s
                m.down = (e - old.received) / s
            }
            last = (now, new.id, g, e)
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
        known = id
        Task { await refresh() }
    }

    func copy(_ address: String) {
        pasteboard.clearContents()
        pasteboard.setString(address, forType: .string)
        m.copied = address
        Task { try? await Task.sleep(for: .seconds(1.5)); if m.copied == address { m.copied = nil } }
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
        guard !working, m.home, m.renewable else { return }
        working = true
        Task {
            let old = m.ip
            set(.working, tr("Reconnecting, briefly offline"))
            let r = await ask("renew", locations: locations, id: known ?? "")
            warning = r.code != 0
            note = switch r.code {
            case 0: tr("Previously %@", old)
            case 3: tr("%@ silent, nothing disconnected", m.name)
            case 5: tr("Not your router, nothing disconnected")
            case 6: tr("Router refused, nothing disconnected")
            case 4 where !r.ip.isEmpty: tr("Got the same IP again")
            default: tr("Renewal failed")
            }
            if r.code == 6 { refuser = known ?? "" }
            working = false
            await refresh()
        }
    }

    #if TEST
    /// Opens, closes and sends real mouse events to every control.
    func test() async {
        setvbuf(stdout, nil, _IONBF, 0)
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func check(_ name: String, _ ok: Bool) { print(ok ? "ok   " : "FAIL ", name) }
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
        check("only public IPv6", publicOnly("fd00::1") == nil && publicOnly("fe80::1") == nil && publicOnly("2003::1") != nil && ownAddress(to: "nonsense") == nil)
        check("reads locations", location("HTTP/1.1 200 OK\r\nLocation: http://192.168.1.1:5000/r.xml\r\nST: x\r\n") == "http://192.168.1.1:5000/r.xml" && location("LOCATION: http://1.1.1.1@b/x\r\n") == nil && location("LOCATION: http://1.1.1.1/a b\r\n") == nil)
        await press(Bubble.margin + Bubble.size.width - 35, top - 41); await pause(0.2); check("link closes the window", !isOpen || m.router == nil); await pause(0.4)
        if !isOpen { click() }; await pause(0.5)
        print([nil, 5, 60, 976, 3600, 172_799, 172_800].map { connected(since: $0) })
        await press(160, Bubble.margin + 30); await press(160, Bubble.margin + 30) // double click must disconnect once
        await pause(9); check("still open and highlighted", isOpen && item.button!.isHighlighted)
        close(); check("highlight gone", !item.button!.isHighlighted)
        print("done")
    }
    #endif
}

MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() } // NSApplication holds the delegate weakly
}
