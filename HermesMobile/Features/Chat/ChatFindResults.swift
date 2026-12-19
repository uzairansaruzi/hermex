import SwiftUI

struct ChatFindResults: View {
    @Bindable var find: ChatFind
    var sidebar = false
    var loadFailure: ChatTranscriptLoadFailure?

    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage(ChatTranscriptDisplaySettings.hidesAttachmentPathsKey) private var hidesAttachmentPaths = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if sidebar {
                VStack(spacing: 1) {
                    Text(find.isPromptList ? "Jump to Prompt" : "Find in Chat")
                        .font(AppFont.headline())
                    if !type.isAccessibilitySize {
                        Text(verbatim: find.title)
                            .font(AppFont.caption())
                            .foregroundStyle(Color(.appTextSecondary))
                    }
                }
                .foregroundStyle(.appPrimary)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .accessibilityAddTraits(.isHeader)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .padding(.top, 8)
            }
            field
                .foregroundStyle(.appPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            if let loadFailure {
                loadFailure
            } else {
                matches.foregroundStyle(.appPrimary)
            }
        }
        .frame(maxWidth: ChatReadingWidth.maximum)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.appCanvas).ignoresSafeArea())
        .onChange(of: find.focusRequest, initial: true) { focused = find.focusRequest != nil }
        .onChange(of: focused) { find.searchFocusChanged(focused) }
    }

    private var matches: some View {
        VStack(spacing: 0) {
            if !find.isPromptList {
                speakers
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView {
                        if find.visible.isEmpty || find.pendingExcerpt != nil {
                            status
                                .frame(minHeight: max(0, viewport.size.height - 24))
                                .padding(.horizontal, 22)
                        } else {
                            results
                        }
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .onChange(of: find.selectedID, initial: true) { _, id in
                        if let id { scroll.scrollTo(id, anchor: type.isAccessibilitySize ? .top : nil) }
                    }
                    .onChange(of: find.speaker) {
                        scroll.scrollTo("results-top", anchor: .top)
                        if sidebar { find.previewNewestIfNeeded() }
                    }
                    .onChange(of: find.query) { scroll.scrollTo("results-top", anchor: .top) }
                }
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                if !type.isAccessibilitySize {
                    Image(systemName: "magnifyingglass")
                        .font(AppFont.body(weight: .medium))
                        .foregroundStyle(Color(.appTextSecondary))
                        .accessibilityHidden(true)
                }
                TextField(find.isPromptList ? "Filter prompts" : find.roomMembers == nil ? "Find in Chat" : "Find in Room",
                          text: $find.query)
                    .font(AppFont.body())
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { focused = false }
                    .padding(.vertical, 8)
                if !find.query.isEmpty {
                    Button {
                        find.query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .foregroundStyle(Color(.appTextSecondary))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, find.query.isEmpty ? 12 : 0)
            .frame(minHeight: 44)
            .background(.quaternary, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { focused = true }
            Button("Done") { find.close() }
                .font(AppFont.body(weight: .semibold))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.tint)
                .frame(minWidth: 44, minHeight: 44)
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var speakers: some View {
        if let members = find.roomMembers { roomSpeakers(members) } else { chatSpeakers }
    }

    private func roomSpeakers(_ roomMembers: [BotGroupRoom.Member]) -> some View {
        let counts = !find.term.isEmpty && !find.hits.isEmpty
        var seen = Set<String>()
        let members = roomMembers.filter { seen.insert($0.id).inserted }
        let options = [ChatMatch.Speaker.all, .user] + members.map { .member($0.id) }
        return AppFilterStrip(options: options, selection: find.speaker, title: { speaker in
            let title = switch speaker {
            case .all: String(localized: "All")
            case .user: String(localized: "You")
            case .assistant: find.assistant
            case .member(let id): members.first { $0.id == id }?.name ?? id
            }
            guard counts else { return title }
            let count = speaker == .all ? find.hits.count : find.hits.count(where: { $0.speaker == speaker })
            return "\(title)  \(count.formatted())"
        }, pick: { find.speaker = $0 })
        .padding(.horizontal, -16)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .onChange(of: options, initial: true) {
            if !options.contains(find.speaker) { find.speaker = .all }
        }
    }

    @ViewBuilder private var chatSpeakers: some View {
        let counts = !find.term.isEmpty && !find.hits.isEmpty
        let users = counts ? find.hits.count(where: { $0.speaker == .user }) : 0
        let picker = Picker("Speaker", selection: $find.speaker) {
            option(String(localized: "All"), count: counts ? find.hits.count : nil).tag(ChatMatch.Speaker.all)
            option(String(localized: "You"), count: counts ? users : nil).tag(ChatMatch.Speaker.user)
            option(find.assistant, count: counts ? find.hits.count - users : nil).tag(ChatMatch.Speaker.assistant)
        }
        .labelsHidden()
        if type.isAccessibilitySize {
            picker.pickerStyle(.menu)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private func option(_ title: String, count: Int?) -> Text {
        Text(verbatim: count.map { "\(title)  \($0.formatted())" } ?? title)
    }

    private var results: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).id("results-top")
            ForEach(find.days(in: calendar)) { day in
                dayHeading(day.id)
                    .font(AppFont.footnote(weight: .semibold))
                    .foregroundStyle(Color(.appTextSecondary))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                    .padding(.horizontal, 8)
                ForEach(day.rows) { match in
                    let selected = match.id == find.selectedID
                    Button {
                        focused = false
                        find.select(match.id)
                    } label: {
                        ChatFindResultRow(match: match, assistant: match.sender ?? find.assistant, term: find.term, selected: selected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .id(match.id)
                    if match.id != day.rows.last?.id, !selected {
                        Divider().padding(.horizontal, 8)
                    }
                }
            }
            earlier
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 18)
    }

    private func dayHeading(_ date: Date?) -> Text {
        guard let date else { return Text("Unknown Date") }
        if calendar.isDateInToday(date) { return Text("Today") }
        if calendar.isDateInYesterday(date) { return Text("Yesterday") }
        return Text(date, format: .dateTime.month().day().year())
    }

    private var status: some View {
        VStack(spacing: 12) {
            if find.isPromptList && find.loadFailed {
                Text("Could Not Load Prompts")
                Button("Try Again") { find.retry += 1 }
            } else if find.transcriptFailed {
                Text("Could Not Load Messages")
            } else if let excerpt = find.pendingExcerpt {
                if let preview = excerpt.preview(hidingAttachmentPaths: hidesAttachmentPaths) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let isUser = excerpt.isFromUser {
                            ChatFindSpeaker(isUser: isUser, assistant: find.assistant)
                        }
                        Text(ChatFindResultRow.highlight(preview.text, term: find.term, selected: false))
                            .font(AppFont.body())
                            .lineLimit(type.isAccessibilitySize ? nil : 5)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quinary, in: .rect(cornerRadius: 14))
                    .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 2) }
                    .padding(.bottom, 8)
                }
                if find.hasSearched {
                    Text(find.hasOlder ? "Not in recent messages" : "No matching messages")
                    earlier
                    if !find.visible.isEmpty {
                        Button("Show results") { find.showOtherResults() }
                    }
                } else {
                    Text("Loading…").foregroundStyle(Color(.appTextSecondary))
                }
            } else if !find.hasSearched {
                if find.isPromptList { Text("Loading…").foregroundStyle(Color(.appTextSecondary)) }
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(Color(.appTextSecondary))
                    .accessibilityHidden(true)
                if find.isPromptList {
                    Text(find.term.isEmpty ? "No prompts" : "No matching prompts")
                } else {
                    Text("No matching messages")
                }
                if find.speaker != .all, !find.hits.isEmpty {
                    Button("Show all speakers") { find.speaker = .all }
                }
                if find.hasOlder {
                    earlier
                } else if !find.query.isEmpty && find.hits.isEmpty {
                    Button("Clear search") { find.query = ""; focused = true }
                }
            }
        }
        .font(AppFont.body(weight: .medium))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var earlier: some View {
        if find.hasOlder && !find.isPromptList {
            let loading = find.loadingOlder || find.requestedEarlier != nil || find.pendingSelection != nil
            Button {
                focused = false
                if loading { find.stopEarlierSearch() } else { find.searchEarlier() }
            } label: {
                Label {
                    if find.requestedEarlier != nil { Text("Cancel") }
                    else if loading { Text("Loading…") }
                    else if find.loadFailed { Text("Try Again") }
                    else { Text("Search earlier messages") }
                } icon: {
                    Image(systemName: find.requestedEarlier == nil ? "clock.arrow.circlepath" : "stop.circle")
                }
                .font(AppFont.subheadline(weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(.tint)
            .disabled(loading && find.requestedEarlier == nil)
        }
    }
}

private struct ChatFindSpeaker: View {
    let isUser: Bool
    let assistant: String
    @ScaledMetric(relativeTo: .footnote) private var markHeight: CGFloat = 14

    var body: some View {
        HStack(spacing: 6) {
            if isUser {
                Image(systemName: "person")
                    .accessibilityHidden(true)
                Text("You")
            } else {
                ComposerStartMark.path(height: markHeight)
                    .fill(.tint)
                    .frame(width: markHeight * 0.84, height: markHeight)
                    .accessibilityHidden(true)
                Text(verbatim: assistant)
            }
        }
        .font(AppFont.footnote(weight: .semibold))
        .foregroundStyle(Color(.appTextSecondary))
    }
}

private struct ChatFindResultRow: View {
    let match: ChatMatch
    let assistant: String
    let term: String
    let selected: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if match.prompt == nil {
                    let speaker = ChatFindSpeaker(isUser: match.speaker == .user, assistant: assistant)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            speaker.fixedSize()
                            Spacer(minLength: 4)
                            time.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            speaker
                            time
                        }
                    }
                }
                Text(Self.highlight(match.excerpt, term: term, selected: selected))
                    .font(AppFont.body())
                    .multilineTextAlignment(.leading)
                    .lineLimit(type.isAccessibilitySize ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if match.prompt != nil { time }
            }
            if !type.isAccessibilitySize {
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .medium))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .background(.tint.opacity(selected ? 0.11 : 0), in: .rect(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    private var time: some View {
        Group {
            if match.isWriting {
                Text("Writing")
            } else if let date = match.date {
                Text(date, style: .time)
            }
        }
        .font(AppFont.caption())
        .foregroundStyle(Color(.appTextSecondary))
    }

    static func highlight(_ text: String, term: String, selected: Bool) -> AttributedString {
        var result = AttributedString(text)
        guard !term.isEmpty else { return result }
        var start = result.startIndex
        while start < result.endIndex, let range = result[start...].range(
            of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current
        ), !range.isEmpty {
            result[range].backgroundColor = selected ? Color(.appAccent) : Color(.appAccent).opacity(0.24)
            if selected { result[range].foregroundColor = Color(.appOnAccent) }
            result[range].inlinePresentationIntent = .stronglyEmphasized
            start = range.upperBound
        }
        return result
    }
}

struct ChatFindLayer: ViewModifier {
    let find: ChatFind
    let model: ChatViewModel
    let ready: Bool
    let loadFailure: ChatTranscriptLoadFailure?
    @Environment(\.dismiss) private var dismiss
    let returnToSessionSearch: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .modifier(ChatFindPresentation(find: find, loadFailure: loadFailure) {
                find.close()
                if let returnToSessionSearch { returnToSessionSearch() } else { dismiss() }
            })
            .background {
                if find.mode == .messages { ChatFindDriver(find: find, model: model, ready: ready) }
                if find.isPresented, let jump = model.promptJump { ChatPromptDriver(find: find, jump: jump) }
            }
            .onChange(of: model.hermesBotChat?.engine.root, initial: true) {
                guard let engine = model.hermesBotChat?.engine, let root = engine.root else { return }
                find.identifyBotChat(root: root, tip: engine.storedKey)
            }
    }
}

struct ChatFindPresentation: ViewModifier {
    let find: ChatFind
    var loadFailure: ChatTranscriptLoadFailure?
    let back: () -> Void
    @Environment(\.sidebarFind) private var sidebar

    func body(content: Content) -> some View {
        let local = find.isPresented && sidebar !== find
        let showingResults = local && !find.isReading
        VStack(spacing: 0) {
            if local && find.isReading {
                ChatFindBar(find: find, back: back)
            }
            content
                .opacity(showingResults ? 0 : 1)
                .allowsHitTesting(!showingResults)
                .accessibilityHidden(showingResults)
        }
        .overlay {
            if showingResults {
                ChatFindResults(find: find, loadFailure: loadFailure)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
            }
        }
        .alert(Text(verbatim: find.failure ?? ""), isPresented: Binding(
            get: { find.failure != nil }, set: { if !$0 { find.failure = nil } }
        )) {}
    }
}

private struct ChatFindBar: View {
    let find: ChatFind
    let back: () -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: 0) {
            Button(action: find.returnsToSessions ? back : find.showResults) {
                HStack(spacing: 9) {
                    Image(systemName: find.returnsToSessions ? "chevron.backward" : "list.bullet")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    if !type.isAccessibilitySize {
                        Text(verbatim: caption)
                            .lineLimit(1)
                            .foregroundStyle(.appPrimary)
                    }
                }
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(find.returnsToSessions ? Text("Search sessions") : Text("Show results"))
            .accessibilityValue(Text(verbatim: caption))
            Text(verbatim: find.resultLabel)
                .font(AppFont.footnote().monospacedDigit())
                .foregroundStyle(Color(.appTextSecondary))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .layoutPriority(1)
                .padding(.trailing, 4)
            Group {
                Button("Previous match", systemImage: "chevron.up") { find.step(-1) }
                Button("Next match", systemImage: "chevron.down") { find.step(1) }
            }
            .disabled(find.visible.count < 2 || find.pendingSelection != nil)
            Button("Close search", systemImage: "xmark") { find.close() }
                .keyboardShortcut(.cancelAction)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FindButtonStyle())
        .font(AppFont.body(weight: .medium))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(maxWidth: ChatReadingWidth.maximum)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity)
        .background(Color(.appCanvas))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var caption: String {
        if find.isPromptList { return String(localized: "Prompts") }
        return find.trimmedQuery.isEmpty ? String(localized: "Messages") : find.trimmedQuery
    }

    private struct FindButtonStyle: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .foregroundStyle(.appPrimary)
                .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.5 : 1)
        }
    }
}
