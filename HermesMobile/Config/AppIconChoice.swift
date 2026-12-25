import UIKit

enum AppIconChoice: String, CaseIterable, Identifiable {
    case system
    case light = "AppIconLight"
    case dark = "AppIconDark"
    case disco = "AppIconDisco"
    case monochromeLight = "AppIconMonochromeLight"
    case monochromeDark = "AppIconMonochromeDark"
    case gradientLight = "AppIconGradientLight"
    case gradientDark = "AppIconGradientDark"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:
            String(localized: "System")
        case .light:
            String(localized: "Light")
        case .dark:
            String(localized: "Dark")
        case .disco:
            String(localized: "Disco")
        case .monochromeLight:
            String(localized: "Monochrome Light")
        case .monochromeDark:
            String(localized: "Monochrome Dark")
        case .gradientLight:
            String(localized: "Gradient Light")
        case .gradientDark:
            String(localized: "Gradient Dark")
        }
    }

    var alternateIconName: String? { self == .system ? nil : rawValue }

    var previewImageName: String? { alternateIconName.map { $0 + "Preview" } }

    static func resolved(from alternateIconName: String?) -> AppIconChoice {
        alternateIconName.flatMap(Self.init) ?? .system
    }

    @MainActor
    static var current: AppIconChoice {
        resolved(from: UIApplication.shared.alternateIconName)
    }
}
