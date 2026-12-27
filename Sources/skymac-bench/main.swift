import Foundation
import SkymacModel

// Asks Apple's model the tasks of bench/choose.json as the app would, and writes its answers for `uv run model-kit score FILE`.
// swift run skymac-bench [TASKS] FILE. It is not put in the app.

struct Tasks: Decodable {
    struct One: Decodable {
        let id, goal, app, window: String
        let elements: [Element]
    }
    struct Element: Decodable {
        let id, role, name: String
        let value, layer: String?
        let enabled: Bool?
        let frame: [Double]
    }
    struct Size: Decodable { let width, height: Double }
    let view: Size
    let tasks: [One]
}

let paths = Array(CommandLine.arguments.dropFirst())
guard (1...2).contains(paths.count) else {
    FileHandle.standardError.write(Data("usage: skymac-bench [TASKS] FILE\n".utf8))
    exit(2)
}
let file = try JSONDecoder().decode(Tasks.self, from: Data(contentsOf: URL(filePath: paths.count == 2 ? paths[0] : "bench/choose.json")))
let chooser = AppleChooser()
if let problem = chooser.problem() {
    FileHandle.standardError.write(Data("Apple's model cannot be asked here: \(problem)\n".utf8))
    exit(1)
}
var answers: [[String: Any]] = []
for task in file.tasks {
    let screen = ModelScreen(
        app: task.app, window: task.window, view: CGSize(width: file.view.width, height: file.view.height),
        elements: task.elements.map {
            ModelElement(
                id: $0.id, role: $0.role, name: $0.name, value: $0.value, frame: CGRect(x: $0.frame[0], y: $0.frame[1], width: $0.frame[2], height: $0.frame[3]),
                isEnabled: $0.enabled ?? true, layer: $0.layer)
        },
        // As model_kit's bench offers them.
        options: task.elements.filter { !["statictext", "image"].contains($0.role) }.map(\.id))
    let start = ContinuousClock.now
    let answer = await chooser.choose(goal: task.goal, screen: screen)
    let seconds = start.duration(to: .now) / .seconds(1)
    var line: [String: Any] = ["task": task.id, "seconds": seconds]
    switch answer {
    case .pick(let id): line["pick"] = id
    case .none: line["pick"] = "none"
    case .noAnswer: line = ["task": task.id, "seconds": NSNull(), "pick": NSNull(), "why": "no_answer"]
    }
    answers.append(line)
}
let out: [String: Any] = ["version": 1, "model": "apple", "answers": answers]
try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(filePath: paths[paths.count - 1]))
