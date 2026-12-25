import SwiftUI
import AppKit

struct DatabaseSchemaView: View {
    let schemaText: String
    @Binding var isPresented: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Database Schema")
                    .font(.recorderTitle2)
                    .foregroundColor(.recorderInk)

                Spacer()

                Button(action: { isPresented = false }) {
                    RecorderSymbol("xmark.circle.fill", size: 20)
                        .foregroundColor(.recorderSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding()
            .background(Color.recorderBackground)

            Divider().overlay(Color.recorderBorder)

            ScrollView {
                Text(schemaText.isEmpty ? "Loading..." : schemaText)
                    .font(.recorderMonoSmall)
                    .foregroundColor(.recorderTermInk)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .background(Color.recorderTermBg)

            Divider().overlay(Color.recorderBorder)

            HStack {
                Spacer()

                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(schemaText, forType: .string)
                }) {
                    HStack(spacing: 6) {
                        RecorderSymbol("doc.on.doc", size: 13)
                        Text("Copy to Clipboard")
                    }
                    .font(.recorderCallout)
                }
                .buttonStyle(.plain)
                .foregroundColor(.recorderInk)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.recorderAccentWash)
                .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
            }
            .padding()
            .background(Color.recorderBackground)
        }
        .frame(width: 600, height: 500)
        .background(Color.recorderBackground)
        .clipShape(RoundedRectangle(cornerRadius: .radiusLg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: .radiusLg, style: .continuous).stroke(Color.recorderBorder, lineWidth: 1))
    }
}
