import CollabUI
import SwiftUI

// `swift run CollabUIDemo` → menu bar icon with mock data.
struct DemoApp: App {
    @State private var model = InboxModel()
    var body: some Scene {
        MenuBarExtra("Collab", systemImage: "tray") { MenuBarRoot(model: model) }
            .menuBarExtraStyle(.window)
    }
}
DemoApp.main()
