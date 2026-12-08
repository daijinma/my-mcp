import CollabUI
import SwiftUI

// `swift run CollabUIDemo` → menu bar icon with mock data. TODO(ui-v2): `--snapshot <dir>` as before.
struct DemoApp: App {
    @State private var model = InboxModel()
    var body: some Scene {
        MenuBarExtra("协作信箱", systemImage: "tray") { MenuBarRoot(model: model) }
            .menuBarExtraStyle(.window)
    }
}
DemoApp.main()
