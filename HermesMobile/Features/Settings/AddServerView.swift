import AuthenticationServices
import SwiftUI

struct AddServerView: View {
    private enum Field: Hashable { case address, username, password }
    private enum SubmitPlacement { case inline, footer, toolbar }

    @FocusState private var focusedField: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Bindable var authManager: AuthManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    private let onAdded: (URL) -> Void
    private let isSigningInAgain: Bool
    @State private var form: OnboardingViewModel
    @State private var operation: Task<Void, Never>?
    @State private var isConfirmingReplace = false
    @State private var scrollPosition = ScrollPosition(idType: Field.self)
    @State private var displayName = ""
    @State private var initials = ""
    @State private var colorHex = HeaderLogoColor.defaultHex

    init(authManager: AuthManager, entry: OnboardingViewModel.Entry = .addServer, savedServer: URL? = nil,
         moveSource: OnboardingViewModel.MoveSource? = nil, onAdded: @escaping (URL) -> Void = { _ in }) {
        self.authManager = authManager
        self.onAdded = onAdded
        isSigningInAgain = savedServer != nil
        _form = State(initialValue: OnboardingViewModel(
            entry: entry,
            moveSource: moveSource,
            savedServer: savedServer,
            savedHeaders: savedServer.map(authManager.savedCustomHeaders(for:)) ?? [],
            initialErrorMessage: savedServer == nil ? nil : authManager.lastErrorMessage
        ))
    }

    private var canSubmit: Bool { form.canSubmit && !form.isWorking }
    private var isMoveSignIn: Bool { form.moveSource != nil }

    private var title: String {
        if isMoveSignIn { return String(localized: "Sign in to Hermes") }
        return isSigningInAgain ? String(localized: "Sign In") : String(localized: "Add Server")
    }

    private var submitTitle: String {
        if form.isWorking { return form.detectedKind == nil ? String(localized: "Checking server…") : String(localized: "Connecting…") }
        if form.showsHermesSignIn, form.signInMethod == .browser { return String(localized: "Sign In with Browser") }
        if form.detectedKind == nil, !form.showsPasswordField { return String(localized: "Continue") }
        return String(localized: "Connect")
    }

    private var showsSignIn: Bool {
        form.offersSignInChoice || form.browserHeaderRejection != nil || form.showsPasswordField
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                connectionForm(submitPlacement: submitPlacement(in: proxy.size))
            }
            .defaultFocus($focusedField, isSigningInAgain ? .password : .address)
            .onChange(of: form.showsPasswordField) { _, shown in
                if !shown {
                    scrollPosition.scrollTo(edge: .top)
                } else if form.savedSignIns.isEmpty, form.errorMessage == nil {
                    focusedField = form.showsHermesCredentials ? .username : .password
                }
            }
            .themedPageBackground()
            .navigationTitle(title)
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .confirmationDialog("Replace the webui server?", isPresented: $isConfirmingReplace, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { submit(replacingWebuiServer: true) }
        } message: {
            Text("Its sign-in, cached chats and drafts are removed from this iPhone. Conversations on the host stay.")
        }
        .adaptiveFormPresentation()
        .onAppear {
            if form.serverURLString.isEmpty { focusedField = .address }
        }
        .onDisappear { operation?.cancel() }
    }

    private func submitPlacement(in size: CGSize) -> SubmitPlacement {
        if dynamicTypeSize.isAccessibilitySize { return .inline }
        if size.height < 240 { return .toolbar }
        if !showsSignIn && size.width >= 520 && size.height >= 440 { return .inline }
        return .footer
    }

    private func connectionForm(submitPlacement: SubmitPlacement) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsCard(title: String(localized: "Hermes address"), isFocused: focusedField == .address) {
                        addressFields
                    }
                    .disabled(form.isConnectionLocked)

                    statusLine
                        .padding(.horizontal, 4)
                }

                if showsSignIn {
                    SettingsCard(title: String(localized: "Sign In"), isFocused: focusedField == .username || focusedField == .password) {
                        signInFields
                    }
                    .disabled(form.isConnectionLocked)
                }

                if let source = form.moveSource, !source.headers.isEmpty {
                    SettingsCard {
                        moveSourceHeaders(source)
                    }
                    .disabled(form.isConnectionLocked)
                }
                connectionOptionsRow
                    .disabled(form.isConnectionLocked)

                if submitPlacement == .inline { submitButton }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(submitPlacement == .inline ? .center : .top, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($scrollPosition)
        .onChange(of: focusedField) { _, _ in revealFocusedField(submitPlacement: submitPlacement) }
        .onScrollGeometryChange(for: CGSize.self) { geometry in
            CGSize(width: geometry.containerSize.width, height: geometry.visibleRect.height)
        } action: { previous, current in
            if current.height < previous.height || current.width != previous.width {
                revealFocusedField(submitPlacement: submitPlacement)
            }
        }
        .onChange(of: form.errorMessage) { _, error in
            if error != nil { scrollPosition.scrollTo(edge: .top) }
        }
        .background(Color(.appCanvas))
        .toolbar {
            if submitPlacement == .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: submit) { Text(verbatim: submitTitle) }
                        .disabled(!canSubmit)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if submitPlacement == .footer {
                submitButton
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .background(.appMaterial(.bar))
            }
        }
    }

    private func revealFocusedField(submitPlacement: SubmitPlacement) {
        guard let focusedField else { return }
        if focusedField == .address {
            scrollPosition.scrollTo(edge: .top)
        } else {
            let showsBothFields = submitPlacement == .footer && form.showsHermesCredentials
            scrollPosition.scrollTo(id: showsBothFields ? .username : focusedField, anchor: .center)
        }
    }

    @ViewBuilder
    private var addressFields: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
            TextField("URL", text: $form.serverURLString, prompt: Text(verbatim: "https://hermes.example.com"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .address)
                .submitLabel(form.showsPasswordField ? .next : .go)
                .onSubmit {
                    if form.showsPasswordField {
                        focusedField = form.showsHermesCredentials ? .username : .password
                    } else {
                        submit()
                    }
                }
                .forcedLeftToRight()
                .frame(minHeight: 44)

            if form.serverURLString.isEmpty {
                PasteButton(payloadType: String.self) { values in
                    guard !form.isConnectionLocked, form.serverURLString.isEmpty, let value = values.first else { return }
                    form.serverURLString = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .labelStyle(.iconOnly)
                .controlSize(.large)
            } else if focusedField == .address {
                Button {
                    form.serverURLString = ""
                } label: {
                    Label("Clear", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(AppFont.body())
                        .foregroundStyle(.appSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(AppFont.body())

        if let preview = form.addressPreview, preview.absoluteString != form.serverURLString {
            Text("Will connect to \(preview.absoluteString + "\u{200E}")")
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let errorMessage = form.errorMessage {
            warning(errorMessage)
            if form.needsWebappSignIn {
                Link("Webapp sign-in guide", destination: URL(staticString: "https://hermes-agent.nousresearch.com/docs/user-guide/features/webapp-auth"))
            }

            if let attempt = form.failedAttempt {
                ConnectionAttemptDetails(attempt: attempt)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if form.offersWebuiReplace {
                Button("Replace…", role: .destructive) { isConfirmingReplace = true }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(form.isConnectionLocked)
            }
        } else if form.showsHermesSignIn, form.signInMethod == .open {
            warning(HermesSignInMethod.openWarning)
                .accessibilityIdentifier("hermes-open-dashboard-warning")
        } else if form.showsHermesSignIn {
            Label {
                Text(verbatim: ["Hermes", form.hermesVersion].compactMap { $0 }.joined(separator: " "))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(AppFont.footnote(weight: .medium))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func warning(_ message: String) -> some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(AppFont.subheadline())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var signInFields: some View {
        if form.offersSignInChoice {
            HermesSignInMethodPicker(selection: $form.signInMethod)
        }

        if let rejection = form.browserHeaderRejection {
            warning(rejection)
        }

        if form.showsHermesCredentials {
            savedSignInRows
        }

        if form.showsPasswordField {
            VStack(spacing: 0) {
                if form.showsHermesCredentials {
                    HStack(spacing: 12) {
                        Image(systemName: "person")
                            .frame(minWidth: 22)
                            .foregroundStyle(.appSecondary)
                            .accessibilityHidden(true)
                        TextField("Username", text: $form.username)
                            .textContentType(.username)
                            .focused($focusedField, equals: .username)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .password }
                            .frame(minHeight: 48)
                    }
                    .id(Field.username)

                    Divider()
                }

                HStack(spacing: 12) {
                    Image(systemName: "lock")
                        .frame(minWidth: 22)
                        .foregroundStyle(.appSecondary)
                        .accessibilityHidden(true)
                    SecureField(
                        "Password",
                        text: $form.password,
                        prompt: form.showsHermesCredentials ? Text("Password") : Text("Server password")
                    )
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .frame(minHeight: 48)
                }
                .id(Field.password)
            }
            .scrollTargetLayout()
            .font(AppFont.body())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var savedSignInRows: some View {
        if let reused = form.reusedSignIn {
            Label("Filled in from \(reused.serverName)’s Hermes connection.", systemImage: "checkmark.circle")
                .font(AppFont.footnote())
                .foregroundStyle(.appSecondary)
        } else {
            ForEach(form.savedSignIns, id: \.connection.id) { saved in
                Button {
                    focusedField = nil
                    form.useSavedSignIn(saved)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.key.fill")
                            .font(AppFont.subheadline(weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use the sign-in saved on \(saved.serverName)")
                                .font(AppFont.subheadline(weight: .medium))
                                .foregroundStyle(Color.accentColor)
                            Text("Fills in the username, password and headers.")
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Use the sign-in saved on \(saved.serverName)"))
                .accessibilityHint(Text("Fills in the username, password and headers."))
            }
        }
    }

    @ViewBuilder
    private func moveSourceHeaders(_ source: OnboardingViewModel.MoveSource) -> some View {
        if form.offersMoveSourceHeaders {
            Button {
                form.useMoveSourceHeaders()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(AppFont.subheadline(weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use \(source.name)’s Headers")
                            .font(AppFont.subheadline(weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text("\(source.headers.count) headers")
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
        SettingsFootnote(form.usedMoveSourceHeaders
            ? String(localized: "Copied from \(source.name). Edit or remove them if this host uses a different token.")
            : String(localized: "If the same Cloudflare Access protects both hosts, \(source.name)’s service token works here too."))
    }

    private var changedOptionCount: Int {
        form.customHeaders.filter { !$0.sanitizedName.isEmpty && !$0.sanitizedValue.isEmpty }.count
            + (displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
            + (initials.isEmpty ? 0 : 1)
            + (colorHex == HeaderLogoColor.defaultHex ? 0 : 1)
    }

    private var connectionOptionsRow: some View {
        NavigationLink {
            ConnectionOptionsPage(form: form, displayName: $displayName, initials: $initials, colorHex: $colorHex)
        } label: {
            HStack(spacing: 12) {
                Label("Connection Options", systemImage: "slider.horizontal.3")
                    .foregroundStyle(.appPrimary)
                Spacer(minLength: 0)
                if changedOptionCount > 0 {
                    Text(changedOptionCount, format: .number)
                        .font(AppFont.footnote(weight: .medium))
                        .foregroundStyle(.appSecondary)
                        .monospacedDigit()
                }
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary)
                    .accessibilityHidden(true)
            }
            .font(AppFont.callout(weight: .medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var submitButton: some View {
        Button(action: submit) { Text(verbatim: submitTitle) }
            .buttonStyle(OnboardingPrimaryButtonStyle(usesAppAccent: form.entry != .onboarding))
            .disabled(!canSubmit)
    }

    private func submit() { submit(replacingWebuiServer: false) }

    private func submit(replacingWebuiServer: Bool) {
        guard canSubmit, !form.isConnectionLocked else { return }
        focusedField = nil
        let savedServers = Set(authManager.servers.map(\.id))
        operation = Task {
            guard let url = await form.connect(authManager: authManager, replacingWebuiServer: replacingWebuiServer,
                                               browser: .init(webAuthenticationSession)), !Task.isCancelled else { return }
            let choseIdentity = !displayName.isEmpty || !initials.isEmpty || colorHex != HeaderLogoColor.defaultHex
            if !savedServers.contains(url.absoluteString) || choseIdentity { applyIdentity(to: url) }
            onAdded(url)
            dismiss()
        }
    }

    private func applyIdentity(to url: URL) {
        guard let account = authManager.servers.first(where: { $0.id == url.absoluteString }) else { return }

        let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.serverLabel
            : displayName
        let finalInitials = SessionIdentitySettings.displayInitials(
            displayName: finalName,
            storedInitials: initials,
            fallbackFullName: url.serverLabel
        )
        authManager.updateServerIdentity(
            account,
            displayName: finalName,
            initials: finalInitials,
            headerLogoColorHex: colorHex
        )
    }
}

private struct ConnectionOptionsPage: View {
    @Bindable var form: OnboardingViewModel
    @Binding var displayName: String
    @Binding var initials: String
    @Binding var colorHex: String

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SettingsCard(title: "Cloudflare Access") {
                    SettingsTextFieldRow(
                        title: String(localized: "Client ID"),
                        text: $form.accessClientID,
                        placeholder: "",
                        autocapitalization: .never
                    )

                    SettingsTextFieldRow(
                        title: String(localized: "Client Secret"),
                        text: $form.accessClientSecret,
                        placeholder: "",
                        autocapitalization: .never,
                        isSecure: true
                    )
                }
                .disabled(form.isConnectionLocked)

                SettingsCard(title: String(localized: "Connection Headers")) {
                    CustomHeadersEditor(headers: $form.otherHeaders)
                }
                .disabled(form.isConnectionLocked)

                SettingsCard(title: String(localized: "Identity")) {
                    ServerIdentityEditor(
                        displayName: $displayName,
                        initials: $initials,
                        colorHex: $colorHex,
                        fallbackName: form.addressPreview?.serverLabel ?? ""
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 36)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.appCanvas))
        .themedPageBackground()
        .navigationTitle(String(localized: "Connection Options"))
        .editorNavigationBar()
    }
}

struct ServerIdentityEditor: View {
    @Binding var displayName: String
    @Binding var initials: String
    @Binding var colorHex: String
    let fallbackName: String
    var allowsCollapse = false
    @State private var isEditing = false

    private var previewInitials: String {
        SessionIdentitySettings.displayInitials(
            displayName: displayName.isEmpty ? fallbackName : displayName,
            storedInitials: initials,
            fallbackFullName: fallbackName
        )
    }

    private var initialsBinding: Binding<String> {
        Binding(
            get: { initials },
            set: { initials = SessionIdentitySettings.normalizedInitials($0) }
        )
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { HeaderLogoColor.color(for: colorHex) },
            set: { if let hex = HeaderLogoColor.hexString(from: $0) { colorHex = hex } }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if allowsCollapse {
                Button {
                    isEditing.toggle()
                } label: {
                    HStack(spacing: 12) {
                        avatar
                        Text("Identity")
                            .font(AppFont.body(weight: .medium))
                        Spacer(minLength: 0)
                        Text(isEditing ? String(localized: "Done") : String(localized: "Edit"))
                            .foregroundStyle(.tint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 12) {
                    avatar
                    Text("Server Avatar")
                        .font(AppFont.callout(weight: .medium))
                }
            }

            if !allowsCollapse || isEditing {
                Divider()
                SettingsTextFieldRow(
                    title: String(localized: "Display Name"),
                    text: $displayName,
                    placeholder: fallbackName.isEmpty ? String(localized: "Server") : fallbackName
                )

                SettingsTextFieldRow(title: String(localized: "Initials"), text: initialsBinding, placeholder: previewInitials)
                Divider()
                HeaderLogoColorSettings(selectedHex: $colorHex, customColor: colorBinding)
            }
        }
    }

    private var avatar: some View {
        ServerAvatarBadge(initials: previewInitials, colorHex: colorHex, size: 44)
    }
}

private struct SettingsCard<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let title: String?
    let isFocused: Bool
    let content: Content

    init(title: String? = nil, isFocused: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.isFocused = isFocused
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        let highContrast = colorSchemeContrast == .increased

        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(AppFont.headline())
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.appSurface), in: shape)
            .overlay {
                shape.strokeBorder(
                    isFocused ? Color.accentColor : Color(.appText).opacity(highContrast ? 0.45 : 0.07),
                    lineWidth: isFocused ? 2 : 1
                )
                .allowsHitTesting(false)
            }
        }
    }
}

private struct SettingsFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
