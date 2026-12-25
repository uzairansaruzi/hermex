import Foundation
import Observation

@MainActor
@Observable
final class ServerSyncedToggle {
    private(set) var isOn: Bool
    private(set) var errorMessage: String?
    private(set) var pendingWrite: Task<Void, Never>?

    private let key: String
    private let defaults: UserDefaults
    private let write: @MainActor (Bool) async throws -> Void
    private var confirmedValue: Bool?
    private var writeGeneration = 0

    init(
        isOn: Bool,
        key: String,
        defaults: UserDefaults = .standard,
        write: @escaping @MainActor (Bool) async throws -> Void
    ) {
        self.isOn = isOn
        self.key = key
        self.defaults = defaults
        self.write = write
    }

    func adopt(_ serverValue: Bool?) {
        confirmedValue = serverValue
        guard let serverValue else { return }

        errorMessage = nil
        persist(serverValue)
    }

    func set(_ newValue: Bool) {
        guard newValue != isOn else { return }

        persist(newValue)
        errorMessage = nil

        guard confirmedValue != nil else { return }

        writeGeneration += 1
        let generation = writeGeneration
        let predecessor = pendingWrite
        pendingWrite = Task { [weak self] in
            await predecessor?.value
            guard let self, self.writeGeneration == generation else { return }
            do {
                try await self.write(newValue)
                self.confirmedValue = newValue
            } catch {
                guard self.writeGeneration == generation else { return }
                self.persist(self.confirmedValue ?? !newValue)
                self.errorMessage = String(
                    localized: "Could not save to the server. The toggle was reverted."
                )
            }
        }
    }

    private func persist(_ value: Bool) {
        isOn = value
        defaults.set(value, forKey: key)
    }
}
