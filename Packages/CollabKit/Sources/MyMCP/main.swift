import CollabUI
import SwiftUI

struct MyMCPApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var controller

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(model: controller.model)
        } label: {
            MenuBarLabel(model: controller.model)
        }
        .menuBarExtraStyle(.window)
    }
}

MyMCPApp.main()
