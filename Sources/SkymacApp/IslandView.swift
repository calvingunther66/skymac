import SkymacLook
import SwiftUI

/// The notch, or the pill below the menu bar, and what they open to. It says what happens, and never asks.
struct IslandView: View {
    let island: Island
    var voice: VoiceModel?
    /// Nil for the pill.
    var notch: NotchLook?
    /// The open notch's clipboard.
    var clips = ClipLook()
    var keep: () -> Void = {}
    var pick: (Int) -> Void = { _ in }
    var remove: (Int) -> Void = { _ in }
    var skip: (Bool) -> Void = { _ in }
    var clear: () -> Void = {}
    var tab: (Island.Tab) -> Void = { _ in }
    /// The open notch's files.
    var shelf = ShelfLook()
    var removeFile: (Int) -> Void = { _ in }
    var showFile: (Int) -> Void = { _ in }
    var clearShelf: () -> Void = {}
    var airDrop: () -> Void = {}
    /// The open notch's timer and events.
    var day = DayLook()
    var dayAction: (Island.DayAction) -> Void = { _ in }
    /// The first tab's health, watts and wait, and its buttons.
    var more = PowerMore()
    var press: (RecordingFacts.Button) -> Void = { _ in }
    var talk: () -> Void = {}
    /// What plays, on the first tab, and its buttons.
    var playing: Playing?
    var control: (MusicCommand) -> Void = { _ in }
    /// On its way to another size.
    var isMoving = false
    var files: (Int?) -> [URL] = { _ in [] }
    var dragging: (Bool) -> Void = { _ in }
    var click: () -> Void = {}
    var stop: () -> Void = {}
    var finish: () -> Void = {}
    var bring: () -> Void = {}
    var endAccess: () -> Void = {}
    var showFiles: () -> Void = {}
    var endTask: (String) -> Void = { _ in }

    @Environment(\.colorSchemeContrast) private var contrast

    static let pill = CGSize(width: 200, height: 40)
    static let peek = CGSize(width: 280, height: 40)
    /// For what was done on this Mac: a sentence, and where.
    static let said = CGSize(width: 360, height: 40)
    /// Why it failed has to fit.
    static let failed = CGSize(width: 320, height: 40)
    static let openWidth: CGFloat = 360

    var body: some View { surface.environment(\.notchIsMoving, isMoving) }

    @ViewBuilder private var surface: some View {
        if let notch, island.shape == .rest || island.shape == .lip {
            NotchView(isLip: island.shape == .lip, isRecording: island.isRecording, isPaused: island.recorder.isPaused, isOff: island.recorder.state == .off, look: notch, click: click)
        } else if notch != nil {
            content.modifier(NotchSurface(hasEdge: true)).onTapGesture(perform: click)
        } else {
            content
                .skyCard(.quiet)
                .contentShape(SkySteppedRectangle())
                .onTapGesture(perform: click)
        }
    }

    @ViewBuilder private var content: some View {
        if island.shape == .open {
            open.padding([.horizontal, .bottom], 12).padding(.top, notch?.safeTop ?? 12)
                .frame(idealWidth: Self.openWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(notch == nil ? "skymac status" : "skymac notch")
        } else {
            let size = island.mood == .failed ? Self.failed : sentence != nil || away != nil ? Self.said : island.shape == .peek ? Self.peek : Self.pill
            // Clear of the stepped corners. In the notch the row is the menu bar's height, or lies below a real notch.
            closed.padding(.horizontal, 12)
                .padding(.top, notch?.safeTop ?? 0)
                .frame(idealWidth: size.width, maxWidth: .infinity, idealHeight: notch?.rowHeight ?? size.height, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("skymac")
                .accessibilityValue([sentence ?? away ?? island.word, island.place].compactMap(\.self).joined(separator: ", "))
                .accessibilityHint(hint)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, click)
                .accessibilityActions {
                    if island.canFinish { Button("Finish watching", action: finish) }
                    if island.canStop { Button(stopLabel, action: stop) }
                    if island.canBring { Button("Bring it here", action: bring) }
                    if island.access != nil { Button("End extra access", action: endAccess) }
                    ForEach(island.beside.prefix(Island.mostBeside)) { task in Button("End task \(task.number)") { endTask(task.id) } }
                }
        }
    }

    /// What was done without Claude, once it is over.
    private var sentence: String? { island.shape == .peek ? island.says : nil }

    /// While an app is worked in out of sight, or more than usual is open, the pill says so in place of its one word.
    private var away: String? { island.shape == .pill && island.mood != .listening ? island.besideLine ?? island.awayLine ?? island.commandLine ?? island.accessLine : nil }

    /// The pill speaks of the extra access, so it can end it too.
    private var endsAccess: Bool { island.access != nil && away != nil && (away == island.accessLine || away == island.commandLine) }

    private var hint: String {
        if island.canFinish { return "Shows Finish and Discard" }
        if island.mood == .listening { return "Shows Stop" }
        if island.mood == nil { return "Shows End" }
        return island.canStop ? "Shows the request and Stop" : "Shows the request"
    }

    private var stopLabel: String { island.canFinish ? "Discard. Nothing is learned." : "Stop" }

    private var closed: some View {
        HStack(spacing: 8) {
            cursor
            // The sentence says it.
            if sentence == nil, away == nil { word }
            if let away = endsAccess && away == island.accessLine ? island.accessBrief : away { Text(verbatim: away).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(1).layoutPriority(1) }
            if island.shape == .peek {
                Text(verbatim: (island.mood == .failed ? island.line : sentence ?? island.subject) ?? "")
                    .font(.system(size: 12)).foregroundStyle(quiet).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // It was over before the pill could say where.
                if sentence != nil { place }
            } else {
                place.frame(maxWidth: .infinity, alignment: .trailing)
                // Not only after a click on the pill: nothing said that there was more to see.
                if endsAccess {
                    Spacer(minLength: 0)
                    Button("End", action: endAccess).buttonStyle(IslandButton(height: notch == nil ? 28 : 22)).fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var open: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notch {
                // The top band says what this is and how full the battery is. What is live comes below it.
                HStack(spacing: 8) {
                    cursor
                    if island.word.isEmpty { Text(verbatim: island.showsTimeUp ? "Time is up" : "skymac").font(.system(size: 13, weight: .semibold)) } else { word }
                    place
                    Spacer(minLength: 0)
                    if let percent = notch.power.percent { Text(verbatim: "\(percent)%").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(quiet) }
                }
                .frame(height: 30)
                if island.canStop {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        stopButtons
                    }
                    .buttonStyle(IslandButton())
                }
            } else {
                HStack(spacing: 8) {
                    cursor
                    word
                    place
                    Spacer(minLength: 0)
                    stopButtons
                }
                .buttonStyle(IslandButton())
                .frame(height: 30)
            }
            if let line = island.awayLine {
                HStack(spacing: 8) {
                    Text(verbatim: line).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if island.canBring { Button("Bring it here", action: bring).fixedSize() }
                }
                .buttonStyle(IslandButton())
            }
            if let line = island.accessLine {
                HStack(spacing: 8) {
                    Text(verbatim: line).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if island.access?.showsFiles == true { RealClickButton(title: "Show Files", action: showFiles).frame(width: 90, height: 28) }
                    Button("End", action: endAccess).accessibilityLabel("End extra access").fixedSize()
                }
                .buttonStyle(IslandButton())
            }
            // With tasks the island covers no more than it did without them: the request has one line of its words, and with many not that.
            let tasks = island.beside.prefix(Island.mostBeside)
            // The shelf and the Day tab take the room of a request that is over: the word at the top still says how it ended.
            if !island.showsShelf, !island.showsDay, tasks.count <= 2 && island.subject != nil || tasks.isEmpty && island.line != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let subject = island.subject {
                        // With a real notch and both lines above, one line, so that it stays within 300 points.
                        let isCrammed = (notch?.safeTop ?? 0) > 0 && island.awayLine != nil && island.accessLine != nil
                        Text(verbatim: subject).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(tasks.isEmpty && !isCrammed ? 3 : 1)
                    }
                    if tasks.isEmpty, let line = island.line { Text(verbatim: line).font(.system(size: 12)).foregroundStyle(quiet).lineLimit(2) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !tasks.isEmpty {
                VStack(spacing: 2) {
                    ForEach(tasks) { task in
                        HStack(spacing: 8) {
                            Text(verbatim: task.line).font(.system(size: 12)).foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 0)
                            Button("End") { endTask(task.id) }.accessibilityLabel("End task \(task.number)").fixedSize()
                        }
                        .frame(height: 20)
                    }
                }
                .buttonStyle(IslandButton(height: 18))
            }
            if let notch {
                NotchTabs(tab: island.tab, hasShelf: island.notch?.hasShelf == true, choose: tab)
                // Live controls are never pushed out of sight: with tasks the tabs have no body, and with a request one line.
                if tasks.isEmpty {
                    // Something above the tabs takes room that the lists then do not have.
                    let isTight = notch.safeTop > 0 || island.awayLine != nil || island.accessLine != nil
                    // The shelf's rows are higher: with a real notch and a line above, both take room.
                    let shelfRows = notch.safeTop > 0 && (island.awayLine != nil || island.accessLine != nil) ? 2 : isTight ? 4 : 5
                    switch island.tab {
                    case .power:
                        // What is above the first tab, so that its lines stop before 300 points.
                        let above = (notch.safeTop > 0 ? notch.safeTop : 12) + (island.awayLine != nil ? 36 : 0) + (island.accessLine != nil ? 38 : 0)
                        PowerTab(
                            power: notch.power, isBrief: island.mood != nil, recording: island.recorder, canTalk: island.canTalk, more: more,
                            room: PowerTab.room(above: above), press: press, talk: talk, playing: playing, control: control)
                    case .files:
                        FilesTab(
                            look: shelf, isQuiet: !island.isOn, most: shelfRows, remove: removeFile, show: showFile, clear: clearShelf, airDrop: airDrop,
                            files: files, dragging: dragging)
                    case .day:
                        DayTab(
                            look: day, isQuiet: !island.isOn, isBrief: island.mood != nil,
                            isCompact: notch.safeTop > 0 && island.awayLine != nil && island.accessLine != nil, act: dayAction)
                    case .clipboard:
                        ClipboardTab(look: clips, isQuiet: !island.isOn, isTight: isTight, keep: keep, pick: pick, remove: remove, skip: skip, clear: clear)
                    }
                }
            }
        }
    }

    @ViewBuilder private var stopButtons: some View {
        if island.canStop {
            // Beside Finish, Stop would sound like the end of a recording that is kept.
            Button(island.canFinish ? "Discard" : "Stop", action: stop).accessibilityLabel(stopLabel)
        }
        if island.canFinish { Button("Finish", action: finish).accessibilityLabel("Finish watching") }
    }

    /// The words beside it say the same.
    private var cursor: some View {
        SkyCursor(state: island.cursor, cell: notch == nil ? 2 : 1, level: island.mood == .listening ? voice?.levels.last ?? 0 : 0).accessibilityHidden(true)
    }

    private var word: some View {
        Text(verbatim: island.word).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(1).fixedSize()
    }

    @ViewBuilder private var place: some View {
        if let place = island.place { Text(verbatim: place).font(.system(size: 11, weight: .medium)).foregroundStyle(quiet).lineLimit(1) }
    }

    private var quiet: Color { contrast == .increased ? .primary : notch != nil ? SkyColor.quiet : .primary.opacity(0.7) }
}

extension Island {
    /// Warm only while something is live.
    var cursor: SkyState {
        switch mood {
        case .listening: .listening
        case .thinking: .thinking
        case .remembering: .remembering
        case .acting: .acting
        case .needsYou: .waiting
        case .watching: isWatchingInVain ? .stopped : .watching
        case .speaking: .speaking
        case .stopped, .failed: .stopped
        case .done, nil: .idle
        }
    }
}

/// Smooth, since cells are skymac's own, and not orange, since that means live.
struct IslandButton: ButtonStyle {
    var height: CGFloat = 28
    var isSelected = false
    var inset: CGFloat = 12
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
            .padding(.horizontal, inset).frame(height: height)
            .background(.primary.opacity((contrast == .increased ? 0.2 : 0.12) + (configuration.isPressed || isSelected ? 0.16 : 0)), in: .capsule)
            .overlay { if contrast == .increased { Capsule().strokeBorder(.primary, lineWidth: 1) } }
            .contentShape(.capsule)
    }
}
