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
    let offlineModel = InboxModel.previewOffline
    let inviteCode = previewModel.actions.createInvite()
    let firstOutboxID = previewModel.outbox.first?.id

    let specs: [(name: String, view: AnyView)] = [
        (
            "inbox",
            AnyView(MenuBarRoot(model: previewModel, tab: .inbox, snapshotRender: true))
        ),
        (
            "reviews",
            AnyView(MenuBarRoot(model: previewModel, tab: .inbox, focusReviewsFirst: true, snapshotRender: true))
        ),
        (
            "outbox",
            AnyView(
                MenuBarRoot(
                    model: previewModel,
                    tab: .outbox,
                    expandedOutboxIDs: firstOutboxID.map { [$0] } ?? [],
                    snapshotRender: true
                )
            )
        ),
        (
            "contacts",
            AnyView(MenuBarRoot(model: previewModel, tab: .contacts, snapshotRender: true))
        ),
        (
            "offline",
            AnyView(MenuBarRoot(model: offlineModel, tab: .inbox, snapshotRender: true))
        ),
        (
            "projects",
            AnyView(MenuBarRoot(model: previewModel, tab: .inbox, overlay: .projects, snapshotRender: true))
        ),
        (
            "invite",
            AnyView(MenuBarRoot(model: previewModel, tab: .contacts, overlay: .invite(inviteCode), snapshotRender: true))
        ),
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
                userInfo: [NSLocalizedDescriptionKey: "Failed to render snapshot: \(spec.name)"]
            )
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "CollabUIDemo",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG: \(spec.name)"]
            )
        }

        let fileURL = outURL.appendingPathComponent("ui-\(spec.name).png")
        try pngData.write(to: fileURL)
        print("Wrote \(fileURL.path) (\(cgImage.width)x\(cgImage.height))")
    }
}

// MARK: - Menu Bar Demo App

struct DemoApp: App {
    @State private var model: InboxModel = {
        let m = InboxModel.preview
        m.actions.quit = { NSApplication.shared.terminate(nil) }
        return m
    }()

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(model: model)
        } label: {
            Label(
                "协作信箱",
                systemImage: model.serviceOnline
                    ? (model.pendingBadgeCount > 0 ? "tray.full.fill" : "tray")
                    : "tray.slash"
            )
        }
        .menuBarExtraStyle(.window)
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
