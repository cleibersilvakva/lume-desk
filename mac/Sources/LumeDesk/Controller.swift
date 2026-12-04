import AppKit
import Foundation

public enum ConnectionState: Equatable {
    case usb(port: String)
    case bluetooth
    case disconnected
    case paused

    public var statusTitle: String {
        switch self {
        case .usb(let port):
            return "Lume Desk — USB (\(port))"
        case .bluetooth:
            return "Lume Desk — Bluetooth"
        case .disconnected:
            return "Lume Desk — Desconectado"
        case .paused:
            return "Lume Desk — Pausado"
        }
    }

    public var isUSB: Bool {
        if case .usb = self { return true }
        return false
    }
}

/// Orchestrates timers, state, Spotify, cover transfers, weather, notifications, snapshots, and USB/BLE routing.
public final class Controller {
    public let linkQueue = DispatchQueue(label: "com.lumedesk.mac.link")
    public let settings: Settings
    public let permissions = Permissions()

    private let serial: SerialLink
    private let ble: BLELink
    private let snapshotReceiver = SnapshotReceiver()
    private let stats = SystemStats()
    private let media = MediaCenter()
    private let coverSender: CoverSender
    private let weather = WeatherClient()
    private let notifications: NotificationMonitor

    private var statsTimer: Timer?
    private var usr1Source: DispatchSourceSignal?
    private var usr2Source: DispatchSourceSignal?
    private var tickCount: Int = 0
    private var currentPage: Int = 0
    private var cachedWeatherLines: [String] = []
    private var wasBLEReady: Bool = false

    public private(set) var connectionState: ConnectionState = .disconnected
    public private(set) var isPaused: Bool = false
    public private(set) var isBLEScanning: Bool = false
    public private(set) var isCapturingSnapshot: Bool = false
    public private(set) var bleNotice: String?

    public var mediaSummary: String {
        media.currentTrack.menuSummary
    }

    public var weatherSummary: String {
        weather.latestForecast?.menuSummary ?? "Tempo: carregando…"
    }

    public var hasPairedBLEDevice: Bool {
        settings.bleIdentifier != nil
    }

    public var onUIUpdate: (() -> Void)?

    public init(settings: Settings = .shared) {
        self.settings = settings
        self.serial = SerialLink(queue: linkQueue, settings: settings)
        self.ble = BLELink(queue: linkQueue, settings: settings)
        self.coverSender = CoverSender(linkQueue: linkQueue)
        self.notifications = NotificationMonitor(settings: settings)
        setupLinks()
        setupMedia()
        setupWeather()
        setupNotifications()
    }

    private func setupLinks() {
        serial.rawDataInterceptor = { [weak self] chunk in
            guard let self else { return chunk }
            return self.snapshotReceiver.feed(chunk)
        }
        serial.onLine = { [weak self] line in
            self?.handleIncomingLine(line)
        }
        serial.onStateChange = { [weak self] portPath in
            guard let self else { return }
            if portPath != nil {
                self.ble.setSuspended(true)
            } else {
                if self.snapshotReceiver.isActive {
                    self.snapshotReceiver.cancel()
                    self.setCapturingSnapshot(false)
                }
                if !self.isPaused {
                    self.ble.setSuspended(false)
                }
            }
            self.refreshConnectionStateOnLinkQueue()
        }
        serial.onDeviceAppeared = { [weak self] in
            guard let self, !self.isPaused else { return }
            if self.serial.openIfNeeded(forceScan: true) {
                DispatchQueue.main.async {
                    self.sendTick()
                    self.sendCachedWeather()
                }
            }
        }

        snapshotReceiver.onComplete = { [weak self] result in
            guard let self else { return }
            self.setCapturingSnapshot(false)
            switch result {
            case .image(let w, let h, let raw):
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let png = SnapshotReceiver.rgb565ToPNG(width: w, height: h, rgb565LE: raw) else {
                        Log.shared.error("print: erro convertendo RGB565 para PNG", category: "app")
                        return
                    }
                    do {
                        let url = try SnapshotReceiver.savePNG(png)
                        Log.shared.info("print salvo: \(url.path)", category: "app")
                        DispatchQueue.main.async {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    } catch {
                        Log.shared.error("print: erro salvando PNG: \(error.localizedDescription)", category: "app")
                    }
                }
            case .gadgetFailed:
                Log.shared.warning("print: o gadget não conseguiu copiar a tela", category: "app")
            case .timeout:
                Log.shared.warning("print: sem resposta do gadget", category: "app")
            }
        }

        ble.onLine = { [weak self] line in
            self?.handleIncomingLine(line)
        }
        ble.onStateChange = { [weak self] in
            guard let self else { return }
            let nowReady = self.ble.isReady
            let becameReady = nowReady && !self.wasBLEReady
            self.wasBLEReady = nowReady
            let scanning = self.ble.isScanning
            self.refreshConnectionStateOnLinkQueue(isBLEScanning: scanning)
            if becameReady {
                DispatchQueue.main.async {
                    self.sendTick()
                    self.sendCachedWeather()
                }
            }
        }
        ble.onPermissionStatusChange = { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.permissions.bluetooth != status {
                    self.permissions.bluetooth = status
                    self.onUIUpdate?()
                }
            }
        }
        ble.onNotice = { [weak self] notice in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.bleNotice != notice {
                    self.bleNotice = notice
                    self.onUIUpdate?()
                }
            }
        }

        coverSender.sendLine = { [weak self] line in
            guard let self, !self.isPaused else { return }
            self.sendEncodedOnLinkQueue(LineCodec.encode(line))
        }
        coverSender.isUSBConnected = { [weak self] in
            self?.serial.isOpen ?? false
        }
        coverSender.bleBulkCount = { [weak self] in
            self?.ble.bulkCount ?? 0
        }
        coverSender.clearBLEBulk = { [weak self] in
            self?.ble.clearBulkQueue()
        }
    }

    private func setupMedia() {
        media.onTrackChange = { [weak self] track, line in
            guard let self else { return }
            self.linkQueue.async {
                self.coverSender.updateCurrentTrack(source: track.cover)
                if !self.isPaused {
                    self.sendEncodedOnLinkQueue(LineCodec.encode(line))
                }
            }
            self.onUIUpdate?()
        }
        media.onSpotifyPermissionStatusChange = { [weak self] status in
            guard let self else { return }
            if self.permissions.automationSpotify != status {
                self.permissions.automationSpotify = status
                self.onUIUpdate?()
            }
        }
    }

    private func setupWeather() {
        weather.onForecast = { [weak self] forecast in
            guard let self else { return }
            self.cachedWeatherLines = forecast.lines
            self.sendCachedWeather()
            self.onUIUpdate?()
        }
    }

    private func setupNotifications() {
        notifications.onNotification = { [weak self] notif in
            self?.sendLine(notif.protocolLine)
        }
        notifications.onStatusChange = { [weak self] status in
            guard let self else { return }
            if self.permissions.fullDiskAccess != status {
                self.permissions.fullDiskAccess = status
                self.onUIUpdate?()
            }
        }
    }

    private func setupSignals() {
        signal(SIGUSR1, SIG_IGN)
        let s1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        s1.setEventHandler { [weak self] in
            self?.captureSnapshot()
        }
        s1.resume()
        usr1Source = s1

        signal(SIGUSR2, SIG_IGN)
        let s2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        s2.setEventHandler { [weak self] in
            self?.sendNextPage()
        }
        s2.resume()
        usr2Source = s2
    }

    public func start() {
        setupSignals()

        linkQueue.async { [weak self] in
            guard let self else { return }
            self.serial.startMonitoring()
            let usbOpen = self.serial.openIfNeeded(forceScan: true)
            self.ble.setSuspended(usbOpen)
            self.ble.start()
            self.refreshConnectionStateOnLinkQueue()
        }

        // Initial tick right away, then every 2 seconds on the main run loop.
        sendTick()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.sendTick()
        }
        if let statsTimer {
            RunLoop.main.add(statsTimer, forMode: .common)
        }
        media.start()
        weather.start()
        notifications.start()
        refreshAccessibilityStatus()
        Log.shared.info("Lume Desk iniciado", category: "app")
    }

    public func stop() {
        statsTimer?.invalidate()
        statsTimer = nil
        usr1Source?.cancel()
        usr1Source = nil
        usr2Source?.cancel()
        usr2Source = nil
        media.stop()
        weather.stop()
        notifications.stop()
        linkQueue.sync {
            snapshotReceiver.cancel()
            ble.stop()
            serial.stopMonitoring()
            serial.closePort(reason: nil)
        }
    }

    public func recheckPermissions() {
        media.recheckPermissions()
        notifications.recheckPermission()
        refreshAccessibilityStatus()
        onUIUpdate?()
    }

    private func refreshAccessibilityStatus() {
        permissions.accessibility = MediaKeyPoster.isAccessibilityTrusted ? .ok : .denied
    }

    public func startBLEPairing() {
        linkQueue.async { [weak self] in
            self?.ble.startPairingScan()
        }
    }

    public func forgetBLEDevice() {
        linkQueue.async { [weak self] in
            self?.ble.forgetDevice()
        }
    }

    public func captureSnapshot() {
        linkQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isPaused, self.serial.isOpen else {
                Log.shared.warning("print: disponível apenas com cabo USB conectado", category: "app")
                return
            }
            guard self.snapshotReceiver.begin(on: self.linkQueue) else {
                return
            }
            self.setCapturingSnapshot(true)
            Log.shared.info("print: solicitando captura da tela (480×480, ~40 s)…", category: "app")
            if !self.serial.write(LineCodec.encode(Messages.snapshot())) {
                self.snapshotReceiver.cancel()
                self.setCapturingSnapshot(false)
            }
        }
    }

    public func togglePause() {
        isPaused.toggle()
        let paused = isPaused
        linkQueue.async { [weak self] in
            guard let self else { return }
            self.serial.setPaused(paused)
            if paused {
                self.ble.setSuspended(true)
            } else {
                self.ble.setSuspended(self.serial.isOpen)
            }
            self.refreshConnectionStateOnLinkQueue()
        }
    }

    public func sendNextPage() {
        currentPage = (currentPage + 1) % 3
        sendLine(Messages.page(currentPage))
        Log.shared.info("página \(currentPage)", category: "app")
    }

    public func sendTestPayload() {
        let now = Clock.hhmm()
        let metrics = stats.sample()
        sendLine(Messages.notification(
            time: now,
            app: "Lume Desk",
            title: "Teste",
            body: "Se você está lendo isto, a ligação funciona. Acentuação: ção, é, ü."
        ))
        sendLine("M\tplaying\tMúsica de teste\tLUME DESK")
        sendLine(Messages.stats(cpu: metrics.cpu, ram: metrics.ram, disk: metrics.disk))
        sendLine(Clock.line())
    }

    @discardableResult
    public func runCLITest() -> Bool {
        let now = Clock.hhmm()
        let metrics = stats.sample()
        let lines = [
            Messages.notification(
                time: now,
                app: "Lume Desk",
                title: "Teste",
                body: "Se você está lendo isto, a ligação funciona. Acentuação: ção, é, ü."
            ),
            "M\tplaying\tMúsica de teste\tLUME DESK",
            Messages.stats(cpu: metrics.cpu, ram: metrics.ram, disk: metrics.disk),
            Clock.line()
        ]
        var allOK = true
        linkQueue.sync {
            guard serial.openIfNeeded(forceScan: true) else {
                Log.shared.error("não foi possível abrir a porta serial para --test", category: "serial")
                allOK = false
                return
            }
            for line in lines {
                if !serial.write(LineCodec.encode(line)) {
                    allOK = false
                }
            }
            serial.closePort(reason: nil)
        }
        return allOK
    }

    public func sendLine(_ line: String) {
        let encoded = LineCodec.encode(line)
        linkQueue.async { [weak self] in
            guard let self, !self.isPaused else { return }
            self.sendEncodedOnLinkQueue(encoded)
        }
    }

    private func sendEncodedOnLinkQueue(_ encoded: Data) {
        if serial.write(encoded) {
            return
        }
        if ble.isReady {
            ble.write(encoded)
        }
    }

    public func resetGadget() {
        linkQueue.async { [weak self] in
            self?.serial.resetBoard()
        }
    }

    private func sendCachedWeather() {
        for line in cachedWeatherLines {
            sendLine(line)
        }
    }

    private func sendTick() {
        guard !isPaused else { return }
        tickCount += 1
        let metrics = stats.sample()
        sendLine(Messages.stats(cpu: metrics.cpu, ram: metrics.ram, disk: metrics.disk))
        sendLine(Clock.line())
        if tickCount % 5 == 1 {
            sendCachedWeather()
            refreshAccessibilityStatus()
        }
        sendLine(media.lastProtocolLine)
        media.refresh(forcePermissionRetry: false)
    }

    private func handleIncomingLine(_ line: String) {
        switch Messages.parseIncoming(line) {
        case .mediaCommand(let cmd):
            DispatchQueue.main.async { [weak self] in
                self?.media.sendCommand(cmd)
            }
        case .artRequest(let id, let offset):
            coverSender.handleRequest(id: id, offset: offset)
        case .corruptedControl(let raw):
            Log.shared.warning("gadget: linha corrompida descartada: \(raw)", category: "gadget")
        case .deviceLog(let msg):
            Log.shared.warning("gadget: \(msg)", category: "gadget")
        case .ignored:
            break
        }
    }

    private func setCapturingSnapshot(_ active: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isCapturingSnapshot = active
            self.onUIUpdate?()
        }
    }

    private func refreshConnectionStateOnLinkQueue(isBLEScanning: Bool? = nil) {
        let nextState: ConnectionState
        if isPaused {
            nextState = .paused
        } else if let port = serial.currentPortPath {
            nextState = .usb(port: port)
        } else if ble.isReady {
            nextState = .bluetooth
        } else {
            nextState = .disconnected
        }
        let scanning = isBLEScanning ?? ble.isScanning

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.connectionState = nextState
            self.isBLEScanning = scanning
            self.onUIUpdate?()
        }
    }
}
