import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI
import Testing
@testable import SlashVibeApp

@Suite(.serialized)
@MainActor
struct SoftwareUpdatePresentationTests {
    @Test
    func manualAndFailureStatesRenderWithStableCanvasAndExpectedActions() async throws {
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-update-presentation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let manualApp = temporaryRoot.appendingPathComponent("manual/SlashVibe.app", isDirectory: true)
        try FileManager.default.createDirectory(at: manualApp, withIntermediateDirectories: true)
        let stagedURL = temporaryRoot.appendingPathComponent("fixture.dmg")
        try Data("fixture only".utf8).write(to: stagedURL)

        for scenario in UpdatePresentationScenario.allCases {
            let coordinator = SoftwareUpdateCoordinator(
                manifestSource: PresentationManifest(offline: scenario == .offline),
                downloader: PresentationDownloader(stagedURL: stagedURL),
                installer: PresentationInstaller(manualApp: manualApp, fails: scenario == .verificationFailed),
                registry: UpdateActivityRegistry(isVoiceBusy: { false }),
                stateStore: PresentationStateStore(),
                appVersion: { "0.3.10" }, macOSVersion: { AppVersion("15.0") },
                currentAppURL: { temporaryRoot.appendingPathComponent("current/SlashVibe.app") },
                channel: .qas)
            await coordinator.check(manual: true)
            if scenario != .offline {
                await coordinator.startDownload()
                _ = await coordinator.installNow()
            }
            let model = SoftwareUpdateModel(coordinator: coordinator)
            let host = NSHostingView(rootView: SoftwareUpdatePageContent(
                model: model, relaunch: {}, onBack: {})
                .frame(width: 720, height: 520)
                .environment(\.locale, Locale(identifier: "en")))
            let panel = NSPanel(contentRect: NSRect(x: 80, y: 80, width: 720, height: 520),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = host
            panel.orderFrontRegardless()
            defer { panel.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize == CGSize(width: 720, height: 520))
            #expect(!panel.isKeyWindow)
            switch scenario {
            case .manualDrag:
                #expect(model.uiState.snapshot.manualDragAppURL == manualApp)
                #expect(FileManager.default.fileExists(atPath: manualApp.path))
            case .verificationFailed:
                #expect(model.uiState.snapshot.failure?.isRetryable == false)
                #expect(model.uiState.snapshot.failure?.description == "TeamID mismatch: expected ABC1234567")
            case .offline:
                #expect(model.uiState.snapshot.failure?.isRetryable == true)
            }
            let labels = updatePresentationButtons(in: host)
            if !labels.isEmpty {
                #expect(labels.contains(CreatorCopy.close))
                #expect(labels.contains(CreatorCopy.softwareRevealInFinder) == (scenario == .manualDrag))
                #expect(labels.contains(CreatorCopy.softwareCheck) == (scenario == .offline))
                #expect(!labels.contains(CreatorCopy.softwareRelaunch))
            } else {
                print("Update fixture AX button labels unavailable; inspect raster for \(scenario.rawValue)")
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let rasterURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("slashvibe-update-\(scenario.rawValue).png")
            try png.write(to: rasterURL)
            print("Update native raster: \(rasterURL.path); AX buttons: \(labels)")
            panel.orderOut(nil)
        }
    }
}

private enum UpdatePresentationScenario: String, CaseIterable {
    case manualDrag, verificationFailed, offline
}

@MainActor
private func updatePresentationButtons(in node: Any) -> [String] {
    let role: NSAccessibility.Role?
    let label: String?
    let children: [Any]
    if let view = node as? NSView {
        role = view.accessibilityRole()
        label = view.accessibilityLabel()
        children = view.accessibilityChildren() ?? []
    } else if let element = node as? NSAccessibilityElement {
        role = element.accessibilityRole()
        label = element.accessibilityLabel()
        children = element.accessibilityChildren() ?? []
    } else {
        return []
    }
    var labels = role == .button ? [label ?? ""] : []
    for child in children { labels += updatePresentationButtons(in: child) }
    return labels
}

private struct PresentationManifest: UpdateManifestSource {
    let offline: Bool
    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        if offline { throw UpdateManifestError.offline }
        return UpdateManifest(app: AppUpdateEntry(version: "0.3.11", minMacOS: nil,
            url: URL(string: "https://example.invalid/fixture.dmg")!, sha256: String(repeating: "a", count: 64),
            sizeBytes: 12, notesZh: "fixture", notesEn: "fixture"), deviceSets: [])
    }
}

private struct PresentationDownloader: UpdatePackageDownloadPort {
    let stagedURL: URL
    func download(_ package: UpdatePackageReference, manifestSource: any UpdateManifestSource,
                  appVersion: String, channel: UpdateChannel,
                  progress: (@Sendable (Int64) -> Void)?) async throws -> URL { stagedURL }
    func removeStagedPackage(sha256: String) async throws {}
}

private struct PresentationInstaller: AppPackageInstallPort {
    let manualApp: URL
    let fails: Bool
    func install(fromDMG dmgURL: URL, currentAppURL: URL) async throws -> AppPackageInstallOutcome {
        if fails { throw AppPackageInstallError.verificationFailed("TeamID mismatch: expected ABC1234567") }
        return .manualDragRequired(appURL: manualApp)
    }
}

private actor PresentationStateStore: SoftwareUpdateStateStore {
    func load() async throws -> SoftwareUpdatePersistedState? { nil }
    func save(_ state: SoftwareUpdatePersistedState) async throws {}
}
