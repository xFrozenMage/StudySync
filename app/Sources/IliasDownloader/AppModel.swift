import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var faecher: [Fach] = []
    @Published var kurse: [Kurs] = []
    @Published var errorMessage: String?
    @Published var syncRunning = false

    let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    init() {
        reloadAll()
    }

    func reloadAll() {
        do {
            let cfg = try engine.loadConfig()
            faecher = cfg.fach
            kurse = cfg.kurse
        } catch {
            errorMessage = "config.json konnte nicht gelesen werden: \(error.localizedDescription)"
            faecher = []
            kurse = []
        }
    }

    func addFach(_ fach: Fach, name id: Int) {
        Task {
            do {
                try await engine.runAsync(["fach", "add", "--id", "\(id)", "--name", fach.name]) { _ in }
                reloadAll()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func addFachWeb(name: String, link: String) {
        Task {
            do {
                try await engine.runAsync(["fach", "add", "--quelle", "web", "--link", link, "--name", name]) { _ in }
                reloadAll()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func runFach(_ arguments: [String], completion: (() -> Void)? = nil) {
        Task {
            do {
                try await engine.runAsync(arguments) { _ in }
                reloadAll()
                completion?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func syncAlle(onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        syncRunning = true
        Task {
            do {
                try await engine.runAsync(["sync", "--faechtner"], onLine: onLine)
            } catch {
                errorMessage = error.localizedDescription
            }
            syncRunning = false
            completion()
        }
    }

    func syncFach(id: Int, onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        syncRunning = true
        Task {
            do {
                try await engine.runAsync(["sync", "--faechtner", "--fach-id", "\(id)"], onLine: onLine)
            } catch {
                errorMessage = error.localizedDescription
            }
            syncRunning = false
            completion()
        }
    }
}