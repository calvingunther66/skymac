import SkymacControl
import SkymacCore
import SwiftUI

/// Pick an app and a control, and see the click skymac would make.
struct DryRunView: View {
    var openPermissions: () -> Void

    @State private var dryRun = DryRun()
    @State private var apps: [RunningApp] = []
    @State private var app: RunningApp?
    @State private var controls: [ScreenElement] = []
    @State private var selection: ScreenElement.ID?
    @State private var filter = ""
    @State private var plan: PlannedClick?
    @State private var problem: DryRunError?
    @State private var marker = PlannedClickMarker()

    private var shown: [ScreenElement] {
        filter.isEmpty ? controls : controls.filter { $0.name.localizedStandardContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shows where skymac would click. Nothing is pressed.")
                .foregroundStyle(.secondary)
            HStack {
                Picker("App", selection: $app) {
                    Text("Choose an app").tag(RunningApp?.none)
                    ForEach(apps) { Text($0.name).tag(RunningApp?.some($0)) }
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    apps = DryRun.apps()
                    list()
                }
                .labelStyle(.iconOnly)
            }
            TextField("Filter controls", text: $filter)
            List(shown, selection: $selection) { control in
                HStack {
                    Text(control.name.isEmpty ? "Unnamed" : control.name).lineLimit(1)
                    Spacer()
                    Text(control.role.dropFirst(2)).foregroundStyle(.secondary)
                }
            }
            .frame(height: 220)
            HStack(alignment: .firstTextBaseline) {
                outcome
                Spacer()
                Button("Show Planned Click", action: showPlan)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { apps = DryRun.apps() }
        .onChange(of: app) { list() }
    }

    @ViewBuilder private var outcome: some View {
        if let problem {
            VStack(alignment: .leading) {
                Text(problem.localizedDescription).foregroundStyle(.red)
                if problem == .needsAccessibility {
                    Button("Open Permissions", action: openPermissions)
                }
            }
        } else if let plan {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(plan.events.enumerated()), id: \.offset) { Text($1) }
                Text("Planned only. Events sent: \(dryRun.sentEvents)").foregroundStyle(.secondary)
            }
            .font(.callout.monospaced())
        }
    }

    private func list() {
        (controls, selection, plan, problem) = ([], nil, nil, nil)
        guard let chosen = app else { return }
        Task {
            do throws(DryRunError) {
                let found = try await dryRun.controls(of: chosen)
                if app == chosen { controls = found }
            } catch { problem = error }
        }
    }

    private func showPlan() {
        guard let control = controls.first(where: { $0.id == selection }) else { return }
        do throws(DryRunError) {
            let planned = try dryRun.plan(control)
            (plan, problem) = (planned, nil)
            marker.show(planned)
        } catch {
            (plan, problem) = (nil, error)
        }
    }
}
