import CollabUI
import SwiftUI

struct CollabInboxApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var controller

    var body: some Scene {
        MenuBarExtra("协作信箱", systemImage: controller.menuIcon) {
            MenuBarRoot(model: controller.model)
        }
        .menuBarExtraStyle(.window)
    }
}

CollabInboxApp.main()
