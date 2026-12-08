import SwiftUI

/// Root of the menu bar popover (`MenuBarExtra(...) { MenuBarRoot(model:) }.menuBarExtraStyle(.window)`).
public struct MenuBarRoot: View {
    @Bindable var model: InboxModel
    public init(model: InboxModel) { self.model = model }
    public var body: some View {
        Text("TODO(ui-v2)").padding()
    }
}
