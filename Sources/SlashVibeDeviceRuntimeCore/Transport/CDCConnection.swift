import Darwin
import CryptoKit
import Foundation
import OSLog
import SlashVibeDeviceProtocols

public protocol CDCConnection: AnyObject, Sendable {
    var bytes: AsyncStream<Data> { get }
    var ownershipPath: String? { get }
    var physicalUSBRegistryID: UInt64? { get }

    func open() async throws
    func close() async
    func write(_ data: Data) async throws
}

public protocol CDCWriteTelemetry: AnyObject {
    func takeLastWriteMetrics() -> CDCWriteMetrics?
}

public extension CDCConnection {
    var ownershipPath: String? { nil }
    var physicalUSBRegistryID: UInt64? { nil }
}

protocol CDCConnectionOwnershipTransfer: CDCConnection {
    func detachOwnershipLease() -> POSIXCDCPortOwnershipLease?
    func installBorrowedOwnershipLease(_ lease: POSIXCDCPortOwnershipLease) throws
    func assumeOwnership(of lease: POSIXCDCPortOwnershipLease) throws
}

/// A serial port candidate: the serial node path and the identity of its owning USB device; the identity is nil when the USB side cannot be found.
public struct CDCPortCandidate: Sendable, Equatable {
    public let path: String
    public let vendorID: UInt16?
    public let productID: UInt16?
    public let productName: String?
    public let physicalUSBRegistryID: UInt64?

    public init(path: String, vendorID: UInt16? = nil, productID: UInt16? = nil,
                productName: String? = nil, physicalUSBRegistryID: UInt64? = nil) {
        self.path = path
        self.vendorID = vendorID
        self.productID = productID
        self.productName = productName
        self.physicalUSBRegistryID = physicalUSBRegistryID
    }
}

public enum CDCPortDiscovery {
    /// Firmware USB identity: the normal app and the standalone Recovery share VID/PID and are distinguished by the product string.
    /// Layout source: firmware repo `components/bsp/src/usb_device/descriptors.c`.
    static let slashVibeVendorID: UInt16 = IOKitPluginDisplayBulkConnection.vendorID
    static let slashVibeScreenProductID: UInt16 = IOKitPluginDisplayBulkConnection.productID
    static let dashboardProductName = "SlashVibe V1"

    public static func discoverCandidatePaths() -> [String] {
        filterCandidatePaths(
            serialCandidates: IOKitSerialPortEnumerator.candidates(),
            legacyGlobPaths: glob("/dev/cu.usbmodem*") + glob("/dev/cu.*SLASHVIBE*")
        )
    }

    /// Primary candidates are collected by the VID/PID traced through IOKit; the name-match fallback only adds paths not yet seen, and the same physical board
    /// does not produce duplicate candidates (the factory MAC serial appears in the serial path name of old firmware; the current firmware's path name is the plain MAC).
    static func filterCandidatePaths(
        serialCandidates: [CDCPortCandidate],
        legacyGlobPaths: [String]
    ) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        let matched = serialCandidates.filter {
            $0.vendorID == slashVibeVendorID && $0.productID == slashVibeScreenProductID
        }
        for path in prioritize(matched).map(\.path) where seen.insert(path).inserted {
            ordered.append(path)
        }
        for path in legacyCandidatePaths(legacyGlobPaths) where seen.insert(path).inserted {
            ordered.append(path)
        }
        return ordered
    }

    /// Normal app first, Recovery after; within a group, sorted lexicographically by path for determinism.
    static func prioritize(_ candidates: [CDCPortCandidate]) -> [CDCPortCandidate] {
        candidates.sorted {
            let lhsPriority = $0.productName == dashboardProductName ? 0 : 1
            let rhsPriority = $1.productName == dashboardProductName ? 0 : 1
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return $0.path < $1.path
        }
    }

    /// A serial path name containing the product string is the only clue of old firmware (the current firmware's path name is the plain MAC serial number).
    static func legacyCandidatePaths(_ paths: [String]) -> [String] {
        Set(paths).filter { path in
            URL(fileURLWithPath: path).lastPathComponent.lowercased().contains("slashvibe")
        }.sorted()
    }

    static func glob(_ pattern: String) -> [String] {
        var result = glob_t()
        defer { globfree(&result) }
        guard Darwin.glob(pattern, 0, nil, &result) == 0,
              let glPathv = result.gl_pathv else {
            return []
        }
        return (0..<Int(result.gl_pathc)).compactMap { index in
            glPathv[index].map { String(cString: $0) }
        }
    }
}

struct POSIXCDCSystemCalls: @unchecked Sendable {
    typealias OpenResult = (descriptor: Int32, errorCode: Int32?)

    let open: @Sendable (String) -> OpenResult
    let setExclusive: @Sendable (Int32) -> Int32?
    let configureRawMode: @Sendable (Int32) -> Int32?
    let setDTRAndRTS: @Sendable (Int32) -> Int32?
    let flushInput: @Sendable (Int32) -> Void
    let close: @Sendable (Int32) -> Void
    var write: @Sendable (Int32, UnsafeRawBufferPointer) -> (count: Int, errorCode: Int32) = { descriptor, buffer in
        let count = Darwin.write(descriptor, buffer.baseAddress, buffer.count)
        return (count, count < 0 ? errno : 0)
    }
    var read: @Sendable (Int32, UnsafeMutableRawBufferPointer) -> (count: Int, errorCode: Int32) = { descriptor, buffer in
        let count = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        return (count, count < 0 ? errno : 0)
    }

    static let live = POSIXCDCSystemCalls(
        open: { path in
            let descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
            return descriptor >= 0 ? (descriptor, nil) : (descriptor, errno)
        },
        setExclusive: { descriptor in
            guard Darwin.ioctl(descriptor, TIOCEXCL) == 0 else { return errno }
            return nil
        },
        configureRawMode: { descriptor in
            var options = termios()
            guard tcgetattr(descriptor, &options) == 0 else { return errno }
            cfmakeraw(&options)
            cfsetspeed(&options, speed_t(B115200))
            options.c_cflag |= tcflag_t(CLOCAL | CREAD)
            guard tcsetattr(descriptor, TCSANOW, &options) == 0 else { return errno }
            return nil
        },
        setDTRAndRTS: { descriptor in
            var modemBits = Int32(TIOCM_DTR | TIOCM_RTS)
            guard Darwin.ioctl(descriptor, TIOCMBIS, &modemBits) == 0 else { return errno }
            return nil
        },
        flushInput: { descriptor in
            _ = tcflush(descriptor, TCIFLUSH)
        },
        close: { descriptor in
            Darwin.close(descriptor)
        }
    )
}

public final class POSIXCDCConnection: CDCConnection, CDCWriteTelemetry, CDCCallbackWriter, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "screenTransport")
    public let bytes: AsyncStream<Data>
    public var ownershipPath: String? { path }
    public var physicalUSBRegistryID: UInt64? {
        lock.withLock { fileDescriptor >= 0 ? openedUSBRegistryID : nil }
    }

    private let path: String
    private let systemCalls: POSIXCDCSystemCalls
    private let resolveUSBRegistryID: @Sendable (String) -> UInt64?
    private let startsReadLoop: Bool
    private let ownershipLeaseDirectory: URL
    private let byteContinuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var fileDescriptor: Int32 = -1
    private var openedUSBRegistryID: UInt64?
    private var ownershipLease: POSIXCDCPortOwnershipLease?
    private var releasesOwnershipLease = true
    private let writeTimeout: Duration
    private var connectionGeneration: UInt64 = 0
    private var terminalError: POSIXCDCConnectionError?
    private var lastWriteMetrics: CDCWriteMetrics?

    // Dedicated serial I/O lanes: one serial queue each for read and write; byte I/O does not go through the cooperative pool.
    private let readQueue = DispatchQueue(label: "com.slashvibe.screen.link.read", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "com.slashvibe.screen.link.write", qos: .userInitiated)
    private var readSource: DispatchSourceRead?
    private var readPollTimer: DispatchSourceTimer?
    private var pendingWriteJobs: [CDCPendingWrite] = []
    private var activeWriteJob: CDCPendingWrite?

    public convenience init(path: String) {
        self.init(
            path: path,
            systemCalls: .live,
            startsReadLoop: true,
            ownershipLeaseDirectory: FileManager.default.temporaryDirectory,
            resolveUSBRegistryID: IOKitSerialPortEnumerator.physicalUSBRegistryID(forPath:)
        )
    }

    init(
        path: String,
        systemCalls: POSIXCDCSystemCalls,
        startsReadLoop: Bool,
        ownershipLeaseDirectory: URL = FileManager.default.temporaryDirectory,
        writeTimeout: Duration = .seconds(5),
        byteBufferCapacity: Int = 256,
        resolveUSBRegistryID: @escaping @Sendable (String) -> UInt64? = { _ in nil }
    ) {
        self.path = path
        self.systemCalls = systemCalls
        self.resolveUSBRegistryID = resolveUSBRegistryID
        self.startsReadLoop = startsReadLoop
        self.ownershipLeaseDirectory = ownershipLeaseDirectory
        precondition(byteBufferCapacity > 0)
        self.writeTimeout = writeTimeout
        var continuation: AsyncStream<Data>.Continuation?
        self.bytes = AsyncStream(bufferingPolicy: .bufferingOldest(byteBufferCapacity)) { captured in
            continuation = captured
        }
        self.byteContinuation = continuation!
        self.byteContinuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { await self?.close() }
        }
    }

    public func open() async throws {
        let preparedLease = try prepareOwnershipLease()
        let ownershipLease = preparedLease.lease
        let openingUSBRegistryID = resolveUSBRegistryID(path)
        let opened = systemCalls.open(path)
        let descriptor = opened.descriptor
        guard descriptor >= 0 else {
            discardOwnershipLeaseAfterFailedOpen(preparedLease)
            throw POSIXCDCConnectionError.openFailed(path)
        }

        if let errorCode = systemCalls.setExclusive(descriptor) {
            systemCalls.close(descriptor)
            discardOwnershipLeaseAfterFailedOpen(preparedLease)
            throw POSIXCDCConnectionError.exclusiveAccessFailed(path, errorCode)
        }

        if let errorCode = systemCalls.configureRawMode(descriptor) {
            systemCalls.close(descriptor)
            discardOwnershipLeaseAfterFailedOpen(preparedLease)
            throw POSIXCDCConnectionError.configureFailed(errorCode)
        }
        if let errorCode = systemCalls.setDTRAndRTS(descriptor) {
            systemCalls.close(descriptor)
            discardOwnershipLeaseAfterFailedOpen(preparedLease)
            throw POSIXCDCConnectionError.configureFailed(errorCode)
        }
        systemCalls.flushInput(descriptor)
        // If the serial port re-enumerates during open, the USB node cannot be matched to the file descriptor.
        let confirmedUSBRegistryID = openingUSBRegistryID == resolveUSBRegistryID(path) ? openingUSBRegistryID : nil
        lock.withLock {
            connectionGeneration &+= 1
            fileDescriptor = descriptor
            openedUSBRegistryID = confirmedUSBRegistryID
            self.ownershipLease = ownershipLease
            releasesOwnershipLease = preparedLease.releasesOnClose
        }
        if startsReadLoop {
            startReadLoop(descriptor)
        }
    }

    public func close() async {
        // Close only settles state: after fd is cleared the write loop sees notOpen on its next round, so there is no need to wait for it.
        lock.withLock { closeLocked(cause: .explicitClose) }
    }

    private func closeLocked(cause: CDCConnectionCloseCause) {
        let wasOpen = fileDescriptor >= 0
        let generation = connectionGeneration
        let detail = terminalError.map { String(describing: $0) } ?? ""
        readSource?.cancel()
        readSource = nil
        readPollTimer?.cancel()
        readPollTimer = nil
        byteContinuation.finish()
        if fileDescriptor >= 0 {
            systemCalls.close(fileDescriptor)
            fileDescriptor = -1
        }
        if releasesOwnershipLease {
            ownershipLease?.release()
        } else {
            ownershipLease?.endBorrowing()
        }
        ownershipLease = nil
        releasesOwnershipLease = true
        if wasOpen {
            Self.logger.notice(
                "link.close gen=\(generation) cause=\(cause.rawValue, privacy: .public) detail=\(detail, privacy: .public)"
            )
        }
    }

    public func takeLastWriteMetrics() -> CDCWriteMetrics? {
        lock.withLock {
            defer { lastWriteMetrics = nil }
            return lastWriteMetrics
        }
    }

    public func write(_ data: Data) async throws {
        let cancellation = CDCWriteCancellation()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let physical = enqueueWrite(data, validation: { true }) { continuation.resume(with: $0) }
                cancellation.install { physical.cancel() }
            }
        } onCancel: { cancellation.cancel() }
    }

    @discardableResult
    func enqueueWrite(
        _ data: Data,
        validation: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) -> CDCWriteCancellation {
        let cancellation = CDCWriteCancellation()
        let job = CDCPendingWrite(
            data: data, generation: lock.withLock { connectionGeneration },
            startedAt: DispatchTime.now().uptimeNanoseconds, validation: validation
        )
        job.completion = completion
        cancellation.install { [weak self, weak job] in
            guard let self, let job else { return }
            job.cancel()
            self.writeQueue.async {
                if self.activeWriteJob === job { self.performWriteJob(job) }
            }
        }
        writeQueue.async { [self] in
            guard pendingWriteJobs.count + (activeWriteJob == nil ? 0 : 1) < 64 else {
                completion(.failure(CDCWriterError.waiterCapacityExceeded)); return
            }
            pendingWriteJobs.append(job)
            drainWriteJobs()
        }
        return cancellation
    }

    private func drainWriteJobs() {
        guard activeWriteJob == nil, !pendingWriteJobs.isEmpty else { return }
        let job = pendingWriteJobs.removeFirst()
        activeWriteJob = job
        job.deadline = ContinuousClock.now.advanced(by: writeTimeout)
        performWriteJob(job)
    }

    private func performWriteJob(_ job: CDCPendingWrite) {
        guard activeWriteJob === job else { return }
        while true {
            let servicedAt = DispatchTime.now().uptimeNanoseconds
            if let previous = job.lastAttemptAt, servicedAt > previous {
                let gap = servicedAt - previous
                if gap > 2_000_000_000 {
                    if !job.schedulingGraceUsed {
                        job.deadline = ContinuousClock.now.advanced(by: writeTimeout)
                        job.schedulingGraceUsed = true
                        let gapMilliseconds = gap / 1_000_000
                        Self.logger.notice("HostLink write scheduling gap_ms=\(gapMilliseconds)")
                    }
                } else {
                    job.servicedNanoseconds &+= gap
                }
            }
            job.lastAttemptAt = servicedAt
            if job.isCancelled {
                finishWriteJob(job, result: .failure(CancellationError()), close: job.offset > 0)
                return
            }
            if job.offset == 0, !job.validation() {
                finishWriteJob(job, result: .failure(CDCTransportError.staleWrite), close: false)
                return
            }
            let step: Result<(count: Int, errorCode: Int32), POSIXCDCConnectionError> = lock.withLock {
                if let terminalError { return .failure(terminalError) }
                guard fileDescriptor >= 0, connectionGeneration == job.generation else { return .failure(.notOpen) }
                guard job.servicedNanoseconds < 10_000_000_000,
                      let deadline = job.deadline, ContinuousClock.now < deadline else {
                    return .success((-1, ETIMEDOUT))
                }
                if job.offset == job.data.count { return .success((0, 0)) }
                let began = DispatchTime.now().uptimeNanoseconds
                let result = job.data.withUnsafeBytes { buffer in
                    systemCalls.write(fileDescriptor, UnsafeRawBufferPointer(rebasing: buffer[job.offset...]))
                }
                job.syscallNanoseconds &+= DispatchTime.now().uptimeNanoseconds - began
                return .success(result)
            }
            let outcome: (count: Int, errorCode: Int32)
            switch step {
            case .failure(let error):
                finishWriteJob(job, result: .failure(error), close: false); return
            case .success(let value): outcome = value
            }
            if job.offset == job.data.count {
                finishWriteJob(job, result: .success(()), close: false); return
            }
            if outcome.count > 0 {
                job.offset += outcome.count
                job.deadline = ContinuousClock.now.advanced(by: writeTimeout)
                if job.offset >= job.data.count {
                    finishWriteJob(job, result: .success(()), close: false); return
                }
                continue
            }
            if outcome.count < 0 && (outcome.errorCode == EAGAIN || outcome.errorCode == EINTR) {
                job.eagainCount += 1
                let retryStarted = DispatchTime.now().uptimeNanoseconds
                writeQueue.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self, weak job] in
                    guard let self, let job, self.activeWriteJob === job else { return }
                    job.sleepNanoseconds &+= DispatchTime.now().uptimeNanoseconds - retryStarted
                    self.performWriteJob(job)
                }
                return
            }
            if outcome.errorCode == ETIMEDOUT {
                finishWriteJob(job, result: .failure(POSIXCDCConnectionError.writeTimedOut), close: true)
                return
            }
            finishWriteJob(job, result: .failure(POSIXCDCConnectionError.writeFailed(
                outcome.count == 0 ? EIO : outcome.errorCode)), close: true)
            return
        }
    }

    private func finishWriteJob(
        _ job: CDCPendingWrite,
        result: Result<Void, Error>,
        close: Bool
    ) {
        let finishedAt = DispatchTime.now().uptimeNanoseconds
        recordWriteMetrics(job, finishedAt: finishedAt)
        activeWriteJob = nil
        if close {
            let cause: CDCConnectionCloseCause = job.isCancelled ? .cancelled : .writeError
            lock.withLock { closeLocked(cause: cause) }
        }
        job.completion(result)
        if close {
            failPendingWriteJobs(result)
        } else {
            drainWriteJobs()
        }
    }

    private func failPendingWriteJobs(_ result: Result<Void, Error>) {
        let pending = pendingWriteJobs
        pendingWriteJobs.removeAll()
        for job in pending {
            job.completion(result)
        }
    }

    private func recordWriteMetrics(_ job: CDCPendingWrite, finishedAt: UInt64) {
        lock.withLock {
            lastWriteMetrics = CDCWriteMetrics(
                startedAtNanoseconds: job.startedAt,
                finishedAtNanoseconds: finishedAt,
                syscallNanoseconds: job.syscallNanoseconds,
                sleepNanoseconds: job.sleepNanoseconds,
                eagainCount: job.eagainCount,
                byteCount: job.offset
            )
        }
    }

    private func startReadLoop(_ descriptor: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: readQueue)
        source.setEventHandler { [weak self] in
            self?.drainReads(descriptor)
        }
        source.resume()
        // Fallback polling: neither a tty's EOF nor a test double's fake fd is guaranteed to trigger the read source.
        // Polling likewise runs on the read queue and does not occupy the cooperative pool; normal data is still woken immediately by the source.
        let pollTimer = DispatchSource.makeTimerSource(queue: readQueue)
        pollTimer.schedule(
            deadline: .now() + .milliseconds(50),
            repeating: .milliseconds(50),
            leeway: .milliseconds(10)
        )
        pollTimer.setEventHandler { [weak self] in
            self?.drainReads(descriptor)
        }
        pollTimer.resume()
        lock.withLock {
            readSource = source
            readPollTimer = pollTimer
        }
    }
    private func drainReads(_ descriptor: Int32) {
        for _ in 0..<16 {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let result: (count: Int, errorCode: Int32)? = lock.withLock {
                guard fileDescriptor == descriptor else { return nil }
                return buffer.withUnsafeMutableBytes { systemCalls.read(descriptor, $0) }
            }
            guard let result else { return }
            if result.count > 0 {
                switch byteContinuation.yield(Data(buffer.prefix(result.count))) {
                case .enqueued:
                    continue
                case .dropped:
                    lock.withLock {
                        terminalError = .receiveBufferOverflow
                        closeLocked(cause: .receiveBufferOverflow)
                    }
                    return
                case .terminated:
                    return
                @unknown default:
                    return
                }
            }
            if result.count < 0 && (result.errorCode == EAGAIN || result.errorCode == EINTR) {
                return
            }
            lock.withLock {
                closeLocked(cause: result.count == 0 ? .endOfStream : .readError)
            }
            return
        }
    }

    deinit {
        lock.withLock { closeLocked(cause: .deinitialized) }
    }

    private func prepareOwnershipLease() throws -> (
        lease: POSIXCDCPortOwnershipLease,
        acquiredForOpen: Bool,
        releasesOnClose: Bool
    ) {
        if let prepared = lock.withLock({ () -> (POSIXCDCPortOwnershipLease, Bool)? in
            guard let ownershipLease else { return nil }
            return (ownershipLease, releasesOwnershipLease)
        }) {
            guard prepared.0.matches(portPath: path) else {
                throw POSIXCDCConnectionError.advisoryLockFailed(path, EINVAL)
            }
            return (prepared.0, false, prepared.1)
        }
        let lease = try POSIXCDCPortOwnershipLease.acquire(
            portPath: path,
            lockDirectory: ownershipLeaseDirectory
        )
        return (lease, true, true)
    }

    private func discardOwnershipLeaseAfterFailedOpen(
        _ prepared: (
            lease: POSIXCDCPortOwnershipLease,
            acquiredForOpen: Bool,
            releasesOnClose: Bool
        )
    ) {
        if prepared.acquiredForOpen {
            prepared.lease.release()
            return
        }
        let discardedBorrow = lock.withLock { () -> Bool in
            guard ownershipLease === prepared.lease else { return false }
            ownershipLease = nil
            releasesOwnershipLease = true
            return !prepared.releasesOnClose
        }
        if discardedBorrow { prepared.lease.endBorrowing() }
    }
}

extension POSIXCDCConnection: CDCConnectionOwnershipTransfer {
    func detachOwnershipLease() -> POSIXCDCPortOwnershipLease? {
        lock.withLock {
            let lease = ownershipLease
            ownershipLease = nil
            releasesOwnershipLease = true
            return lease
        }
    }

    func installBorrowedOwnershipLease(_ lease: POSIXCDCPortOwnershipLease) throws {
        guard lease.matches(portPath: path) else {
            throw POSIXCDCConnectionError.advisoryLockFailed(path, EINVAL)
        }
        if lock.withLock({ ownershipLease === lease }) { return }
        try lease.beginBorrowing()
        do {
            try lock.withLock {
                guard ownershipLease == nil else {
                    throw POSIXCDCConnectionError.advisoryLockFailed(path, EBUSY)
                }
                ownershipLease = lease
                releasesOwnershipLease = false
            }
        } catch {
            lease.endBorrowing()
            throw error
        }
    }

    func assumeOwnership(of lease: POSIXCDCPortOwnershipLease) throws {
        guard lease.matches(portPath: path) else {
            throw POSIXCDCConnectionError.advisoryLockFailed(path, EINVAL)
        }
        let endedBorrow = try lock.withLock { () -> Bool in
            guard ownershipLease == nil || ownershipLease === lease else {
                throw POSIXCDCConnectionError.advisoryLockFailed(path, EBUSY)
            }
            let endedBorrow = ownershipLease === lease && !releasesOwnershipLease
            ownershipLease = lease
            releasesOwnershipLease = true
            return endedBorrow
        }
        if endedBorrow { lease.endBorrowing() }
    }
}

final class POSIXCDCPortOwnershipLease: @unchecked Sendable {
    private static let activeLeases = POSIXCDCPortOwnershipRegistry()

    let portPath: String
    let lockFileURL: URL

    private let lock = NSLock()
    private var descriptor: Int32
    private var borrowerCount = 0
    private var releasePending = false

    private init(portPath: String, lockFileURL: URL, descriptor: Int32) {
        self.portPath = portPath
        self.lockFileURL = lockFileURL
        self.descriptor = descriptor
    }

    static func acquire(
        portPath: String,
        lockDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> POSIXCDCPortOwnershipLease {
        let canonicalPath = URL(fileURLWithPath: portPath).resolvingSymlinksInPath().path
        let lockFileURL = lockDirectory
            .appendingPathComponent(lockFileName(forCanonicalPath: canonicalPath))
        let lockPath = lockFileURL.path

        let reserved = activeLeases.reserve(lockPath)
        guard reserved else {
            throw POSIXCDCConnectionError.advisoryLockFailed(canonicalPath, EBUSY)
        }

        do {
            try FileManager.default.createDirectory(
                at: lockDirectory,
                withIntermediateDirectories: true
            )
            let descriptor = Darwin.open(
                lockPath,
                O_RDWR | O_CREAT | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
            guard descriptor >= 0 else {
                throw POSIXCDCConnectionError.advisoryLockFailed(canonicalPath, errno)
            }
            do {
                guard Darwin.fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
                    throw POSIXCDCConnectionError.advisoryLockFailed(canonicalPath, errno)
                }
                var exclusiveLock = flock()
                exclusiveLock.l_type = Int16(F_WRLCK)
                exclusiveLock.l_whence = Int16(SEEK_SET)
                guard Darwin.fcntl(descriptor, F_SETLK, &exclusiveLock) == 0 else {
                    throw POSIXCDCConnectionError.advisoryLockFailed(canonicalPath, errno)
                }
                writeOwnerMetadata(
                    descriptor: descriptor,
                    portPath: canonicalPath
                )
                return POSIXCDCPortOwnershipLease(
                    portPath: canonicalPath,
                    lockFileURL: lockFileURL,
                    descriptor: descriptor
                )
            } catch {
                Darwin.close(descriptor)
                throw error
            }
        } catch {
            activeLeases.release(lockPath)
            throw error
        }
    }

    func release() {
        let descriptor = lock.withLock { () -> Int32 in
            releasePending = true
            return takeDescriptorIfReleasableLocked()
        }
        releaseDescriptor(descriptor)
    }

    func beginBorrowing() throws {
        try lock.withLock {
            guard descriptor >= 0, !releasePending else {
                throw POSIXCDCConnectionError.advisoryLockFailed(portPath, EBUSY)
            }
            borrowerCount += 1
        }
    }

    func endBorrowing() {
        let descriptor = lock.withLock { () -> Int32 in
            precondition(borrowerCount > 0, "CDC ownership lease borrower underflow.")
            borrowerCount -= 1
            return takeDescriptorIfReleasableLocked()
        }
        releaseDescriptor(descriptor)
    }

    private func takeDescriptorIfReleasableLocked() -> Int32 {
        guard releasePending, borrowerCount == 0 else { return -1 }
        let current = descriptor
        descriptor = -1
        return current
    }

    private func releaseDescriptor(_ descriptor: Int32) {
        guard descriptor >= 0 else { return }
        _ = Darwin.ftruncate(descriptor, 0)
        _ = Darwin.fsync(descriptor)
        var unlocked = flock()
        unlocked.l_type = Int16(F_UNLCK)
        unlocked.l_whence = Int16(SEEK_SET)
        _ = Darwin.fcntl(descriptor, F_SETLK, &unlocked)
        Darwin.close(descriptor)
        Self.activeLeases.release(lockFileURL.path)
    }

    deinit {
        release()
    }

    static func lockFileName(forCanonicalPath canonicalPath: String) -> String {
        let readableName = URL(fileURLWithPath: canonicalPath).lastPathComponent.prefix(80)
        let digest = SHA256.hash(data: Data(canonicalPath.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "slashvibe-screen-cdc-\(readableName)-\(digest).lock"
    }

    func matches(portPath: String) -> Bool {
        self.portPath == URL(fileURLWithPath: portPath).resolvingSymlinksInPath().path
    }

    private static func writeOwnerMetadata(descriptor: Int32, portPath: String) {
        let metadata: [String: Any] = [
            "pid": Int(getpid()),
            "user": NSUserName(),
            "port": portPath,
            "owner": "mac-host",
            "acquired_at": ISO8601DateFormatter().string(from: Date()),
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: metadata) else { return }
        data.append(0x0A)
        _ = Darwin.ftruncate(descriptor, 0)
        _ = data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return 0 }
            return Darwin.write(descriptor, baseAddress, buffer.count)
        }
        _ = Darwin.fsync(descriptor)
    }
}

private final class POSIXCDCPortOwnershipRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []

    func reserve(_ path: String) -> Bool {
        lock.withLock { paths.insert(path).inserted }
    }

    func release(_ path: String) {
        _ = lock.withLock { paths.remove(path) }
    }
}

/// The cancel flag is protected by its own lock; other mutable state is read and written only on the write queue.
private final class CDCPendingWrite: @unchecked Sendable {
    let data: Data
    let generation: UInt64
    var deadline: ContinuousClock.Instant?
    var lastAttemptAt: UInt64?
    var schedulingGraceUsed = false
    var servicedNanoseconds: UInt64 = 0
    let startedAt: UInt64
    let validation: @Sendable () -> Bool
    /// Called only on the write queue; the caller must finish the assignment before dispatching the job onto the write queue.
    var completion: @Sendable (Result<Void, Error>) -> Void = { _ in }
    var offset = 0
    var syscallNanoseconds: UInt64 = 0
    var sleepNanoseconds: UInt64 = 0
    var eagainCount = 0

    private let cancelLock = NSLock()
    private var cancelFlag = false

    /// The cancellation flag is read and written across threads: onCancel sets it on the caller's thread, and the write loop reads it on the write queue.
    var isCancelled: Bool { cancelLock.withLock { cancelFlag } }

    func cancel() { cancelLock.withLock { cancelFlag = true } }

    init(
        data: Data,
        generation: UInt64,
        startedAt: UInt64,
        validation: @escaping @Sendable () -> Bool
    ) {
        self.data = data
        self.generation = generation
        self.startedAt = startedAt
        self.validation = validation
    }
}

public enum POSIXCDCConnectionError: Error, Equatable, Sendable {
    case openFailed(String)
    case advisoryLockFailed(String, Int32)
    case exclusiveAccessFailed(String, Int32)
    case configureFailed(Int32)
    case notOpen
    case writeFailed(Int32)
    case writeTimedOut
    case receiveBufferOverflow
    case unhandledMixedAudio
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
