import SkymacLook
import SwiftUI

/// Apps with a bar for the time in each. Twenty at first.
struct AppList: View {
    private let apps: [AppUsageData]
    private let range: String
    private let actions: ScreenHistoryActions
    private let icon: (String) -> AnyView
    private let siteIcon: (String) -> AnyView
    @Binding private var open: String?
    @State private var shown = 20

    init(
        apps: [AppUsageData], range: String, actions: ScreenHistoryActions, icon: @escaping (String) -> AnyView,
        siteIcon: @escaping (String) -> AnyView, open: Binding<String?>
    ) {
        (self.apps, self.range, self.actions, self.icon, self.siteIcon) = (apps, range, actions, icon, siteIcon)
        _open = open
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(apps.prefix(shown), id: \.appBundleID) { app in
                let isOpen = open == app.appBundleID
                Button { open = isOpen ? nil : app.appBundleID } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right").frame(width: 12).foregroundStyle(.secondary).accessibilityHidden(true)
                        icon(app.appBundleID).frame(width: 18, height: 18).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(app.appName).lineLimit(1)
                            if app.uniqueItemCount > 0 { Text(app.uniqueItemLabel).font(.caption).foregroundStyle(.secondary) }
                        }
                        .frame(width: 150, alignment: .leading)
                        ShareBar(share: app.duration / max(apps.first?.duration ?? 1, 1))
                        Text(ScreenHistoryWords.duration(app.duration)).monospacedDigit().frame(width: 80, alignment: .trailing)
                        Text(app.percentage, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityValue(isOpen ? "Open" : "Closed")
                if isOpen { AppDetail(app: app, actions: actions, siteIcon: siteIcon).padding(.leading, 20).id("\(app.appBundleID) \(range)") }
            }
            if apps.count > shown { Button("Show More Apps") { shown += 10 }.buttonStyle(.link) }
        }
    }
}

private struct ShareBar: View {
    let share: Double

    var body: some View {
        GeometryReader { geometry in
            RoundedRectangle(cornerRadius: 2).fill(SkyColor.remember).frame(width: max(2, geometry.size.width * share))
        }
        .frame(height: 8).frame(minWidth: 40).accessibilityHidden(true)
    }
}

/// The windows or websites of one app, and its sessions. Read when it is opened.
struct AppDetail: View {
    private let app: AppUsageData
    private let actions: ScreenHistoryActions
    private let siteIcon: (String) -> AnyView
    @State private var windows = Loadable<WindowUsagePage>.loading
    @State private var limit = 10
    @State private var openSite: String?
    @State private var tabs = Loadable<[WindowUsageData]>.loading
    @State private var sessions = Loadable<[AppSessionDetail]>.loading
    @State private var hasMoreSessions = false

    init(app: AppUsageData, actions: ScreenHistoryActions, siteIcon: @escaping (String) -> AnyView) {
        (self.app, self.actions, self.siteIcon) = (app, actions, siteIcon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(app.isBrowser ? "Websites" : "Windows").font(.subheadline.weight(.semibold))
            switch windows {
            case .loading: Loading("Reading…")
            case .failed: Failed("These can’t be read.", retry: nil)
            case .ready(let page):
                ForEach(page.rows) { window in
                    let isSite = app.isBrowser && window.isWebsite && window.windowName != nil
                    row(window, title: title(window), isSite: isSite)
                    if isSite, openSite == window.windowName { tabRows.padding(.leading, 20) }
                }
                if page.totalCount > page.rows.count { Button("Show More") { limit += 10 }.buttonStyle(.link) }
            }
            Text("Sessions").font(.subheadline.weight(.semibold)).padding(.top, 6)
            switch sessions {
            case .loading: Loading("Reading…")
            case .failed: Failed("The sessions can’t be read.", retry: nil)
            case .ready(let list):
                ForEach(list) { session in
                    HStack(spacing: 10) {
                        Text(session.startDate.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                        Text(ScreenHistoryWords.duration(session.duration)).foregroundStyle(.secondary)
                        Text(DashboardWindowTitleFormatter.displayTitle(for: session.windowName ?? "", appBundleID: app.appBundleID))
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 8)
                        Button("View") { actions.openAt(session.startDate) }
                    }
                }
                if hasMoreSessions { Button("More Sessions") { Task { await readSessions(after: list) } }.buttonStyle(.link) }
            }
        }
        .padding(.bottom, 8)
        .task(id: limit) {
            let page = await actions.windows(app, limit)
            if let page { windows = .ready(page) } else { windows = .failed }
        }
        .task { if sessions.value == nil { await readSessions(after: []) } }
        .task(id: openSite) {
            guard let openSite else { return }
            tabs = .loading
            let found = await actions.tabs(app, openSite)
            if let found { tabs = .ready(found) } else { tabs = .failed }
        }
    }

    private func readSessions(after list: [AppSessionDetail]) async {
        guard let more = await actions.sessions(app, list.count, 10) else {
            sessions = .failed
            return
        }
        hasMoreSessions = more.count == 10
        sessions = .ready(list + more)
    }

    private func title(_ window: WindowUsageData) -> String {
        DashboardWindowTitleFormatter.displayTitle(for: window.displayName, appBundleID: app.appBundleID)
    }

    private func row(_ window: WindowUsageData, title: String, isSite: Bool) -> some View {
        HStack(spacing: 8) {
            if isSite {
                Button { openSite = openSite == window.windowName ? nil : window.windowName } label: {
                    Image(systemName: openSite == window.windowName ? "chevron.down" : "chevron.right").frame(width: 12)
                }
                .buttonStyle(.plain).accessibilityLabel("Tabs of \(title)")
                siteIcon(window.windowName ?? "").frame(width: 14, height: 14).accessibilityHidden(true)
            }
            Button { actions.openWindow(app, window) } label: { Text(title).lineLimit(1) }
                .buttonStyle(.plain).help("Show in the timeline")
            if let count = window.tabCount, count > 0 { Text("\(count) \(count == 1 ? "tab" : "tabs")").font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            Text(ScreenHistoryWords.duration(window.duration)).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var tabRows: some View {
        switch tabs {
        case .loading: Loading("Reading…")
        case .failed: Failed("The tabs can’t be read.", retry: nil)
        case .ready(let list): ForEach(list) { row($0, title: title($0), isSite: false) }
        }
    }
}

/// The twelve apps with the most time, each as large as its share.
struct AppMap: View {
    let apps: [AppUsageData]
    @Binding var open: String?
    let icon: (String) -> AnyView
    @State private var size = CGSize.zero

    private static let height: CGFloat = 260

    private static func isNamed(_ place: CGRect) -> Bool { place.width > 60 && place.height > 34 }

    /// Those whose tile is too small for a name.
    private var unnamed: [AppUsageData] {
        guard size.width > 0 else { return [] }
        let shown = Array(apps.prefix(12))
        return zip(shown, Self.places(shown.map(\.duration), in: CGRect(origin: .zero, size: size))).filter { !Self.isNamed($0.1) }.map(\.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            tiles
            if !unnamed.isEmpty {
                Text("Small tiles: " + unnamed.map { "\($0.appName) \(ScreenHistoryWords.duration($0.duration))" }.joined(separator: ", ") + ".")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tiles: some View {
        GeometryReader { geometry in
            let shown = Array(apps.prefix(12))
            let places = Self.places(shown.map(\.duration), in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                ForEach(shown.indices, id: \.self) { index in
                    let app = shown[index], place = places[index]
                    Button { open = open == app.appBundleID ? nil : app.appBundleID } label: {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(SkyColor.remember.opacity(open == app.appBundleID ? 0.45 : 0.18))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(SkyColor.remember))
                            .overlay(alignment: .topLeading) {
                                if Self.isNamed(place) {
                                    VStack(alignment: .leading) {
                                        Text(app.appName).lineLimit(1)
                                        Text(ScreenHistoryWords.duration(app.duration)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .font(.callout).padding(5)
                                } else if place.width > 22, place.height > 22 {
                                    icon(app.appBundleID).frame(width: 16, height: 16).padding(3).accessibilityHidden(true)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .frame(width: max(0, place.width - 2), height: max(0, place.height - 2))
                    .offset(x: place.minX, y: place.minY)
                    .help("\(app.appName), \(ScreenHistoryWords.duration(app.duration))")
                    .accessibilityLabel("\(app.appName), \(ScreenHistoryWords.duration(app.duration))")
                }
            }
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    }

    /// Cuts the space in two, across its longer side, with about half the time on each, and so on.
    static func places(_ sizes: [Double], in rect: CGRect) -> [CGRect] {
        guard sizes.count > 1 else { return sizes.map { _ in rect } }
        let total = sizes.reduce(0, +)
        var count = 1, first = sizes[0]
        while count < sizes.count - 1, first + sizes[count] / 2 < total / 2 {
            first += sizes[count]
            count += 1
        }
        let share = total > 0 ? first / total : 0.5
        let slice = rect.width > rect.height ? CGRectEdge.minXEdge : .minYEdge
        let (near, far) = rect.divided(atDistance: (slice == .minXEdge ? rect.width : rect.height) * share, from: slice)
        return places(Array(sizes[..<count]), in: near) + places(Array(sizes[count...]), in: far)
    }
}
