import SwiftUI
import RecorderShared

public struct OpenRouterAIAnswerView: View {
    @ObservedObject var viewModel: SearchViewModel
    var onSelectCitation: ((OpenRouterCitation) -> Void)?

    public init(
        viewModel: SearchViewModel,
        onSelectCitation: ((OpenRouterCitation) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onSelectCitation = onSelectCitation
    }

    @State private var didCopy = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    RecorderSymbol("sparkles", size: 13, weight: .semibold)
                        .foregroundColor(.recorderAccent)
                    Text("skymac AI Answer")
                        .font(.recorderHeadline)
                        .foregroundColor(.recorderPrimary)
                }

                Spacer()

                if viewModel.isAIGenerating {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                        Text("Synthesizing...")
                            .font(.recorderCaption2Medium)
                            .foregroundColor(.recorderSecondary)
                    }
                }

                if let answer = viewModel.aiGeneratedAnswer, !answer.isEmpty, !viewModel.isAIGenerating {
                    Button(action: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer, forType: .string)
                        didCopy = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            didCopy = false
                        }
                    }) {
                        HStack(spacing: 4) {
                            RecorderSymbol(didCopy ? "checkmark" : "doc.on.doc", size: 12)
                            Text(didCopy ? "Copied" : "Copy")
                                .font(.recorderCaption2Medium)
                        }
                        .foregroundColor(.recorderSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy answer")
                }

                Button(action: {
                    viewModel.clearAIAnswer()
                }) {
                    RecorderSymbol("xmark.circle.fill", size: 14)
                        .foregroundColor(.recorderInk2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear AI answer")
            }

            // Error banner if any
            if let error = viewModel.aiError {
                HStack(spacing: 10) {
                    RecorderSymbol("exclamationmark.triangle.fill", size: 14)
                        .foregroundColor(.recorderWarningText)
                    Text(error)
                        .font(.recorderCaption)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    Button("Open Settings") {
                        NotificationCenter.default.post(name: NSNotification.Name("OpenSettingsAI"), object: nil)
                    }
                    .font(.recorderCaptionMedium)
                    .foregroundColor(.recorderAccent)
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(Color.recorderWarningBg)
                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
            } else if let answer = viewModel.aiGeneratedAnswer {
                // Generated Text
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(answer.isEmpty && viewModel.isAIGenerating ? "Searching screen records..." : answer)
                            .font(.recorderCallout)
                            .lineSpacing(4)
                            .foregroundColor(.recorderPrimary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)

                // Citations list
                if !viewModel.aiCitations.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cited Screen Records:")
                            .font(.recorderCaption2Medium)
                            .foregroundColor(.recorderSecondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(viewModel.aiCitations) { citation in
                                    Button(action: {
                                        onSelectCitation?(citation)
                                    }) {
                                        HStack(spacing: 6) {
                                            RecorderSymbol("clock.arrow.circlepath", size: 10, label: "")
                                                .foregroundColor(.recorderAccent)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(citation.appName)
                                                    .font(.recorderTinyBold)
                                                    .foregroundColor(.recorderPrimary)
                                                Text(formatCitationDate(citation.timestamp))
                                                    .font(RecorderFont.mono(size: 9))
                                                    .foregroundColor(.recorderSecondary)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.recorderSurfaceSunken)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                                                .stroke(Color.recorderBorder, lineWidth: 1)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color.recorderSurface)
        .overlay(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: .radiusMd, style: .continuous))
        .recorderElevation(.md)
    }

    private func formatCitationDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
