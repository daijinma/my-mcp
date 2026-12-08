import CollabUI
import SwiftUI

struct MyMCPApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var controller

    var body: some Scene {
        MenuBarExtra("MyMCP", systemImage: controller.menuIcon) {
            MenuBarRoot(model: controller.model)
        }
        .menuBarExtraStyle(.window)
    }
}

MyMCPApp.main()
