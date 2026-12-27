import RecorderCore
import RecorderShared
import SwiftUI

extension SettingsView {
    var phraseLevelRedactionPhrases: [String] {
        if let data = phraseLevelRedactionPhrasesRaw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            return normalizePhraseLevelRedactionPhrases(decoded)
        }

        let fallback = phraseLevelRedactionPhrasesRaw
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map(String.init)
        return normalizePhraseLevelRedactionPhrases(fallback)
    }

    func recordSecretScrubberToggleMetric(enabled: Bool) {
        Task {
            let payload: [String: Any] = [
                "enabled": enabled,
                "hasMasterKey": hasMasterKeyInKeychain,
                "source": "settings"
            ]
            let metadata = Self.inPageURLMetricMetadata(payload)
            try? await coordinatorWrapper.coordinator.recordMetricEvent(
                metricType: .secretScrubberToggle,
                metadata: metadata
            )
        }
    }

    func normalizePhraseLevelRedactionPhrases(_ phrases: [String]) -> [String] {
        var seen: Set<String> = []
        var normalized: [String] = []
        normalized.reserveCapacity(phrases.count)

        for phrase in phrases {
            let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let dedupeKey = trimmed.lowercased()
            guard seen.insert(dedupeKey).inserted else { continue }
            normalized.append(trimmed)
        }

        return normalized
    }

    func persistPhraseLevelRedactionPhrases(_ phrases: [String], action: String) {
        let normalized = normalizePhraseLevelRedactionPhrases(phrases)
        if let data = try? JSONEncoder().encode(normalized),
           let encoded = String(data: data, encoding: .utf8) {
            phraseLevelRedactionPhrasesRaw = encoded
            Task { @MainActor in
                showSettingsToast("Keyword redaction rules updated")
            }
            recordPhraseLevelRedactionRulesMetric(action: action, phraseCount: normalized.count)
            return
        }
        phraseLevelRedactionPhrasesRaw = "[]"
    }

    func addPhraseLevelRedactionPhrase() {
        guard phraseLevelRedactionEnabled else { return }
        let input = phraseLevelRedactionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        var phrases = phraseLevelRedactionPhrases
        phrases.append(input)
        persistPhraseLevelRedactionPhrases(phrases, action: "add")
        phraseLevelRedactionInput = ""
    }

    func removePhraseLevelRedactionPhrase(_ phrase: String) {
        guard phraseLevelRedactionEnabled else { return }
        var phrases = phraseLevelRedactionPhrases
        phrases.removeAll { $0.caseInsensitiveCompare(phrase) == .orderedSame }
        persistPhraseLevelRedactionPhrases(phrases, action: "remove")
    }

    func recordPhraseLevelRedactionRulesMetric(action: String, phraseCount: Int) {
        Task {
            let payload: [String: Any] = [
                "action": action,
                "phraseCount": phraseCount
            ]
            let metadata = Self.inPageURLMetricMetadata(payload)
            try? await coordinatorWrapper.coordinator.recordMetricEvent(
                metricType: .phraseLevelRedactionRulesUpdated,
                metadata: metadata
            )
        }
    }
}
