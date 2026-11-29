import Foundation
import Testing
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct IOKitPluginDisplayBulkConnectionTests {
    final class FakePipe: IOKitPluginDisplayBulkPipe, @unchecked Sendable {
        private let lock = NSLock()
        private var pipeClosed = false
        private(set) var writes: [Data] = []
        private(set) var writeAfterCloseCount = 0

        func write(_ data: Data) throws {
            lock.lock()
            defer { lock.unlock() }
            if pipeClosed {
                writeAfterCloseCount += 1
                return
            }
            writes.append(data)
        }

        func close() {
            lock.lock()
            pipeClosed = true
            lock.unlock()
        }

        func recordedWrites() -> [Data] {
            lock.lock()
            defer { lock.unlock() }
            return writes
        }
    }

    @Test
    func writeBeforeOpenAndAfterCloseThrows() async throws {
        let pipe = FakePipe()
        let connection = IOKitPluginDisplayBulkConnection(
            systemCalls: IOKitPluginDisplayBulkSystemCalls { _, _, _ in .success(pipe) })

        await #expect(throws: PluginDisplayBulkError.notOpen) {
            try await connection.write(Data([1]))
        }

        try await connection.open()
        await connection.close()
        await #expect(throws: PluginDisplayBulkError.closed) {
            try await connection.write(Data([1]))
        }
        await #expect(throws: PluginDisplayBulkError.closed) {
            try await connection.open()
        }
    }

    @Test
    func openIsIdempotentWritesUntilClosedAndPropagatesSeamError() async throws {
        final class CallCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func increment() {
                lock.lock()
                count += 1
                lock.unlock()
            }
            var value: Int {
                lock.lock()
                defer { lock.unlock() }
                return count
            }
        }

        let pipe = FakePipe()
        let openCalls = CallCounter()
        let connection = IOKitPluginDisplayBulkConnection(
            systemCalls: IOKitPluginDisplayBulkSystemCalls { _, _, _ in
                openCalls.increment()
                return .success(pipe)
            })
        try await connection.open()
        try await connection.open()
        #expect(openCalls.value == 1)

        let unavailable = IOKitPluginDisplayBulkConnection(
            systemCalls: IOKitPluginDisplayBulkSystemCalls { _, _, _ in
                .failure(.deviceNotFound)
            })
        await #expect(throws: PluginDisplayBulkError.deviceNotFound) {
            try await unavailable.open()
        }
        // After an open failure the connection stays in the not-open state, and the pipe is still not established.
        await #expect(throws: PluginDisplayBulkError.notOpen) {
            try await unavailable.write(Data([1]))
        }

        // Normal path: after open, writes go straight to the pipe; after close, nothing more is written.
        let writable = FakePipe()
        let writableConnection = IOKitPluginDisplayBulkConnection(
            systemCalls: IOKitPluginDisplayBulkSystemCalls { _, _, _ in .success(writable) })
        try await writableConnection.open()
        try await writableConnection.write(Data([0x01, 0x02]))
        try await writableConnection.write(Data([0x03]))
        await writableConnection.close()
        #expect(writable.recordedWrites() == [Data([0x01, 0x02]), Data([0x03])])
        #expect(writable.writeAfterCloseCount == 0)
    }
}
