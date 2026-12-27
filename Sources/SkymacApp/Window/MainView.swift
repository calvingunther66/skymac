import SwiftUI

/// The sidebar and the page.
struct MainView: View {
    @Bindable var model: WindowModel
    let services: WindowServices
    @State private var query = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 210, ideal: 215, max: 260)
        } detail: {
            PageHost(model: model, services: services).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            Button("Search Settings") { isSearching = true }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0).accessibilityHidden(true)
        }
    }

    private var sidebar: some View {
        List(selection: Binding<WindowPage?>(get: { model.page }, set: { if let page = $0 { model.go(page) } })) {
            Section { rows(WindowPage.main) }
            Section("Settings") {
                TextField("Search Settings", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearching)
                    .onSubmit {
                        if let hit = SettingsSearch.hits(matching: query).first {
                            model.go(hit.page, target: hit.id)
                        } else if let first = WindowPage.settings(matching: query).first {
                            model.go(first)
                        }
                    }
                // Activity has its row above, so here it is a button.
                if WindowPage.settings(matching: query).contains(.activity) {
                    Button { model.go(.activity) } label: { Label(WindowPage.activity.title, systemImage: WindowPage.activity.symbol) }
                        .buttonStyle(.plain)
                }
                rows(WindowPage.settings(matching: query).filter(\.isSettings))
                if WindowPage.settings(matching: query).isEmpty { Text("No setting has those words.").foregroundStyle(.secondary) }
                // The rows that have the words, each opening its page there.
                ForEach(SettingsSearch.hits(matching: query)) { hit in
                    Button { model.go(hit.page, target: hit.id) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hit.label)
                            Text(hit.page.title).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let version { Text(version).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(8) }
        }
    }

    private func rows(_ pages: [WindowPage]) -> some View {
        ForEach(pages) { page in Label(page.title, systemImage: page.symbol).tag(page) }
    }

    private var version: String? {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        return "skymac \(version)" + ((info?["RecorderGitCommit"] as? String).map { " (\($0))" } ?? "")
    }
}
