import SwiftUI
import RecorderShared
import RecorderSearch

public struct OpenRouterSettingsView: View {
    @AppStorage("openRouterEnabled", store: settingsStore) private var isEnabled: Bool = false
    @AppStorage(OpenRouterCredentialsManager.selectedModelDefaultsKey, store: settingsStore) private var selectedModel: String = "anthropic/claude-3.5-sonnet"
    @AppStorage(OpenRouterCredentialsManager.maxContextFramesDefaultsKey, store: settingsStore) private var maxContextFrames: Double = 25
    @AppStorage("openRouterTemperature", store: settingsStore) private var temperature: Double = 0.2

    @AppStorage(OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey, store: settingsStore) private var isSemanticIndexingEnabled: Bool = false
    @AppStorage(OpenRouterCredentialsManager.indexingModelDefaultsKey, store: settingsStore) private var indexingModel: String = OpenRouterCredentialsManager.defaultIndexingModel
    @State private var customIndexingModelInput: String = ""
    @State private var isCustomIndexingModel: Bool = false
    // Same sentinel-decoupling fix as `selectedModelPickerTag` above.
    @State private var indexingModelPickerTag: String = ""
    @State private var isRestartingIndexing: Bool = false
    @State private var restartStatusMessage: String? = nil

    @State private var apiKeyInput: String = ""
    @State private var hasStoredKey: Bool = false
    @State private var keyWasRefused: Bool = false
    @State private var isShowingKey: Bool = false
    @State private var isTestingConnection: Bool = false
    @State private var testStatusMessage: String? = nil
    @State private var testStatusIsError: Bool = false
    @State private var customModelInput: String = ""
    @State private var isCustomModel: Bool = false
    // Drives the Picker's `selection` — deliberately NOT the same storage as `selectedModel`.
    // Binding the Picker directly to the @AppStorage value meant selecting "Custom Model..."
    // wrote the literal sentinel string "custom" straight into the stored model slug (and if
    // the user closed Settings before clicking Apply, "custom" would be sent to OpenRouter
    // verbatim on every request). It also meant that once Apply *did* write a real custom slug,
    // the Picker's selection matched no tag and rendered blank on reopen. This sentinel is
    // local UI state only; `selectedModel` is written to exactly once, by Apply.
    @State private var selectedModelPickerTag: String = ""

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Header Card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.recorderAccentWash)
                            .frame(width: 40, height: 40)
                        RecorderSymbol("sparkles", size: 18, weight: .semibold)
                            .foregroundColor(.recorderAccent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenRouter & AI Search")
                            .font(.recorderTitle2)
                            .foregroundColor(.recorderInk)
                        Text("Granular AI search, natural language queries, and timeline Q&A with any LLM")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                    }
                }
            }
            .padding(.bottom, 4)

            // Master Enable Toggle
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable AI Granular Search")
                            .font(.recorderBodyMedium)
                            .foregroundColor(.recorderPrimary)
                        Text("Synthesize answers across screen history using OpenRouter models")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                    }

                    Spacer(minLength: 12)

                    Toggle("", isOn: $isEnabled)
                        .labelsHidden()
                        .toggleStyle(RecorderSwitchStyle())
                        .accessibilityLabel("Enable AI Granular Search")
                }
            }
            .recorderCard()

            // API Key Section
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("API Configuration")
                        .font(.recorderHeadline)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    Button(action: {
                        if let url = URL(string: "https://openrouter.ai/keys") {
                            NSWorkspace.shared.open(url)
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text("Get API Key")
                                .font(.recorderCaptionMedium)
                            RecorderSymbol("arrow.up.right", size: 10, label: "")
                        }
                        .foregroundColor(.recorderAccent)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("OpenRouter API Key")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)

                    HStack(spacing: 8) {
                        if isShowingKey {
                            TextField("sk-or-v1-...", text: $apiKeyInput)
                                .textFieldStyle(.plain)
                                .font(.recorderMono)
                                .foregroundColor(.recorderInk)
                                .padding(10)
                                .background(Color.recorderSurface)
                                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))
                                .onSubmit {
                                    saveKey()
                                }
                        } else {
                            SecureField(hasStoredKey ? "••••••••••••••••••••••••••••••••" : "sk-or-v1-...", text: $apiKeyInput)
                                .textFieldStyle(.plain)
                                .font(.recorderMono)
                                .foregroundColor(.recorderInk)
                                .padding(10)
                                .background(Color.recorderSurface)
                                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))
                                .onSubmit {
                                    saveKey()
                                }
                        }

                        Button(action: toggleKeyVisibility) {
                            RecorderSymbol(isShowingKey ? "eye.slash" : "eye", size: 13)
                                .foregroundColor(.recorderSecondary)
                                .frame(width: 36, height: 36)
                                .background(Color.recorderSurface)
                                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isShowingKey ? "Hide API key" : "Show API key")
                        .help(isShowingKey ? "Hide API key" : "Show API key")

                        if hasStoredKey || !apiKeyInput.isEmpty {
                            Button(action: copyKey) {
                                RecorderSymbol("doc.on.doc", size: 13)
                                    .foregroundColor(.recorderSecondary)
                                    .frame(width: 36, height: 36)
                                    .background(Color.recorderSurface)
                                    .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Copy API key")
                            .help("Copy API key to clipboard")
                        }

                        Button(action: saveKey) {
                            Text("Save")
                        }
                        .buttonStyle(RecorderButtonStyle(.primary))
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if hasStoredKey {
                            Button(action: deleteKey) {
                                RecorderSymbol("trash", size: 13)
                                    .foregroundColor(.recorderCritical.opacity(0.8))
                                    .frame(width: 36, height: 36)
                                    .background(Color.recorderSurface)
                                    .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete API key")
                            .help("Delete API key from Keychain")
                        }
                    }

                    if keyWasRefused {
                        HStack(spacing: 6) {
                            RecorderSymbol("exclamationmark.triangle.fill", size: 11)
                                .foregroundColor(.recorderWarningText)
                            Text("Your key is saved, but macOS did not let skymac read it. Press Test API Connection and allow it when macOS asks.")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                        .padding(.top, 2)
                    } else if hasStoredKey {
                        HStack(spacing: 6) {
                            RecorderSymbol("checkmark.shield.fill", size: 11)
                                .foregroundColor(.recorderGood)
                            Text("API Key is securely saved in macOS Keychain")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                        .padding(.top, 2)
                    }
                }

                // Test Connection Button
                HStack(spacing: 12) {
                    Button(action: testConnection) {
                        HStack(spacing: 6) {
                            if isTestingConnection {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .frame(width: 14, height: 14)
                            } else {
                                RecorderSymbol("bolt.horizontal.fill", size: 11)
                            }
                            Text("Test API Connection")
                        }
                    }
                    .buttonStyle(RecorderButtonStyle(.secondary))
                    .disabled(isTestingConnection || (!hasStoredKey && apiKeyInput.isEmpty))

                    if let message = testStatusMessage {
                        HStack(spacing: 6) {
                            RecorderSymbol(testStatusIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill", size: 13)
                                .foregroundColor(testStatusIsError ? .recorderWarningText : .recorderGood)
                            Text(message)
                                .font(.recorderCaption)
                                .foregroundColor(.recorderPrimary)
                        }
                    }
                }
            }
            .recorderCard()

            // Model Selection
            VStack(alignment: .leading, spacing: 16) {
                Text("Model Selection")
                    .font(.recorderHeadline)
                    .foregroundColor(.recorderPrimary)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Selected Model")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)

                    Picker("", selection: $selectedModelPickerTag) {
                        ForEach(OpenRouterConfig.popularModels, id: \.self) { modelName in
                            Text(modelName).tag(modelName)
                        }
                        Text("Custom Model...").tag("custom")
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: selectedModelPickerTag) { newValue in
                        isCustomModel = (newValue == "custom")
                        if newValue != "custom" {
                            selectedModel = newValue
                        }
                    }

                    if isCustomModel || !OpenRouterConfig.popularModels.contains(selectedModel) {
                        HStack {
                            TextField("Enter any OpenRouter model slug (e.g. qwen/qwen-2.5-72b-instruct)", text: $customModelInput)
                                .textFieldStyle(.plain)
                                .font(.recorderMono)
                                .foregroundColor(.recorderInk)
                                .padding(10)
                                .background(Color.recorderSurface)
                                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))

                            Button("Apply") {
                                let trimmed = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty {
                                    selectedModel = trimmed
                                }
                            }
                            .buttonStyle(RecorderButtonStyle(.secondary))
                        }
                        .padding(.top, 4)
                    }
                }

                Divider().overlay(Color.recorderBorder)

                // Granular Context Window
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Context Window Size")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                        Spacer()
                        Text("\(Int(maxContextFrames)) frames")
                            .font(.recorderMonoSmall)
                            .monospacedDigit()
                            .foregroundColor(.recorderInk)
                    }

                    Slider(value: $maxContextFrames, in: 5...50, step: 5)
                        .tint(.recorderAccent)

                    Text("Number of highest-relevance OCR frames passed into the model prompt.")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)
                }

                Divider().overlay(Color.recorderBorder)

                // Temperature Slider
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Temperature (Creativity vs Determinism)")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                        Spacer()
                        Text(String(format: "%.1f", temperature))
                            .font(.recorderMonoSmall)
                            .monospacedDigit()
                            .foregroundColor(.recorderInk)
                    }

                    Slider(value: $temperature, in: 0.0...1.0, step: 0.1)
                        .tint(.recorderAccent)

                    Text("Lower values (0.0 - 0.3) provide more factual, grounded citations.")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)
                }
            }
            .recorderCard()

            // AI Visual Semantic Indexing
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable AI Visual Indexing")
                            .font(.recorderHeadline)
                            .foregroundColor(.recorderPrimary)
                        Text("Processes frames in two stages: fast on-device Apple Intelligence baseline indexing (unlimited, zero network requests) followed by deep visual multi-layer cross-referencing (self-limited to 600 requests/day). Direct searches in the timeline have an independent dedicated quota of 100 requests/day. Screenshots from apps excluded from OCR are never sent.")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                    }

                    Spacer(minLength: 12)

                    Toggle("", isOn: $isSemanticIndexingEnabled)
                        .labelsHidden()
                        .toggleStyle(RecorderSwitchStyle())
                        .accessibilityLabel("Enable AI Visual Indexing")
                }

                if isSemanticIndexingEnabled {
                    Divider().overlay(Color.recorderBorder)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Indexing Model (must support image input)")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)

                        Picker("", selection: $indexingModelPickerTag) {
                            Text("NVIDIA Nemotron 3 Nano Omni (free, vision)").tag(OpenRouterCredentialsManager.defaultIndexingModel)
                            Text("Custom Model...").tag("custom")
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onChange(of: indexingModelPickerTag) { newValue in
                            isCustomIndexingModel = (newValue == "custom")
                            if newValue != "custom" {
                                indexingModel = newValue
                            }
                        }

                        if isCustomIndexingModel || indexingModel != OpenRouterCredentialsManager.defaultIndexingModel {
                            HStack {
                                TextField("Enter a vision-capable OpenRouter model slug", text: $customIndexingModelInput)
                                    .textFieldStyle(.plain)
                                    .font(.recorderMono)
                                    .foregroundColor(.recorderInk)
                                    .padding(10)
                                    .background(Color.recorderSurface)
                                    .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).stroke(Color.recorderBorderStrong, lineWidth: 1))

                                Button("Apply") {
                                    let trimmed = customIndexingModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !trimmed.isEmpty {
                                        indexingModel = trimmed
                                    }
                                }
                                .buttonStyle(RecorderButtonStyle(.secondary))
                            }
                            .padding(.top, 4)
                        }
                    }

                    Divider().overlay(Color.recorderBorder)

                    HStack(spacing: 12) {
                        Button(action: {
                            isRestartingIndexing = true
                            restartStatusMessage = "Restarting and resetting backlog..."
                            NotificationCenter.default.post(name: .forceRestartSemanticIndexing, object: nil)
                            Task {
                                try? await Task.sleep(for: .seconds(1), clock: .continuous)
                                await MainActor.run {
                                    isRestartingIndexing = false
                                    restartStatusMessage = "AI indexing restarted & backlog reset"
                                }
                                try? await Task.sleep(for: .seconds(3), clock: .continuous)
                                await MainActor.run {
                                    if restartStatusMessage == "AI indexing restarted & backlog reset" {
                                        restartStatusMessage = nil
                                    }
                                }
                            }
                        }) {
                            HStack(spacing: 6) {
                                if isRestartingIndexing {
                                    ProgressView()
                                        .scaleEffect(0.6)
                                        .frame(width: 14, height: 14)
                                } else {
                                    RecorderSymbol("arrow.clockwise", size: 11, weight: .semibold, label: "")
                                }
                                Text(isRestartingIndexing ? "Restarting…" : "Force Restart Indexing")
                            }
                        }
                        .buttonStyle(RecorderButtonStyle(.secondary))
                        .disabled(isRestartingIndexing)
                        .help("Clears rate-limit backoff, resets stalled frames to pending, and immediately triggers an indexing cycle")

                        if let msg = restartStatusMessage {
                            Text(msg)
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                    }
                }
            }
            .recorderCard()
        }
        .onAppear {
            loadKeyStatus()
        }
    }

    /// macOS may ask the person first, and the window must not freeze meanwhile.
    private func withStoredKey(ifMissing: @escaping @MainActor () -> Void = {}, _ body: @escaping @MainActor (String) -> Void) {
        Task { @MainActor in
            let read = await OpenRouterCredentialsManager.askForKey()
            OpenRouterCredentialsManager.correctStoredFlag(after: read)
            hasStoredKey = read != .missing
            keyWasRefused = read == .refused
            if case .key(let key) = read { body(key) } else if read == .missing { ifMissing() }
        }
    }

    private func loadKeyStatus() {
        withStoredKey { _ in }
        // A persisted literal `"custom"` is the stale picker sentinel from before the Picker/
        // @AppStorage decoupling fix, not a real (if unrecognized) model slug — treating it as
        // one would populate the text field with the word "custom" and, if the user hits Apply
        // without editing it, re-persist the same broken value forever. Reset to a real default.
        if selectedModel == "custom" {
            selectedModel = "anthropic/claude-3.5-sonnet"
        }
        if OpenRouterConfig.popularModels.contains(selectedModel) {
            selectedModelPickerTag = selectedModel
        } else {
            isCustomModel = true
            customModelInput = selectedModel
            selectedModelPickerTag = "custom"
        }

        if indexingModel == OpenRouterCredentialsManager.defaultIndexingModel {
            indexingModelPickerTag = OpenRouterCredentialsManager.defaultIndexingModel
        } else {
            isCustomIndexingModel = true
            customIndexingModelInput = indexingModel
            indexingModelPickerTag = "custom"
        }
    }

    private func toggleKeyVisibility() {
        isShowingKey.toggle()
        if isShowingKey && apiKeyInput.isEmpty && hasStoredKey {
            withStoredKey { stored in
                if isShowingKey, apiKeyInput.isEmpty { apiKeyInput = stored }
            }
        }
    }

    private func copyKey() {
        if apiKeyInput.isEmpty { withStoredKey(copy) } else { copy(apiKeyInput) }
    }

    private func copy(_ key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        testStatusMessage = "API Key copied to clipboard"
        testStatusIsError = false
    }

    private func saveKey() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try OpenRouterCredentialsManager.saveAPIKey(trimmed)
            hasStoredKey = true
            keyWasRefused = false
            testStatusMessage = "API Key saved securely to Keychain ✓"
            testStatusIsError = false
        } catch {
            testStatusMessage = "Save failed: \(error.localizedDescription)"
            testStatusIsError = true
        }
    }

    private func deleteKey() {
        do {
            try OpenRouterCredentialsManager.deleteAPIKey()
            hasStoredKey = false
            keyWasRefused = false
            apiKeyInput = ""
            testStatusMessage = "API Key removed from Keychain."
            testStatusIsError = false
        } catch {
            testStatusMessage = "Delete failed: \(error.localizedDescription)"
            testStatusIsError = true
        }
    }

    private func testConnection() {
        let trimmedInput = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInput.isEmpty {
            saveKey()
            testConnection(with: trimmedInput)
        } else {
            withStoredKey(ifMissing: {
                testStatusMessage = "Please enter an API Key first"
                testStatusIsError = true
            }, testConnection)
        }
    }

    private func testConnection(with key: String) {
        let model = (selectedModel == "custom" || isCustomModel) ? customModelInput.trimmingCharacters(in: .whitespacesAndNewlines) : selectedModel
        isTestingConnection = true
        testStatusMessage = nil

        Task {
            let client = OpenRouterClient()
            do {
                let success = try await client.testConnection(apiKey: key, model: model.isEmpty ? "anthropic/claude-3.5-sonnet" : model)
                await MainActor.run {
                    isTestingConnection = false
                    if success {
                        testStatusMessage = "Connection verified successfully ✓ (\(model))"
                        testStatusIsError = false
                    } else {
                        testStatusMessage = "Connection check failed."
                        testStatusIsError = true
                    }
                }
            } catch {
                await MainActor.run {
                    isTestingConnection = false
                    testStatusMessage = error.localizedDescription
                    testStatusIsError = true
                }
            }
        }
    }
}
