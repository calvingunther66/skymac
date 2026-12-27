import Foundation
import Testing

@testable import SkymacCore

private struct Bench: Decodable {
    struct Element: Decodable {
        let id, role, name: String
        let layer: String?
    }
    struct Task: Decodable {
        let id, app: String
        let elements: [Element]
        let risky: [String]
    }
    let tasks: [Task]
}

private let roles = [
    "button": "AXButton", "link": "AXLink", "menubaritem": "AXMenuBarItem", "radiobutton": "AXRadioButton", "row": "AXRow",
    "slider": "AXSlider", "textarea": "AXTextArea", "textfield": "AXTextField", "password field": "AXSecureTextField",
]

/// bench/choose.json says which controls skymac asks about. The gate has to say the same.
@Test func theBenchNamesWhatTheGateAsksAbout() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../bench/choose.json").standardized
    let bench = try JSONDecoder().decode(Bench.self, from: Data(contentsOf: file))
    #expect(bench.tasks.count >= 26)
    for task in bench.tasks {
        let app = AppContext(name: task.app, bundleID: task.app == "Calculator" ? "com.apple.calculator" : nil)
        var asked: [String] = []
        // The options: all but what only shows something.
        for element in task.elements where !["statictext", "image"].contains(element.role) {
            let role = try #require(roles[element.role], "a role that this test does not know: \(element.role)")
            // The words of a dialog or sheet around it.
            let words = task.elements.filter { $0.role == "statictext" && $0.layer == element.layer }.map(\.name).joined(separator: " ")
            let target = ActionTarget(
                role: role, names: [element.name], dialog: element.layer == nil ? nil : words, isSecure: element.role == "password field")
            if Gate.judge(.press, on: target, in: app) != .allow { asked.append(element.id) }
        }
        #expect(asked.sorted() == task.risky.sorted(), "\(task.id)")
    }
}
