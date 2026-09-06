import SwiftUI

@main
struct IliasDownloaderApp: App {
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