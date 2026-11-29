import Foundation

/// `~/Library/Application Support/<App>/keymap.json`.
/// Watches the directory (an editor's atomic save is "write a temp file then rename") and the file itself (in-place write); both trigger a re-read.
/// Declared by Composition to conform to the Application's `KeymapFileStore` (Infrastructure does not depend on Application).
public final class FileKeymapStore: @unchecked Sendable {
    public let fileURL: URL
    private let directoryURL: URL
    private let queue = DispatchQueue(label: "com.slashvibe.keymap.watch")
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var onChange: (@Sendable () -> Void)?

    public static func defaultURL(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
            .appendingPathComponent("keymap.json", isDirectory: false)
    }

    public init(fileURL: URL = FileKeymapStore.defaultURL()) {
        self.fileURL = fileURL
        self.directoryURL = fileURL.deletingLastPathComponent()
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    public func read() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return nil
        }
    }

    public func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func startWatching(_ onChange: @escaping @Sendable () -> Void) {
        queue.sync {
            self.onChange = onChange
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            directorySource?.cancel()
            directorySource = makeSource(path: directoryURL.path, events: [.write, .rename, .delete]) { [weak self] in
                self?.rearmFileSource()
                self?.onChange?()
            }
            rearmFileSource()
        }
    }

    public func stopWatching() {
        queue.sync {
            directorySource?.cancel()
            directorySource = nil
            fileSource?.cancel()
            fileSource = nil
            onChange = nil
        }
    }

    /// After the file is replaced the old descriptor points to a deleted inode and must be reopened.
    private func rearmFileSource() {
        fileSource?.cancel()
        fileSource = makeSource(path: fileURL.path, events: [.write, .extend, .rename, .delete]) { [weak self] in
            self?.rearmFileSource()
            self?.onChange?()
        }
    }

    private func makeSource(path: String, events: DispatchSource.FileSystemEvent,
                            handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
