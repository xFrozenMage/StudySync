import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Benachrichtigung.anfragen()
    }
}

@main
struct IliasDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            FachListeView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1000, height: 640)
    }
}