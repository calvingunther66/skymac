import AppKit
import Recorder
import SkymacControl
import SkymacMemory
import SkymacSenses

/// Checks for scripts, which print and quit. Open the app with
/// `open -n -W --stdout FILE Skymac.app --args …`, so that macOS applies skymac's
/// own permissions and not the terminal's.
enum Check {
    /// `--permissions`: what macOS allows. Never asks for anything.
    case permissions
    /// `--dry-run APP CONTROL`: plans a click and does not make it.
    case dryRun(app: String, control: String)
    /// `--ask TEXT`: gives Claude a request as if it was spoken, and prints the answer. This
    /// one acts, through the gate.
    case ask(String)
    /// `--history WORDS`: how the recording is doing, and how long a search takes. Prints counts
    /// and no content.
    case history(String)
    /// `--hear WORD`: listens for 15 s. Prints how loud it was and whether the word was
    /// heard, but nothing else that was said.
    case hear(String)

    init?(_ arguments: [String]) {
        switch arguments.dropFirst().first {
        case "--permissions": self = .permissions
        case "--dry-run" where arguments.count == 4:
            self = .dryRun(app: arguments[2], control: arguments[3])
        case "--history" where arguments.count == 3: self = .history(arguments[2])
        case "--ask" where arguments.count == 3: self = .ask(arguments[2])
        case "--hear" where arguments.count == 3: self = .hear(arguments[2])
        default: return nil
        }
    }

    @MainActor
    func run() -> Never {
        switch self {
        case .ask(let request):
            NSApplication.shared.setActivationPolicy(.accessory)
            Task {
                do {
                    let agent = try Agent(name: "check-\(getpid())")
                    let start = Date.now
                    let answer = try await agent.answer(request, onTool: { print("  uses \($0)") })
                    print("\(answer)\n(\(Int(Date.now.timeIntervalSince(start))) s)")
                    agent.close()
                    exit(0)
                } catch {
                    print("Failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
            NSApplication.shared.run()
        case .history(let words):
            Task {
                do {
                    let history = History()
                    let health = try await history.health()
                    print("Problem: \(RecorderHost.shared.clicksProblem(health) ?? "none")")
                    print("Last picture: \(health.lastPicture?.description ?? "none"). Last click or key: \(health.lastAction?.description ?? "none")")
                    let clock = ContinuousClock()
                    var count = 0
                    var time = try await clock.measure { count = try await history.search(words).count }
                    print("Search: \(count) found in \(time)")
                    time = try await clock.measure { count = try await history.stretches(from: .now.addingTimeInterval(-86400), to: .now).count }
                    print("Last day: \(count) stretches in \(time)")
                    let (actions, hidden) = try await history.actions(from: .now.addingTimeInterval(-86400), to: .now)
                    print("Last day: \(Demonstration(actions).steps.count) steps, \(hidden) kept back")
                    exit(0)
                } catch {
                    print("Failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
            NSApplication.shared.run()
        case .hear(let word):
            Task {
                let listener = Listener()
                Task {
                    try? await Task.sleep(for: .seconds(15))
                    listener.stop()
                }
                print("Microphone: \(Listener.microphone ?? "none")")
                let start = Date.now
                func log(_ what: String) { print(Date.now.timeIntervalSince(start).formatted(.number.precision(.fractionLength(1))), what) }
                var (loudest, count, heard) = (0.0, 0, false)
                for await event in listener.events {
                    switch event {
                    case .level(let level): (loudest, count) = (max(loudest, level), count + 1)
                        if count % 10 == 0 { log("\(count) readings, loudest \(loudest.formatted(.number.precision(.fractionLength(2))))") }
                    case .partial(let text), .utterance(let text): heard = heard || text.localizedCaseInsensitiveContains(word)
                        log("\(text.split(separator: " ").count) words")
                    default: log("\(event)")
                    }
                }
                print("Loudest \(loudest.formatted(.number.precision(.fractionLength(2)))) of 1, \(count) readings. “\(word)” heard: \(heard)")
                exit(0)
            }
            NSApplication.shared.run()
        case .permissions:
            for permission in Permission.allCases {
                print("\(permission.title): \(permission.isGranted ? "allowed" : "not allowed")")
            }
        case .dryRun(let name, let control):
            Task {
                do {
                    guard let app = DryRun.apps().first(where: { $0.name == name }) else {
                        throw DryRunError.appGone
                    }
                    let dryRun = DryRun()
                    guard
                        let element = try await dryRun.controls(of: app).first(where: {
                            $0.name == control || $0.identifier == control
                        })
                    else { throw DryRunError.notFound(control) }
                    let click = try dryRun.plan(element)
                    print("Would click “\(element.name)” (\(element.role)) in \(click.app)")
                    click.events.forEach { print("  \($0)") }
                    print("Events sent: \(dryRun.sentEvents)")
                } catch {
                    print("Failed: \(error.localizedDescription)")
                    exit(1)
                }
                exit(0)
            }
            NSApplication.shared.run()
        }
        exit(0)
    }
}
