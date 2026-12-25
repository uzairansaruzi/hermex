import SwiftUI

struct ModelPickerConfiguration {
    let navigationTitle: LocalizedStringKey
    var dismissTitle: LocalizedStringKey = "Cancel"
    var dismissPlacement = ToolbarItemPlacement.cancellationAction
    var customActionTitle: LocalizedStringKey = "Use Custom"
    var requiresCustomProviderID = true
    var showsModelFavoriteStars = false
    var showsCurrentCustomModelGroup = true
    var dismissesOnCommit = true
    var isComposer = false

    static let composer = ModelPickerConfiguration(
        navigationTitle: "Models",
        dismissTitle: "Done",
        dismissPlacement: .topBarTrailing,
        showsModelFavoriteStars: true,
        isComposer: true
    )

    static let choose = ModelPickerConfiguration(
        navigationTitle: "Choose Model",
        dismissTitle: "Done",
        dismissPlacement: .topBarTrailing
    )

    static let serverDefault = ModelPickerConfiguration(
        navigationTitle: "Default Model",
        customActionTitle: "Save Custom Model",
        requiresCustomProviderID: false,
        showsModelFavoriteStars: true,
        showsCurrentCustomModelGroup: false,
        dismissesOnCommit: false
    )

    static let hermesProfileDefault = ModelPickerConfiguration(
        navigationTitle: "Default Model",
        customActionTitle: "Save Custom Model",
        dismissesOnCommit: false
    )

    static let cronJob = ModelPickerConfiguration(navigationTitle: "Task Model")
}

struct ModelPickerClearAction {
    let title: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void
}

enum ModelPickerLoadStatus: Equatable {
    case loaded
    case loading
    case failed(String)
}
