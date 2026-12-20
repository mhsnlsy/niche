import SwiftUI
import AppKit

// MARK: - Medya kontrolü (Spotify ve Müzik, AppleScript ile)

final class MediaController: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var isPlaying = false
    @Published var app = ""
    @Published var artworkURL: URL?
    func start() {
        refresh()
        // Zamanlayıcı yok: Spotify ve Müzik parça/durum değişince bildirim yollar, sadece o zaman sorgularız.
        let center = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    private func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    @discardableResult
    private func run(_ source: String) -> String? {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil ? result?.stringValue : nil
    }

    func refresh() {
        var best: (title: String, artist: String, playing: Bool, app: String, art: URL?)?
        let players = [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]
        for (bundleID, name) in players where isRunning(bundleID) {
            let art = name == "Spotify" ? "(artwork url of current track)" : "\"\""
            let src = """
            tell application "\(name)"
              if player state is stopped then return ""
              return (name of current track) & "|" & (artist of current track) & "|" & (player state as text) & "|" & \(art)
            end tell
            """
            guard let out = run(src), !out.isEmpty else { continue }
            let p = out.components(separatedBy: "|")
            guard p.count >= 4 else { continue }
            let playing = p[2] == "playing"
            if best == nil || (playing && best?.playing == false) {
                best = (p[0], p[1], playing, name, URL(string: p[3]))
            }
        }
        if let b = best {
            if title != b.title { title = b.title }
            if artist != b.artist { artist = b.artist }
            if isPlaying != b.playing { isPlaying = b.playing }
            if app != b.app { app = b.app }
            if artworkURL != b.art { artworkURL = b.art }
        } else {
            if !title.isEmpty { title = "" }
            if !artist.isEmpty { artist = "" }
            if isPlaying { isPlaying = false }
            if !app.isEmpty { app = "" }
            if artworkURL != nil { artworkURL = nil }
        }
    }

    private func send(_ command: String) {
        guard !app.isEmpty else { return }
        run("tell application \"\(app)\" to \(command)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.refresh() }
    }

    func togglePlay() { send("playpause") }
    func next() { send("next track") }
    func previous() { send("previous track") }

    func open(bundleID: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

// MARK: - Çentik durumu ve AirDrop rafı

final class NotchState: NSObject, ObservableObject, NSSharingServiceDelegate {
    @Published var expanded = false
    @Published var shelf: [URL] = []
    var notchH: CGFloat = 0
    var onChange: (() -> Void)?

    private var hovering = false
    private var dragging = false
    private var pinned = false
    private var work: DispatchWorkItem?
    private var service: NSSharingService?

    func setHover(_ h: Bool) { hovering = h; update() }
    func setDragging(_ d: Bool) { dragging = d; update() }

    private func update() {
        work?.cancel()
        let wantOpen = hovering || dragging || pinned
        let delay = wantOpen ? 0.12 : 0.35
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let open = self.hovering || self.dragging || self.pinned
            if self.expanded != open {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.expanded = open }
                self.onChange?()
            }
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func loadURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        var urls: [URL] = []
        let lock = NSLock()
        let group = DispatchGroup()
        for p in providers where p.hasItemConformingToTypeIdentifier("public.file-url") {
            group.enter()
            p.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                var found: URL?
                if let d = item as? Data { found = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = item as? URL { found = u }
                if let f = found { lock.lock(); urls.append(f); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls) }
    }

    func addToShelf(_ providers: [NSItemProvider]) {
        loadURLs(providers) { [weak self] urls in
            guard let self = self else { return }
            for u in urls where !self.shelf.contains(u) { self.shelf.append(u) }
        }
    }

    func airdropNow(_ providers: [NSItemProvider]) {
        loadURLs(providers) { [weak self] urls in self?.share(urls) }
    }

    func share(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: urls) else {
            NSSound.beep()
            return
        }
        s.delegate = self
        service = s
        pinned = true
        update()
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            self?.pinned = false
            self?.update()
        }
        NSApp.activate(ignoringOtherApps: true)
        s.perform(withItems: urls)
    }

    func remove(_ url: URL) { shelf.removeAll { $0 == url } }
    func clear() { shelf.removeAll() }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        pinned = false
        update()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        pinned = false
        update()
    }
}

// MARK: - Görünümler

struct NotchShape: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
                       control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius),
                       control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

struct MediaCard: View {
    @ObservedObject var media: MediaController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                artwork
                VStack(alignment: .leading, spacing: 3) {
                    Text(media.title.isEmpty ? "Çalan bir şey yok" : media.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(media.artist.isEmpty ? "Spotify veya Müzik'i aç" : media.artist)
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                    if !media.app.isEmpty {
                        Text(media.app == "Music" ? "Müzik" : media.app)
                            .font(.system(size: 10))
                            .foregroundColor(.gray.opacity(0.7))
                    }
                }
                Spacer(minLength: 0)
            }
            if media.app.isEmpty {
                HStack(spacing: 10) {
                    pill("Spotify") { media.open(bundleID: "com.spotify.client") }
                    pill("Müzik") { media.open(bundleID: "com.apple.Music") }
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 28) {
                    control("backward.fill", 16) { media.previous() }
                    control(media.isPlaying ? "pause.fill" : "play.fill", 22) { media.togglePlay() }
                    control("forward.fill", 16) { media.next() }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1))
            if let url = media.artworkURL {
                AsyncImage(url: url) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "music.note").foregroundColor(.gray)
                }
            } else {
                Image(systemName: "music.note").font(.system(size: 20)).foregroundColor(.gray)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func control(_ symbol: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    private func pill(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }
}

struct AirDropCard: View {
    @ObservedObject var state: NotchState
    @State private var zoneTargeted = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                    .foregroundColor(zoneTargeted ? .blue : Color.gray.opacity(0.6))
                VStack(spacing: 4) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 18))
                        .foregroundColor(zoneTargeted ? .blue : .white)
                    Text("AirDrop'a bırak")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                }
            }
            .frame(height: 58)
            .onDrop(of: ["public.file-url"], isTargeted: $zoneTargeted) { providers in
                state.airdropNow(providers)
                return true
            }

            if state.shelf.isEmpty {
                Text("Ya da dosyayı çentiğe bırak, rafta bekler")
                    .font(.system(size: 10))
                    .foregroundColor(.gray)
                    .frame(maxWidth: .infinity, minHeight: 34)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(state.shelf, id: \.self) { url in
                            VStack(spacing: 2) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable()
                                    .frame(width: 24, height: 24)
                                Text(url.lastPathComponent)
                                    .font(.system(size: 8))
                                    .foregroundColor(.gray)
                                    .lineLimit(1)
                                    .frame(width: 44)
                            }
                            .onTapGesture { state.remove(url) }
                            .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }
                }
                .frame(height: 38)

                HStack(spacing: 8) {
                    Button(action: { state.share(state.shelf) }) {
                        Text("AirDrop ile gönder (\(state.shelf.count))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.blue))
                    }
                    .buttonStyle(.plain)
                    Button(action: { state.clear() }) {
                        Text("Temizle")
                            .font(.system(size: 11))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var media: MediaController
    @State private var dropTargeted = false

    var body: some View {
        ZStack(alignment: .top) {
            NotchShape(radius: state.expanded ? 24 : 10).fill(Color.black)
            if state.expanded {
                HStack(alignment: .top, spacing: 18) {
                    MediaCard(media: media).frame(width: 270)
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1)
                    AirDropCard(state: state).frame(maxWidth: .infinity)
                }
                .padding(.top, max(state.notchH, 10) + 6)
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDrop(of: ["public.file-url"], isTargeted: $dropTargeted) { providers in
            state.addToShelf(providers)
            return true
        }
        .onChange(of: dropTargeted) { newValue in state.setDragging(newValue) }
    }
}

// MARK: - Pencere ve uygulama

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class TrackingHostingView: NSHostingView<RootView> {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero,
                               options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = NotchState()
    let media = MediaController()
    var panel: NotchPanel!
    var statusItem: NSStatusItem!
    var notchW: CGFloat = 200
    var notchH: CGFloat = 0

    func notchScreen() -> NSScreen {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    func computeGeometry() {
        let s = notchScreen()
        notchH = s.safeAreaInsets.top
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            notchW = s.frame.width - l.width - r.width
        } else {
            notchW = 200
        }
        state.notchH = notchH
    }

    func targetFrame(_ expanded: Bool) -> NSRect {
        let s = notchScreen().frame
        let w: CGFloat = expanded ? 580 : notchW + 12
        let h: CGFloat = expanded ? 210 : max(notchH, 6)
        return NSRect(x: s.midX - w / 2, y: s.maxY - h, width: w, height: h)
    }

    func relayout() {
        panel.setFrame(targetFrame(state.expanded), display: true, animate: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        computeGeometry()

        panel = NotchPanel(contentRect: targetFrame(false),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false

        let host = TrackingHostingView(rootView: RootView(state: state, media: media))
        host.sizingOptions = []
        host.onHover = { [weak self] h in self?.state.setHover(h) }
        panel.contentView = host
        panel.orderFrontRegardless()

        state.onChange = { [weak self] in
            guard let self = self else { return }
            self.relayout()
            if self.state.expanded { self.media.refresh() }
        }
        media.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                           accessibilityDescription: "Niche")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Niche'tan çık", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        statusItem.menu = menu

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.computeGeometry()
            self.panel.setFrame(self.targetFrame(self.state.expanded), display: true)
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
