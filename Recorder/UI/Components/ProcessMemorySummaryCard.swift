import Foundation
import SwiftUI
import RecorderShared

struct ProcessMemorySummaryCard: View {
    private static let memoryRowsPageSize = 10
    private static let memoryRowsContainerHeight: CGFloat = 268
    private static let tableLeadingPadding: CGFloat = 6
    private static let tableTrailingPadding: CGFloat = 10
    private static let tableVerticalPadding: CGFloat = 10
    private static let compactRankColumnWidth: CGFloat = 34
    private static let expandedRankColumnWidth: CGFloat = 42
    private static let processRowSpacing: CGFloat = 4
    private static let recorderExpansionScrollAnchorY: CGFloat = 0
    private static let recorderExpansionScrollDelayMilliseconds = 40

    typealias MemoryProcessScrollTarget = ProcessMemoryCardScrollTarget
    private typealias DisplayedMemoryRow = ProcessMemoryCardDisplayedRow

    private let onRowsHoverChanged: ((Bool) -> Void)?
    private let onRecorderRowToggle: ((Bool) -> Void)?
    private let isRowsScrollEnabled: Bool
    private let showsOCRBacklogAttribution: Bool

    @ObservedObject private var processCPUMonitor = ProcessCPUMonitor.shared
    @StateObject private var appMetadataCache = AppMetadataCache.shared
    @StateObject private var cardController = ProcessMemoryCardController()

    init(
        onRowsHoverChanged: ((Bool) -> Void)? = nil,
        onRecorderRowToggle: ((Bool) -> Void)? = nil,
        isRowsScrollEnabled: Bool = true,
        showsOCRBacklogAttribution: Bool = false
    ) {
        self.onRowsHoverChanged = onRowsHoverChanged
        self.onRecorderRowToggle = onRecorderRowToggle
        self.isRowsScrollEnabled = isRowsScrollEnabled
        self.showsOCRBacklogAttribution = showsOCRBacklogAttribution
    }

    var body: some View {
        let snapshot = processCPUMonitor.snapshot

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                RecorderSymbol("memorychip", size: 13.5)
                    .foregroundColor(.recorderInk2)

                HStack(spacing: 3) {
                    Text("Memory Log")
                        .font(.recorderCalloutBold)
                        .foregroundColor(.recorderInk)
                    Text("*")
                        .font(RecorderFont.font(size: 11, weight: .semibold))
                        .foregroundColor(.recorderInk2)
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Rectangle().fill(Color.recorderBorder).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                Text("Avg and Peak are sampled across the visible 12h window. Now is the latest sample.")
                    .font(RecorderFont.font(size: 11, weight: .medium))
                    .foregroundColor(.recorderInk2)

                if snapshot.hasRenderableMemoryData {
                    let presentation = cardController.presentation(
                        for: snapshot,
                        isRowsScrollEnabled: isRowsScrollEnabled,
                        compactRankColumnWidth: Self.compactRankColumnWidth,
                        expandedRankColumnWidth: Self.expandedRankColumnWidth
                    )

                    Text("Sampled duration: \(formatWindowDuration(snapshot.sampleDurationSeconds)) • Current Total: \(formatMemoryBytes(snapshot.totalTrackedCurrentResidentBytes)) • Avg Total: \(formatMemoryBytes(snapshot.totalTrackedAverageResidentBytes))")
                        .font(RecorderFont.font(size: 10, weight: .medium))
                        .foregroundColor(.recorderInk2)

                    VStack(spacing: 0) {
                        HStack {
                            Text("Top memory owners")
                                .font(RecorderFont.font(size: 10, weight: .semibold))
                                .foregroundColor(.recorderInk2)
                            Spacer()
                            Text("Now")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                            .frame(width: 66, alignment: .trailing)
                            Text("Avg")
                            .font(RecorderFont.font(size: 10, weight: .bold))
                            .foregroundColor(.recorderAccent)
                            .frame(width: 66, alignment: .trailing)
                            Text("Peak")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                            .frame(width: 66, alignment: .trailing)
                        }
                        .padding(.bottom, 6)

                        ScrollViewReader { proxy in
                            ScrollView(showsIndicators: true) {
                                // Use a non-lazy stack + slot-based identity to avoid stale row reuse
                                // when process ranks reshuffle every second.
                                VStack(spacing: 0) {
                                    ForEach(Array(presentation.displayedRows.enumerated()), id: \.offset) { index, displayedRow in
                                        memoryProcessRowView(
                                            displayedRow: displayedRow,
                                            rankColumnWidth: presentation.rankColumnWidth
                                        )
                                        .id(displayedRow.rank.map(Self.memoryProcessRowAnchorID) ?? displayedRow.id)

                                        if index < presentation.displayedRows.count - 1 {
                                            Rectangle().fill(Color.recorderBorder).frame(height: 1)
                                        }
                                    }
                                }
                            }
                            .scrollDisabled(!presentation.allowsInnerScroll)
                            .frame(height: Self.memoryRowsContainerHeight)
                            .clipped()
                            .onHover { hovering in
                                cardController.handleRowsHoverChanged(hovering)
                                onRowsHoverChanged?(Self.parentHoverState(
                                    isHoveringRows: hovering,
                                    allowsInnerScroll: presentation.allowsInnerScroll
                                ))
                            }
                            .onChange(of: presentation.allowsInnerScroll) { enabled in
                                onRowsHoverChanged?(Self.parentHoverState(
                                    isHoveringRows: cardController.isHoveringRows,
                                    allowsInnerScroll: enabled
                                ))
                            }
                            .onChange(of: cardController.scrollTarget) { target in
                                guard let target else { return }
                                Task { @MainActor in
                                    try? await Task.sleep(
                                        for: .milliseconds(Self.recorderExpansionScrollDelayMilliseconds)
                                    )
                                    withAnimation(.easeInOut(duration: 0.22)) {
                                        proxy.scrollTo(
                                            target.id,
                                            anchor: UnitPoint(x: 0.5, y: target.anchorY)
                                        )
                                    }
                                    cardController.clearScrollTarget()
                                }
                            }
                        }

                        if presentation.hasMoreRows {
                            HStack {
                                Spacer()
                                Button("Load 10 more") {
                                    cardController.loadMore(totalRows: presentation.totalRows)
                                }
                                .buttonStyle(.plain)
                                .font(RecorderFont.font(size: 11, weight: .semibold))
                                .foregroundColor(.recorderAccent)

                                Text("(\(presentation.visibleRows) / \(presentation.totalRows))")
                                    .font(RecorderFont.font(size: 10, weight: .medium))
                                    .foregroundColor(.recorderInk2)
                                Spacer()
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(.leading, Self.tableLeadingPadding)
                    .padding(.trailing, Self.tableTrailingPadding)
                    .padding(.vertical, Self.tableVerticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                            .fill(Color.recorderSurface)
                    )

                    memoryUsageGuidePanel
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("No recent process memory history yet. Sampling now...")
                            .font(.recorderCaption2)
                            .foregroundColor(.recorderInk2)
                    }
                }
            }
            .padding(12)
        }
        .background(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .fill(Color.recorderSurfaceSunken)
        )
        .overlay(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
        .onAppear {
            cardController.handleAppear()
        }
        .onDisappear {
            onRowsHoverChanged?(false)
            cardController.handleDisappear()
        }
    }

    private func formatMemoryBytes(_ bytes: UInt64) -> String {
        Self.formatMemoryBytesForDisplay(bytes)
    }

    static func formatMemoryBytesForDisplay(_ bytes: UInt64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let tb = gb * 1024.0
        let value = Double(bytes)
        let megabytes = value / mb

        if value >= tb {
            return String(format: "%.2f TB", value / tb)
        }
        if (megabytes * 10).rounded() >= 10_000 {
            return String(format: "%.2f GB", value / gb)
        }
        if value >= mb {
            return String(format: "%.1f MB", megabytes)
        }
        if value >= kb {
            return String(format: "%.0f KB", value / kb)
        }
        return "\(bytes) B"
    }

    private static func memoryProcessRowAnchorID(_ rowNumber: Int) -> String {
        ProcessMemoryCardPresentation.memoryProcessRowAnchorID(rowNumber)
    }

    static func recorderExpansionScrollTarget(firstCategoryID: String?) -> MemoryProcessScrollTarget? {
        ProcessMemoryCardController.recorderExpansionScrollTarget(
            firstCategoryID: firstCategoryID,
            anchorY: recorderExpansionScrollAnchorY
        )
    }

    static func shouldEnableInnerScroll(
        isRowsScrollEnabled: Bool,
        visibleRows: Int,
        displayedRowsCount: Int
    ) -> Bool {
        ProcessMemoryCardController.shouldEnableInnerScroll(
            isRowsScrollEnabled: isRowsScrollEnabled,
            visibleRows: visibleRows,
            displayedRowsCount: displayedRowsCount,
            pageSize: Self.memoryRowsPageSize
        )
    }

    static func parentHoverState(isHoveringRows: Bool, allowsInnerScroll: Bool) -> Bool {
        ProcessMemoryCardController.parentHoverState(
            isHoveringRows: isHoveringRows,
            allowsInnerScroll: allowsInnerScroll
        )
    }

    @ViewBuilder
    private func memoryProcessRowView(
        displayedRow: DisplayedMemoryRow,
        rankColumnWidth: CGFloat
    ) -> some View {
        let row = displayedRow.row

        HStack(spacing: Self.processRowSpacing) {
            rankIndicatorView(for: displayedRow, rankColumnWidth: rankColumnWidth)
            rowToggleIndicatorView(for: displayedRow)

            memoryRowIconView(for: displayedRow)

            Text(row.name)
                .font(RecorderFont.font(size: 12, weight: .regular))
                .foregroundColor(textColor(for: displayedRow))
                .lineLimit(1)

            if displayedRow.isPinnedRecorder && showsOCRBacklogAttribution {
                RecorderBadge("OCR running", tone: .accent)
            }

            Spacer(minLength: 2)

            memoryValueView(bytes: row.currentBytes, weight: .medium, color: .recorderInk2)
            memoryValueView(bytes: row.averageBytes, weight: .semibold, color: .recorderInk)
            memoryValueView(bytes: row.peakBytes, weight: .medium, color: .recorderInk2)
        }
        .padding(.vertical, 3)
        .padding(.leading, leadingPadding(for: displayedRow))
        .background(backgroundColor(for: displayedRow))
        .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            cardController.handleRowTap(
                displayedRow,
                snapshot: processCPUMonitor.snapshot,
                onRecorderRowToggle: onRecorderRowToggle
            )
        }
    }

    @ViewBuilder
    private func rankIndicatorView(
        for displayedRow: DisplayedMemoryRow,
        rankColumnWidth: CGFloat
    ) -> some View {
        Group {
            if let rowNumber = displayedRow.rank {
                Text("\(rowNumber).")
                    .font(RecorderFont.mono(size: 12, weight: .medium))
                    .foregroundColor(.recorderInk2)
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
            }
        }
        .lineLimit(1)
        .frame(width: rankColumnWidth, alignment: .leading)
    }

    @ViewBuilder
    private func rowToggleIndicatorView(for displayedRow: DisplayedMemoryRow) -> some View {
        Group {
            if displayedRow.isPinnedRecorder {
                RecorderSymbol(cardController.isRecorderExpanded ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                    .foregroundColor(.recorderInk2)
            } else if displayedRow.isRecorderCategory {
                let isExpanded = displayedRow.recorderCategoryID.map {
                    cardController.expandedAttributionCategoryIDs.contains($0)
                } ?? false
                RecorderSymbol(isExpanded ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                    .foregroundColor(.recorderInk2)
            } else if displayedRow.isRecorderFamily {
                let isExpanded = displayedRow.recorderFamilyExpansionKey.map {
                    cardController.expandedAttributionFamilyIDs.contains($0)
                } ?? false
                RecorderSymbol(isExpanded ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                    .foregroundColor(.recorderInk2)
            } else {
                Color.clear
                    .frame(width: 10, height: 10)
            }
        }
        .frame(width: 10, height: 10, alignment: .center)
    }

    private func memoryValueView(bytes: UInt64, weight: Font.Weight, color: Color) -> some View {
        Text(formatMemoryBytes(bytes))
            .font(RecorderFont.mono(size: 12, weight: weight))
            .foregroundColor(color)
            .frame(width: 66, alignment: .trailing)
    }

    private func backgroundColor(for displayedRow: DisplayedMemoryRow) -> Color {
        if displayedRow.isPinnedRecorder {
            return Color.recorderAccentWash
        }
        if displayedRow.isRecorderCategory {
            return Color.recorderAccentWash
        }
        if displayedRow.isRecorderFamily {
            return Color.recorderSurfaceHover
        }
        if displayedRow.isRecorderComponent {
            return Color.recorderSurfaceSunken
        }
        return .clear
    }

    private var memoryUsageGuidePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Avg Memory Usage Guide")
                .font(RecorderFont.font(size: 11, weight: .semibold))
                .foregroundColor(.recorderInk)
                .padding(.bottom, 4)

            memoryUsageScaleBar
                .padding(.top, 4)
            memoryBoundaryValueRow

            Text("skymac expands into explicit, inferred, and unattributed memory. Each category expands into families, then individual ledger components.")
                .font(RecorderFont.font(size: 10, weight: .regular))
                .foregroundColor(.recorderInk2)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            Text("However skymac's process should be consistent across different process tools")
                .font(RecorderFont.font(size: 10, weight: .regular))
                .foregroundColor(.recorderInk2)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                .fill(Color.recorderSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
    }

    private var memoryUsageScaleBar: some View {
        Capsule(style: .continuous)
            .fill(Color.recorderSurfaceSunken)
            .frame(height: 10)
            .overlay {
                // Three solid bands: good, caution, bad (thresholds at 33% and 66% of the bar).
                GeometryReader { geometry in
                    let width = geometry.size.width
                    HStack(spacing: 1) {
                        Rectangle().fill(Color.recorderGood).frame(width: width * 0.33)
                        Rectangle().fill(Color.recorderWarningText).frame(width: width * 0.33)
                        Rectangle().fill(Color.recorderCritical)
                    }
                    .background(Color.recorderSurface)
                }
                .clipShape(Capsule(style: .continuous))
                .allowsHitTesting(false)
            }
            .overlay {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .stroke(Color.recorderBorder, lineWidth: 1)
                        Rectangle()
                            .fill(Color.recorderInk2)
                            .frame(width: 1, height: 12)
                            .offset(x: max(0, (width * 0.33) - 0.5), y: -1)
                        Rectangle()
                            .fill(Color.recorderInk2)
                            .frame(width: 1, height: 12)
                            .offset(x: max(0, (width * 0.66) - 0.5), y: -1)
                    }
                }
                .allowsHitTesting(false)
            }
            .accessibilityLabel("Memory usage guide scale")
            .accessibilityValue("Thresholds at 1 and 2 gigabytes, with lower memory usage better")
    }

    private var memoryBoundaryValueRow: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                HStack {
                    Text("Good")
                        .font(RecorderFont.font(size: 10, weight: .semibold))
                    Spacer()
                    Text("Bad")
                        .font(RecorderFont.font(size: 10, weight: .semibold))
                }

                Text("Caution")
                    .font(RecorderFont.font(size: 10, weight: .semibold))
                    .frame(width: 50, alignment: .center)
                    .offset(x: max(0, (width * 0.495) - 25))

                Text("1.0 GB")
                    .font(RecorderFont.mono(size: 10, weight: .semibold))
                    .frame(width: 52, alignment: .center)
                    .offset(x: max(0, (width * 0.33) - 26))
                Text("2.0 GB")
                    .font(RecorderFont.mono(size: 10, weight: .semibold))
                    .frame(width: 52, alignment: .center)
                    .offset(x: max(0, (width * 0.66) - 26))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 14)
        .foregroundColor(.recorderInk2)
    }

    @ViewBuilder
    private func memoryRowIconView(for displayedRow: DisplayedMemoryRow) -> some View {
        switch displayedRow.kind {
        case .primary:
            processIconView(for: displayedRow.row)
                .frame(width: 17, height: 17)
        case .recorderCategory:
            RecorderSymbol("square.split.2x1.fill", size: 11, weight: .semibold)
                .foregroundColor(.recorderAccent)
                .frame(width: 17, height: 17)
        case .recorderFamily:
            RecorderSymbol("square.stack.3d.up.fill", size: 11, weight: .semibold)
                .foregroundColor(.recorderAccent)
                .frame(width: 17, height: 17)
        case .recorderComponent:
            RecorderSymbol("circle.hexagongrid.fill", size: 10, weight: .medium)
                .foregroundColor(.recorderInk2)
                .frame(width: 17, height: 17)
        }
    }

    private func textColor(for displayedRow: DisplayedMemoryRow) -> Color {
        if displayedRow.isRecorderCategory {
            return .recorderInk
        }
        if displayedRow.isRecorderFamily {
            return .recorderInk
        }
        if displayedRow.isRecorderComponent {
            return .recorderInk2
        }
        return .recorderInk
    }

    private func leadingPadding(for displayedRow: DisplayedMemoryRow) -> CGFloat {
        if displayedRow.isRecorderComponent {
            return 42
        }
        if displayedRow.isRecorderFamily {
            return 28
        }
        if displayedRow.isRecorderCategory {
            return 14
        }
        return 0
    }

    @ViewBuilder
    private func processIconView(for row: ProcessMemoryRow) -> some View {
        Group {
            if let icon = cachedProcessIcon(for: row) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: .radiusSm / 2, style: .continuous))
            } else {
                RecorderSymbol("app.fill", size: 12)
                    .foregroundColor(.recorderInk2)
            }
        }
        .onAppear {
            requestProcessIconIfNeeded(for: row)
        }
    }

    private func cachedProcessIcon(for row: ProcessMemoryRow) -> NSImage? {
        if let bundleID = processBundleID(for: row),
           let icon = appMetadataCache.icon(for: bundleID) {
            return icon
        }

        if row.id.hasPrefix("skymac-proc:") {
            return appMetadataCache.icon(forAppPath: preferredRecorderIconAppPath())
        }

        if isRecorderProcess(row),
           let icon = appMetadataCache.icon(forAppPath: preferredRecorderIconAppPath()) {
            return icon
        }

        if row.id == "app:skymac" {
            return appMetadataCache.icon(forAppPath: preferredRecorderIconAppPath())
        }

        if let appPath = processAppPath(from: row.id),
           let icon = appMetadataCache.icon(forAppPath: appPath) {
            return icon
        }

        if let icon = appMetadataCache.icon(forProcessName: row.name) {
            return icon
        }

        return nil
    }

    private func requestProcessIconIfNeeded(for row: ProcessMemoryRow) {
        if let bundleID = processBundleID(for: row) {
            appMetadataCache.requestMetadata(for: bundleID)
            if isRecorderProcess(row) {
                appMetadataCache.requestIcon(forAppPath: preferredRecorderIconAppPath())
            }
            appMetadataCache.requestIcon(forProcessName: row.name)
            return
        }

        if row.id.hasPrefix("skymac-proc:") {
            appMetadataCache.requestIcon(forAppPath: preferredRecorderIconAppPath())
            return
        }

        if row.id == "app:skymac" {
            appMetadataCache.requestIcon(forAppPath: preferredRecorderIconAppPath())
            return
        }

        if let appPath = processAppPath(from: row.id) {
            appMetadataCache.requestIcon(forAppPath: appPath)
            return
        }

        appMetadataCache.requestIcon(forProcessName: row.name)
    }

    private func isRecorderProcess(_ row: ProcessMemoryRow) -> Bool {
        if row.id == "app:skymac" || row.id.hasPrefix("skymac-proc:") {
            return true
        }

        guard let recorderBundleID = Bundle.main.bundleIdentifier?.lowercased(),
              let bundleID = processBundleID(for: row)?.lowercased() else {
            return false
        }
        return recorderBundleID == bundleID
    }

    private func processBundleID(for row: ProcessMemoryRow) -> String? {
        if row.id.hasPrefix("bundle:") {
            return String(row.id.dropFirst("bundle:".count))
        }
        if row.id == "app:skymac" {
            return Bundle.main.bundleIdentifier
        }
        return nil
    }

    private func processAppPath(from processGroupID: String) -> String? {
        guard processGroupID.hasPrefix("app:") else { return nil }
        let rawValue = String(processGroupID.dropFirst(4))
        guard rawValue.contains("/"), rawValue.hasSuffix(".app") else { return nil }
        return rawValue
    }

    private func preferredRecorderIconAppPath() -> String {
        let installedPath = Bundle.main.bundlePath
        if FileManager.default.fileExists(atPath: installedPath) {
            return installedPath
        }
        return Bundle.main.bundlePath
    }

    private func formatWindowDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let hours = clamped / 3600
        let minutes = clamped / 60
        let remainingMinutes = (clamped % 3600) / 60
        let remainingSeconds = clamped % 60

        if hours > 0 {
            if remainingMinutes == 0 {
                return "\(hours)h"
            }
            return "\(hours)h \(remainingMinutes)m"
        }
        if minutes == 0 {
            return "\(remainingSeconds)s"
        }
        if remainingSeconds == 0 {
            return "\(minutes)m"
        }
        return "\(minutes)m \(remainingSeconds)s"
    }
}
