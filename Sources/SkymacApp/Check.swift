import AppKit
import SkymacControl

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

    init?(_ arguments: [String]) {
        switch arguments.dropFirst().first {
        case "--permissions": self = .permissions
        case "--dry-run" where arguments.count == 4:
            self = .dryRun(app: arguments[2], control: arguments[3])
        case "--ask" where arguments.count == 3: self = .ask(arguments[2])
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
                    let answer = try await agent.answer(request) { print("  uses \($0)") }
                    print("\(answer)\n(\(Int(Date.now.timeIntervalSince(start))) s)")
                    agent.close()
                    exit(0)
                } catch {
                    print("Failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
            NSApplication.shared.run()
        case .permissions:
            for permission in Permission.allCases {
                print("\(permission.title): \(permission.isGranted ? "allowed" : "not allowed")")
            }
        case .dryRun(let name, let control):
            do {
                guard let app = DryRun.apps().first(where: { $0.name == name }) else {
                    throw DryRunError.appGone
                }
                let dryRun = DryRun()
                guard
                    let element = try dryRun.controls(of: app).first(where: {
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
        }
        exit(0)
    }
}
