import SwiftUI
import UserNotifications

enum NotificationOffer {
    enum Offer: Equatable {
        case localAlerts
        case push
    }

    static let hasOfferedKey = "notificationOffer.hasOffered"

    static func decide(
        hasOffered: Bool,
        localAlertsEnabled: Bool,
        authorization: UNAuthorizationStatus,
        isPaired: @autoclosure () -> Bool,
        canPair: @autoclosure () -> Bool
    ) -> Offer? {
        guard !hasOffered, !localAlertsEnabled, authorization != .denied, !isPaired() else { return nil }
        return canPair() ? .push : .localAlerts
    }

    @MainActor
    static func claim(
        server: URL,
        defaults: UserDefaults = .standard,
        isCurrent: @MainActor () -> Bool = { true },
        isPushPaired: @MainActor (URL) -> Bool = { @MainActor in PushRegistrar.shared?.pairing(for: $0) != nil },
        canPair: @MainActor (URL) -> Bool = { @MainActor in
            PushRegistrar.shared != nil && (try? BotConnectionStore().load(server: $0)) != nil
        },
        scheduler: any ResponseCompletionNotificationScheduling = UserNotificationResponseCompletionScheduler()
    ) async -> Offer? {
        guard !defaults.bool(forKey: hasOfferedKey),
              !defaults.bool(forKey: ResponseCompletionNotifications.isEnabledKey) else { return nil }
        let authorization = await scheduler.authorizationStatus()
        guard isCurrent(),
              let offer = decide(
                hasOffered: defaults.bool(forKey: hasOfferedKey),
                localAlertsEnabled: defaults.bool(forKey: ResponseCompletionNotifications.isEnabledKey),
                authorization: authorization,
                isPaired: isPushPaired(server),
                canPair: canPair(server)
              ) else { return nil }
        defaults.set(true, forKey: hasOfferedKey)
        return offer
    }
}

extension View {
    func openNotificationSettings(perform handler: @escaping () -> Void) -> some View {
        modifier(OpenNotificationSettingsModifier(handler: handler))
    }
}

final class OpenNotificationSettingsAction {
    var handler: () -> Void = {}

    func callAsFunction() { handler() }
}

private struct OpenNotificationSettingsKey: EnvironmentKey {
    static let defaultValue = OpenNotificationSettingsAction()
}

extension EnvironmentValues {
    var openNotificationSettings: OpenNotificationSettingsAction {
        get { self[OpenNotificationSettingsKey.self] }
        set { self[OpenNotificationSettingsKey.self] = newValue }
    }
}

private struct OpenNotificationSettingsModifier: ViewModifier {
    let handler: () -> Void
    @State private var action = OpenNotificationSettingsAction()

    func body(content: Content) -> some View {
        action.handler = handler
        return content.environment(\.openNotificationSettings, action)
    }
}
