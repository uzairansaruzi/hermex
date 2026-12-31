import SwiftUI

@Observable final class ImageLightboxGallery<Item: Identifiable>: Identifiable {
    let items: [Item]
    let startID: Item.ID
    fileprivate let viewports: [ImageLightboxViewport]
    fileprivate var selectedID: Item.ID?
    fileprivate var showsChrome = true

    var id: Item.ID { startID }

    init(tapped: Item, siblings: [Item], isImage: (Item) -> Bool) {
        var seen = Set<Item.ID>()
        let images = siblings.filter { isImage($0) && seen.insert($0.id).inserted }
        items = images.contains { $0.id == tapped.id } ? images : [tapped]
        startID = tapped.id
        selectedID = tapped.id
        viewports = items.map { _ in ImageLightboxViewport() }
    }
}

enum ImageLightboxAdmission {
    static func admits(index: Int, selectedIndex: Int) -> Bool {
        abs(index - selectedIndex) <= 1
    }
}

final class ImageLightboxViewport {
    var scale: CGFloat = 1
    var center = CGPoint(x: 0.5, y: 0.5)
}

struct ImageLightboxPage {
    let viewport: ImageLightboxViewport
    let position: (index: Int, count: Int)?
    let showsChrome: Binding<Bool>
    let onZoomChange: (Bool) -> Void
    let onStep: ((Int) -> Void)?
}

struct ImageLightboxPager<Item: Identifiable, Page: View>: View {
    @Bindable private var gallery: ImageLightboxGallery<Item>
    private var items: [Item] { gallery.items }
    private let page: (Item, ImageLightboxPage) -> Page
    private let onPageChange: () -> Void

    @State private var zoomedIDs: Set<Item.ID> = []

    init(
        gallery: ImageLightboxGallery<Item>,
        onPageChange: @escaping () -> Void = {},
        @ViewBuilder page: @escaping (Item, ImageLightboxPage) -> Page
    ) {
        self.gallery = gallery
        self.page = page
        self.onPageChange = onPageChange
    }

    var body: some View {
        if items.count == 1, let item = items.first {
            page(
                item,
                ImageLightboxPage(
                    viewport: gallery.viewports[0],
                    position: nil,
                    showsChrome: $gallery.showsChrome,
                    onZoomChange: { _ in },
                    onStep: nil
                )
            )
        } else {
            pager
        }
    }

    private var pager: some View {
        let selectedID = gallery.selectedID
        let selectedIndex = items.firstIndex { $0.id == selectedID } ?? 0
        let anchor = UnitPoint(x: CGFloat(selectedIndex) / CGFloat(max(1, items.count - 1)), y: 0.5)

        return GeometryReader { proxy in
            let safeArea = proxy.safeAreaInsets
            let pageWidth = proxy.size.width + safeArea.leading + safeArea.trailing

            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            Group {
                                if ImageLightboxAdmission.admits(index: index, selectedIndex: selectedIndex) {
                                    page(item, pageContext(index: index, id: item.id, selectedIndex: selectedIndex))
                                        .safeAreaPadding(safeArea)
                                } else {
                                    Color.black
                                }
                            }
                            .frame(width: pageWidth)
                            .accessibilityHidden(index != selectedIndex)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $gallery.selectedID)
                .defaultScrollAnchor(anchor, for: .initialOffset)
                .onChange(of: pageWidth) {
                    if let selectedID = gallery.selectedID { reader.scrollTo(selectedID, anchor: .center) }
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(selectedID.map(zoomedIDs.contains) ?? false)
                .onChange(of: selectedIndex) { _, selectedIndex in
                    onPageChange()
                    let admitted = items.indices
                        .filter { ImageLightboxAdmission.admits(index: $0, selectedIndex: selectedIndex) }
                        .map { items[$0].id }
                    zoomedIDs.formIntersection(admitted)
                }
                .ignoresSafeArea()
            }
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func pageContext(index: Int, id: Item.ID, selectedIndex: Int) -> ImageLightboxPage {
        ImageLightboxPage(
            viewport: gallery.viewports[index],
            position: (index, items.count),
            showsChrome: $gallery.showsChrome,
            onZoomChange: { isZoomed in
                if isZoomed {
                    zoomedIDs.insert(id)
                } else {
                    zoomedIDs.remove(id)
                }
            },
            onStep: { step in
                let target = selectedIndex + step
                guard items.indices.contains(target) else { return }
                gallery.selectedID = items[target].id
            }
        )
    }
}
