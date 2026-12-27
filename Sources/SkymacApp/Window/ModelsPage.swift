import AppKit
import Recorder
import SkymacLook
import SkymacModel
import SwiftUI

// Who plans and does the work, Apple's model and the owner's own. Only this page adds, lets in and sets them: there is no tool, intent or
// address for it, and skymac's window is off limits to every brain.

struct ModelsHost: View {
    let hub: ModelHub
    var apple: AppleModel?
    var target: String?
    @State private var appleUse = AppleModel.Use.offline
    @State private var appleProblem: AppleChooser.Problem?
    @State private var models: [ModelHub.Info] = []
    @State private var tallies: [String: [ModelJob: Tally]] = [:]
    @State private var problem: String?

    var body: some View {
        ModelsPage(
            models: models, tallies: tallies, problem: problem, target: target,
            appleUse: appleUse, appleProblem: appleProblem,
            setApple: { use in
                apple?.use = use
                appleUse = apple?.use ?? use
            },
            add: { id in attempt { try hub.add(id) } },
            agree: { id, card in attempt { try hub.agree(id, to: card) } },
            set: { setting, job, id in attempt { try hub.set(setting, for: job, of: id) } },
            remove: { id in attempt { try hub.remove(id) } }
        )
        .task {
            while !Task.isCancelled {
                models = hub.models()
                // Read while the page is open: it can change in System Settings, and by Reset All.
                if let apple { (appleUse, appleProblem) = (apple.use, apple.chooser.problem()) }
                // The first time, and after the file starts anew, this reads it. Not on the main thread.
                tallies = await Task.detached { [hub] in hub.comparisons() }.value
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @discardableResult private func attempt(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            problem = nil
            models = hub.models()
            tallies = hub.comparisons()
            return true
        } catch {
            problem = Self.words(error)
            return false
        }
    }

    static func words(_ error: any Error) -> String {
        switch error as? ModelError {
        case .badID: "A name is 1 to 40 of a-z, 0-9 and -."
        case .exists: "There is a model with that name already."
        case .unknown: "That model is no longer there."
        case .cardChanged: "The model changed what it asks for. Read it again."
        case .notOffered: "That cannot be set for this model."
        case .socket: "skymac could not open the socket for your models."
        case nil: "That did not work. \(error.localizedDescription)"
        }
    }
}

/// Plain values, so that it can be drawn without a socket.
struct ModelsPage: View {
    let models: [ModelHub.Info]
    var tallies: [String: [ModelJob: Tally]] = [:]
    var problem: String?
    var target: String?
    var appleUse = AppleModel.Use.offline
    /// Why this Mac has no model of Apple's to ask. Nil if it has one.
    var appleProblem: AppleChooser.Problem?
    var setApple: (AppleModel.Use) -> Void = { _ in }
    var add: (String) -> Bool = { _ in true }
    var agree: (String, ModelCard) -> Void = { _, _ in }
    var set: (JobSetting, ModelJob, String) -> Void = { _, _, _ in }
    var remove: (String) -> Void = { _ in }
    @State private var name = ""
    @State private var removing: String?

    var body: some View {
        SettingsScroll("Models", target: target) {
            PageSection(title: "Claude") {
                Text("It plans and does the work.").fixedSize(horizontal: false, vertical: true)
            }
            .id("models.claude")
            PageSection(title: "Apple's model") {
                SettingNote("macOS has a model of its own. It can say which control you mean when no rule can tell. It runs on this Mac and nothing leaves it. skymac asks you before it presses.")
                SettingRow("When to ask it") {
                    Picker("When to ask it", selection: Binding(get: { appleUse }, set: { setApple($0) })) {
                        ForEach(AppleModel.Use.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).accessibilityLabel("When to ask Apple's model")
                }
                if let appleProblem { Label(Self.words(appleProblem), systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true) }
                SettingNote("Claude gets the request if something on the screen already has exactly the name you said, or the model has no answer. Your own model, set to Use, is asked instead.")
            }
            .id("models.apple")
            PageSection(title: "Your own model") {
                SettingNote("A program of your own can say which control you mean when no rule can tell. skymac then asks you before it presses.")
                ForEach(models) { model in
                    row(model)
                    Divider()
                }
                HStack(spacing: 8) {
                    TextField("Name: a-z, 0-9, -", text: $name).textFieldStyle(.roundedBorder).frame(maxWidth: 220).onSubmit(addNamed).accessibilityLabel("Name of the new model")
                    Button("Add", action: addNamed).disabled(name.isEmpty)
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true) }
                SettingNote("The key ties a connection to your choice. It does not protect against other programs that run as you. Start the model from a terminal without Accessibility and Screen Recording.")
            }
            .id("models.own")
        }
        .alert("Remove “\(removing ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { id in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove(id) }
        } message: { _ in
            Text("Its connection ends, and its key, your choices and what comparing found are deleted.")
        }
    }

    private func addNamed() {
        if !name.isEmpty, add(name) { name = "" }
    }

    private func row(_ model: ModelHub.Info) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingRow(model.id, help: Self.state(model.state)) {
                Button("Remove…") { removing = model.id }.accessibilityLabel("Remove \(model.id)")
            }
            if model.state == .wantsIn, let card = model.card {
                asking(model.id, card)
                // What was agreed to before stays in force while a changed card waits, so it can still be turned off.
                if !model.settings.isEmpty { SettingNote("Until you agree, what you chose before still holds.") }
            }
            ForEach(ModelJob.used.filter { model.settings[$0] != nil }, id: \.self) { job in
                SettingRow(Self.title(job), help: Self.found(job, tallies[model.id]?[job])) {
                    Picker(Self.title(job), selection: Binding(get: { model.settings[job] ?? .off }, set: { set($0, job, model.id) })) {
                        ForEach(job.settings, id: \.self) { Text(Self.title($0)).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).accessibilityLabel("\(Self.title(job)), \(model.id)")
                }
            }
            if model.state != .wantsIn {
                if let card = model.card, card.usable.isEmpty { SettingNote("It has no job that skymac can give it.") }
                if let card = model.card, let unused = Self.unused(card) { SettingNote(unused) }
                if model.state != .connected { start(model.id, model.file) }
            }
        }
    }

    private func asking(_ id: String, _ card: ModelCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What it asks for").font(.callout.weight(.semibold))
            ForEach(card.usable, id: \.self) { Text("Job: \(Self.title($0).lowercased()), at first only compared").fixedSize(horizontal: false, vertical: true) }
            if let unused = Self.unused(card) { Text(unused).fixedSize(horizontal: false, vertical: true) }
            if card.usable.isEmpty { Text("It has no job that skymac can give it.") }
            Text("Wants to see: \(Self.senses(card))").fixedSize(horizontal: false, vertical: true)
            Label(Self.place(card.place), systemImage: card.place == .hosted ? "exclamationmark.triangle.fill" : "desktopcomputer")
            Text("It can read what is in your windows while it works.").fixedSize(horizontal: false, vertical: true)
            Text("It also gets what you ask skymac, in your words.").fixedSize(horizontal: false, vertical: true)
            Text("Once you agree, start it again.").fixedSize(horizontal: false, vertical: true)
            AgreeButton(label: "Agree to what \(id) asks for", agree: { agree(id, card) }).id(Self.stamp(card))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
    }

    private func start(_ id: String, _ file: URL) -> some View {
        let command = Self.command(file)
        return VStack(alignment: .leading, spacing: 4) {
            SettingNote("Start it in a terminal. In ml/model-kit, this starts the example; put your own module in its place. Its card's id must be \(id).")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: command).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .accessibilityLabel("Copy the command for \(id)")
            }
        }
    }

    // MARK: Words

    static func title(_ use: AppleModel.Use) -> String {
        switch use {
        case .off: "Off"
        case .offline: "Only without internet"
        case .use: "Use"
        }
    }

    static func words(_ problem: AppleChooser.Problem) -> String {
        switch problem {
        case .intelligenceOff: "It is not asked: Apple Intelligence is off."
        case .cannotRun: "It is not asked: this Mac cannot run it."
        case .notReady: "It is not asked: it is not ready yet."
        }
    }

    /// The path is quoted for the shell. It never holds the key.
    static func command(_ file: URL) -> String {
        "SKYMAC_MODEL='\(file.path.replacing("'", with: "'\\''"))' uv run python -m model_kit.stub"
    }

    static func state(_ state: ModelHub.State) -> String {
        switch state {
        case .neverConnected: "Never connected"
        case .wantsIn: "Wants to be let in"
        case .connected: "Connected"
        case .notConnected: "Not connected"
        }
    }

    static func title(_ job: ModelJob) -> String {
        switch job {
        case .route: "Deciding who takes a request"
        case .choose: "Picking the control you mean"
        case .ground: "Finding a place in a picture"
        case .plan: "Planning the steps"
        case .judge: "Judging a step"
        case .answer: "Answering"
        case .control: "Controlling an app"
        }
    }

    static func title(_ setting: JobSetting) -> String {
        switch setting {
        case .off: "Off"
        case .compare: "Compare only"
        case .use: "Use"
        }
    }

    /// Choosing is compared with skymac's rules, and planning with Claude.
    static func found(_ job: ModelJob, _ tally: Tally?) -> String {
        guard let tally, tally.of > 0 else { return "Nothing compared yet" }
        return "\(job == .plan ? "Same step as Claude" : "Same as skymac") \(tally.same) of \(tally.of) times"
    }

    static func unused(_ card: ModelCard) -> String? {
        let unused = ModelJob.allCases.filter { card.jobs.contains($0) && !ModelJob.used.contains($0) }.map { title($0).lowercased() }
        return unused.isEmpty ? nil : "Not used by skymac yet: \(unused.joined(separator: ", "))."
    }

    static func senses(_ card: ModelCard) -> String {
        let words = ModelSense.allCases.filter(card.senses.contains).map { sense in
            switch sense {
            case .elements: "the controls in your windows: their names, what is in them and where they are"
            case .image: "pictures of windows (skymac sends none yet)"
            case .frames: "a stream of pictures (skymac sends none yet)"
            case .audio: "sound (skymac sends none yet)"
            case .pointer: "where the pointer is (skymac does not send it yet)"
            }
        }
        return words.isEmpty ? "nothing." : words.joined(separator: "; ") + "."
    }

    static func place(_ place: ModelPlace) -> String {
        switch place {
        case .thisMac: "Says it runs on this Mac"
        case .iPhone: "Says it runs on an iPhone"
        case .hosted: "Says it sends what it sees to a server"
        }
    }

    private static func stamp(_ card: ModelCard) -> String {
        "\(card.id) \(card.jobs.map(\.rawValue).sorted()) \(card.senses.map(\.rawValue).sorted()) \(card.place.rawValue)"
    }
}

/// Only a person's own click agrees, and not one that was on its way when the card came.
private struct AgreeButton: View {
    let label: String
    let agree: () -> Void
    @State private var shown = Date.now

    var body: some View {
        RealClickButton(title: "Agree", label: label) {
            if shown.timeIntervalSinceNow <= -0.6 { agree() }
        }
        .frame(width: 100, height: 30)
    }
}
