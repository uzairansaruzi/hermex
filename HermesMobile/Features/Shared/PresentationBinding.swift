import SwiftUI

extension Binding where Value == Bool {
    init<Item>(isPresenting item: Binding<Item?>) {
        self.init(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

extension View {
    func messageAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(isPresenting: message), presenting: message.wrappedValue) { _ in
            Button("OK") {}
        } message: { Text(verbatim: $0) }
    }
}
