import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// The manifest wire shape is aligned with the server contract (slashvibe_server apps/user-api/user.api):
/// the app key may be omitted, deviceSets is always an array, and versions are bare strings (bad versions are rejected at the decoding layer).
@Suite
struct UpdateManifestTests {

    @Test
    func nullAppDecodesAsNoAppUpdate() throws {
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(#"{"app":null,"deviceSets":[]}"#.utf8))
        #expect(manifest.app == nil)
    }

    @Test
    func fullPayloadDecodesTypedVersionsAndPackages() throws {
        let json = """
        {
          "app": {
            "version": "0.3.7",
            "minMacOS": "13.0",
            "url": "https://download.slashvibe.ai/app/SlashVibe-0.3.7.dmg",
            "sha256": "\(String(repeating: "b", count: 64))",
            "sizeBytes": 35000000,
            "notesZh": "Fix several issues",
            "notesEn": "Fixes"
          },
          "deviceSets": [
            {
              "id": "baseline-0.3.6",
              "minAppVersion": "0.3.6",
              "notesZh": "Baseline",
              "notesEn": "Baseline",
              "p4": {
                "version": "0.3.55",
                "url": "https://download.slashvibe.ai/firmware/p4/p4-0.3.55.bin",
                "sha256": "\(String(repeating: "c", count: 64))",
                "sizeBytes": 2363568,
                "layout_sha256": "\(String(repeating: "a", count: 64))",
                "assets": {
                  "url": "https://download.slashvibe.ai/firmware/p4/ui-assets-1.1.0.bin",
                  "sha256": "\(String(repeating: "d", count: 64))",
                  "sizeBytes": 2226385
                },
                "requiresTxVersion": "1.1.0.108"
              },
              "rx": {
                "version": "1.0.0.37",
                "url": "https://download.slashvibe.ai/firmware/rx/rx-1.0.0.37.bin",
                "sha256": "\(String(repeating: "e", count: 64))",
                "sizeBytes": 318616
              }
            }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))

        #expect(manifest.deviceSets.first?.p4?.layoutSHA256 == String(repeating: "a", count: 64))
        let app = try #require(manifest.app)
        #expect(app.version == "0.3.7")
        #expect(app.minMacOS == "13.0")
        #expect(app.package.sizeBytes == 35000000)

        let set = try #require(manifest.deviceSets.first)
        #expect(set.id == "baseline-0.3.6")
        #expect(set.tx == nil)
        let p4 = try #require(set.p4)
        #expect(p4.version == P4FirmwareVersion(string: "0.3.55"))
        #expect(p4.requiresTxVersion == TXFirmwareVersion(string: "1.1.0.108"))
        #expect(p4.assets?.sizeBytes == 2226385)
        let rx = try #require(set.rx)
        #expect(rx.version == RXFirmwareVersion(string: "1.0.0.37"))
        #expect(rx.requiresTxVersion == nil)
    }

    @Test
    func malformedVersionIsRejectedAtDecode() {
        let json = """
        {"deviceSets":[{"id":"bad","notesZh":"n","notesEn":"n",
          "p4":{"version":"0.3","url":"https://download.slashvibe.ai/x","sha256":"\(String(repeating: "a", count: 64))","sizeBytes":1}}]}
        """
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        }
    }

    /// Wire shape of a TX entry (appears in the engineering-environment manifest; the power-user edition omitting it is an ops discipline, not a decoding difference).
    @Test
    func txEntryDecodesTypedVersionAndPackage() throws {
        let json = """
        {"deviceSets":[{"id":"eng","notesZh":"n","notesEn":"n",
          "tx":{"version":"1.1.0.108","url":"https://download.slashvibe.ai/firmware/tx/tx.bin",
                "sha256":"\(String(repeating: "f", count: 64))","sizeBytes":318616}}]}
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        let set = try #require(manifest.deviceSets.first)
        let tx = try #require(set.tx)
        #expect(tx.version == TXFirmwareVersion(string: "1.1.0.108"))
        #expect(tx.package.url.absoluteString == "https://download.slashvibe.ai/firmware/tx/tx.bin")
        #expect(tx.package.sizeBytes == 318616)
    }

    /// User-visible failure copy comes from localizedDescription: an HTTP rejection must carry the status code,
    /// otherwise only the system default "Error N" remains.
    @Test(arguments: [503, 404, 403])
    func serverRejectedDescriptionsCarryStatusCode(statusCode: Int) {
        #expect(UpdateManifestError.serverRejected(statusCode).localizedDescription.contains("\(statusCode)") == true)
        #expect(UpdatePackageDownloadError.serverRejected(status: statusCode).localizedDescription.contains("\(statusCode)") == true)
    }
}
