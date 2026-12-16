import SwiftUI

enum EditSource {
    case server, draft
}

struct EditChange<ID: Hashable>: Identifiable {
    let id: ID
    let label: String
    let server: String?
    let draft: String?
    let suggested: EditSource?
}

struct EditReview<ID: Hashable>: View {
    @Environment(\.dismiss) private var dismiss
    let changes: [EditChange<ID>]
    let apply: (Set<ID>) -> Void
    @State private var choices: [ID: EditSource] = [:]

    private func selection(for change: EditChange<ID>) -> EditSource? {
        choices[change.id] ?? change.suggested
    }

    var body: some View {
        NavigationStack {
            AppList {
                ForEach(changes) { change in
                    Section {
                        option(change, .server)
                        option(change, .draft)
                    } header: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: change.label)
                            if selection(for: change) == nil {
                                Spacer(minLength: 8)
                                Text("Required")
                                    .foregroundStyle(.appPrimary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Review")
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        apply(Set(changes.filter { selection(for: $0) == .draft }.map(\.id)))
                        dismiss()
                    }
                    .disabled(changes.contains { selection(for: $0) == nil })
                }
            }
        }
        .adaptiveFormPresentation()
    }

    private func option(_ change: EditChange<ID>, _ source: EditSource) -> some View {
        let selected = selection(for: change) == source
        let value = source == .draft ? change.draft : change.server
        return Button {
            choices[change.id] = source
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(AppFont.title3())
                    .foregroundStyle(selected ? Color(.appAccent) : Color(.appSeparator))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source == .draft ? "Draft" : "Server")
                        .font(AppFont.footnote(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                    if let value, !value.isEmpty {
                        Text(verbatim: value)
                            .foregroundStyle(.appPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Not set").foregroundStyle(.appSecondary)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
