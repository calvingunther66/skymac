import Recorder
import SkymacControl
import SkymacMemory
import SkymacModel
import SwiftUI

/// What the window needs of the app.
struct WindowServices {
    let journal: Journal
    var skills = SkillStore()
    var history = History()
    var settings: VoiceSettings?
    /// The natural voice's download, and the button to hear the chosen voice.
    var voiceFiles: VoiceFiles?
    var hearVoice: () -> Void = {}
    var island: () -> Island = { Island() }
    var stop: () -> Void = {}
    var watch: () -> Void = {}
    var islandChanged: () -> Void = {}
    /// While details are on the screen, the window is left out of the history.
    var keepOut: (Bool) -> Void = { _ in }
    /// Whether a request runs.
    var isBusy: () -> Bool = { false }
    /// The next request goes on with that conversation. False while one runs.
    var resume: (UUID) -> Bool = { _ in false }
    /// Stored conversations were cleared or removed.
    var forgot: () async -> Void = {}
    var models: ModelHub?
    var apple: AppleModel?
    /// Whether outside use is on, and whether it was on before skymac last started.
    var letsOutside: () -> Bool = { false }
    var remindsOfOutside: () -> Bool = { false }
    /// Turns outside use on or off. False if it could not be turned on.
    var setLetsOutside: (Bool) -> Bool = { _ in false }
    /// Whether it is on again after the next start, and the person's "Keep It On". False if it was not kept on.
    var staysOutside: () -> Bool = { false }
    var keepOutside: () async -> Bool = { false }
    /// Whether a Stop holds back what comes from outside, and the person's "Let it go on".
    var isOutsideHeld: () -> Bool = { false }
    var letOutsideGoOn: () -> Void = {}
    /// The person's "Bring it here", and their turning off of work out of sight.
    var bringHere: () -> Void = {}
    var stopWorkingOutOfSight: () -> Void = {}
    /// The person's End of extra access, and their switch for asking for more.
    var endAccess: () -> Void = {}
    /// The person's Show Files, for the folder of the commands.
    var showFiles: () -> Void = {}
    /// The folder that an entry of Activity names by its id, and the person's Show Files there.
    var keptFiles: (String) -> Hands.KeptFiles? = { _ in nil }
    var showKeptFiles: (String) -> Void = { _ in }
    var asksForMore: () -> Bool = { true }
    var setAsksForMore: (Bool) -> Void = { _ in }
    /// The person's End and "Bring it here" for one task beside.
    var endTask: (String) -> Void = { _ in }
    var bringTaskHere: (String) -> Void = { _ in }
    /// The clipboard history of the notch: what it can do now, their switch, and Clear now.
    var clipboard: () -> ClipState = { .off }
    var keepClipboard: (Bool) -> Void = { _ in }
    var clearClipboard: () -> Void = {}
    /// "Clear the shelf". It says why if something stays.
    var clearShelf: () -> String? = { nil }
    /// The notch's calendar: what the Notch page shows of it, its switch, and a calendar that was switched.
    var nextEvents: () -> NextEvents = { NextEvents() }
    var showNextEvents: (Bool, @escaping @MainActor @Sendable () -> Void) -> Void = { _, _ in }
    var dayChanged: () -> Void = {}
}

private struct ClaudeHost: View {
    let services: WindowServices
    var target: String?
    @State private var isOn = false
    @State private var wasOn = false
    @State private var asks = true
    @State private var stays = false

    var body: some View {
        ClaudePage(
            lastAnswer: services.journal.entries.first { $0.by == .claude && $0.ending == .done }?.ended, target: target,
            letsOutside: isOn, outsideWasOn: wasOn,
            setOutside: {
                defer { refresh() }
                return services.setLetsOutside($0)
            },
            staysOutside: stays,
            keepOutside: {
                defer { refresh() }
                return await services.keepOutside()
            },
            asksForMore: asks,
            setAsksForMore: {
                services.setAsksForMore($0)
                refresh()
            }
        )
        .task {
            await services.journal.load()
            // Reset All turns it off too.
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        (isOn, wasOn, asks, stays) = (services.letsOutside(), services.remindsOfOutside(), services.asksForMore(), services.staysOutside())
    }
}

/// The page that is shown, and only that one, so that nothing runs for the others.
struct PageHost: View {
    @Bindable var model: WindowModel
    let services: WindowServices

    var body: some View {
        switch model.page {
        case .now: NowHost(model: model, services: services)
        case .activity: ActivityHost(model: model, services: services)
        case .skills: SkillsHost(services: services)
        case .history: HistoryHost(model: model, history: services.history)
        case .health: RecorderScreen(content: .health)
        case .voice:
            if let settings = services.settings { VoicePage(settings: settings, voiceFiles: services.voiceFiles, hear: services.hearVoice, target: model.target, islandChanged: services.islandChanged) }
        case .notch:
            NotchPage(target: model.target, changed: services.islandChanged, clipboard: services.clipboard, keepClipboard: services.keepClipboard, clearClipboard: services.clearClipboard, clearShelf: services.clearShelf, nextEvents: services.nextEvents, showNextEvents: services.showNextEvents, dayChanged: services.dayChanged)
        case .claude: ClaudeHost(services: services, target: model.target)
        case .models:
            if let hub = services.models { ModelsHost(hub: hub, apple: services.apple, target: model.target) }
        case .safety: SafetyPage(target: model.target, turnedOff: services.stopWorkingOutOfSight)
        case .permissions: PermissionsView()
        // One branch for all of them, so that the settings stay as they are from tab to tab.
        case .recording, .privacy, .storage, .power, .tags, .ai, .general, .advanced:
            if let tab = model.page.recorderTab { RecorderScreen(content: .settings(tab, target: model.target)) }
        }
    }
}

private struct NowHost: View {
    let model: WindowModel
    let services: WindowServices
    @State private var state = NowState()
    @State private var facts = Need.Facts()
    @State private var history = HistoryLine()
    @State private var reports = CrashReports()
    @State private var isHeld = false

    var body: some View {
        NowPage(
            state: state, needs: Need.needs(facts), today: DaySummary(services.journal.entries, on: .now),
            recent: Array(services.journal.entries.prefix(5)), history: history,
            stop: services.stop, go: { model.go($0) }, act: act, putAway: putAway,
            openEntry: { entry in
                model.go(.activity)
                model.openRows = [entry.id]
            },
            pause: { RecorderHost.shared.pauseRecording(for: $0) }, record: { RecorderHost.shared.startRecording() },
            timeline: { RecorderHost.shared.showTimeline() }, isHeld: isHeld,
            letGoOn: {
                services.letOutsideGoOn()
                isHeld = services.isOutsideHeld()
            },
            bringHere: {
                services.bringHere()
                state = NowState(services.island())
            },
            endAccess: {
                services.endAccess()
                state = NowState(services.island())
            },
            showFiles: services.showFiles,
            endTask: {
                services.endTask($0)
                state = NowState(services.island())
            },
            bringTaskHere: {
                services.bringTaskHere($0)
                state = NowState(services.island())
            }
        )
        .task {
            await services.journal.load()
            var seconds = 0
            var isSized = false, askedAboutLogin = false, hasLooked = false
            while !Task.isCancelled {
                refresh(checksDisk: seconds % 30 == 0)
                if !isSized, RecorderHost.shared.state == .ready {
                    isSized = true
                    history.bytes = await RecorderHost.shared.historySize()
                }
                if seconds % 5 == 0 {
                    facts.textStopped = await RecorderHost.shared.hasTextReadingStopped()
                    facts.recordingEnded = await RecorderHost.shared.hasStoppedByItself()
                }
                // These read report files and count the hours recorded, so not often.
                if seconds % 60 == 0 || !hasLooked, RecorderHost.shared.state != .starting {
                    hasLooked = true
                    await lookAtReports()
                }
                if !askedAboutLogin, RecorderHost.shared.state == .ready {
                    askedAboutLogin = true
                    facts.remindsOfLogin = await RecorderHost.shared.remindsToOpenAtLogin()
                }
                // Once they have allowed it in Login Items. It does nothing while they have not.
                if facts.restartNotAllowed, seconds % 30 == 29 { await RecorderHost.shared.retryRestartAfterCrash() }
                seconds += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func lookAtReports() async {
        reports = await RecorderHost.shared.crashReports()
        (facts.crashed, facts.recoveryFailed) = (reports.hasCrash, reports.hasFailedRecovery)
    }

    private func act(_ need: Need) {
        let recorder = RecorderHost.shared
        switch need {
        case .crashed, .recoveryFailed:
            recorder.showReport(of: reports, isRecovery: need == .recoveryFailed)
            putAway(need)
        case .restartNotAllowed: recorder.openLoginItems()
        case .restartOff: Task { await recorder.retryRestartAfterCrash() }
        case .openAtLogin:
            recorder.openAtLogin()
            facts.remindsOfLogin = false
        default: break
        }
    }

    private func putAway(_ need: Need) {
        switch need {
        case .crashed, .recoveryFailed:
            RecorderHost.shared.putAwayReport(of: reports, isRecovery: need == .recoveryFailed)
            Task { await lookAtReports() }
        case .openAtLogin:
            RecorderHost.shared.stopRemindingToOpenAtLogin()
            facts.remindsOfLogin = false
        default: break
        }
    }

    private func refresh(checksDisk: Bool) {
        let recorder = RecorderHost.shared
        state = NowState(services.island())
        isHeld = services.isOutsideHeld()
        if case .failed = recorder.state { facts.historyFailed = true } else { facts.historyFailed = false }
        facts.hasAccessibility = Permission.accessibility.isGranted
        facts.hasScreenRecording = Permission.screenRecording.isGranted
        facts.hasMicrophone = Permission.microphone.isGranted
        facts.hasInputMonitoring = Permission.inputMonitoring.isGranted
        facts.recordsClicks = recorder.recordsClicks
        facts.hasClaude = ClaudeCode.program != nil
        facts.outsideWaits = services.remindsOfOutside()
        facts.recordingInterrupted = recorder.isInterrupted
        let restart = recorder.restartAfterCrash
        (facts.restartNotAllowed, facts.restartOff) = (restart == .needsApproval, restart == .failed)
        if checksDisk { facts.storageFull = recorder.isStorageNearlyFull }
        history.recording =
            switch recorder.state {
            case .starting: .starting
            case .failed: .closed
            case .ready where recorder.isInterrupted: .interrupted
            case .ready where recorder.isRecording: .on(since: recorder.recordingSince)
            case .ready: recorder.pauseRemaining.map { HistoryLine.Recording.paused(secondsLeft: $0) } ?? .off
            }
    }
}

private struct ActivityHost: View {
    @Bindable var model: WindowModel
    let services: WindowServices
    @State private var stored: [SessionFiles.Kept] = []
    @State private var continuable: Set<UUID> = []
    @State private var message: String?
    @State private var files: [String: Hands.KeptFiles] = [:]

    /// What makes it look again at what is kept.
    private struct Stamp: Equatable {
        var count: Int
        var open: Set<UUID>
    }

    var body: some View {
        let journal = services.journal, lock = services.journal.details
        ActivityPage(
            entries: journal.entries,
            access: DetailAccess(
                state: lock.state, showsFreely: lock.showsFreely, isTurning: journal.isTurning, details: { lock.details(of: $0) },
                // Only these and Continue ever ask, and only when the person uses them.
                show: { Task { _ = await lock.unlock() } }, turn: { on in Task { _ = await journal.setShowsFreely(on) } },
                continuable: continuable, resume: { resume($0) }),
            clear: {
                model.openRows = []
                Task {
                    await journal.clear()
                    await services.forgot()
                    await look()
                }
            },
            open: $model.openRows, keeps: journal.keepsDays, stored: stored,
            keep: { days in
                Task {
                    await journal.setKeeps(days)
                    await look()
                }
            },
            remove: { id in
                Task {
                    if await journal.sessions?.remove(id) == false { message = "That conversation is in use. Try again in a moment." }
                    await services.forgot()
                    await look()
                }
            },
            files: files, showFiles: services.showKeptFiles
        )
        .task(id: Stamp(count: journal.entries.count, open: model.openRows)) {
            await journal.load()
            await look()
            // A command ends, the mark is put on, a folder is deleted: looked at again while a row with files is open.
            repeat {
                lookAtFiles()
                try? await Task.sleep(for: .seconds(1))
            } while !Task.isCancelled && !files.isEmpty
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {}
        // Before any detail is drawn, and whether or not a row is open.
        .onChange(of: lock.state, initial: true) { services.keepOut(lock.state == .open) }
        .onDisappear {
            lock.lock()
            services.keepOut(false)
        }
    }

    private func lookAtFiles() {
        var found: [String: Hands.KeptFiles] = [:]
        for entry in services.journal.entries where model.openRows.contains(entry.id) {
            for folder in entry.commandFolders ?? [] { found[folder] = services.keptFiles(folder) }
        }
        if found != files { files = found }
    }

    private func look() async {
        guard let sessions = services.journal.sessions else { return }
        stored = await sessions.kept()
        var there = Set(stored.map(\.id))
        // One that is not put away yet can be gone on with too.
        for entry in services.journal.entries where model.openRows.contains(entry.id) {
            if let id = entry.session, await sessions.isThere(id) { there.insert(id) }
        }
        // One from outside is not gone on with here.
        continuable = there.subtracting(services.journal.entries.filter { $0.origin == .outside }.compactMap(\.session))
    }

    /// Unlocks as Show Details does, puts the files back and makes the next request go on there.
    private func resume(_ id: UUID) {
        // The row says that it is sealing.
        guard !services.journal.isTurning else { return }
        let busy = "Continue when the running request is done."
        guard !services.journal.entries.contains(where: { $0.origin == .outside && $0.session == id }) else {
            message = "That conversation began outside skymac. Your requests are kept apart from it."
            return
        }
        guard !services.isBusy() else {
            message = busy
            return
        }
        Task {
            guard let sessions = services.journal.sessions, await services.journal.details.unlockAnew() else { return }
            switch await sessions.giveBack(id) {
            case .given:
                message = services.resume(id)
                    ? "Your next request goes on with that conversation, if you make it within ten minutes. It is sent to Claude again and uses your plan."
                    : busy
            case .gone: message = "skymac no longer has that conversation."
            case .locked: message = "It could not be opened on this Mac."
            case .damaged: message = "What skymac kept of it is damaged."
            case .occupied: message = "Claude Code has other files in its place, so nothing was changed."
            case .failed: message = "It could not be put back. Nothing was changed."
            }
        }
    }
}

private struct SkillsHost: View {
    let services: WindowServices
    @State private var skills: [Skill] = []
    @State private var problem: String?

    var body: some View {
        SkillsPage(
            skills: skills, uses: SkillUse.uses(services.journal.entries), keeps: services.journal.keepsDays, problem: problem,
            trash: { skill in
                do {
                    try services.skills.remove(skill.id)
                    (skills, problem) = (services.skills.all(), nil)
                } catch { problem = error.localizedDescription }
            },
            watch: services.watch
        )
        // Claude can add one while this is open.
        .task {
            await services.journal.load()
            while !Task.isCancelled {
                let now = services.skills.all()
                if now != skills { skills = now }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// The recorder's dashboard, or in its place what is recorded and who may read it. Each gets the whole page.
private struct HistoryHost: View {
    let model: WindowModel
    let history: History
    /// What they chose here. Until then the dashboard, unless they asked for History… or Claude may not look.
    @State private var chosen: Bool?
    private var isExplaining: Bool { chosen ?? (model.target == WindowModel.explains || !MemoryTools.usesHistory) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(isExplaining ? "Show Screen History" : "What Is Recorded…") { chosen = !isExplaining }
            }
            .padding(.horizontal, 28).padding(.vertical, 10)
            Divider()
            if isExplaining {
                ScrollView { HistoryView(history: history).frame(maxWidth: .infinity) }
            } else {
                RecorderScreen(content: .history)
            }
        }
        .onChange(of: model.target) { chosen = nil }
    }
}
