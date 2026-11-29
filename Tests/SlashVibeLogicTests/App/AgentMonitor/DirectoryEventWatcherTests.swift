import CoreServices
import Testing
@testable import SlashVibeInfrastructure

/// DirectoryEventWatcher full-reconciliation trigger decision: a root change (WatchRoot) and system-reported
/// dropped events (MustScanSubDirs, including the UserDropped / KernelDropped subdivision) must both require
/// a full owner reconciliation; ordinary file-level events do not.
@Suite struct DirectoryEventWatcherTests {

    private func flags(_ raw: Int) -> FSEventStreamEventFlags {
        FSEventStreamEventFlags(raw)
    }

    /// Row = a set of FSEvents flags; the decision recognizes only two kinds of signal, root change and lost events.
    @Test
    func rescanRequiredOnlyForRootChangesAndDroppedEvents() {
        let cases: [(flags: Int, expected: Bool)] = [
            (kFSEventStreamEventFlagRootChanged, true),
            (kFSEventStreamEventFlagMustScanSubDirs, true),
            (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped, true),
            (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagKernelDropped, true),
            (0, false),
            (kFSEventStreamEventFlagItemModified, false),
            (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed, false),
        ]
        for testCase in cases {
            #expect(
                DirectoryEventWatcher.rescanRequired(forFlags: flags(testCase.flags))
                    == testCase.expected,
                "flags \(testCase.flags) expected rescan \(testCase.expected)"
            )
        }
    }
}
