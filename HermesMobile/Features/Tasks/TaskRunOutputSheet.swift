import SwiftUI
import UIKit

struct TaskRunOutputSheet: View {
    let run: CronRunHistoryItem
    let output: CronRunOutput?
    let isLoading: Bool
    let errorMessage: String?
    let retry: () -> Void
    var failure: TaskFailure?
    var canOpenFix = false
    var fixInChat: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let text = matchingText, !text.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if run.isScriptOutputCut {
                                Text("The server shows only the start of this run's output.")
                                    .font(AppFont.footnote())
                                    .foregroundStyle(.appSecondary)
                            }
                            Text(text)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                } else if isLoading {
                    ProgressView("Loading output...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Could Not Load Output", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try Again", action: retry)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Empty Output", systemImage: "doc.text")
                    }
                }
            }
            .themedPageBackground()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let failure { failureBar(failure) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = matchingText
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .disabled(matchingText?.isEmpty != false)
                }
            }
        }
    }

    private func failureBar(_ failure: TaskFailure) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: failure.symbol)
                    .foregroundStyle(failure.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.label)
                        .font(AppFont.subheadline(weight: .semibold))
                    if let reason = failure.reason?.firstLineSummary(limit: 240), matchingText?.contains(reason) != true {
                        Text(reason)
                            .font(AppFont.footnote())
                            .lineLimit(5)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            if let fixInChat {
                Button(action: fixInChat) {
                    Label("Fix in Chat", systemImage: "bubble.left")
                        .font(AppFont.subheadline(weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color(.appSurface), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canOpenFix)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.bar)
    }

    private var title: String {
        guard let date = run.date else { return run.filename }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var matchingText: String? {
        guard let output, output.filename == run.filename else { return nil }
        return output.text
    }
}
