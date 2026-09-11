import SwiftUI

/// Reine Daten eines kürzlich geladenen/aktualisierten Files (reduzierte
/// TimelineScanner-Logik – bewusst ohne volle Kategorie/Backup-Struktur).
struct DashboardDatei: Identifiable {
    let name: String
    let fachName: String
    let datum: Date
    let icon: String

    var id: String { "\(fachName)/\(name)" }
}

/// Startseite der App: Willkommen, Sync-Status, nächster Auto-Sync und die
/// fünf zuletzt heruntergeladenen bzw. aktualisierten Dateien aller Fächer.
struct DashboardView: View {
    @EnvironmentObject var model: AppModel

    fileprivate static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy, HH:mm"
        return f
    }()

    private var letzterSync: Date? { AppStatistiken.letzterSync }

    private var letzterSyncText: String {
        if let d = letzterSync {
            return Self.dateFormatter.string(from: d)
        }
        return model.letzterSyncInfo
    }

    private var zeitText: String {
        let seit = AppStatistiken.seit
        let form = RelativeDateTimeFormatter()
        form.locale = Locale(identifier: "de_DE")
        return form.localizedString(for: seit, relativeTo: Date())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], alignment: .leading, spacing: 16) {
                    syncKarte
                    autoSyncKarte
                    statistikKarte
                }
                letzteDateien
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "tray.full.fill")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Willkommen bei StudySync")
                    .font(.title.bold())
                Text("Alle deine Unterlagen und Abgabefristen auf einen Blick.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: - Karten

    private var syncKarte: some View {
        DashboardKarte(icon: "arrow.triangle.2.circlepath", titel: "Letzter Sync", tint: .blue) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: syncStatusIcon)
                        .font(.title3)
                        .foregroundStyle(syncFarbe)
                    Text(syncStatusText)
                        .font(.headline)
                }
                Text(letzterSyncText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.syncRunning {
                    Label("Sync läuft gerade …", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var autoSyncKarte: some View {
        DashboardKarte(icon: "clock", titel: "Nächster Auto-Sync", tint: .orange) {
            Text(model.autoSyncInfo)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var statistikKarte: some View {
        DashboardKarte(icon: "chart.bar.fill", titel: "Statistik", tint: .green) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], alignment: .leading, spacing: 8) {
                statistikEintrag("Geladen", wert: AppStatistiken.pdfsGeladen)
                statistikEintrag("Aktualisiert", wert: AppStatistiken.pdfsAktualisiert)
                statistikEintrag("Syncs OK", wert: AppStatistiken.syncsErfolgreich)
                statistikEintrag("Syncs fehlgeschlagen", wert: AppStatistiken.syncsFehlgeschlagen)
            }
            Text("Zählung begann \(zeitText).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    // MARK: - Zuletzt heruntergeladene Dateien

    private var letzteDateien: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Zuletzt heruntergeladen")
                .font(.headline)
            let dateien = model.letzteDateien
            if !dateien.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(dateien.enumerated()), id: \.element.id) { index, datei in
                        DateiZeile(datei: datei)
                        if index < dateien.count - 1 {
                            Divider()
                        }
                    }
                }
                .background(KarteHintergrund())
            } else {
                ContentUnavailableView(
                    "Noch keine Dateien",
                    systemImage: "doc",
                    description: Text("Deine heruntergeladenen Dateien erscheinen hier.")
                )
            }
        }
    }

    private func statistikEintrag(_ label: String, wert: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(wert)")
                .font(.title3.bold())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var syncStatusIcon: String {
        if let _ = letzterSync { return "checkmark.circle.fill" }
        return "exclamationmark.circle.fill"
    }

    private var syncFarbe: Color {
        if let _ = letzterSync { return .green }
        return .orange
    }

    private var syncStatusText: String {
        if let _ = letzterSync { return "Erfolgreich" }
        if model.syncRunning { return "Läuft" }
        return "Noch nie gesynct"
    }
}

private struct DateiZeile: View {
    let datei: DashboardDatei

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: datei.icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(datei.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(datei.fachName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(DashboardView.dateFormatter.string(from: datei.datum))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
    }
}

private struct DashboardKarte<Inhalt: View>: View {
    let icon: String
    let titel: String
    let tint: Color
    @ViewBuilder let inhalt: () -> Inhalt

    init(icon: String, titel: String, tint: Color = .accentColor, @ViewBuilder inhalt: @escaping () -> Inhalt) {
        self.icon = icon
        self.titel = titel
        self.tint = tint
        self.inhalt = inhalt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Text(titel)
                    .font(.headline)
            }
            inhalt()
        }
        .padding(14)
        .background(KarteHintergrund())
    }
}

private struct KarteHintergrund: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )
    }
}