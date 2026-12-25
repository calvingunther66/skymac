import SwiftUI
import RecorderShared

struct ProcessCPUSummaryCard: View {
    private static let cpuRowsPageSize = 10
    private static let cpuRowsContainerHeight: CGFloat = 268
    private static let tableLeadingPadding: CGFloat = 6
    private static let tableTrailingPadding: CGFloat = 10
    private static let tableVerticalPadding: CGFloat = 10
    private static let compactRankColumnWidth: CGFloat = 34
    private static let expandedRankColumnWidth: CGFloat = 42
    private static let processRowSpacing: CGFloat = 4
    private static let latestSampleTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter
    }()

    private let onRowsHoverChanged: ((Bool) -> Void)?
    private let isRowsScrollEnabled: Bool
    private let showsOCRBacklogAttribution: Bool

    private struct DisplayedCPURow: Identifiable {
        let row: ProcessCPURow
        let rank: Int
        let isPinnedRecorder: Bool

        var id: String { row.id }
    }

    @ObservedObject private var processCPUMonitor = ProcessCPUMonitor.shared
    @StateObject private var appMetadataCache = AppMetadataCache.shared
    @State private var cpuProcessRowsVisible = Self.cpuRowsPageSize
    @State private var cpuProcessScrollTargetID: String?
    @State private var isHoveringCPURows = false

    init(
        onRowsHoverChanged: ((Bool) -> Void)? = nil,
        isRowsScrollEnabled: Bool = true,
        showsOCRBacklogAttribution: Bool = false
    ) {
        self.onRowsHoverChanged = onRowsHoverChanged
        self.isRowsScrollEnabled = isRowsScrollEnabled
        self.showsOCRBacklogAttribution = showsOCRBacklogAttribution
    }

    var body: some View {
        let snapshot = processCPUMonitor.snapshot

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                RecorderSymbol("cpu", size: 13.5)
                    .foregroundColor(.recorderInk2)

                Text("CPU Log")
                    .font(.recorderCalloutBold)
                    .foregroundColor(.recorderInk)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Rectangle().fill(Color.recorderBorder).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
            Text("Now % is the latest sampled share of total machine capacity (\(max(snapshot.logicalCoreCount, 1)) cores). Avg % is the window average. Energy is cumulative per-process estimate.")
                .font(RecorderFont.font(size: 11, weight: .medium))
                .foregroundColor(.recorderInk2)

            if snapshot.hasRenderableCPUData {
                let totalRows = snapshot.topProcesses.count
                let visibleRows = min(max(Self.cpuRowsPageSize, cpuProcessRowsVisible), totalRows)
                let hasMoreRows = visibleRows < totalRows
                let displayedRows = buildDisplayedRows(from: snapshot, visibleRows: visibleRows)
                let rankColumnWidth = processRankColumnWidth(for: displayedRows)
                // Keep the parent scroll area in control until the user expands past the first page.
                let allowsInnerScroll = isRowsScrollEnabled && visibleRows > Self.cpuRowsPageSize

                Text(
                    "Sampled duration: \(formatWindowDuration(snapshot.sampleDurationSeconds))"
                        + " • Latest sample: \(formatLatestSampleTime(snapshot.latestSampleTimestamp))"
                        + " • \(formatEnergy(snapshot.totalTrackedEnergyJoules)) J"
                )
                    .font(RecorderFont.font(size: 10, weight: .medium))
                    .foregroundColor(.recorderInk2)

                VStack(spacing: 0) {
                    HStack {
                        Text("Top processes")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                        Spacer()
                        Text("Now %")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                            .frame(width: 50, alignment: .trailing)
                        Text("Energy (J)")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                            .frame(width: 62, alignment: .trailing)
                        Text("Avg %")
                            .font(RecorderFont.font(size: 10, weight: .bold))
                            .foregroundColor(.recorderAccent)
                            .frame(width: 46, alignment: .trailing)
                        Text("Peak %")
                            .font(RecorderFont.font(size: 10, weight: .semibold))
                            .foregroundColor(.recorderInk2)
                            .frame(width: 50, alignment: .trailing)
                    }
                    .padding(.bottom, 6)

                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: true) {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(displayedRows.enumerated()), id: \.element.id) { index, displayedRow in
                                    let row = displayedRow.row
                                    let rowNumber = displayedRow.rank
                                    let peakTotalSharePercent = snapshot.logicalCoreCount > 0
                                        ? ((snapshot.peakPercentByGroup[row.id] ?? 0) / Double(snapshot.logicalCoreCount))
                                        : 0

                                    HStack(spacing: Self.processRowSpacing) {
                                        Text("\(rowNumber).")
                                            .font(RecorderFont.mono(size: 12, weight: .medium))
                                            .foregroundColor(.recorderInk2)
                                            .lineLimit(1)
                                            .frame(width: rankColumnWidth, alignment: .leading)

                                        processIconView(for: row)
                                            .frame(width: 17, height: 17)

                                        Text(row.name)
                                            .font(RecorderFont.font(size: 12, weight: .regular))
                                            .foregroundColor(.recorderInk)
                                            .lineLimit(1)

                                        if displayedRow.isPinnedRecorder && showsOCRBacklogAttribution {
                                            RecorderBadge("OCR running", tone: .accent)
                                        }

                                        Spacer(minLength: 2)

                                        Text(formatCPUPercent(row.currentCapacityPercent))
                                            .font(RecorderFont.mono(size: 12, weight: .medium))
                                            .foregroundColor(.recorderInk)
                                            .frame(width: 50, alignment: .trailing)

                                        Text(formatEnergy(row.energyJoules))
                                            .font(RecorderFont.mono(size: 12, weight: .medium))
                                            .foregroundColor(.recorderInk)
                                            .frame(width: 62, alignment: .trailing)

                                        Text(formatCPUPercent(row.capacityPercent))
                                            .font(RecorderFont.mono(size: 12, weight: .semibold))
                                            .foregroundColor(.recorderInk)
                                            .frame(width: 46, alignment: .trailing)

                                        Text(formatCPUPercent(peakTotalSharePercent))
                                            .font(RecorderFont.mono(size: 12, weight: .medium))
                                            .foregroundColor(.recorderInk2)
                                            .frame(width: 50, alignment: .trailing)
                                    }
                                    .padding(.vertical, 3)
                                    .background(
                                        displayedRow.isPinnedRecorder
                                            ? Color.recorderAccentWash
                                            : Color.clear
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                    .id(cpuProcessRowAnchorID(rowNumber))

                                    if index < displayedRows.count - 1 {
                                        Rectangle().fill(Color.recorderBorder).frame(height: 1)
                                    }
                                }
                            }
                        }
                        .scrollDisabled(!allowsInnerScroll)
                        .frame(height: Self.cpuRowsContainerHeight)
                        .clipped()
                        .onHover { hovering in
                            isHoveringCPURows = hovering
                            onRowsHoverChanged?(Self.parentHoverState(
                                isHoveringRows: hovering,
                                allowsInnerScroll: allowsInnerScroll
                            ))
                        }
                        .onChange(of: allowsInnerScroll) { enabled in
                            onRowsHoverChanged?(Self.parentHoverState(
                                isHoveringRows: isHoveringCPURows,
                                allowsInnerScroll: enabled
                            ))
                        }
                        .onChange(of: cpuProcessScrollTargetID) { targetID in
                            guard let targetID else { return }
                            DispatchQueue.main.async {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    proxy.scrollTo(targetID, anchor: .top)
                                }
                                cpuProcessScrollTargetID = nil
                            }
                        }
                    }

                    if hasMoreRows {
                        HStack {
                            Spacer()
                            Button("Load 10 more") {
                                let nextStartRow = visibleRows + 1
                                guard nextStartRow <= totalRows else { return }
                                cpuProcessRowsVisible = min(totalRows, visibleRows + Self.cpuRowsPageSize)
                                cpuProcessScrollTargetID = cpuProcessRowAnchorID(nextStartRow)
                            }
                            .buttonStyle(.plain)
                            .font(RecorderFont.font(size: 11, weight: .semibold))
                            .foregroundColor(.recorderAccent)

                            Text("(\(visibleRows) / \(totalRows))")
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

                cpuUsageGuidePanel
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("No recent process CPU history yet. Sampling now...")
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
            cpuProcessRowsVisible = Self.cpuRowsPageSize
            cpuProcessScrollTargetID = nil
            isHoveringCPURows = false
        }
        .onDisappear {
            onRowsHoverChanged?(false)
        }
    }

    private func formatCPUPercent(_ percent: Double) -> String {
        String(format: "%.1f%%", percent)
    }

    private func formatEnergy(_ joules: Double) -> String {
        let safeJoules = max(0, joules)
        if safeJoules >= 100 {
            return String(format: "%.0f", safeJoules)
        }
        if safeJoules >= 10 {
            return String(format: "%.1f", safeJoules)
        }
        return String(format: "%.2f", safeJoules)
    }

    private func formatLatestSampleTime(_ timestamp: TimeInterval?) -> String {
        guard let timestamp else { return "waiting..." }
        return Self.latestSampleTimeFormatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private func cpuProcessRowAnchorID(_ rowNumber: Int) -> String {
        "systemMonitor.cpuProcessRow.\(rowNumber)"
    }

    static func parentHoverState(isHoveringRows: Bool, allowsInnerScroll: Bool) -> Bool {
        allowsInnerScroll && isHoveringRows
    }

    private func processRankColumnWidth(for displayedRows: [DisplayedCPURow]) -> CGFloat {
        let hasThreeDigitRank = displayedRows.contains { $0.rank >= 100 }
        return hasThreeDigitRank ? Self.expandedRankColumnWidth : Self.compactRankColumnWidth
    }

    private var cpuUsageGuidePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Avg CPU Usage Guide")
                .font(RecorderFont.font(size: 11, weight: .semibold))
                .foregroundColor(.recorderInk)

            cpuUsageScaleBar
                .padding(.top, 4)
            cpuBoundaryValueRow

            Text("Note: skymac will likely consume more Avg. CPU than other apps")
                .font(RecorderFont.font(size: 10, weight: .regular))
                .foregroundColor(.recorderInk2)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            Text("That is fine so long as it is within the green range. Pause OCR to reduce CPU usage.")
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

    private var cpuUsageScaleBar: some View {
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
            .accessibilityLabel("CPU usage guide scale")
            .accessibilityValue("Thresholds at 5 and 10 percent, with lower usage better")
    }

    private var cpuBoundaryValueRow: some View {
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

                Text("5%")
                    .font(RecorderFont.mono(size: 10, weight: .semibold))
                    .frame(width: 30, alignment: .center)
                    .offset(x: max(0, (width * 0.33) - 15))
                Text("10%")
                    .font(RecorderFont.mono(size: 10, weight: .semibold))
                    .frame(width: 36, alignment: .center)
                    .offset(x: max(0, (width * 0.66) - 18))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 14)
        .foregroundColor(.recorderInk2)
    }

    private func buildDisplayedRows(from snapshot: ProcessCPUSnapshot, visibleRows: Int) -> [DisplayedCPURow] {
        let rankedRows = snapshot.topProcesses
        guard !rankedRows.isEmpty else { return [] }
        let recorderGroupKey = snapshot.recorderGroupKey

        var displayed = rankedRows
            .prefix(visibleRows)
            .enumerated()
            .map { offset, row in
                DisplayedCPURow(
                    row: row,
                    rank: offset + 1,
                    isPinnedRecorder: row.id == recorderGroupKey
                )
            }

        if let recorderGroupKey,
           let recorderIndex = rankedRows.firstIndex(where: { $0.id == recorderGroupKey }),
           recorderIndex >= visibleRows {
            let recorderRow = DisplayedCPURow(
                row: rankedRows[recorderIndex],
                rank: recorderIndex + 1,
                isPinnedRecorder: true
            )

            if displayed.isEmpty {
                displayed.append(recorderRow)
            } else {
                displayed[displayed.count - 1] = recorderRow
            }
        }

        return displayed
    }

    @ViewBuilder
    private func processIconView(for row: ProcessCPURow) -> some View {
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

    private func cachedProcessIcon(for row: ProcessCPURow) -> NSImage? {
        if let bundleID = processBundleID(for: row),
           let icon = appMetadataCache.icon(for: bundleID) {
            return icon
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

    private func requestProcessIconIfNeeded(for row: ProcessCPURow) {
        if let bundleID = processBundleID(for: row) {
            appMetadataCache.requestMetadata(for: bundleID)
            if isRecorderProcess(row) {
                appMetadataCache.requestIcon(forAppPath: preferredRecorderIconAppPath())
            }
            appMetadataCache.requestIcon(forProcessName: row.name)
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

    private func isRecorderProcess(_ row: ProcessCPURow) -> Bool {
        if row.id == "app:skymac" {
            return true
        }

        guard let recorderBundleID = Bundle.main.bundleIdentifier?.lowercased(),
              let bundleID = processBundleID(for: row)?.lowercased() else {
            return false
        }
        return recorderBundleID == bundleID
    }

    private func processBundleID(for row: ProcessCPURow) -> String? {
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
