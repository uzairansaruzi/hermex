import SwiftUI

extension Binding where Value == Bool {
    init<Item>(isPresenting item: Binding<Item?>) {
        self.init(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}
