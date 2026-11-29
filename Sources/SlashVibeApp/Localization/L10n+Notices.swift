import Foundation

/// Error floating-window copy (`Errors` table).
extension L10n {
    enum Notices {
        private static func n(_ value: Int) -> String {
            value.formatted(.number.locale(AppLocale.resolutionLocale))
        }

        static var dismiss: String { L10n.string("notice.dismiss", table: "Errors") }
        static func moreCount(_ count: Int) -> String { L10n.string("notice.moreCount", table: "Errors", arguments: [n(count)]) }
        static var showAll: String { L10n.string("notice.showAll", table: "Errors") }
        static var technicalDetails: String { L10n.string("notice.technicalDetails", table: "Errors") }
        static var copy: String { L10n.string("notice.copy", table: "Errors") }
        static var copied: String { L10n.string("notice.copied", table: "Errors") }
        static var justNow: String { L10n.string("notice.justNow", table: "Errors") }

        enum Action {
            static var restart: String { L10n.string("notice.action.restart", table: "Errors") }
            static var copyInstallCommand: String { L10n.string("notice.action.copyInstallCommand", table: "Errors") }
            static var copyLog: String { L10n.string("notice.action.copyLog", table: "Errors") }
            static var retry: String { L10n.string("notice.action.retry", table: "Errors") }
            static var showInFinder: String { L10n.string("notice.action.showInFinder", table: "Errors") }
            static var openSettings: String { L10n.string("notice.action.openSettings", table: "Errors") }
            static var view: String { L10n.string("notice.action.view", table: "Errors") }
        }

        enum Plugin {
            static var configUnreadableTitle: String { L10n.string("notice.plugin.configUnreadable.title", table: "Errors") }
            static var configUnreadableBody: String { L10n.string("notice.plugin.configUnreadable.body", table: "Errors") }
            static var protocolErrorTitle: String { L10n.string("notice.plugin.protocolError.title", table: "Errors") }
            static var protocolErrorBody: String { L10n.string("notice.plugin.protocolError.body", table: "Errors") }
            static func replaceTitle(_ name: String) -> String { L10n.string("notice.plugin.replace.title", table: "Errors", arguments: [name]) }
            static func replaceMessage(_ installed: String, _ incoming: String) -> String { L10n.string("notice.plugin.replace.message", table: "Errors", arguments: [installed, incoming]) }
            static func replaceOlderMessage(_ installed: String, _ incoming: String) -> String { L10n.string("notice.plugin.replace.olderMessage", table: "Errors", arguments: [installed, incoming]) }
            static var replaceConfirm: String { L10n.string("notice.plugin.replace.confirm", table: "Errors") }
            static func reasonEngine(_ requirement: String) -> String { L10n.string("notice.plugin.reason.engine", table: "Errors", arguments: [requirement]) }
            static var reasonSpawn: String { L10n.string("notice.plugin.reason.spawn", table: "Errors") }
            static func reasonCrashLoop(_ count: Int) -> String { L10n.string("notice.plugin.reason.crashLoop", table: "Errors", arguments: [n(count)]) }
            static var reasonNotReady: String { L10n.string("notice.plugin.reason.notReady", table: "Errors") }
            static var reasonService: String { L10n.string("notice.plugin.reason.service", table: "Errors") }
            static var kind: String { L10n.string("notice.plugin.kind", table: "Errors") }
            static func engineMissingTitle(_ requirement: String) -> String { L10n.string("notice.plugin.engineMissing.title", table: "Errors", arguments: [requirement]) }
            static func engineMissingBody(_ engine: String) -> String { L10n.string("notice.plugin.engineMissing.body", table: "Errors", arguments: [engine]) }
            static func engineOutdatedBody(_ engine: String, _ version: String) -> String {
                L10n.string("notice.plugin.engineOutdated.body", table: "Errors", arguments: [engine, version])
            }
            static var spawnFailedTitle: String { L10n.string("notice.plugin.spawnFailed.title", table: "Errors") }
            static var spawnFailedBody: String { L10n.string("notice.plugin.spawnFailed.body", table: "Errors") }
            static var crashLoopTitle: String { L10n.string("notice.plugin.crashLoop.title", table: "Errors") }
            static func crashLoopBody(_ count: Int) -> String { L10n.string("notice.plugin.crashLoop.body", table: "Errors", arguments: [n(count)]) }
            static var notReadyTitle: String { L10n.string("notice.plugin.notReady.title", table: "Errors") }
            static func notReadyBody(_ seconds: Int) -> String { L10n.string("notice.plugin.notReady.body", table: "Errors", arguments: [n(seconds)]) }
            static var serviceDownTitle: String { L10n.string("notice.plugin.serviceDown.title", table: "Errors") }
            static var serviceDownBody: String { L10n.string("notice.plugin.serviceDown.body", table: "Errors") }
            static var recovered: String { L10n.string("notice.plugin.recovered", table: "Errors") }
            static func groupLaunchFailed(_ count: Int) -> String { L10n.string("notice.plugin.groupLaunchFailed", table: "Errors", arguments: [n(count)]) }
            static var importFailedTitle: String { L10n.string("notice.plugin.importFailed.title", table: "Errors") }
            static var importFailedArchive: String { L10n.string("notice.plugin.importFailed.archive", table: "Errors") }
            static var importFailedStructure: String { L10n.string("notice.plugin.importFailed.structure", table: "Errors") }
            static var importFailedManifest: String { L10n.string("notice.plugin.importFailed.manifest", table: "Errors") }
            static var importFailedOther: String { L10n.string("notice.plugin.importFailed.other", table: "Errors") }
            static func uninstallFailedTitle(_ name: String) -> String { L10n.string("notice.plugin.uninstallFailed.title", table: "Errors", arguments: [name]) }
            static var uninstallFailedBody: String { L10n.string("notice.plugin.uninstallFailed.body", table: "Errors") }
            static func exportFailedTitle(_ name: String) -> String { L10n.string("notice.plugin.exportFailed.title", table: "Errors", arguments: [name]) }
            static var exportFailedBody: String { L10n.string("notice.plugin.exportFailed.body", table: "Errors") }
            static var enableSaveFailedTitle: String { L10n.string("notice.plugin.enableSaveFailed.title", table: "Errors") }
            static var enableSaveFailedBody: String { L10n.string("notice.plugin.enableSaveFailed.body", table: "Errors") }
            static var enablementUnreadableTitle: String { L10n.string("notice.plugin.enablementUnreadable.title", table: "Errors") }
            static var enablementUnreadableBody: String { L10n.string("notice.plugin.enablementUnreadable.body", table: "Errors") }
            static func scanFailedTitle(_ folder: String) -> String { L10n.string("notice.plugin.scanFailed.title", table: "Errors", arguments: [folder]) }
            static var scanFailedBody: String { L10n.string("notice.plugin.scanFailed.body", table: "Errors") }
        }

        enum Records {
            static var kind: String { L10n.string("notice.records.kind", table: "Errors") }
            static var loadFailedTitle: String { L10n.string("notice.records.loadFailed.title", table: "Errors") }
            static var deleteFailed: String { L10n.string("notice.records.deleteFailed", table: "Errors") }
            static var clearFailed: String { L10n.string("notice.records.clearFailed", table: "Errors") }
            static var retryFailedTitle: String { L10n.string("notice.records.retryFailed.title", table: "Errors") }
            static var retryFailedBody: String { L10n.string("notice.records.retryFailed.body", table: "Errors") }
            static var audioUnavailable: String { L10n.string("notice.records.audioUnavailable", table: "Errors") }
            static var exportFailed: String { L10n.string("notice.records.exportFailed", table: "Errors") }
            static var missing: String { L10n.string("notice.records.missing", table: "Errors") }
        }

        enum Dictionary {
            static var kind: String { L10n.string("notice.dictionary.kind", table: "Errors") }
            static var loadFailedTitle: String { L10n.string("notice.dictionary.loadFailed.title", table: "Errors") }
            static var saveFailedTitle: String { L10n.string("notice.dictionary.saveFailed.title", table: "Errors") }
        }

        enum Common {
            static var diskBody: String { L10n.string("notice.common.diskBody", table: "Errors") }
            static var loadFailedBody: String { L10n.string("notice.common.loadFailedBody", table: "Errors") }
        }
        enum Device {
            static var kind: String { L10n.string("notice.device.kind", table: "Errors") }
            static var serviceDownTitle: String { L10n.string("notice.device.serviceDown.title", table: "Errors") }
            static var serviceDownBody: String { L10n.string("notice.device.serviceDown.body", table: "Errors") }
        }

        enum Island {
            static var routeUnavailable: String { L10n.string("notice.island.routeUnavailable", table: "Errors") }
            static var sendFailed: String { L10n.string("notice.island.sendFailed", table: "Errors") }
        }

        enum Keymap {
            static var readFailedHead: String { L10n.string("notice.keymap.readFailed.head", table: "Errors") }
            static var readFailedBody: String { L10n.string("notice.keymap.readFailed.body", table: "Errors") }
            static var saveFailedHead: String { L10n.string("notice.keymap.saveFailed.head", table: "Errors") }
            static var cannotReadChosenFile: String { L10n.string("notice.keymap.cannotReadChosenFile", table: "Errors") }
            static func malformedAtLine(_ line: Int) -> String { L10n.string("notice.keymap.malformedAtLine", table: "Errors", arguments: [n(line)]) }
            static var malformed: String { L10n.string("notice.keymap.malformed", table: "Errors") }
        }

        enum Agent {
            static var kind: String { L10n.string("notice.agent.kind", table: "Errors") }
            static func connectFailed(_ name: String) -> String { L10n.string("notice.agent.connectFailed", table: "Errors", arguments: [name]) }
            static func autoDisabled(_ name: String) -> String { L10n.string("notice.agent.autoDisabled", table: "Errors", arguments: [name]) }
            static var claudeSettingsInvalid: String { L10n.string("notice.agent.claudeSettingsInvalid", table: "Errors") }
        }

        enum Account {
            static var sessionExpired: String { L10n.string("notice.account.sessionExpired", table: "Errors") }
        }
    }
}
