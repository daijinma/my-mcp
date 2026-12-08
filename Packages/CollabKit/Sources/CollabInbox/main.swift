import CollabNode
import CollabUI
import SwiftUI

// TODO(wiring): AppController builds NodeHost (KeychainSecretStore), maps Core/NodeHost state into InboxModel,
// fills InboxActions, posts notifications for new requests / friend requests, handles collabinbox:// links.
struct CollabInboxApp: App {
    @State private var model = InboxModel()
    var body: some Scene {
        MenuBarExtra("协作信箱", systemImage: "tray") { MenuBarRoot(model: model) }
            .menuBarExtraStyle(.window)
    }
}
CollabInboxApp.main()
