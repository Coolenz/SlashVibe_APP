import Foundation

/// session.start request construction: unified resolution rules for model / hot words / polish parameters.
/// The live session (VoiceCaptureSessionRunner) and the manual retry of failed records (DictationTranscriptionRetryEngine)
/// share the same logic, ensuring a retry behaves the same as the live chain at the time.
public enum SpeechSessionRequestBuilder {
    public static func makeRequest(
        caps: SpeechCapabilities,
        settings: VoiceInputSettings,
        hotWords: [String],
        sceneContext: SceneContextPayload? = nil,
        asrContextPlanned: Bool = false
    ) -> SpeechSessionRequest {
        // An explicitly selected model takes priority; nil/empty/not in caps = backend default (the first model of the first provider in caps)
        let defaultModel = caps.asrProviders.first?.models.first ?? ""
        let selectedModel = settings.asrModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownModels = caps.asrProviders.flatMap(\.models)
        let resolvedModel: String
        if let selectedModel, !selectedModel.isEmpty, knownModels.contains(selectedModel) {
            resolvedModel = selectedModel
        } else {
            resolvedModel = defaultModel
        }

        let resolvedProvider = caps.asrProviders.first { $0.models.contains(resolvedModel) }
            ?? caps.asrProviders.first
        // The sample rate is clamped by the same caps as the model (zero presets): the uploaded value must come from caps sampleRates,
        // and a locally persisted old value (such as the converged-and-retired 44100/48000) falls back to the first caps item —
        // otherwise the server's WS_CONFIG_INVALID fatally rejects the whole connection.
        let knownSampleRates = caps.asrProviders.flatMap(\.sampleRates)
        let resolvedSampleRate = knownSampleRates.contains(settings.sampleRate)
            ? settings.sampleRate
            : (knownSampleRates.first ?? settings.sampleRate)
        // The three hot-word limits align with the backend session.start strict validation (exceeding makes the whole session rejected):
        // count = min(backend capability, local dictionary cap); per-item / total characters use the backend-broadcast values directly (total characters 0 = unlimited).
        let maxHotWords = max(0, min(resolvedProvider?.maxHotWords ?? 0, UserDictionaryLimit.maxWords))
        let resolvedHotWords = sanitizedHotWords(
            hotWords,
            maxCount: maxHotWords,
            maxItemScalars: resolvedProvider?.maxHotWordItemChars ?? 0,
            maxTotalScalars: resolvedProvider?.maxHotWordChars ?? 0
        )

        let polish: PolishRequest?
        if settings.polishEnabled, let polishProvider = caps.polishProviders.first {
            let defaultPolishModel = polishProvider.models.first ?? ""
            let selected = settings.polishModel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let polishModel: String
            if let selected, !selected.isEmpty, polishProvider.models.contains(selected) {
                polishModel = selected
            } else {
                polishModel = defaultPolishModel
            }
            polish = polishModel.isEmpty ? nil : PolishRequest(provider: polishProvider.name, model: polishModel)
        } else {
            polish = nil
        }
        // Uploading scene context requires all of: polish requested (otherwise no template to inject into) + the user's scene-awareness master switch on
        // (off = upload no context, and the server uses the generic template) + the server has scene templates configured
        // (caps.polishScenes non-empty; when empty, sending sceneContext would get the whole session rejected with WS_CONFIG_INVALID,
        // degrading to generic polish)
        let sceneEligible = polish != nil && settings.scenePolishEnabled && !caps.polishScenes.isEmpty
        // Style level injection (tone levels + structured level, polish-layer session-level config):
        // take the level the user chose for the current scene (missing key = formal). When the matrix has been broadcast and the scene lacks this level
        // → omit (the same scope as the server falling back to formal; ai matrix = formal+structured). Injected only when scene polish
        // is on — when sceneContext is not uploaded the server uses the generic template and the level is meaningless.
        let resolvedPolish: PolishRequest?
        if sceneEligible, let payload = sceneContext {
            let preferred = settings.polishStyleLevelByScene[payload.scene]
            let style = caps.styleLevelForRequest(preferred: preferred, scene: payload.scene)
            resolvedPolish = polish.map { PolishRequest(provider: $0.provider, model: $0.model, styleLevel: style) }
        } else {
            resolvedPolish = polish
        }
        return SpeechSessionRequest(
            model: resolvedModel,
            sampleRate: resolvedSampleRate,
            language: settings.language,
            hotWords: resolvedHotWords,
            polish: resolvedPolish,
            sceneContext: sceneEligible ? sceneContext : nil,
            asrContextPlanned: asrContextPlanned
        )
    }

    /// Characters are counted in Unicode scalars (= the server's rune scope): combining characters / emoji
    /// would be undercounted compared with the server under grapheme scope, causing local admission but upload rejection with WS_CONFIG_INVALID.
    private static func sanitizedHotWords(
        _ words: [String],
        maxCount: Int,
        maxItemScalars: Int,
        maxTotalScalars: Int
    ) -> [String] {
        guard maxCount > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        var totalScalars = 0
        for rawWord in words {
            let word = UserDictionaryWord.normalize(rawWord)
            let scalarCount = word.unicodeScalars.count
            guard !word.isEmpty,
                  maxItemScalars <= 0 || scalarCount <= maxItemScalars
            else { continue }
            let key = UserDictionaryWord.duplicateKey(for: word)
            guard seen.insert(key).inserted else { continue }
            if maxTotalScalars > 0, totalScalars + scalarCount > maxTotalScalars {
                break   // total characters full: truncate as a whole, consistent with the count truncation policy
            }
            result.append(word)
            totalScalars += scalarCount
            if result.count >= maxCount { break }
        }
        return result
    }
}
