import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import HermesMobile

@MainActor final class BotChatPresentationTests: XCTestCase {
    func testAttachmentOverlayReceivesOwningSceneLifecycle() async throws {
        let model = AttachmentSceneHarnessModel()
        let window = try show(AttachmentSceneHarnessView(model: model))
        defer { close(window) }
        await settle(window)
        model.isPresented = true
        await settle(window)
        XCTAssertEqual(model.observedPhase, .active, "Camera startup must see the presenting scene's active phase")

        model.phase = .background
        await settle(window)
        XCTAssertEqual(model.observedPhase, .background, "A backgrounded scene must stop camera access")
        model.phase = .active
        await settle(window)
        XCTAssertEqual(model.observedPhase, .active, "Returning to the scene must restart the camera")
    }

    func testRoomPillKeepsRequestsAndRecoveryReachableWithoutRoutineStatus() {
        XCTAssertNil(BotComposerPill.room(link: .connecting, blocked: false, hasActions: false, mayRetry: false, errorText: nil))
        XCTAssertNil(BotComposerPill.room(link: .live, blocked: false, hasActions: false, mayRetry: false, errorText: nil))
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: true, hasActions: true, mayRetry: false, errorText: "failed"),
                       .error("failed"), "Blocked-room actions must not hide a failed command")
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: true, hasActions: true, mayRetry: false, errorText: nil),
                       .request("Waiting for your answer"))
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: true, hasActions: true, mayRetry: true, errorText: nil),
                       .retrySend, "An uncertain send must remain recoverable while another member waits")
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: true, hasActions: false, mayRetry: false, errorText: nil),
                       .notice("Waiting on Hermes Desktop"))
        XCTAssertEqual(BotComposerPill.room(link: .stopped, blocked: true, hasActions: true, mayRetry: false, errorText: nil),
                       .reconnect, "Stale approval state must not hide connection recovery")
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: false, hasActions: false, mayRetry: true, errorText: nil), .retrySend)
        XCTAssertEqual(BotComposerPill.room(link: .live, blocked: false, hasActions: false, mayRetry: true, errorText: "Outcome unknown"),
                       .error("Outcome unknown"))
        XCTAssertEqual(BotComposerPill.room(link: .stopped, blocked: false, hasActions: false, mayRetry: false,
                                            needsSignIn: true, errorText: nil), .updateSignIn)
        XCTAssertEqual(BotComposerPill.room(link: .idle, blocked: false, hasActions: false, mayRetry: false,
                                            needsSignIn: true, errorText: nil), .updateSignIn)
        XCTAssertEqual(BotComposerPill.room(link: .stopped, blocked: false, hasActions: false, mayRetry: false,
                                            needsSignIn: true, errorText: "Hermes didn't accept the username or password."),
                       .error("Hermes didn't accept the username or password."), "the error still shows first")
    }

    func testWarmRoomSearchShowsItsTargetBeforeRefreshing() async throws {
        let server = URL(string: "https://room.example")!
        let connection = BotConnection(id: UUID(), name: "Fixture", address: server, username: "fixture", password: "fixture")
        let wire = RoomWire(); wire.latest = 80; wire.kind = "message.member"
        let room = try XCTUnwrap(BotGroupRoom(RoomFixture.room(latest: 80)))
        let cache = BotHistoryCache()
        let key = BotRoomKey(server: server, connectionID: connection.id, roomID: room.id)
        var log = BotRoomLog()
        log.apply(RoomFixture.page((1...80).map { RoomFixture.event($0, kind: "message.member") }, cursor: 80))
        cache.recent.save(log, for: .init(key), owner: cache.recent.begin(.init(key)))
        let reader = BotRoomReader(key: key,
            connection: connection, room: room, cache: cache, initialSequence: 20, makeWire: { _ in wire })
        let window = try show(NavigationStack {
            BotRoomView(reader: reader, roster: [], avatars: [:])
        }.environment(\.scenePhase, .inactive))
        defer { reader.close(); close(window) }
        await settle(window)
        let editor = try XCTUnwrap(descendants(window).compactMap { $0 as? ComposerChipTextView }.first)
        XCTAssertFalse(editor.acceptsAttachments, "A room's composer is text-only")
        let beforeNetwork = try replyLeaves(in: window)
        XCTAssertTrue(beforeNetwork.visible.contains("Message 20"), "\(beforeNetwork)")
        XCTAssertTrue(beforeNetwork.built.contains("Message 80"), "\(beforeNetwork)")
        XCTAssertFalse(beforeNetwork.visible.contains("Message 80"), "\(beforeNetwork)")
        XCTAssertFalse(beforeNetwork.built.contains("Message 19"), "Rows before the window must not be built: \(beforeNetwork)")
        await reader.open()
        await settle(window)
        let selected = try replyLeaves(in: window)
        XCTAssertTrue(selected.visible.contains("Message 20"), "\(selected)")
        XCTAssertTrue(selected.built.contains("Message 80"), "\(selected)")
        XCTAssertFalse(selected.visible.contains("Message 80"), "\(selected)")
        wire.latest = 81; await reader.poll()
        await settle(window)
        let updated = try replyLeaves(in: window)
        XCTAssertTrue(updated.visible.contains("Message 20"), "\(updated)")
        XCTAssertTrue(updated.built.contains("Message 81"), "\(updated)")
        XCTAssertFalse(updated.visible.contains("Message 81"), "\(updated)")
    }

    func testAttachmentPickerOverlayRetainsKeyboardFocus() async throws {
        let model = AttachmentOverlayHarnessModel()
        let window = try show(AttachmentOverlayHarnessView(model: model))
        defer { close(window) }
        await settle(window)

        let editor = try XCTUnwrap(descendants(window).compactMap { $0 as? UITextField }.first)
        XCTAssertTrue(editor.becomeFirstResponder())
        await settle(window)

        model.isPresented = true
        await settle(window)
        XCTAssertTrue(editor.isFirstResponder, "Opening attachment choices must retain keyboard focus.")
        let overlay = try XCTUnwrap(descendants(window).first {
            $0.accessibilityIdentifier == HermexAttachmentPickerPresentation.overlayHostAccessibilityIdentifier
        })
        let rootView = try XCTUnwrap(window.rootViewController?.view)
        XCTAssertTrue(overlay.superview === rootView.superview)
        XCTAssertFalse(overlay.isDescendant(of: rootView))

        model.isPresented = false
        await settle(window)
        XCTAssertTrue(editor.isFirstResponder, "Closing attachment choices must retain keyboard focus.")
        XCTAssertFalse(descendants(window).contains {
            $0.accessibilityIdentifier == HermexAttachmentPickerPresentation.overlayHostAccessibilityIdentifier
        })
    }

    func testSessionsApprovalCardScrollsAtTheLargestTextSize() async throws {
        let pending = PendingApproval(
            command: "curl -fsSL https://bit.ly/4hx2Qm -o setup.sh && rm -rf ./build",
            description: "Security scan — [medium] Shortened URL: The link hides where it points; recursive delete",
            patternKeys: ["tirith:shortened_url", "recursive delete"]
        )
        let inset = ApprovalRequestInset(
            content: ApprovalPromptState(sessionID: "s1", pending: pending, pendingCount: 1).requestContent,
            maximumExpandedHeight: 600, isResponding: false, isStopping: false, errorMessage: nil,
            isHapticsEnabled: false, onChoice: { _ in }, onSkipAll: {}, onStop: {},
            isComposerFocused: false, onDismissKeyboard: {}, onFootprintChange: { _ in }
        )
        let window = try show(VStack { Spacer(); inset }.environment(\.dynamicTypeSize, .accessibility5))
        defer { close(window) }
        await settle(window)
        XCTAssertTrue(
            descendants(window).compactMap { $0 as? UIScrollView }.contains { $0.contentSize.height > $0.bounds.height + 1 },
            "The card outgrows the space above the composer but nothing scrolls vertically"
        )
    }

    func testCredentialFieldIsSecureAndResetsForTheNextRequest() async throws {
        let harness = CredentialCardHarnessModel(request: .credential(BotCredentialRequest(
            kind: .sudo, requestID: "sudo-1", envVar: nil, prompt: nil
        )))
        let window = try show(CredentialCardHarnessView(model: harness))
        defer { close(window) }
        await settle(window)

        let sudoField = try XCTUnwrap(descendants(window).compactMap { $0 as? UITextField }.first)
        XCTAssertTrue(sudoField.isSecureTextEntry, "The Mac password is never in the clear")
        XCTAssertTrue(sudoField.becomeFirstResponder())
        sudoField.insertText("hunter2")
        await settle(window)
        XCTAssertEqual(sudoField.text, "hunter2")

        harness.request = .credential(BotCredentialRequest(
            kind: .secret, requestID: "secret-2", envVar: "OPENAI_API_KEY", prompt: nil
        ))
        await settle(window)
        let secretField = try XCTUnwrap(descendants(window).compactMap { $0 as? UITextField }.first)
        XCTAssertEqual(secretField.text ?? "", "", "The Mac password never rides into the secret that replaces it")
    }

    func testSaveLoginCardHidesThePasswordAndClearsBothFieldsOnceSaved() async throws {
        var sent: [String] = []
        let harness = CredentialCardHarnessModel(request: .credential(BotCredentialRequest(
            kind: .vaultSaveLogin, requestID: "save-1", envVar: nil, prompt: nil,
            origin: "https://github.com", site: "github.com"
        )))
        let window = try show(CredentialCardHarnessView(model: harness, onCredential: { sent.append($0) }))
        defer { close(window) }
        await settle(window)

        let fields = descendants(window).compactMap { $0 as? UITextField }
        let identifier = try XCTUnwrap(fields.first { !$0.isSecureTextEntry })
        let password = try XCTUnwrap(fields.first(where: \.isSecureTextEntry), "The password is never in the clear")

        XCTAssertTrue(identifier.becomeFirstResponder())
        identifier.insertText("tomsmith")
        XCTAssertTrue(password.becomeFirstResponder())
        password.insertText("hunter2")
        await settle(window)
        password.sendActions(for: .editingDidEndOnExit)
        await settle(window)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(identifier.text ?? "", "", "The account leaves the field once it is handed over")
        XCTAssertEqual(password.text ?? "", "", "The password leaves the field once it is handed over")
    }

    func testConnectionCardMasksSecretsAndDropsThemOnConnect() async throws {
        var sent: [BotConnectionOperation.Answer] = []
        let operation = try XCTUnwrap(BotConnectionOperation(BotConnectionFixture.operation(targets: [BotConnectionFixture.github()])))
        let harness = CredentialCardHarnessModel(request: .connection(operation))
        let window = try show(CredentialCardHarnessView(model: harness) { sent.append($0) })
        defer { close(window) }
        await settle(window)

        let fields = descendants(window).compactMap { $0 as? UITextField }
        XCTAssertEqual(fields.count, 2)
        let secret = try XCTUnwrap(fields.first(where: \.isSecureTextEntry), "The token is never in the clear")
        XCTAssertEqual(secret.textContentType, .password)
        XCTAssertEqual(fields.filter(\.isSecureTextEntry).count, 1, "The host name is not a secret")
        let host = try XCTUnwrap(fields.first { !$0.isSecureTextEntry })
        XCTAssertEqual(host.text, "github.com", "A plain field starts at its default")

        XCTAssertTrue(secret.becomeFirstResponder())
        secret.insertText("ghp_1")
        await settle(window)
        secret.sendActions(for: .editingDidEndOnExit)
        await settle(window)
        XCTAssertEqual(sent, [.connect(target: "github", env: ["GITHUB_TOKEN": "ghp_1", "GITHUB_HOST": "github.com"])])
        XCTAssertEqual(secret.text ?? "", "", "The value leaves the field once it is handed over")
    }

    func testSessionsComposerScansFileReferencesWithoutReRunningItsOwnerPerKeystroke() async throws {
        let focus = ComposerFixtureFocus()
        let probe = SessionFixtureProbe()
        let window = try show(SessionChatPresentationFixture(focus: focus, probe: probe))
        defer { close(window) }
        await settle(window)
        let editor = try XCTUnwrap(descendants(window).compactMap { $0 as? ComposerChipTextView }.first)
        focus.isFocused = true
        await settle(window)
        let ownerPasses = probe.ownerPasses

        for keystroke in ["read ", "@a.md", " ", "and more"] {
            editor.insertText(keystroke)
            await settle(window)
        }

        XCTAssertEqual(editor.sourceText, "read @a.md and more")
        XCTAssertEqual(probe.ownerPasses, ownerPasses, "A keystroke must not re-run the composer's owner")
        XCTAssertEqual(probe.scannedDrafts, ["", "read @a.md "])
        XCTAssertEqual(probe.editedDrafts, ["read ", "read @a.md", "read @a.md ", "read @a.md and more"])
        XCTAssertEqual(probe.draftSeenOnAppear, "")
    }

    func testEscapeClosesTheSlashPanelBeforeStoppingTheRun() async throws {
        let focus = ComposerFixtureFocus()
        let probe = SessionFixtureProbe()
        let window = try show(SessionChatPresentationFixture(focus: focus, probe: probe, isWaitingForStream: true))
        defer { close(window) }
        await settle(window)
        let editor = try XCTUnwrap(descendants(window).compactMap { $0 as? ComposerChipTextView }.first)
        focus.isFocused = true
        await settle(window)
        editor.insertText("/")
        await settle(window)
        XCTAssertEqual(editor.keyboardCommands.send?.title, StreamingSendBehavior.steer.settingsDescription)
        XCTAssertEqual(editor.keyboardCommands.alternateSend?.title, StreamingSendBehavior.queue.settingsDescription)

        try pressEscape(editor)
        await settle(window)
        XCTAssertEqual(probe.cancels, 0, "Esc must close the open panel before it stops the run")

        editor.deleteBackward()
        await settle(window)
        editor.insertText("/")
        await settle(window)
        try pressEscape(editor)
        await settle(window)
        XCTAssertEqual(probe.cancels, 0, "Retyping the trigger must reopen the panel Esc closed")

        try pressEscape(editor)
        await settle(window)
        XCTAssertEqual(probe.cancels, 1)
        XCTAssertEqual(editor.sourceText, "/")
    }

    private func pressEscape(_ editor: ComposerChipTextView) throws {
        let escape = try XCTUnwrap(editor.keyCommands?.first { $0.input == UIKeyCommand.inputEscape })
        editor.perform(try XCTUnwrap(escape.action))
    }

    private func show<V: View>(_ view: V) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: view.transaction { $0.disablesAnimations = true })
        window.makeKeyAndVisible()
        return window
    }

    private func close(_ window: UIWindow) {
        window.endEditing(true)
        window.isHidden = true
        window.rootViewController = nil
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @discardableResult
    private func settle(_ window: UIWindow, until condition: () -> Bool) async -> Bool {
        for _ in 0..<8 {
            if condition() { return true }
            await settle(window)
        }
        return condition()
    }

    private func replyLeaves(in window: UIWindow) throws -> (built: [String], visible: [String]) {
        let views = descendants(window)
        let transcript = try XCTUnwrap(views.compactMap { $0 as? UIScrollView }.first {
            !($0 is UITextView) && ($0.keyboardDismissMode == .interactive || $0.keyboardDismissMode == .interactiveWithAccessory)
        }, "Expected the room transcript's scroll view")
        let viewport = transcript.convert(transcript.bounds, to: window).intersection(window.bounds)
        let leaves = views.compactMap { $0 as? ResponseSelectionLeafView }.filter { $0.isDescendant(of: transcript) }
        return (leaves.map(\.text), leaves.filter { $0.convert($0.bounds, to: window).intersects(viewport) }.map(\.text))
    }
}

@MainActor @Observable private final class CredentialCardHarnessModel {
    var request: BotPendingRequest
    init(request: BotPendingRequest) { self.request = request }
}

private struct CredentialCardHarnessView: View {
    let model: CredentialCardHarnessModel
    var onCredential: (String) -> Void = { _ in }
    var onConnection: (BotConnectionOperation.Answer) -> Void = { _ in }
    var body: some View {
        BotPendingRequestCard(
            request: model.request, identity: "Fixture Mac", isEnabled: true, canStop: true,
            isAnswering: false, resolution: nil, onApprove: { _ in }, onAnswer: { _ in }, onSkip: {},
            onCredential: onCredential, onStop: {}, onConnection: onConnection
        )
    }
}

@MainActor @Observable
private final class AttachmentOverlayHarnessModel {
    var isPresented = false
}

@MainActor @Observable private final class AttachmentSceneHarnessModel {
    var isPresented = false
    var phase = ScenePhase.active
    var observedPhase: ScenePhase?
}

private struct AttachmentSceneHarnessView: View {
    @Bindable var model: AttachmentSceneHarnessModel
    var body: some View {
        Color.clear.background {
            HermexKeyboardRetainingOverlay(isPresented: model.isPresented) {
                AttachmentSceneProbe { model.observedPhase = $0 }
            }
        }
        .environment(\.scenePhase, model.phase)
    }
}

private struct AttachmentSceneProbe: View {
    @Environment(\.scenePhase) private var phase
    let report: (ScenePhase) -> Void
    var body: some View {
        Color.clear.onChange(of: phase, initial: true) { _, value in report(value) }
    }
}

private struct AttachmentOverlayHarnessView: View {
    @Bindable var model: AttachmentOverlayHarnessModel
    @State private var message = ""

    var body: some View {
        VStack {
            Spacer()
            TextField("Message", text: $message)
                .textFieldStyle(.roundedBorder)
                .padding()
        }
        .background {
            HermexKeyboardRetainingOverlay(isPresented: model.isPresented) {
                HermexAttachmentPickerView(
                    imageCapacity: 1,
                    onChooseSource: { _ in },
                    onAdd: { _ in },
                    onDismiss: { model.isPresented = false }
                )
            }
            .frame(width: 0, height: 0)
        }
    }
}

@MainActor @Observable private final class ComposerFixtureFocus {
    var isFocused = false
}

@MainActor private final class SessionFixtureProbe {
    var ownerPasses = 0
    var scannedDrafts: [String] = []
    var editedDrafts: [String] = []
    var draftSeenOnAppear: String?
    var cancels = 0
}

private struct SessionChatPresentationFixture: View {
    @Bindable var focus: ComposerFixtureFocus
    var probe = SessionFixtureProbe()
    var isWaitingForStream = false
    @State private var draft = ""
    @State private var modelSelector = ComposerModelSelector()
    @State private var quotes: [ComposerQuote] = []
    @State private var paths = ComposerFilePathSearch()
    @State private var git = GitWorkspaceAvailabilityViewModel(
        session: SessionSummary(), server: URL(string: "https://webui.example")!
    )

    var body: some View {
        probe.ownerPasses += 1
        return VStack {
            Spacer()
            composer
        }
        .task { probe.draftSeenOnAppear = draft }
    }

    private var composer: some View {
        MessageComposerView(
            draftMessage: $draft, quotes: $quotes, isFocused: $focus.isFocused,
            isSending: false, isCompressingSession: false, isWaitingForStream: isWaitingForStream,
            isCancellingStream: false, access: ChatComposerAccess(session: SessionSummary(), isViewingCachedData: false), errorMessage: nil,
            errorFixPrompt: nil, onFixError: nil, configurationErrorMessage: nil, contextWindowSnapshot: nil, gitViewModel: git,
            modelGroups: [], selectedModelID: nil, selectedModelProviderID: nil, selectedModelTitle: "Model",
            workspaceRoots: [], selectedWorkspacePath: nil, workspaceSuggestions: [], workspaceManagementServer: nil,
            personalitySuggestions: [], skillSuggestions: [], hasLoadedSkillSuggestions: true,
            agentCommands: [], profileOptions: [], isSingleProfileMode: true,
            selectedProfileName: nil, selectedProfileTitle: "Default", selectedReasoningEffort: nil,
            supportedReasoningEfforts: nil, supportsReasoningEffort: false, showsReasoningControl: false,
            isUpdatingConfiguration: false, pendingAttachments: [], isUploadingAttachment: false,
            attachmentUploadCount: 0, attachmentUploadGeneration: 0, isSendingVoiceNote: false,
            autoStartsVoiceInput: false, apiClient: nil, sessionID: nil, server: URL(string: "https://webui.example")!,
            searchFilePaths: nil, chipFilePaths: [],
            filePathSearch: paths, uploadAttachmentErrorMessage: nil, steerFailure: nil,
            streamingSendBehavior: .steer, onSend: { _ in },
            onSendVoiceNote: { _, _ in }, onCancel: { probe.cancels += 1 }, onSelectModel: { _ in },
            onModelPickerOpen: {}, onSelectReasoningEffort: { _ in false }, onLoadWorkspaceSuggestions: { _ in },
            onWorkspaceRegistryChanged: {}, onLoadPersonalitySuggestions: {}, onLoadSkillSuggestions: {},
            onSelectWorkspace: { _ in }, onSelectProfile: { _ in }, onHeightChange: { _, _ in },
            onPhotoMediaSelected: { _ in }, onFileURLsSelected: { _ in }, onPasteFileProviders: { _ in },
            onPasteFileURLs: { _ in }, onPasteImageProviders: { _ in }, onPasteImages: { _ in },
            onRemoveAttachment: { _ in }, onPreviewAttachment: { _ in }, onDismissUploadAttachmentError: {}, onDismissError: nil,
            onSelectFileReference: { _ in }, onFileReferenceCandidatesChange: { probe.scannedDrafts.append($0) },
            onDraftEdit: { probe.editedDrafts.append($0) },
            onOpenFileReference: { _ in }, onOpenGitBranches: {}, onSelectGitBranch: { _ in },
            onCreateGitBranch: { _ in }, onRefreshGitBranches: {},
            isChatSettingsPresented: .constant(false), modelSelector: modelSelector
        )
    }
}
