import Contacts
import Foundation

struct DeviceContact: Equatable, Sendable {
    struct Detail: Equatable, Sendable {
        var label: String?
        let value: String
    }

    let name: String
    var details: [DeviceContactField: [Detail]] = [:]
}

enum DeviceContactQuery: Equatable, Sendable {
    case name(String), email(String), phone(String)

    init(_ text: String) {
        if text.contains("@") {
            self = .email(text)
        } else if text.contains(where: \.isNumber), !text.contains(where: \.isLetter) {
            self = .phone(text)
        } else {
            self = .name(text)
        }
    }
}

protocol DeviceContacts: DeviceSource {
    var isLimited: Bool { get }
    func contacts(matching query: DeviceContactQuery, with fields: Set<DeviceContactField>) async throws -> [DeviceContact]
}

actor ContactsStore: DeviceContacts {
    private lazy var store = CNContactStore()

    nonisolated var permission: DevicePermission {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: .granted
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    nonisolated var isLimited: Bool { CNContactStore.authorizationStatus(for: .contacts) == .limited }

    func requestPermission() async -> Bool {
        (try? await store.requestAccess(for: .contacts)) ?? false
    }

    func contacts(matching query: DeviceContactQuery, with fields: Set<DeviceContactField>) throws -> [DeviceContact] {
        let predicate = switch query {
        case .name(let name): CNContact.predicateForContacts(matchingName: name)
        case .email(let email): CNContact.predicateForContacts(matchingEmailAddress: email)
        case .phone(let phone): CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
        }
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)] + fields.map { $0.key as any CNKeyDescriptor }
        return try store.unifiedContacts(matching: predicate, keysToFetch: keys).map { contact in
            DeviceContact(name: CNContactFormatter.string(from: contact, style: .fullName) ?? "",
                          details: Dictionary(uniqueKeysWithValues: fields.map { ($0, $0.details(of: contact)) }))
        }
    }
}

private extension DeviceContactField {
    var key: String {
        switch self {
        case .phone: CNContactPhoneNumbersKey
        case .email: CNContactEmailAddressesKey
        case .birthday: CNContactBirthdayKey
        case .address: CNContactPostalAddressesKey
        }
    }

    func details(of contact: CNContact) -> [DeviceContact.Detail] {
        func labelled<Value>(_ values: [CNLabeledValue<Value>], _ text: (Value) -> String) -> [DeviceContact.Detail] {
            values.map { .init(label: $0.label.map { CNLabeledValue<Value>.localizedString(forLabel: $0) }, value: text($0.value)) }
        }
        switch self {
        case .phone: return labelled(contact.phoneNumbers, \.stringValue)
        case .email: return labelled(contact.emailAddresses) { $0 as String }
        case .address:
            return labelled(contact.postalAddresses) {
                CNPostalAddressFormatter.string(from: $0, style: .mailingAddress).replacing("\n", with: ", ")
            }
        case .birthday:
            guard let month = contact.birthday?.month, let day = contact.birthday?.day else { return [] }
            return [.init(value: (contact.birthday?.year.map { String(format: "%04d", $0) } ?? "-") + String(format: "-%02d-%02d", month, day))]
        }
    }
}

struct DeviceContactAnswers: Sendable {
    let contacts: any DeviceContacts
    let share: DeviceAccessShare

    func search(_ arguments: BotJSON) async -> DeviceAccessAnswer {
        guard let text = arguments["query"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return .failed("Name the person, email address or phone number to look up.")
        }
        let query = DeviceContactQuery(text)
        switch query {
        case .email where !share.contactFields.contains(.email): return .unavailable("Email addresses are not shared with this agent. Search by name.")
        case .phone where !share.contactFields.contains(.phone): return .unavailable("Phone numbers are not shared with this agent. Search by name.")
        default: break
        }
        let asked = arguments["fields"].list.map { Set($0.compactMap(\.text).compactMap(DeviceContactField.init)) }
        let limit = min(max(arguments["limit"].integer ?? 5, 1), 10)
        do {
            let found = try await contacts.contacts(matching: query, with: share.contactFields.intersection(asked ?? share.contactFields))
            var data: [String: BotJSON] = ["contacts": .array(found.prefix(limit).map(json)), "truncated": .bool(found.count > limit)]
            if contacts.isLimited { data["note"] = .string("The user lets Hermex see only some contacts, so others may be missing.") }
            return .succeeded(data)
        } catch {
            return .failed("iOS could not search contacts: \(error.localizedDescription)")
        }
    }

    private func json(_ contact: DeviceContact) -> BotJSON {
        var fields: [String: BotJSON] = ["name": .string(contact.name)]
        for (field, details) in contact.details where !details.isEmpty {
            fields[field.rawValue] = field == .birthday ? .string(details[0].value) : .array(details.map { detail in
                var entry: [String: BotJSON] = ["value": .string(detail.value)]
                entry["label"] = detail.label.map(BotJSON.string)
                return .object(entry)
            })
        }
        return .object(fields)
    }
}
