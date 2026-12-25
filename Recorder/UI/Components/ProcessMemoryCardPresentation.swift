import Foundation
import SwiftUI

struct ProcessMemoryCardScrollTarget: Equatable {
    let id: String
    let anchorY: CGFloat
}

struct ProcessMemoryCardDisplayedRow: Identifiable {
    enum Kind {
        case primary(rank: Int, isPinnedRecorder: Bool)
        case recorderCategory
        case recorderFamily(categoryID: String)
        case recorderComponent(categoryID: String, familyID: String)
    }

    let row: ProcessMemoryRow
    let kind: Kind

    var id: String {
        switch kind {
        case .primary:
            return row.id
        case .recorderCategory:
            return ProcessMemoryCardPresentation.recorderCategoryRowID(row.id)
        case let .recorderFamily(categoryID):
            return ProcessMemoryCardPresentation.recorderFamilyRowID(
                categoryID: categoryID,
                familyID: row.id
            )
        case let .recorderComponent(categoryID, familyID):
            return "recorderComponent.\(categoryID).\(familyID).\(row.id)"
        }
    }

    var rank: Int? {
        switch kind {
        case let .primary(rank, _):
            return rank
        case .recorderCategory, .recorderFamily, .recorderComponent:
            return nil
        }
    }

    var isPinnedRecorder: Bool {
        switch kind {
        case let .primary(_, isPinnedRecorder):
            return isPinnedRecorder
        case .recorderCategory, .recorderFamily, .recorderComponent:
            return false
        }
    }

    var isRecorderCategory: Bool {
        if case .recorderCategory = kind {
            return true
        }
        return false
    }

    var isRecorderFamily: Bool {
        if case .recorderFamily = kind {
            return true
        }
        return false
    }

    var isRecorderComponent: Bool {
        if case .recorderComponent = kind {
            return true
        }
        return false
    }

    var recorderCategoryID: String? {
        switch kind {
        case .primary:
            return nil
        case .recorderCategory:
            return row.id
        case let .recorderFamily(categoryID):
            return categoryID
        case let .recorderComponent(categoryID, _):
            return categoryID
        }
    }

    var recorderFamilyID: String? {
        switch kind {
        case .primary:
            return nil
        case .recorderCategory:
            return nil
        case .recorderFamily:
            return row.id
        case let .recorderComponent(_, familyID):
            return familyID
        }
    }

    var recorderFamilyExpansionKey: String? {
        guard let categoryID = recorderCategoryID,
              let familyID = recorderFamilyID else { return nil }
        return ProcessCPUDisplayMetrics.recorderMemoryAttributionFamilyExpansionKey(
            categoryID: categoryID,
            familyID: familyID
        )
    }
}

struct ProcessMemoryCardPresentation {
    let totalRows: Int
    let visibleRows: Int
    let displayedRows: [ProcessMemoryCardDisplayedRow]
    let hasMoreRows: Bool
    let rankColumnWidth: CGFloat
    let allowsInnerScroll: Bool

    static func memoryProcessRowAnchorID(_ rowNumber: Int) -> String {
        "systemMonitor.memoryProcessRow.\(rowNumber)"
    }

    static func recorderCategoryRowID(_ categoryID: String) -> String {
        "recorderCategory.\(categoryID)"
    }

    static func recorderFamilyRowID(categoryID: String, familyID: String) -> String {
        "recorderFamily.\(categoryID).\(familyID)"
    }

    static func rankColumnWidth(
        for displayedRows: [ProcessMemoryCardDisplayedRow],
        compactWidth: CGFloat,
        expandedWidth: CGFloat
    ) -> CGFloat {
        let hasThreeDigitRank = displayedRows.contains { ($0.rank ?? 0) >= 100 }
        return hasThreeDigitRank ? expandedWidth : compactWidth
    }

    static func buildDisplayedRows(
        from snapshot: ProcessCPUSnapshot,
        visibleRows: Int,
        isRecorderExpanded: Bool,
        expandedAttributionCategoryIDs: Set<String>,
        expandedAttributionFamilyIDs: Set<String>
    ) -> [ProcessMemoryCardDisplayedRow] {
        let rankedRows = snapshot.topMemoryProcesses
        guard !rankedRows.isEmpty else { return [] }
        let recorderGroupKey = snapshot.recorderGroupKey

        var displayed = rankedRows
            .prefix(visibleRows)
            .enumerated()
            .map { offset, row in
                ProcessMemoryCardDisplayedRow(
                    row: row,
                    kind: .primary(rank: offset + 1, isPinnedRecorder: row.id == recorderGroupKey)
                )
            }

        if let recorderGroupKey,
           let recorderIndex = rankedRows.firstIndex(where: { $0.id == recorderGroupKey }),
           recorderIndex >= visibleRows {
            let recorderRow = ProcessMemoryCardDisplayedRow(
                row: rankedRows[recorderIndex],
                kind: .primary(rank: recorderIndex + 1, isPinnedRecorder: true)
            )

            if displayed.isEmpty {
                displayed.append(recorderRow)
            } else {
                displayed[displayed.count - 1] = recorderRow
            }
        }

        guard isRecorderExpanded,
              let recorderDisplayIndex = displayed.firstIndex(where: { $0.isPinnedRecorder }) else {
            return displayed
        }

        var expandedRows: [ProcessMemoryCardDisplayedRow] = []
        expandedRows.reserveCapacity(
            displayed.count
                + snapshot.recorderMemoryAttributionTree.categories.count
        )

        for (index, displayedRow) in displayed.enumerated() {
            expandedRows.append(displayedRow)
            guard index == recorderDisplayIndex else { continue }

            let attributionTree = snapshot.recorderMemoryAttributionTree
            for categoryRow in attributionTree.categories {
                let categoryDisplayedRow = ProcessMemoryCardDisplayedRow(
                    row: categoryRow,
                    kind: .recorderCategory
                )
                expandedRows.append(categoryDisplayedRow)

                guard expandedAttributionCategoryIDs.contains(categoryRow.id) else { continue }
                let familyRows = attributionTree.familiesByCategory[categoryRow.id] ?? []
                for familyRow in familyRows {
                    let familyDisplayedRow = ProcessMemoryCardDisplayedRow(
                        row: familyRow,
                        kind: .recorderFamily(categoryID: categoryRow.id)
                    )
                    expandedRows.append(familyDisplayedRow)

                    let familyExpansionKey = ProcessCPUDisplayMetrics.recorderMemoryAttributionFamilyExpansionKey(
                        categoryID: categoryRow.id,
                        familyID: familyRow.id
                    )
                    guard expandedAttributionFamilyIDs.contains(familyExpansionKey) else { continue }
                    let componentRows = attributionTree.componentsByCategoryFamily[familyExpansionKey] ?? []
                    expandedRows.append(contentsOf: componentRows.map {
                        ProcessMemoryCardDisplayedRow(
                            row: $0,
                            kind: .recorderComponent(
                                categoryID: categoryRow.id,
                                familyID: familyRow.id
                            )
                        )
                    })
                }
            }
        }

        return expandedRows
    }
}

@MainActor
final class ProcessMemoryCardController: ObservableObject {
    @Published private(set) var visibleRows: Int
    @Published private(set) var isHoveringRows = false
    @Published private(set) var isRecorderExpanded = false
    @Published private(set) var expandedAttributionCategoryIDs: Set<String> = []
    @Published private(set) var expandedAttributionFamilyIDs: Set<String> = []
    @Published var scrollTarget: ProcessMemoryCardScrollTarget?

    private let pageSize: Int
    private let recorderExpansionScrollAnchorY: CGFloat

    init(
        pageSize: Int = 10,
        recorderExpansionScrollAnchorY: CGFloat = 0
    ) {
        self.pageSize = pageSize
        self.recorderExpansionScrollAnchorY = recorderExpansionScrollAnchorY
        self.visibleRows = pageSize
    }

    func handleAppear() {
        visibleRows = pageSize
        scrollTarget = nil
        isHoveringRows = false
        isRecorderExpanded = false
        expandedAttributionCategoryIDs.removeAll()
        expandedAttributionFamilyIDs.removeAll()
    }

    func handleDisappear() {
        scrollTarget = nil
        isHoveringRows = false
        isRecorderExpanded = false
        expandedAttributionCategoryIDs.removeAll()
        expandedAttributionFamilyIDs.removeAll()
    }

    func handleRowsHoverChanged(_ hovering: Bool) {
        isHoveringRows = hovering
    }

    func clearScrollTarget() {
        scrollTarget = nil
    }

    func loadMore(totalRows: Int) {
        let nextStartRow = visibleRows + 1
        guard nextStartRow <= totalRows else { return }
        visibleRows = min(totalRows, visibleRows + pageSize)
        scrollTarget = ProcessMemoryCardScrollTarget(
            id: ProcessMemoryCardPresentation.memoryProcessRowAnchorID(nextStartRow),
            anchorY: 0
        )
    }

    func handleRowTap(
        _ displayedRow: ProcessMemoryCardDisplayedRow,
        snapshot: ProcessCPUSnapshot,
        onRecorderRowToggle: ((Bool) -> Void)? = nil
    ) {
        if displayedRow.isPinnedRecorder {
            let willExpand = !isRecorderExpanded
            withAnimation(.easeInOut(duration: 0.18)) {
                isRecorderExpanded = willExpand
                if !willExpand {
                    expandedAttributionCategoryIDs.removeAll()
                    expandedAttributionFamilyIDs.removeAll()
                }
            }
            if willExpand {
                scrollTarget = Self.recorderExpansionScrollTarget(
                    firstCategoryID: snapshot.recorderMemoryAttributionTree.categories.first?.id,
                    anchorY: recorderExpansionScrollAnchorY
                )
            }
            onRecorderRowToggle?(willExpand)
            return
        }

        if displayedRow.isRecorderCategory,
           let categoryID = displayedRow.recorderCategoryID {
            withAnimation(.easeInOut(duration: 0.18)) {
                if expandedAttributionCategoryIDs.contains(categoryID) {
                    expandedAttributionCategoryIDs.remove(categoryID)
                    expandedAttributionFamilyIDs = Set(
                        expandedAttributionFamilyIDs.filter { !$0.hasPrefix(categoryID + "|") }
                    )
                } else {
                    expandedAttributionCategoryIDs.insert(categoryID)
                }
            }
            return
        }

        guard displayedRow.isRecorderFamily,
              let familyExpansionKey = displayedRow.recorderFamilyExpansionKey else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            if expandedAttributionFamilyIDs.contains(familyExpansionKey) {
                expandedAttributionFamilyIDs.remove(familyExpansionKey)
            } else {
                expandedAttributionFamilyIDs.insert(familyExpansionKey)
            }
        }
    }

    func presentation(
        for snapshot: ProcessCPUSnapshot,
        isRowsScrollEnabled: Bool,
        compactRankColumnWidth: CGFloat,
        expandedRankColumnWidth: CGFloat
    ) -> ProcessMemoryCardPresentation {
        let totalRows = snapshot.topMemoryProcesses.count
        let clampedVisibleRows = min(max(pageSize, visibleRows), totalRows)
        let displayedRows = ProcessMemoryCardPresentation.buildDisplayedRows(
            from: snapshot,
            visibleRows: clampedVisibleRows,
            isRecorderExpanded: isRecorderExpanded,
            expandedAttributionCategoryIDs: expandedAttributionCategoryIDs,
            expandedAttributionFamilyIDs: expandedAttributionFamilyIDs
        )
        return ProcessMemoryCardPresentation(
            totalRows: totalRows,
            visibleRows: clampedVisibleRows,
            displayedRows: displayedRows,
            hasMoreRows: clampedVisibleRows < totalRows,
            rankColumnWidth: ProcessMemoryCardPresentation.rankColumnWidth(
                for: displayedRows,
                compactWidth: compactRankColumnWidth,
                expandedWidth: expandedRankColumnWidth
            ),
            allowsInnerScroll: Self.shouldEnableInnerScroll(
                isRowsScrollEnabled: isRowsScrollEnabled,
                visibleRows: clampedVisibleRows,
                displayedRowsCount: displayedRows.count,
                pageSize: pageSize
            )
        )
    }

    static func recorderExpansionScrollTarget(
        firstCategoryID: String?,
        anchorY: CGFloat = 0
    ) -> ProcessMemoryCardScrollTarget? {
        guard let firstCategoryID, !firstCategoryID.isEmpty else { return nil }
        return ProcessMemoryCardScrollTarget(
            id: ProcessMemoryCardPresentation.recorderCategoryRowID(firstCategoryID),
            anchorY: anchorY
        )
    }

    static func shouldEnableInnerScroll(
        isRowsScrollEnabled: Bool,
        visibleRows: Int,
        displayedRowsCount: Int,
        pageSize: Int = 10
    ) -> Bool {
        guard isRowsScrollEnabled else { return false }
        return visibleRows > pageSize || displayedRowsCount > visibleRows
    }

    static func parentHoverState(isHoveringRows: Bool, allowsInnerScroll: Bool) -> Bool {
        allowsInnerScroll && isHoveringRows
    }
}
