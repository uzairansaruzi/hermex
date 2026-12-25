import SwiftUI

extension View {
    @ViewBuilder
    func profileTitle(_ title: LocalizedStringResource, profile: String?) -> some View {
        if let profile = profile.map(HermesProfileName.display) {
            if #available(iOS 26, *) {
                themedPageBackground().navigationTitle(Text(title)).navigationSubtitle(profile)
            } else {
                themedPageBackground().navigationTitle(Text(verbatim: "\(String(localized: title)) · \(profile)"))
            }
        } else {
            themedPageBackground().navigationTitle(Text(title))
        }
    }
}
