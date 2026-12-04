import Darwin
import Foundation
import IOKit
import IOKit.serial

/// Manages the USB serial connection to the CH340 (1a86:7523) ESP32-4848S040 board.
/// All public methods must be called on `queue` (the controller's serial `linkQueue`).
public final class SerialLink {
    private static let ch340VendorID = 0x1a86
    private static let scanCooldownSeconds: TimeInterval = 2.0
    private static let writeTimeoutMs: Int32 = 2000

    // macOS Darwin <sys/ttycom.h> ioctl constants (not bridged directly as Swift constants from C macros)
    private static let ioctlTIOCEXCL: UInt = 0x2000_740d  // _IO('t', 13)
    private static let ioctlTIOCMBIS: UInt = 0x8004_746c  // _IOW('t', 108, int)
    private static let ioctlTIOCMBIC: UInt = 0x8004_746b  // _IOW('t', 107, int)

    private let queue: DispatchQueue
    private let settings: Settings

    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var splitter = LineSplitter()
    private var lastScanTime: Date = .distantPast
    private var isPaused: Bool = false

    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0

    public private(set) var currentPortPath: String?

    /// Invoked on `queue` whenever a complete line arrives (not intercepted by snapshot receiver).
    public var onLine: ((String) -> Void)?

    /// Optional raw byte interceptor (used by SnapshotReceiver). Returns bytes that should continue
    /// to the normal `LineSplitter`.
    public var rawDataInterceptor: ((Data) -> Data)?

    /// Invoked on `queue` whenever connection state changes (`portPath` non-nil = open, nil = closed).
    public var onStateChange: ((String?) -> Void)?

    /// Invoked on `queue` when a serial device appears on USB (hotplug).
    public var onDeviceAppeared: (() -> Void)?

    public var isOpen: Bool {
        fd >= 0
    }

    public init(queue: DispatchQueue, settings: Settings = .shared) {
        self.queue = queue
        self.settings = settings
    }

    deinit {
        stopMonitoring()
        closePort(reason: nil)
    }

    // MARK: - Hotplug monitoring (IOKit)

    public func startMonitoring() {
        guard notifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            return
        }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, queue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        if let matchAdded = IOServiceMatching(kIOSerialBSDServiceValue) {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOFirstMatchNotification,
                matchAdded,
                { refcon, iterator in
                    guard let refcon else { return }
                    let link = Unmanaged<SerialLink>.fromOpaque(refcon).takeUnretainedValue()
                    link.drainIterator(iterator)
                    link.lastScanTime = .distantPast
                    link.onDeviceAppeared?()
                },
                selfPtr,
                &addedIterator
            )
            if kr == KERN_SUCCESS {
                drainIterator(addedIterator)
            }
        }

        if let matchRemoved = IOServiceMatching(kIOSerialBSDServiceValue) {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                matchRemoved,
                { refcon, iterator in
                    guard let refcon else { return }
                    let link = Unmanaged<SerialLink>.fromOpaque(refcon).takeUnretainedValue()
                    link.drainIterator(iterator)
                    // If our open port disappeared from /dev, close cleanly right away.
                    if let path = link.currentPortPath, !FileManager.default.fileExists(atPath: path) {
                        link.closePort(reason: "cabo desconectado")
                    }
                },
                selfPtr,
                &removedIterator
            )
            if kr == KERN_SUCCESS {
                drainIterator(removedIterator)
            }
        }
    }

    public func stopMonitoring() {
        if addedIterator != 0 {
            IOObjectRelease(addedIterator)
            addedIterator = 0
        }
        if removedIterator != 0 {
            IOObjectRelease(removedIterator)
            removedIterator = 0
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
    }

    private func drainIterator(_ iterator: io_iterator_t) {
        while true {
            let obj = IOIteratorNext(iterator)
            if obj == 0 { break }
            IOObjectRelease(obj)
        }
    }

    // MARK: - Pause / Resume

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            closePort(reason: "pausado pelo usuário")
        } else {
            lastScanTime = .distantPast
            _ = openIfNeeded(forceScan: true)
        }
    }

    // MARK: - Open / Write / Close

    /// Attempts to open the serial port if not already open. Respects the 2 s scan cooldown unless `forceScan` is true.
    @discardableResult
    public func openIfNeeded(forceScan: Bool = false) -> Bool {
        if isPaused { return false }
        if isOpen { return true }

        let now = Date()
        if !forceScan && now.timeIntervalSince(lastScanTime) < Self.scanCooldownSeconds {
            return false
        }
        lastScanTime = now

        guard let portPath = discoverPort() else {
            return false
        }
        return openPort(at: portPath)
    }

    /// Writes encoded protocol bytes to the serial port. Opens the port if needed.
    /// Returns `true` if written via USB, or `false` if unavailable/failed (port is closed on error).
    @discardableResult
    public func write(_ data: Data) -> Bool {
        if isPaused { return false }
        if !isOpen {
            guard openIfNeeded() else { return false }
        }
        guard fd >= 0 else { return false }

        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return true }
            var written = 0
            let total = data.count

            while written < total {
                let n = Darwin.write(fd, base.advanced(by: written), total - written)
                if n > 0 {
                    written += n
                    continue
                }
                if n == -1 && errno == EINTR {
                    continue
                }
                if n == -1 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pr = Darwin.poll(&pfd, 1, Self.writeTimeoutMs)
                    if pr > 0 && (pfd.revents & Int16(POLLOUT)) != 0 {
                        continue
                    }
                    if pr == 0 {
                        closePort(reason: "timeout escrevendo na serial")
                    } else {
                        closePort(reason: String(cString: strerror(errno)))
                    }
                    return false
                }
                closePort(reason: String(cString: strerror(errno)))
                return false
            }
            return true
        }
    }

    /// Pulses RTS for 150 ms while keeping DTR cleared to cleanly reboot the ESP32-S3.
    public func resetBoard() {
        guard isOpen, fd >= 0 else { return }
        var clearBoth: Int32 = TIOCM_DTR | TIOCM_RTS
        var setRTS: Int32 = TIOCM_RTS
        var clearRTS: Int32 = TIOCM_RTS
        _ = ioctl(fd, Self.ioctlTIOCMBIC, &clearBoth)
        _ = ioctl(fd, Self.ioctlTIOCMBIS, &setRTS)
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.fd >= 0 else { return }
            _ = ioctl(self.fd, Self.ioctlTIOCMBIC, &clearRTS)
            Log.shared.info("gadget reiniciado via pulso RTS", category: "serial")
        }
    }

    public func closePort(reason: String?) {
        guard fd >= 0 || readSource != nil else { return }

        if let reason {
            Log.shared.info("serial perdida: \(reason)", category: "serial")
        }

        if let src = readSource {
            readSource = nil
            src.cancel()
        }
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        currentPortPath = nil
        splitter.reset()
        onStateChange?(nil)
    }

    private func openPort(at path: String) -> Bool {
        // Never open /dev/tty.* (blocks waiting for DCD).
        guard !path.hasPrefix("/dev/tty.") else {
            Log.shared.warning("ignorando porta /dev/tty.*: \(path)", category: "serial")
            return false
        }

        let newFD = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard newFD >= 0 else {
            return false
        }

        var tio = termios()
        guard tcgetattr(newFD, &tio) == 0 else {
            Darwin.close(newFD)
            return false
        }

        tio.c_iflag = 0
        tio.c_oflag = 0
        tio.c_lflag = 0
        tio.c_cflag = tcflag_t(CS8 | CREAD | CLOCAL)
        cfsetispeed(&tio, speed_t(B115200))
        cfsetospeed(&tio, speed_t(B115200))

        guard tcsetattr(newFD, TCSANOW, &tio) == 0 else {
            Darwin.close(newFD)
            return false
        }

        _ = ioctl(newFD, Self.ioctlTIOCEXCL)

        // Release both DTR and RTS into a known idle state (never assert DTR alone).
        var modemBits: Int32 = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(newFD, Self.ioctlTIOCMBIC, &modemBits)

        self.fd = newFD
        self.currentPortPath = path
        self.splitter.reset()

        let source = DispatchSource.makeReadSource(fileDescriptor: newFD, queue: queue)
        source.setEventHandler { [weak self] in
            self?.handleReadable(expectedFD: newFD)
        }
        source.resume()
        self.readSource = source

        Log.shared.info("serial aberta: \(path)", category: "serial")
        onStateChange?(path)
        return true
    }

    private func handleReadable(expectedFD: Int32) {
        guard fd == expectedFD, fd >= 0 else { return }

        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                var chunk = Data(bytes: buffer, count: n)
                if let interceptor = rawDataInterceptor {
                    chunk = interceptor(chunk)
                }
                if !chunk.isEmpty {
                    let lines = splitter.feed(chunk)
                    for line in lines where !line.isEmpty {
                        onLine?(line)
                    }
                }
            } else if n == 0 {
                closePort(reason: "EOF")
                return
            } else {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                if err == EINTR {
                    continue
                }
                closePort(reason: String(cString: strerror(err)))
                return
            }
        }
    }

    // MARK: - Port discovery

    public func discoverPort() -> String? {
        if let override = settings.serialPort {
            return FileManager.default.fileExists(atPath: override) ? override : nil
        }

        if let iokitPort = findCH340ViaIOKit() {
            return iokitPort
        }

        return findCH340FallbackInDev()
    }

    private func findCH340ViaIOKit() -> String? {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) else {
            return nil
        }
        let dict = matching as NSMutableDictionary
        dict[kIOSerialBSDTypeKey] = kIOSerialBSDAllTypes

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            let vendorObj = IORegistryEntrySearchCFProperty(
                service,
                kIOServicePlane,
                "idVendor" as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            )
            guard let vendorNum = vendorObj as? NSNumber,
                  vendorNum.intValue == Self.ch340VendorID else {
                continue
            }

            if let callout = IORegistryEntryCreateCFProperty(
                service,
                kIOCalloutDeviceKey as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String {
                return callout
            }
        }
        return nil
    }

    private func findCH340FallbackInDev() -> String? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else {
            return nil
        }
        let matches = entries
            .filter { $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.wchusbserial") }
            .sorted()
        guard let first = matches.first else { return nil }
        return "/dev/\(first)"
    }
}
