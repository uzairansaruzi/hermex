import Foundation

struct HealthResponse: Decodable {
    let status: String?
}

struct AuthStatusResponse: Decodable {
    let authEnabled: Bool?
    let loggedIn: Bool?
    let passwordAuthEnabled: Bool?
    let oidcEnabled: Bool?
    let trustedAuthEnabled: Bool?

    var isAlreadySignedIn: Bool { loggedIn == true }

    init(
        authEnabled: Bool? = nil,
        loggedIn: Bool? = nil,
        passwordAuthEnabled: Bool? = nil,
        oidcEnabled: Bool? = nil,
        trustedAuthEnabled: Bool? = nil
    ) {
        self.authEnabled = authEnabled
        self.loggedIn = loggedIn
        self.passwordAuthEnabled = passwordAuthEnabled
        self.oidcEnabled = oidcEnabled
        self.trustedAuthEnabled = trustedAuthEnabled
    }
}

struct LoginResponse: Decodable {
    let ok: Bool?
}
