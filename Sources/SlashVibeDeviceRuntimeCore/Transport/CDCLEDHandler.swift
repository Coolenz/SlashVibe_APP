import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

struct CDCLEDRequest: Sendable {
    let binding: CDCSessionBinding
    let requestID: UInt32
    let enabled: Bool?
    let response = CDCLEDResponse()

    var operation: String { enabled == nil ? "STATUS" : "SET" }
    /// A debug command at address 4; the frame carries no newline.
    var command: String {
        let value = enabled.map { $0 ? "1" : "0" } ?? "STATUS"
        return "SVDBG:LED \(value) \(requestID)"
    }
}

/// At most one request; a response is accepted only when both the request ID and the HostLink binding match.
final class CDCLEDHandler: @unchecked Sendable {
    private let lock = NSLock()
    private var active: CDCLEDRequest?
    private var nextID = UInt32.random(in: 1...UInt32.max)

    func begin(binding: CDCSessionBinding, enabled: Bool?) throws -> CDCLEDRequest {
        try lock.withLock {
            guard active == nil else { throw ScreenLEDError.busy }
            let request = CDCLEDRequest(binding: binding, requestID: nextID, enabled: enabled)
            nextID = nextID == .max ? 1 : nextID + 1
            active = request
            return request
        }
    }

    func finish(_ request: CDCLEDRequest) {
        lock.withLock {
            if active?.response === request.response { active = nil }
        }
    }

    func invalidate() -> CDCLEDResponse? {
        lock.withLock {
            let response = active?.response
            active = nil
            return response
        }
    }

    func ingest(_ line: String, binding: CDCSessionBinding) async {
        guard let request = lock.withLock({ active }), request.binding == binding else { return }
        if line == "SVDBG:UNKNOWN LED" || line.hasPrefix("SVDBG:UNKNOWN LED ") {
            await request.response.resolve(.failure(.unsupported))
            return
        }
        guard line.utf8.count <= 256, line.hasPrefix("SVDBG:LED "),
              let fields = ScreenDebugLineParser.keyValueFields(in: line),
              let id = fields["request"], !id.isEmpty,
              id.utf8.allSatisfy({ (48...57).contains($0) }),
              UInt32(id) == request.requestID,
              fields["op"] == request.operation else { return }
        do {
            guard let result = fields["result"] else { throw ScreenLEDError.invalidResponse }
            guard result == "ESP_OK" else {
                if result == "ESP_ERR_NOT_SUPPORTED" { throw ScreenLEDError.unsupported }
                throw ScreenLEDError.deviceFailure(result)
            }
            guard fields["supported"] == "1", let enabled = Self.flag(fields["enabled"]),
                  let gpioText = fields["gpio"], !gpioText.isEmpty,
                  gpioText.utf8.allSatisfy({ (48...57).contains($0) }),
                  let gpio = Int(gpioText), (0...54).contains(gpio),
                  Self.flag(fields["active_low"]) != nil,
                  request.enabled == nil || request.enabled == enabled else {
                throw ScreenLEDError.invalidResponse
            }
            await request.response.resolve(.success(.init(
                enabled: enabled,
                bindingGeneration: .init(rawValue: binding.generation)
            )))
        } catch let error as ScreenLEDError {
            await request.response.resolve(.failure(error))
        } catch {
            await request.response.resolve(.failure(.invalidResponse))
        }
    }

    private static func flag(_ text: String?) -> Bool? {
        switch text { case "0": false; case "1": true; default: nil }
    }
}

actor CDCLEDResponse {
    private var result: Result<ScreenLEDObservation, ScreenLEDError>?
    private var continuation: CheckedContinuation<ScreenLEDObservation, Error>?

    func resolve(_ result: Result<ScreenLEDObservation, ScreenLEDError>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func wait() async throws -> ScreenLEDObservation {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result { continuation.resume(with: result) }
                else {
                    precondition(self.continuation == nil)
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { await self.resolve(.failure(.cancelled)) }
        }
    }
}
