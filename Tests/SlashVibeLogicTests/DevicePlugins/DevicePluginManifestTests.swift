import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

private func makeTempPluginsDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("sv-plugin-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func writePlugin(
    in directory: URL,
    folder: String,
    manifestJSON: String
) throws {
    let pluginDirectory = directory.appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: pluginDirectory, withIntermediateDirectories: true)
    try manifestJSON.data(using: .utf8)!.write(
        to: pluginDirectory.appendingPathComponent("manifest.json"))
}

@Suite
struct DevicePluginManifestTests {
    /// Schema rules for hand-written manifest declarations (plugin-package-v1 "Package format"): id character set, config field types,
    /// duplicate keys; without a declared defaultValue the zero value of the type is used, and choice takes the first option.
    /// The same rule on the reader side: readerMapsFieldProblems / readerRejectsBadConfigDeclarations.
    @Test
    func manifestAndConfigFieldSchemaRules() throws {
        let invalidManifests: [(String, () throws -> Void)] = [
            ("id \u{4E3A}\u{7A7A}", { _ = try DevicePluginManifest(id: "", displayName: "E", entry: "run.sh", version: "1.0.0") }),
            ("id \u{8D85}\u{957F}", { _ = try DevicePluginManifest(id: String(repeating: "a", count: 65), displayName: "E", entry: "run.sh", version: "1.0.0") }),
            ("id \u{542B}\u{975E} ASCII", { _ = try DevicePluginManifest(id: "\u{63D2}\u{4EF6}", displayName: "E", entry: "run.sh", version: "1.0.0") }),
            ("id \u{542B}\u{7A7A}\u{683C}", { _ = try DevicePluginManifest(id: "has space", displayName: "E", entry: "run.sh", version: "1.0.0") }),
        ]
        for (label, make) in invalidManifests {
            #expect(throws: DevicePluginManifestError.self, "\(label)") { try make() }
        }

        let invalidFields: [(String, () throws -> DevicePluginConfigField)] = [
            ("key \u{542B}\u{7A7A}\u{683C}", { try DevicePluginConfigField(key: "has space", title: "t", kind: .string) }),
            ("title \u{4E3A}\u{7A7A}", { try DevicePluginConfigField(key: "k", title: "", kind: .string) }),
            ("choice \u{65E0}\u{9009}\u{9879}", { try DevicePluginConfigField(key: "k", title: "t", kind: .choice([])) }),
            ("\u{9ED8}\u{8BA4}\u{503C}\u{7C7B}\u{578B}\u{4E0D}\u{7B26}", { try DevicePluginConfigField(key: "k", title: "t", kind: .number, defaultValue: .string("x")) }),
            ("\u{9ED8}\u{8BA4}\u{503C}\u{4E0D}\u{5728}\u{9009}\u{9879}\u{5185}", { try DevicePluginConfigField(key: "k", title: "t", kind: .choice(["a", "b"]), defaultValue: .string("c")) }),
        ]
        for (label, make) in invalidFields {
            #expect(throws: DevicePluginManifestError.self, "\(label)") { _ = try make() }
        }

        let duplicate = try DevicePluginConfigField(key: "k", title: "t", kind: .string)
        #expect(throws: DevicePluginManifestError.self, "duplicate key") {
            _ = try DevicePluginManifest(
                id: "a.b", displayName: "d", entry: "run.sh", config: [duplicate, duplicate], version: "1.0.0")
        }
        // No config declared means an empty table.
        #expect(try DevicePluginManifest(id: "a.b", displayName: "d", entry: "run.sh", version: "1.0.0").config.isEmpty)

        // Declared defaults take effect as is; undeclared ones take the zero value of the type, and choice takes the first option.
        let declared = try DevicePluginConfigField(
            key: "greeting", title: "Greeting", kind: .string, defaultValue: .string("hello"))
        #expect(declared.resolvedDefaultValue == .string("hello"))
        #expect(try DevicePluginConfigField(key: "s", title: "t", kind: .secret).resolvedDefaultValue == .string(""))
        #expect(try DevicePluginConfigField(key: "n", title: "t", kind: .number).resolvedDefaultValue == .number(0))
        #expect(try DevicePluginConfigField(key: "b", title: "t", kind: .boolean).resolvedDefaultValue == .boolean(false))
        #expect(try DevicePluginConfigField(key: "c", title: "t", kind: .choice(["a", "b"])).resolvedDefaultValue == .string("a"))
    }

    @Test
    func escapingEntryThrows() {
        #expect(throws: DevicePluginManifestError.self) {
            _ = try DevicePluginManifest(id: "a.b", displayName: "E", entry: "/bin/sh", version: "1.0.0")
        }
        #expect(throws: DevicePluginManifestError.self) {
            _ = try DevicePluginManifest(id: "a.b", displayName: "E", entry: "~/run.sh", version: "1.0.0")
        }
        #expect(throws: DevicePluginManifestError.self) {
            _ = try DevicePluginManifest(id: "a.b", displayName: "E", entry: "../outside.sh", version: "1.0.0")
        }
        #expect(throws: DevicePluginManifestError.self) {
            _ = try DevicePluginManifest(id: "a.b", displayName: "E", entry: "bin/../outside.sh", version: "1.0.0")
        }
    }

    @Test
    func readerReportsPerPluginOutcome() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "alpha",
            manifestJSON: #"{"id":"a.alpha","displayName":"Alpha","entry":"run.sh","version":"1.0.0"}"#)
        try writePlugin(
            in: directory, folder: "beta",
            manifestJSON: #"{"id":"b.beta","displayName":"Beta","entry":"bin/tool","version":"0.1.0"}"#)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("broken", isDirectory: true),
            withIntermediateDirectories: true)
        // Non-directory entries inside the directory (README and so on) do not constitute a plugin and should be filtered.
        try "not a plugin".write(
            to: directory.appendingPathComponent("notes.txt"),
            atomically: true,
            encoding: .utf8)

        let reader = DevicePluginManifestReader(pluginsDirectory: directory)
        let outcomes = await reader.manifests()

        #expect(outcomes.count == 3)
        guard case .loaded(let alpha) = outcomes[0] else {
            Issue.record("expected loaded for alpha, got \(outcomes[0])")
            return
        }
        #expect(alpha.manifest.id == "a.alpha")
        #expect(alpha.directory.lastPathComponent == "alpha")
        guard case .loaded(let beta) = outcomes[1] else {
            Issue.record("expected loaded for beta, got \(outcomes[1])")
            return
        }
        #expect(beta.manifest.id == "b.beta")
        guard case .failed(let name, let error) = outcomes[2], name == "broken" else {
            Issue.record("expected failure for broken, got \(outcomes[2])")
            return
        }
        #expect(error == .manifestMissing)
    }

    @Test
    func readerMapsFieldProblems() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "missing-entry",
            manifestJSON: #"{"id":"a.x","displayName":"X"}"#)
        try writePlugin(
            in: directory, folder: "bad-json",
            manifestJSON: "{not json")
        try writePlugin(
            in: directory, folder: "bad-id",
            manifestJSON: #"{"id":"bad id","displayName":"X","entry":"run.sh","version":"1.0.0"}"#)

        let reader = DevicePluginManifestReader(pluginsDirectory: directory)
        let outcomes = await reader.manifests()

        guard case .failed(_, let missing) = outcomes.first(where: {
            if case .failed(let name, _) = $0 { return name == "missing-entry" }
            return false
        }) else {
            Issue.record("expected missing-entry failure")
            return
        }
        #expect(missing == .missingField("entry"))

        guard case .failed(_, let unreadable) = outcomes.first(where: {
            if case .failed(let name, _) = $0 { return name == "bad-json" }
            return false
        }) else {
            Issue.record("expected bad-json failure")
            return
        }
        #expect(unreadable == .manifestUnreadable("manifest.json is not a JSON object"))

        guard case .failed(_, let invalid) = outcomes.first(where: {
            if case .failed(let name, _) = $0 { return name == "bad-id" }
            return false
        }) else {
            Issue.record("expected bad-id failure")
            return
        }
        #expect(invalid == .invalidField(field: "id", reason: "must be 1…64 chars of [A-Za-z0-9._-]"))
    }

    @Test
    func missingPluginsDirectoryIsEmpty() async {
        let reader = DevicePluginManifestReader(
            pluginsDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("sv-plugin-tests-absent-\(UUID().uuidString)", isDirectory: true))
        let outcomes = await reader.manifests()
        #expect(outcomes.isEmpty)
    }

    @Test
    func pluginPathsLayoutIsPinned() {
        // Placement contract: host paths of the plugin install directory and the managed configuration directory.
        #expect(DevicePluginPaths.pluginsDirectoryURL().path.hasSuffix("/.slashvibe/plugins"))
        #expect(DevicePluginPaths.configDirectoryURL().path.hasSuffix("/.slashvibe/plugin-configs"))
    }

    // MARK: - Configuration declarations

    @Test
    func readerParsesConfigDeclarations() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "cfg",
            manifestJSON: #"""
                {"id":"a.cfg","displayName":"C","entry":"run.sh","version":"1.0.0","config":[
                    {"key":"greeting","title":"Greeting","type":"string","defaultValue":"hello"},
                    {"key":"volume","title":"Volume","type":"number","defaultValue":5},
                    {"key":"on","title":"Switch","type":"boolean","defaultValue":true},
                    {"key":"mode","title":"Mode","type":"choice","options":["quiet","loud"],"defaultValue":"quiet"},
                    {"key":"apiKey","title":"API key","type":"secret"}
                ]}
                """#)

        let outcomes = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        guard case .loaded(let plugin)? = outcomes.first else {
            Issue.record("expected loaded plugin with config")
            return
        }
        #expect(plugin.manifest.config.count == 5)
        #expect(plugin.manifest.config[0].kind == .string)
        #expect(plugin.manifest.config[1].kind == .number)
        #expect(plugin.manifest.config[2].kind == .boolean)
        #expect(plugin.manifest.config[3].kind == .choice(["quiet", "loud"]))
        #expect(plugin.manifest.config[4].kind == .secret)
        #expect(plugin.manifest.config[0].defaultValue == .string("hello"))
        #expect(plugin.manifest.config[1].defaultValue == .number(5))
        #expect(plugin.manifest.config[2].defaultValue == .boolean(true))
        #expect(plugin.manifest.config[3].defaultValue == .string("quiet"))
        #expect(plugin.manifest.config[4].defaultValue == nil)
    }

    @Test
    func readerRejectsBadConfigDeclarations() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "unknown-type",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","config":[{"key":"k","title":"t","type":"colour"}]}"#)
        try writePlugin(
            in: directory, folder: "bad-default",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","config":[{"key":"k","title":"t","type":"number","defaultValue":"five"}]}"#)
        try writePlugin(
            in: directory, folder: "missing-options",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","config":[{"key":"k","title":"t","type":"choice"}]}"#)
        try writePlugin(
            in: directory, folder: "not-array",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","config":{"key":"k"}}"#)

        let outcomes = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        func failure(_ folder: String) -> DevicePluginManifestError? {
            for outcome in outcomes {
                if case .failed(let name, let error) = outcome, name == folder { return error }
            }
            return nil
        }
        #expect(failure("unknown-type") == .invalidField(field: "config[0].type", reason: "unknown type colour"))
        #expect(failure("bad-default") == .invalidField(field: "config[0].defaultValue", reason: "must match the field type"))
        #expect(failure("missing-options") == .missingField("config[0].options"))
        #expect(failure("not-array") == .manifestUnreadable("config must be an array of objects"))
    }

    // MARK: - Version and engine declarations

    @Test
    func readerParsesOptionalMetadataAndEngine() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "meta",
            manifestJSON: #"{"id":"a.meta","displayName":"Meta","entry":"main.js","version":"1.2.3","author":"Ada","description":"Example plugin","engine":{"type":"node","version":"22"}}"#)
        try writePlugin(
            in: directory, folder: "bare",
            manifestJSON: #"{"id":"a.bare","displayName":"Bare","entry":"run.sh","version":"0.9.0"}"#)

        let outcomes = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        guard case .loaded(let meta)? = outcomes.first(where: {
            if case .loaded(let plugin) = $0 { return plugin.manifest.id == "a.meta" }
            return false
        }) else {
            Issue.record("expected loaded meta plugin")
            return
        }
        #expect(meta.manifest.version == "1.2.3")
        #expect(meta.manifest.author == "Ada")
        #expect(meta.manifest.pluginDescription == "Example plugin")
        #expect(meta.manifest.engine == DevicePluginEngineRequirement(kind: .node, minimumVersion: "22"))
        guard case .loaded(let bare)? = outcomes.first(where: {
            if case .loaded(let plugin) = $0 { return plugin.manifest.id == "a.bare" }
            return false
        }) else {
            Issue.record("expected loaded bare plugin")
            return
        }
        // Required fields only: optional metadata is all absent.
        #expect(bare.manifest.version == "0.9.0")
        #expect(bare.manifest.engine == nil)
        // A manifest without version is a scan failure: the install/uninstall surface follows the same rule as the scan surface.
        try writePlugin(
            in: directory, folder: "no-version",
            manifestJSON: #"{"id":"a.nov","displayName":"N","entry":"run.sh"}"#)
        let reread = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        guard case .failed(let failedName, let failedError)? = reread.first(where: {
            if case .failed(let name, _) = $0 { return name == "no-version" }
            return false
        }) else {
            Issue.record("expected no-version failure")
            return
        }
        #expect(failedName == "no-version")
        #expect(failedError == .missingField("version"))
    }

    /// `kind` defaults to device plugin; unrecognized or wrongly typed values, a recognition plugin with pages, and a retained configuration item of the wrong type are all eliminated at parse time,
    /// and are not launched as device plugins.
    @Test
    func readerParsesPluginKind() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = #""id":"a.x","displayName":"X","entry":"run.py","version":"1.0.0""#
        let cases: [(folder: String, extra: String, expected: Result<PluginKind, DevicePluginManifestError>)] = [
            ("no-kind", "", .success(.device)),
            ("device", #","kind":"device""#, .success(.device)),
            ("speech", #","kind":"speech-recognition","config":[{"key":"apiKey","title":"Key","type":"secret"},{"key":"model","title":"M","type":"choice","options":["a","b"]},{"key":"endpoint","title":"E","type":"string"},{"key":"extra","title":"X","type":"number"}]"#, .success(.speechRecognition)),
            ("unknown", #","kind":"tts""#, .failure(.invalidField(field: "kind", reason: "unknown plugin kind tts"))),
            ("not-string", #","kind":1"#, .failure(.invalidField(field: "kind", reason: "must be a non-empty string when present"))),
            ("speech-page", #","kind":"speech-recognition","page":{"title":"P","entry":"web/index.html"}"#, .failure(.invalidField(field: "page", reason: "speech-recognition plugins have no page"))),
            ("speech-plain-key", #","kind":"speech-recognition","config":[{"key":"apiKey","title":"Key","type":"string"}]"#, .failure(.invalidField(field: "config[apiKey].type", reason: "reserved key apiKey must be secret"))),
            ("speech-number-model", #","kind":"speech-recognition","config":[{"key":"model","title":"M","type":"number"}]"#, .failure(.invalidField(field: "config[model].type", reason: "reserved key model must be string or choice"))),
        ]
        for item in cases {
            try writePlugin(in: directory, folder: item.folder, manifestJSON: "{" + base + item.extra + "}")
        }

        let outcomes = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        for item in cases {
            let outcome = outcomes.first { outcome in
                switch outcome {
                case .loaded(let plugin): plugin.directory.lastPathComponent == item.folder
                case .failed(let name, _): name == item.folder
                }
            }
            switch (outcome, item.expected) {
            case (.loaded(let plugin)?, .success(let kind)):
                #expect(plugin.manifest.kind == kind, "\(item.folder)")
            case (.failed(_, let error)?, .failure(let expected)):
                #expect(error == expected, "\(item.folder)")
            default:
                Issue.record("\(item.folder): unexpected \(String(describing: outcome))")
            }
        }
    }

    @Test
    func readerRejectsBadMetadataAndEngine() async throws {
        let directory = try makeTempPluginsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writePlugin(
            in: directory, folder: "empty-version",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":""}"#)
        try writePlugin(
            in: directory, folder: "wrong-author-type",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","author":7}"#)
        try writePlugin(
            in: directory, folder: "engine-not-object",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","engine":"node"}"#)
        try writePlugin(
            in: directory, folder: "engine-unknown-type",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","engine":{"type":"deno"}}"#)
        try writePlugin(
            in: directory, folder: "engine-bad-version",
            manifestJSON: #"{"id":"a.x","displayName":"X","entry":"run.sh","version":"1.0.0","engine":{"type":"python","version":"3.x"}}"#)

        let outcomes = await DevicePluginManifestReader(pluginsDirectory: directory).manifests()
        func failure(_ folder: String) -> DevicePluginManifestError? {
            for outcome in outcomes {
                if case .failed(let name, let error) = outcome, name == folder { return error }
            }
            return nil
        }
        #expect(failure("empty-version") == .missingField("version"))
        #expect(failure("wrong-author-type") == .invalidField(field: "author", reason: "must be a non-empty string when present"))
        #expect(failure("engine-not-object") == .invalidField(field: "engine", reason: "must be an object with type and optional version"))
        #expect(failure("engine-unknown-type") == .invalidField(field: "engine.type", reason: "unknown engine type deno"))
        #expect(failure("engine-bad-version") == .invalidField(field: "engine.version", reason: "must be dotted numeric segments like 22 or 22.4"))
    }

    @Test
    func engineRequirementComparison() {
        let node22 = DevicePluginEngineRequirement(kind: .node, minimumVersion: "22")
        #expect(node22.isSatisfied(byInstalledVersion: "v22.11.0"))
        #expect(node22.isSatisfied(byInstalledVersion: "v23.1.0"))
        #expect(!node22.isSatisfied(byInstalledVersion: "v21.7.1"))
        let python312 = DevicePluginEngineRequirement(kind: .python, minimumVersion: "3.12")
        #expect(python312.isSatisfied(byInstalledVersion: "Python 3.12.1"))
        #expect(!python312.isSatisfied(byInstalledVersion: "Python 3.11.9"))
        // A larger high segment satisfies already: 22.11 covers "22.4".
        let node224 = DevicePluginEngineRequirement(kind: .node, minimumVersion: "22.4")
        #expect(node224.isSatisfied(byInstalledVersion: "v22.11.0"))
        #expect(!node224.isSatisfied(byInstalledVersion: "v22.3.9"))
        // No version declared always satisfies; unparseable probe output counts as not satisfying.
        let anyNode = DevicePluginEngineRequirement(kind: .node, minimumVersion: nil)
        #expect(anyNode.isSatisfied(byInstalledVersion: "whatever"))
        #expect(!node22.isSatisfied(byInstalledVersion: "no digits here"))
    }
}
