import RecorderSearch
import RecorderShared
import SwiftUI

/// The AI page with the keychain and the stored settings behind it. Opening it reads nothing from the keychain:
/// that happens only when a button is pressed.
public struct OpenRouterSettingsView: View {
    @AppStorage(OpenRouterCredentialsManager.selectedModelDefaultsKey, store: settingsStore) private var selectedModel = OpenRouterConfig.default.model
    @AppStorage(OpenRouterCredentialsManager.maxContextFramesDefaultsKey, store: settingsStore) private var maxContextFrames = Double(OpenRouterConfig.default.maxContextFrames)
    @AppStorage("openRouterTemperature", store: settingsStore) private var temperature = OpenRouterConfig.default.temperature
    @AppStorage(OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey, store: settingsStore) private var isSemanticIndexingEnabled = false
    @AppStorage(OpenRouterCredentialsManager.indexingModelDefaultsKey, store: settingsStore) private var indexingModel = OpenRouterCredentialsManager.defaultIndexingModel
    /// Changes when a key is saved or removed.
    @AppStorage(OpenRouterCredentialsManager.hasKeyDefaultsKey, store: settingsStore) private var hasStoredKey = false

    @AppStorage(DescriptionProvider.defaultsKey, store: settingsStore) private var describedBy = DescriptionProvider.openRouter
    @AppStorage(DescriptionProvider.shortcutIDKey, store: settingsStore) private var shortcutID = ""
    @AppStorage(DescriptionProvider.shortcutNameKey, store: settingsStore) private var shortcutName = ""
    @AppStorage(DescriptionProvider.appleAwayOnlyKey, store: settingsStore) private var onlyWhileAway = true
    @AppStorage(DescriptionProvider.appleBudgetKey, store: settingsStore) private var appleBudget = DescriptionProvider.usualAppleBudget

    @State private var shortcuts: [AppleShortcut] = []
    @State private var shortcutsRead = false
    @State private var isTestingShortcut = false
    @State private var shortcutResult: String?
    @State private var shortcutResultIsProblem = false
    @State private var activity: String?
    /// What describing is doing now.
    private let describing: @MainActor () async -> String?

    // The pickers' choices are not the stored models: "custom" must never be stored as one.
    @State private var modelChoice = ""
    @State private var customModel = ""
    @State private var indexingChoice = ""
    @State private var customIndexingModel = ""
    @State private var keyInput = ""
    @State private var keyWasRefused = false
    @State private var isTesting = false
    @State private var status: String?
    @State private var statusIsProblem = false
    @State private var isRemoving = false
    @State private var isRestarting = false
    @State private var restartStatus: String?

    public init(describing: @escaping @MainActor () async -> String? = { nil }) {
        self.describing = describing
    }

    public var body: some View {
        AIPage(
            keyInput: $keyInput, hasStoredKey: hasStoredKey, keyWasRefused: keyWasRefused, isTesting: isTesting, status: status,
            statusIsProblem: statusIsProblem, saveKey: saveKey, test: testConnection, removeKey: { isRemoving = true },
            getKey: { if let url = URL(string: "https://openrouter.ai/keys") { NSWorkspace.shared.open(url) } },
            models: OpenRouterConfig.popularModels,
            modelChoice: Binding(get: { modelChoice }, set: { modelChoice = $0; if $0 != "custom" { selectedModel = $0 } }),
            customModel: $customModel, applyModel: { apply(customModel) { selectedModel = $0 } },
            contextFrames: $maxContextFrames, temperature: $temperature, describes: $isSemanticIndexingEnabled,
            usualIndexingModel: OpenRouterCredentialsManager.defaultIndexingModel,
            indexingChoice: Binding(get: { indexingChoice }, set: { indexingChoice = $0; if $0 != "custom" { indexingModel = $0 } }),
            customIndexingModel: $customIndexingModel, applyIndexingModel: { apply(customIndexingModel) { indexingModel = $0 } },
            isRestarting: isRestarting, restartStatus: restartStatus, restartIndexing: restartIndexing,
            describedBy: $describedBy, shortcuts: shortcuts, shortcutsRead: shortcutsRead,
            shortcut: Binding(get: { shortcutID }, set: pickShortcut), shortcutName: shortcutName,
            refreshShortcuts: { Task { await readShortcuts() } }, testShortcut: testShortcut, isTestingShortcut: isTestingShortcut,
            shortcutResult: shortcutResult, shortcutResultIsProblem: shortcutResultIsProblem, activity: activity,
            onlyWhileAway: $onlyWhileAway, appleBudget: $appleBudget
        )
        .onAppear(perform: load)
        // The shortcuts are asked for only when the page shows with Apple picked, and on Refresh.
        .task(id: describedBy) {
            if describedBy == .apple { await readShortcuts() }
            while !Task.isCancelled {
                activity = await describing()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .confirmationDialog("Remove the OpenRouter key?", isPresented: $isRemoving) {
            Button("Remove Key", role: .destructive, action: deleteKey)
        } message: {
            Text("The key is deleted from your keychain. Your settings and descriptions already made stay.")
        }
    }

    private func load() {
        // The second: a key that Retrace kept, which nothing has asked for yet. Neither reads the keychain.
        keyWasRefused = OpenRouterCredentialsManager.keyNeedsPerson || OpenRouterCredentialsManager.earlierKeyWaits
        // A stored "custom" is left over from an earlier picker, not a model.
        if selectedModel == "custom" { selectedModel = OpenRouterConfig.default.model }
        if OpenRouterConfig.popularModels.contains(selectedModel) {
            modelChoice = selectedModel
        } else {
            (modelChoice, customModel) = ("custom", selectedModel)
        }
        if indexingModel == OpenRouterCredentialsManager.defaultIndexingModel {
            indexingChoice = indexingModel
        } else {
            (indexingChoice, customIndexingModel) = ("custom", indexingModel)
        }
    }

    private func apply(_ input: String, _ store: (String) -> Void) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { store(trimmed) }
    }

    private func report(_ message: String, isProblem: Bool = false) {
        (status, statusIsProblem) = (message, isProblem)
    }

    /// macOS may ask the person first, and the window must not freeze meanwhile.
    private func withStoredKey(ifMissing: @escaping @MainActor () -> Void, _ body: @escaping @MainActor (String) -> Void) {
        Task { @MainActor in
            let read = await OpenRouterCredentialsManager.askForKey()
            OpenRouterCredentialsManager.correctStoredFlag(after: read)
            keyWasRefused = read == .refused
            if case .key(let key) = read { body(key) } else if read == .missing { ifMissing() }
        }
    }

    private func saveKey() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try OpenRouterCredentialsManager.saveAPIKey(trimmed)
            (keyInput, keyWasRefused) = ("", false)
            report("Key saved in your keychain.")
        } catch {
            report("Save failed: \(error.localizedDescription)", isProblem: true)
        }
    }

    private func deleteKey() {
        do {
            try OpenRouterCredentialsManager.deleteAPIKey()
            (keyInput, keyWasRefused) = ("", false)
            report("Key removed from your keychain.")
        } catch {
            report("Remove failed: \(error.localizedDescription)", isProblem: true)
        }
    }

    private func testConnection() {
        let typed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            saveKey()
            testConnection(with: typed)
        } else {
            withStoredKey(ifMissing: { report("Enter a key first.", isProblem: true) }, testConnection)
        }
    }

    private func testConnection(with key: String) {
        let chosen = modelChoice == "custom" ? customModel.trimmingCharacters(in: .whitespacesAndNewlines) : selectedModel
        let model = chosen.isEmpty ? OpenRouterConfig.default.model : chosen
        isTesting = true
        status = nil
        Task { @MainActor in
            do {
                if try await OpenRouterClient().testConnection(apiKey: key, model: model) {
                    report("Connection works with \(model).")
                } else {
                    report("Connection check failed.", isProblem: true)
                }
            } catch {
                report(error.localizedDescription, isProblem: true)
            }
            isTesting = false
        }
    }

    private func pickShortcut(_ id: String) {
        shortcutID = id
        shortcutName = shortcuts.first { $0.id == id }?.name ?? ""
        shortcutResult = nil
    }

    private func readShortcuts() async {
        do {
            shortcuts = try await AppleCloudShortcut().shortcuts()
            shortcutsRead = true
            if let name = shortcuts.first(where: { $0.id == shortcutID })?.name { shortcutName = name }
        } catch {
            (shortcutResult, shortcutResultIsProblem) = ("The list of shortcuts cannot be read. \(error.localizedDescription)", true)
        }
    }

    private func testShortcut() {
        let picked = shortcutID
        isTestingShortcut = true
        shortcutResult = nil
        Task { @MainActor in
            defer { isTestingShortcut = false }
            await readShortcuts()
            guard shortcuts.contains(where: { $0.id == picked }), let picture = AppleCloudTestPicture.jpeg() else { return }
            do {
                let outcome = try await AppleCloudShortcut().describe([.init(frameID: 0, jpegData: picture)], shortcut: picked)
                // Only a Test that works lifts a wait for Apple's limit.
                AppleDailyLimit.store(nil, in: settingsStore)
                (shortcutResult, shortcutResultIsProblem) = ("It works. It saw: \(outcome.parsed.first?.description ?? "")", false)
            } catch {
                if error as? AppleCloudError == .dailyLimit {
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                    AppleDailyLimit.store(AppleDailyLimit.met(after: AppleDailyLimit.stored(in: settingsStore), nowMs: nowMs), in: settingsStore)
                }
                (shortcutResult, shortcutResultIsProblem) = (error.localizedDescription, true)
            }
        }
    }

    private func restartIndexing() {
        isRestarting = true
        restartStatus = "Restarting and resetting what waits…"
        NotificationCenter.default.post(name: .forceRestartSemanticIndexing, object: nil)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            (isRestarting, restartStatus) = (false, "Restarted.")
            try? await Task.sleep(for: .seconds(3))
            restartStatus = nil
        }
    }
}
