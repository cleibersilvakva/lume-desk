import CoreBluetooth
import Foundation

/// Pure dual-queue BLE chunk scheduler (testable without Bluetooth hardware).
/// - `priority`: all non-`A` lines (stats, clock, music, weather, notifications). Max 200; drops oldest on overflow.
/// - `bulk`: cover `A` chunks. Only sent when `priority` is empty. Switching cover ID clears stale chunks.
/// - `currentChunks`: fragments of the line currently in flight (never interleaved with another line).
public struct BLEWriteQueue {
    public static let maxPriorityCount = 200

    private var priority: [Data] = []
    private var bulk: [Data] = []
    private var currentBulkArtID: Data?
    private var currentChunks: [Data] = []

    public init() {}

    public var bulkCount: Int { bulk.count }
    public var priorityCount: Int { priority.count }
    public var hasPending: Bool { !currentChunks.isEmpty || !priority.isEmpty || !bulk.isEmpty }

    public mutating func clear() {
        priority.removeAll(keepingCapacity: false)
        bulk.removeAll(keepingCapacity: false)
        currentBulkArtID = nil
        currentChunks.removeAll(keepingCapacity: false)
    }

    /// Drops queued bulk cover chunks (used when the gadget asks to resume from an earlier offset).
    public mutating func clearBulk() {
        bulk.removeAll(keepingCapacity: true)
        currentBulkArtID = nil
    }

    public mutating func enqueue(_ lineData: Data) {
        if lineData.starts(with: Data("A\t".utf8)) {
            let artID = extractArtID(from: lineData)
            if let existing = currentBulkArtID, existing != artID {
                bulk.removeAll(keepingCapacity: true)
            }
            currentBulkArtID = artID
            bulk.append(lineData)
        } else {
            priority.append(lineData)
            if priority.count > Self.maxPriorityCount {
                priority.removeFirst(priority.count - Self.maxPriorityCount)
            }
        }
    }

    /// Returns the current head chunk to write (without removing it yet, so auth retries can resend it).
    public mutating func peekNextChunk(maxChunkSize: Int) -> Data? {
        let step = max(20, maxChunkSize)
        if currentChunks.isEmpty {
            let nextLine: Data?
            if !priority.isEmpty {
                nextLine = priority.removeFirst()
            } else if !bulk.isEmpty {
                nextLine = bulk.removeFirst()
                if bulk.isEmpty {
                    currentBulkArtID = nil
                }
            } else {
                nextLine = nil
            }
            guard let line = nextLine else { return nil }
            currentChunks = splitData(line, chunkSize: step)
        }
        return currentChunks.first
    }

    /// Removes the head chunk once `didWriteValueFor` reports success.
    public mutating func popCurrentChunk() {
        if !currentChunks.isEmpty {
            currentChunks.removeFirst()
        }
    }

    private func extractArtID(from data: Data) -> Data {
        // Format: A\t<id>\t...
        guard data.count > 2 else { return Data() }
        let start = data.index(data.startIndex, offsetBy: 2)
        if let tab = data[start...].firstIndex(of: 0x09) {
            return Data(data[start..<tab])
        }
        return Data(data[start...])
    }

    private func splitData(_ data: Data, chunkSize: Int) -> [Data] {
        guard !data.isEmpty else { return [] }
        var parts: [Data] = []
        parts.reserveCapacity((data.count + chunkSize - 1) / chunkSize)
        var idx = data.startIndex
        while idx < data.endIndex {
            let end = data.index(idx, offsetBy: chunkSize, limitedBy: data.endIndex) ?? data.endIndex
            parts.append(Data(data[idx..<end]))
            idx = end
        }
        return parts
    }
}

/// CoreBluetooth central link to the Lume Desk gadget (Nordic UART Service).
/// All methods and delegate callbacks run on `queue` (`Controller.linkQueue`).
public final class BLELink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    public static let deviceName = "Lume Desk"
    public static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let rxUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let txUUID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    private static let scanTimeoutSeconds: TimeInterval = 60.0
    private static let authRetryIntervalSeconds: TimeInterval = 1.0
    private static let authRetryDeadlineSeconds: TimeInterval = 90.0

    private let queue: DispatchQueue
    private let settings: Settings

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?

    private var writeQueue = BLEWriteQueue()
    private var rxSplitter = LineSplitter()
    private var isWriting: Bool = false
    private var authRetryStart: Date?
    private var authRetryWorkItem: DispatchWorkItem?
    private var scanTimeoutWorkItem: DispatchWorkItem?

    private var isSuspended: Bool = false
    private var pendingUserScan: Bool = false
    private var adapterOffWarned: Bool = false

    public private(set) var isReady: Bool = false
    public private(set) var isScanning: Bool = false
    public private(set) var maxWriteChunkSize: Int = 20

    public var bulkCount: Int { writeQueue.bulkCount }

    /// Invoked on `queue` for each incoming line on TX.
    public var onLine: ((String) -> Void)?
    /// Invoked on `queue` when BLE ready/scanning state changes.
    public var onStateChange: (() -> Void)?
    /// Invoked on `queue` when Bluetooth permission status changes.
    public var onPermissionStatusChange: ((PermissionStatus) -> Void)?
    /// Invoked on `queue` for user-visible scan status notices (e.g. timeout).
    public var onNotice: ((String?) -> Void)?

    public init(queue: DispatchQueue, settings: Settings = .shared) {
        self.queue = queue
        self.settings = settings
        super.init()
    }

    // MARK: - Lifecycle (call on `queue`)

    public func start() {
        guard central == nil else { return }
        // Guard against macOS TCC SIGABRT when running unbundled debug binary without Info.plist.
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else {
            Log.shared.warning("bluetooth: Info.plist sem NSBluetoothAlwaysUsageDescription (execute Lume Desk.app para ativar BLE)", category: "ble")
            onPermissionStatusChange?(.unknown)
            return
        }
        central = CBCentralManager(delegate: self, queue: queue)
    }

    public func stop() {
        cancelScan()
        cancelAuthRetry()
        if let central, let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        resetConnectionState(logReason: nil)
        peripheral = nil
        central = nil
    }

    /// Suspends BLE while USB is connected (or paused), releasing the single NimBLE slot.
    public func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            cancelScan()
            cancelAuthRetry()
            if let central, let peripheral {
                central.cancelPeripheralConnection(peripheral)
            }
            resetConnectionState(logReason: isReady ? "USB conectado" : nil)
            onStateChange?()
        } else {
            resumeConnectionIfPossible()
        }
    }

    /// Starts an interactive 60-second scan to find and pair with the Lume Desk gadget.
    public func startPairingScan() {
        onNotice?(nil)
        if central == nil {
            start()
        }
        guard let central else { return }
        if isSuspended {
            Log.shared.info("bluetooth: desconecte o cabo USB para parear por Bluetooth", category: "ble")
            onNotice?("Desconecte o cabo USB para parear")
            return
        }
        if central.state != .poweredOn {
            pendingUserScan = true
            return
        }
        beginScan(forceForgetCurrent: true)
    }

    /// Forgets the saved peripheral identifier and disconnects.
    public func forgetDevice() {
        settings.bleIdentifier = nil
        pendingUserScan = false
        cancelScan()
        cancelAuthRetry()
        if let central, let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        resetConnectionState(logReason: isReady ? "gadget esquecido" : nil)
        Log.shared.info("bluetooth: gadget esquecido", category: "ble")
        onNotice?(nil)
        onStateChange?()
    }

    /// Enqueues an already CRC-encoded line to write over BLE RX.
    public func write(_ encodedLine: Data) {
        guard isReady, !isSuspended else { return }
        writeQueue.enqueue(encodedLine)
        pumpWrite()
    }

    /// Clears stale queued cover chunks when resuming a cover transfer from a new offset.
    public func clearBulkQueue() {
        writeQueue.clearBulk()
    }

    // MARK: - Connection helpers

    private func resumeConnectionIfPossible() {
        guard !isSuspended, let central, central.state == .poweredOn else { return }

        if pendingUserScan {
            pendingUserScan = false
            beginScan(forceForgetCurrent: true)
            return
        }

        if let savedID = settings.bleIdentifier {
            let found = central.retrievePeripherals(withIdentifiers: [savedID])
            if let p = found.first {
                peripheral = p
                p.delegate = self
                central.connect(p, options: nil)
                return
            }
        }

        // No saved identifier yet: do an automatic discovery scan (60 s timeout).
        beginScan(forceForgetCurrent: false)
    }

    private func beginScan(forceForgetCurrent: Bool) {
        guard let central, central.state == .poweredOn, !isSuspended else { return }

        if forceForgetCurrent, let p = peripheral {
            central.cancelPeripheralConnection(p)
            peripheral = nil
            resetConnectionState(logReason: nil)
        }

        cancelScan()
        isScanning = true
        onNotice?(nil)
        Log.shared.info("bluetooth: procurando \(Self.deviceName)…", category: "ble")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        onStateChange?()

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isScanning else { return }
            self.cancelScan()
            Log.shared.warning("bluetooth: gadget não encontrado (60 s)", category: "ble")
            self.onNotice?("Gadget não encontrado (60 s)")
            self.onStateChange?()
        }
        scanTimeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + Self.scanTimeoutSeconds, execute: timeout)
    }

    private func cancelScan() {
        scanTimeoutWorkItem?.cancel()
        scanTimeoutWorkItem = nil
        if isScanning {
            isScanning = false
            central?.stopScan()
        }
    }

    private func cancelAuthRetry() {
        authRetryWorkItem?.cancel()
        authRetryWorkItem = nil
        authRetryStart = nil
    }

    private func resetConnectionState(logReason: String?) {
        if isReady, let logReason {
            Log.shared.info("bluetooth desconectado: \(logReason)", category: "ble")
        }
        isReady = false
        rxChar = nil
        txChar = nil
        isWriting = false
        cancelAuthRetry()
        writeQueue.clear()
        rxSplitter.reset()
    }

    private func pumpWrite() {
        guard isReady, !isSuspended, !isWriting,
              let peripheral, let rxChar else {
            return
        }
        let mtuChunk = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        maxWriteChunkSize = mtuChunk

        guard let chunk = writeQueue.peekNextChunk(maxChunkSize: mtuChunk) else {
            return
        }
        isWriting = true
        peripheral.writeValue(chunk, for: rxChar, type: .withResponse)
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if adapterOffWarned {
                Log.shared.info("bluetooth do Mac ligado de novo", category: "ble")
                adapterOffWarned = false
            }
            onPermissionStatusChange?(.ok)
            resumeConnectionIfPossible()

        case .poweredOff:
            if !adapterOffWarned {
                Log.shared.warning("bluetooth do Mac desligado", category: "ble")
                adapterOffWarned = true
            }
            cancelScan()
            resetConnectionState(logReason: "adaptador desligado")
            onStateChange?()

        case .unauthorized:
            Log.shared.warning("bluetooth: sem permissão", category: "ble")
            cancelScan()
            resetConnectionState(logReason: nil)
            onPermissionStatusChange?(.denied)
            onStateChange?()

        case .unsupported:
            Log.shared.warning("bluetooth: indisponível neste Mac", category: "ble")
            onPermissionStatusChange?(.error("indisponível"))
            onStateChange?()

        case .resetting, .unknown:
            resetConnectionState(logReason: nil)
            onStateChange?()

        @unknown default:
            break
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard !isSuspended else { return }

        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let advUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let matchesName = (localName == Self.deviceName) || (peripheral.name == Self.deviceName)
        let matchesService = advUUIDs.contains(Self.serviceUUID)

        guard matchesName || matchesService else { return }

        cancelScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        settings.bleIdentifier = peripheral.identifier
        Log.shared.info("bluetooth: encontrado \(peripheral.name ?? Self.deviceName) (\(peripheral.identifier.uuidString))", category: "ble")
        onNotice?(nil)
        onStateChange?()
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !isSuspended else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? "falha ao conectar"
        Log.shared.warning("bluetooth: falha ao conectar: \(reason)", category: "ble")
        resetConnectionState(logReason: nil)
        onStateChange?()
        if !isSuspended && settings.bleIdentifier == peripheral.identifier && central.state == .poweredOn {
            queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, !self.isSuspended, let c = self.central, c.state == .poweredOn,
                      self.peripheral?.identifier == peripheral.identifier else { return }
                c.connect(peripheral, options: nil)
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? "fora de alcance"
        resetConnectionState(logReason: reason)
        onStateChange?()

        if !isSuspended, settings.bleIdentifier == peripheral.identifier, central.state == .poweredOn {
            central.connect(peripheral, options: nil)
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            Log.shared.warning("bluetooth: erro descobrindo serviços: \(error.localizedDescription)", category: "ble")
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            Log.shared.warning("bluetooth: serviço NUS não encontrado", category: "ble")
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.rxUUID, Self.txUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            Log.shared.warning("bluetooth: erro descobrindo características: \(error.localizedDescription)", category: "ble")
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        for char in service.characteristics ?? [] {
            if char.uuid == Self.rxUUID {
                rxChar = char
            } else if char.uuid == Self.txUUID {
                txChar = char
            }
        }
        guard let txChar, rxChar != nil else {
            Log.shared.warning("bluetooth: características RX/TX ausentes", category: "ble")
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.setNotifyValue(true, for: txChar)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.txUUID else { return }
        if let error {
            Log.shared.warning("bluetooth: erro ativando notify em TX: \(error.localizedDescription)", category: "ble")
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        guard characteristic.isNotifying, !isSuspended else { return }

        maxWriteChunkSize = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        isReady = true
        Log.shared.info("bluetooth conectado (MTU \(maxWriteChunkSize + 3))", category: "ble")
        onNotice?(nil)
        onStateChange?()
        pumpWrite()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.txUUID, error == nil, let value = characteristic.value else {
            return
        }
        let lines = rxSplitter.feed(value)
        for line in lines where !line.isEmpty {
            onLine?(line)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.rxUUID else { return }
        isWriting = false

        if let error {
            let nsErr = error as NSError
            let isAuthError = (nsErr.domain == CBATTErrorDomain)
                && (nsErr.code == CBATTError.insufficientAuthentication.rawValue
                    || nsErr.code == CBATTError.insufficientEncryption.rawValue)

            if isAuthError {
                let now = Date()
                if authRetryStart == nil {
                    authRetryStart = now
                    Log.shared.info("bluetooth: aguardando pareamento com PIN…", category: "ble")
                }
                if let start = authRetryStart, now.timeIntervalSince(start) < Self.authRetryDeadlineSeconds {
                    cancelAuthRetryPreservingStart()
                    let work = DispatchWorkItem { [weak self] in
                        self?.pumpWrite()
                    }
                    authRetryWorkItem = work
                    queue.asyncAfter(deadline: .now() + Self.authRetryIntervalSeconds, execute: work)
                    return
                }
                Log.shared.warning("bluetooth: tempo esgotado aguardando pareamento (90 s)", category: "ble")
            } else {
                Log.shared.warning("bluetooth: erro na escrita RX: \(error.localizedDescription)", category: "ble")
            }

            cancelAuthRetry()
            central?.cancelPeripheralConnection(peripheral)
            return
        }

        cancelAuthRetry()
        writeQueue.popCurrentChunk()
        pumpWrite()
    }

    private func cancelAuthRetryPreservingStart() {
        authRetryWorkItem?.cancel()
        authRetryWorkItem = nil
    }
}
