import Darwin
import Foundation

public enum LoopbackRedirectError: Error, Equatable, Sendable {
    case portInUse(UInt16)
    case listenerFailed(String)
    case timedOut
    case cancelled
}

/// The query of one request received on the callback address.
public struct LoopbackRedirectCallback: Equatable, Sendable {
    public let queryItems: [URLQueryItem]

    public init(queryItems: [URLQueryItem]) {
        self.queryItems = queryItems
    }

    public func value(_ name: String) -> String? {
        queryItems.first { $0.name == name }?.value
    }
}

/// The result the callback page tells the user.
public enum LoopbackRedirectPage: Equatable, Sendable {
    case signedIn
    /// The user gave up on this attempt.
    case cancelled
    case failed
}

/// One-shot local callback listener (RFC 8252 §7.3 loopback redirect): binds only a fixed port on `127.0.0.1`,
/// stops listening immediately after the first GET that hits the callback path; a timeout or cancellation also stops it immediately. Other paths get 404 and it keeps waiting.
/// The listener does not know whether state matches or whether the token was obtained: the connection of that callback is held without an answer,
/// and the page is written back only after the caller gives the result with ``respond(_:)``.
public final class LoopbackRedirectListener: @unchecked Sendable {
    public let port: UInt16
    public let path: String
    public let redirectURI: URL

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "ai.slashvibe.auth.loopback")
    private static let queueKey = DispatchSpecificKey<Void>()
    private let socketClosed = DispatchSemaphore(value: 0)
    private var source: DispatchSourceRead?
    private var continuation: CheckedContinuation<LoopbackRedirectCallback, Error>?
    private var outcome: Result<LoopbackRedirectCallback, LoopbackRedirectError>?
    /// The result is handed over only after the socket is really closed: when the caller gets the result the port is already released and can be bound again immediately.
    private var isSocketClosed = false
    private var isAwaited = false
    /// The connection of that callback, waiting for ``respond(_:)`` to answer; `chinese` is its browser's preferred language.
    private var pendingClient: (fd: Int32, chinese: Bool)?

    private init(fd: Int32, port: UInt16, path: String) {
        self.port = port
        self.path = path
        guard let uri = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            preconditionFailure("Invalid loopback redirect path: \(path)")
        }
        self.redirectURI = uri
        queue.setSpecific(key: Self.queueKey, value: ())
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending(listenFD: fd) }
        // The fd can only be closed after the dispatch source is cancelled; hand over the result after closing.
        let socketClosed = socketClosed
        source.setCancelHandler { [weak self] in
            Darwin.close(fd)
            self?.socketDidClose()
            socketClosed.signal()
        }
        self.source = source
        source.resume()
    }

    deinit {
        source?.cancel()
        if let pendingClient { Darwin.close(pendingClient.fd) }
    }

    /// Binds the port and starts listening. Throws ``LoopbackRedirectError/portInUse(_:)`` when the port is occupied.
    public static func bind(port: UInt16, path: String) throws -> LoopbackRedirectListener {
        precondition(path.hasPrefix("/"), "Loopback redirect path must start with /")
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackRedirectError.listenerFailed(Self.errnoDescription()) }
        // SO_REUSEADDR only lets through the TIME_WAIT left by the previous sign-in; when an active listener already exists on the same address, bind still reports EADDRINUSE.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            if code == EADDRINUSE { throw LoopbackRedirectError.portInUse(port) }
            throw LoopbackRedirectError.listenerFailed(String(cString: strerror(code)))
        }
        guard listen(fd, 8) == 0, fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
            let reason = Self.errnoDescription()
            Darwin.close(fd)
            throw LoopbackRedirectError.listenerFailed(reason)
        }
        return LoopbackRedirectListener(fd: fd, port: port, path: path)
    }

    /// Waits for the first callback. Can only wait once; a timeout or task cancellation closes the listener.
    public func nextCallback(timeout: Duration) async throws -> LoopbackRedirectCallback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<LoopbackRedirectCallback, Error>) in
                lock.lock()
                if isAwaited {
                    lock.unlock()
                    continuation.resume(throwing: LoopbackRedirectError.listenerFailed("callback already awaited"))
                    return
                }
                isAwaited = true
                if let outcome, isSocketClosed {
                    lock.unlock()
                    continuation.resume(with: outcome.mapError { $0 as Error })
                    return
                }
                self.continuation = continuation
                lock.unlock()
                let components = timeout.components
                let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
                queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                    self?.finish(.failure(.timedOut))
                }
            }
        } onCancel: {
            finish(.failure(.cancelled))
        }
    }

    /// Closes the listener; the callback being waited for ends with ``LoopbackRedirectError/cancelled``, and callback connections not yet answered are dropped directly.
    /// When called outside the listener queue, the port is already released before it returns.
    public func close() {
        let cancelled = finish(.failure(.cancelled))
        if cancelled, DispatchQueue.getSpecific(key: Self.queueKey) == nil {
            socketClosed.wait()
        }
        if let pending = takePendingClient() { Darwin.close(pending.fd) }
    }

    /// Answers the connection of that callback: writes the result page back in its browser language. Answers only once, and does nothing when there is no connection waiting for an answer.
    public func respond(_ page: LoopbackRedirectPage) {
        guard let pending = takePendingClient() else { return }
        Self.write(pending.fd, status: "200 OK", body: Self.page(page, chinese: pending.chinese))
        Darwin.close(pending.fd)
    }

    private func takePendingClient() -> (fd: Int32, chinese: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        let pending = pendingClient
        pendingClient = nil
        return pending
    }

    /// Returns whether this call triggered the socket close.
    @discardableResult
    private func finish(_ result: Result<LoopbackRedirectCallback, LoopbackRedirectError>) -> Bool {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return false
        }
        outcome = result
        let source = self.source
        self.source = nil
        lock.unlock()
        source?.cancel()
        return source != nil
    }

    private func socketDidClose() {
        lock.lock()
        isSocketClosed = true
        let continuation = self.continuation
        self.continuation = nil
        let outcome = self.outcome
        lock.unlock()
        if let continuation, let outcome {
            continuation.resume(with: outcome.mapError { $0 as Error })
        }
    }

    private func acceptPending(listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            handle(client: client)
            lock.lock()
            let done = outcome != nil
            lock.unlock()
            if done { return }
        }
    }

    private func handle(client: Int32) {
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let flags = fcntl(client, F_GETFL)
        _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)

        guard let request = Self.readRequestHead(client) else {
            Darwin.close(client)
            return
        }
        let parts = request.line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1\(parts[1])"),
              components.path == path else {
            Self.write(client, status: "404 Not Found", body: "")
            Darwin.close(client)
            return
        }
        lock.lock()
        pendingClient = (client, Self.prefersChinese(acceptLanguage: request.acceptLanguage))
        lock.unlock()
        finish(.success(LoopbackRedirectCallback(queryItems: components.queryItems ?? [])))
    }

    /// Reads until the end of the request headers (blank line); when the headers are not fully read, the request line already read is still handed over.
    private static func readRequestHead(_ fd: Int32) -> (line: String, acceptLanguage: String?)? {
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while buffer.count < 16 * 1024 {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0..<count])
            if let text = String(bytes: buffer, encoding: .utf8), text.contains("\r\n\r\n") { break }
        }
        guard let text = String(bytes: buffer, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let line = lines.first, !line.isEmpty else { return nil }
        let prefix = "accept-language:"
        let acceptLanguage = lines.dropFirst().first { $0.lowercased().hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }
        return (line, acceptLanguage)
    }

    /// When the browser's preferred language (the item with the highest weight in `Accept-Language`, the earlier one when tied) is Chinese, the Chinese page is used; otherwise the English page.
    static func prefersChinese(acceptLanguage: String?) -> Bool {
        var best: (tag: String, weight: Double)?
        for range in (acceptLanguage ?? "").split(separator: ",") {
            let parts = range.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let tag = parts.first, !tag.isEmpty else { continue }
            let weight = parts.dropFirst().first { $0.hasPrefix("q=") }.flatMap { Double($0.dropFirst(2)) } ?? 1
            if weight > (best?.weight ?? -1) { best = (tag.lowercased(), weight) }
        }
        return best?.tag.hasPrefix("zh") ?? false
    }

    private static func write(_ fd: Int32, status: String, body: String) {
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let data = Data(head.utf8) + payload
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    private static func errnoDescription() -> String {
        String(cString: strerror(errno))
    }

    /// The callback page: one title, one explanation, the brand slash, plus an "Open SlashVibe" button.
    /// After the page loads it opens `slashvibe://open` automatically: the browser yields the foreground to the app launched by the system, which is more reliable than the app grabbing the foreground itself;
    /// the browser asks once whether to allow it; if the user refuses or the browser blocks it, the button is the manual entry.
    /// Light and dark follow the system. Only system fonts are used, and no outward request is made.
    /// The slash's left edge at the viewport midline is fixed at 62vw, and the text is at most 56.7vw wide: however narrow and tall the window, the slash never overlaps the text.
    static func page(_ page: LoopbackRedirectPage, chinese: Bool) -> String {
        let language = chinese ? "zh-Hans" : "en"
        let title: String
        let detail: String
        switch (page, chinese) {
        case (.signedIn, true): (title, detail) = ("\u{767B}\u{5F55}\u{6210}\u{529F}", "\u{53EF}\u{4EE5}\u{5173}\u{95ED}\u{8FD9}\u{4E2A}\u{9875}\u{9762}\u{4E86}\u{3002}")  // Chinese callback page text: "Sign-in succeeded" / "You can close this page now."
        case (.signedIn, false): (title, detail) = ("You’re signed in", "You can close this tab.")
        case (.cancelled, true): (title, detail) = ("\u{5DF2}\u{53D6}\u{6D88}\u{767B}\u{5F55}", "\u{53EF}\u{4EE5}\u{5173}\u{95ED}\u{8FD9}\u{4E2A}\u{9875}\u{9762}\u{4E86}\u{3002}")  // Chinese callback page text: "Sign-in cancelled" / "You can close this page now."
        case (.cancelled, false): (title, detail) = ("Sign-in cancelled", "You can close this tab.")
        case (.failed, true): (title, detail) = ("\u{767B}\u{5F55}\u{6CA1}\u{6709}\u{5B8C}\u{6210}", "\u{8BF7}\u{5728} SlashVibe \u{91CC}\u{91CD}\u{65B0}\u{767B}\u{5F55}\u{3002}")  // Chinese callback page text: "Sign-in not completed" / "Please sign in again in SlashVibe."
        case (.failed, false): (title, detail) = ("Sign-in didn’t finish", "Try again in SlashVibe.")
        }
        let open = chinese ? "\u{6253}\u{5F00} SlashVibe" : "Open SlashVibe"  // Chinese button label: "Open SlashVibe"
        let slash = "<path d=\"M1.88198 10H0L3.70861 0H5.59058L1.88198 10Z\"/>"
        return """
        <!doctype html><html lang="\(language)"><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <meta name="color-scheme" content="light dark"><title>SlashVibe</title><style>\
        :root{--bg:#F8F8F6;--tx:#151515;--mut:#6B6B6B}\
        @media (prefers-color-scheme:dark){:root{--bg:#111111;--tx:#FCFCFB;--mut:#8E8E8E}}\
        html,body{height:100%;margin:0}\
        body{position:relative;overflow:hidden;background:var(--bg);color:var(--tx);\
        font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Segoe UI",system-ui,sans-serif}\
        .slash{position:absolute;left:calc(62vw - 24.2vh);top:-15vh;height:131vh;fill:#72FF47}\
        .brand{position:absolute;left:6.7vw;top:64px;display:flex;align-items:center;gap:12px;\
        font-weight:500;font-size:20px;line-height:28px;letter-spacing:.02em}\
        .mark{width:32px;height:32px;border-radius:8px;background:#000;\
        box-shadow:inset 0 0 0 1px rgba(255,255,255,.07);display:flex;align-items:center;justify-content:center}\
        .mark svg{width:9.5px;height:17px;fill:#72FF47}\
        .msg{position:absolute;left:6.7vw;top:50%;transform:translateY(-50%);max-width:min(600px,50vw);\
        display:flex;flex-direction:column;gap:18px}\
        h1{margin:0;font-weight:500;font-size:clamp(32px,3.9vw,56px);line-height:1.2;letter-spacing:-.01em;\
        text-wrap:balance}\
        p{margin:0;font-size:18px;line-height:28px;color:var(--mut)}\
        a{align-self:flex-start;margin-top:10px;padding:8px 16px;border-radius:8px;border:1px solid var(--mut);\
        color:var(--tx);font-size:14px;line-height:20px;font-weight:500;text-decoration:none}\
        </style></head><body>\
        <svg class="slash" viewBox="0 0 5.59058 10" aria-hidden="true">\(slash)</svg>\
        <div class="brand"><span class="mark"><svg viewBox="0 0 5.59058 10" aria-hidden="true">\(slash)</svg></span>SlashVibe</div>\
        <div class="msg"><h1>\(title)</h1><p>\(detail)</p>\
        <a href="\(BrowserSignInConfiguration.appLink)">\(open)</a></div>\
        <script>location.href="\(BrowserSignInConfiguration.appLink)"</script>\
        </body></html>
        """
    }
}
