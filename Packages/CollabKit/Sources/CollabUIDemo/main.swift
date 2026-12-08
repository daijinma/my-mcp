import AppKit
import CollabUI
import Foundation
import SwiftUI

// MARK: - Snapshot Runner

@MainActor
private func runSnapshots(outputDirPath: String) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.appearance = NSAppearance(named: .aqua)

    let outURL = URL(fileURLWithPath: outputDirPath, isDirectory: true)
    try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

    let previewModel = InboxModel.preview
    let emptyModel = InboxModel.previewEmpty
    let offlineModel = InboxModel.previewOffline

    let specs: [(filename: String, view: AnyView)] = [
        ("ui-menubar-label.png", AnyView(MenuBarLabel(model: previewModel).padding(6))),
        ("ui-popover.png", AnyView(MenuBarRoot(model: previewModel, snapshotRender: true))),
        ("ui-popover-empty.png", AnyView(MenuBarRoot(model: emptyModel, snapshotRender: true))),
        ("ui-popover-offline.png", AnyView(MenuBarRoot(model: offlineModel, snapshotRender: true))),
        (
            "ui-main-chat.png",
            AnyView(MainWindowView(model: previewModel, initialSelection: .friend("c-linxi"), snapshotRender: true))
        ),
        (
            "ui-main-held.png",
            AnyView(MainWindowView(model: previewModel, initialSelection: .friend("c-chenmo"), snapshotRender: true))
        ),
        (
            "ui-main-settings.png",
            AnyView(MainWindowView(model: previewModel, initialSelection: .settings, snapshotRender: true))
        ),
        (
            "ui-main-projects.png",
            AnyView(MainWindowView(model: previewModel, initialSelection: .projects, snapshotRender: true))
        ),
        ("ui-main-empty.png", AnyView(MainWindowView(model: emptyModel, snapshotRender: true))),
    ]

    for spec in specs {
        let content = spec.view
            .environment(\.colorScheme, .light)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2.0

        guard let cgImage = renderer.cgImage else {
            throw NSError(
                domain: "CollabUIDemo",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to render snapshot: \(spec.filename)"]
            )
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "CollabUIDemo",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG: \(spec.filename)"]
            )
        }

        let fileURL = outURL.appendingPathComponent(spec.filename)
        try pngData.write(to: fileURL)
        print("Wrote \(fileURL.path) (\(cgImage.width)x\(cgImage.height))")
    }
}

// MARK: - Menu Bar Demo App

struct DemoApp: App {
    @Environment(\.openWindow) private var openWindow
    @State private var model: InboxModel = {
        let m = InboxModel.preview
        m.actions.quit = { NSApplication.shared.terminate(nil) }
        return m
    }()

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(model: model)
                .onAppear {
                    model.actions.openMainWindow = {
                        openWindow(id: "workspace")
                        NSApp.activate()
                    }
                }
        } label: {
            Label(
                "MyMCP",
                systemImage: model.serviceOnline
                    ? (model.totalWaitingCount > 0 ? "tray.full.fill" : "tray")
                    : "tray.slash"
            )
        }
        .menuBarExtraStyle(.window)

        Window("MyMCP", id: "workspace") {
            MainWindowView(model: model)
        }
        .defaultSize(width: 800, height: 580)
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
if let flagIndex = args.firstIndex(of: "--snapshot") {
    let dirIndex = args.index(after: flagIndex)
    guard dirIndex < args.endIndex else {
        fputs("Usage: CollabUIDemo --snapshot <output-dir>\n", stderr)
        exit(2)
    }
    let dirPath = args[dirIndex]
    do {
        try MainActor.assumeIsolated {
            try runSnapshots(outputDirPath: dirPath)
        }
        exit(0)
    } catch {
        fputs("Snapshot error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
} else {
    DemoApp.main()
}
