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

/// Reine Daten einer extrahierten Abgabefrist für die Dashboard-Karte.
struct DashboardTermin: Identifiable {
    let fachName: String
    let datum: Date
    let titel: String
    let hinweis: String?

    var id: String { "\(fachName)/\(titel)" }
}

/// Die wählbaren Dashboard-Bereiche (Einstellungen → Dashboard).
enum DashboardKartenArt: String, CaseIterable, Identifiable {
    case sync = "sync"
    case autoSync = "autoSync"
    case statistik = "statistik"
    case abgaben = "abgaben"
    case letzteDateien = "letzteDateien"

    var id: String { rawValue }
}

/// Startseite der App: Willkommen, Sync-Status, nächster Auto-Sync und die
/// fünf zuletzt heruntergeladenen bzw. aktualisierten Dateien aller Fächer.
struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @State private var kartenVersion = UUID()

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

    /// Welche Info-Karten (Sync, Auto-Sync, Abgaben) laut Einstellungen gezeigt
    /// werden – alle gleich breit in einer Reihe (Reihenfolge fest).
    private var infoKarten: [DashboardKartenArt] {
        [
            AppEinstellungen.dashboardSyncKarte ? .sync : nil,
            AppEinstellungen.dashboardAutoSyncKarte ? .autoSync : nil,
            AppEinstellungen.dashboardAbgabenKarte ? .abgaben : nil,
        ].compactMap { $0 }
    }

    private var zeigeLetzteDateien: Bool { AppEinstellungen.dashboardLetzteDateienKarte }

    /// Nur die noch ausstehenden (heute oder später fälligen) Fristen, baldige zuerst.
    private var kommendeTermine: [DashboardTermin] {
        let heute = Calendar.autoupdatingCurrent.startOfDay(for: Date())
        return model.dashboardTermine
            .filter { $0.datum >= heute }
            .sorted { $0.datum < $1.datum }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !infoKarten.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(infoKarten) { karte in
                            kartenInhalt(karte)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
                if AppEinstellungen.dashboardStatistikKarte {
                    statistikKarte
                }
                if zeigeLetzteDateien {
                    letzteDateien
                }
            }
            .id(kartenVersion)
            .padding(.top, 0)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .background {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea(edges: .top)
        }
        .onReceive(NotificationCenter.default.publisher(for: .dashboardEinstellungGeaendert)) { _ in
            kartenVersion = UUID()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Übersicht")
                .font(.largeTitle.bold())
            Text("Sync-Status, anstehende Fristen und deine neuesten Dateien.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 4)
    }

    // MARK: - Karten

    /// Baut die Karte zum gewählten Typ (nur Info-Karten aus `infoKarten`).
    private func kartenInhalt(_ karte: DashboardKartenArt) -> AnyView {
        switch karte {
        case .sync: return AnyView(syncKarte)
        case .autoSync: return AnyView(autoSyncKarte)
        case .statistik: return AnyView(statistikKarte)
        case .abgaben: return AnyView(abgabenKarte)
        case .letzteDateien: return AnyView(EmptyView())
        }
    }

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
        DashboardKarte(icon: "chart.bar", titel: "Statistik", tint: .green) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], alignment: .leading, spacing: 14) {
                statistikEintrag("Geladen", wert: AppStatistiken.pdfsGeladen)
                statistikEintrag("Aktualisiert", wert: AppStatistiken.pdfsAktualisiert)
                statistikEintrag("Syncs OK", wert: AppStatistiken.syncsErfolgreich)
                statistikEintrag("Syncs fehlgeschlagen", wert: AppStatistiken.syncsFehlgeschlagen)
            }
            Text("Zählung begann \(zeitText).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
        }
    }

    private var abgabenKarte: some View {
        DashboardKarte(icon: "calendar.badge.exclamationmark", titel: "Nächste Abgabefristen", tint: .purple) {
            let termine = kommendeTermine
            if termine.isEmpty {
                Text("Keine anstehenden Abgabefristen.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(termine.prefix(8).enumerated()), id: \.element.id) { index, termin in
                        TerminZeile(termin: termin)
                        if index < min(termine.count, 8) - 1 {
                            Divider().padding(.leading, 40)
                        }
                    }
                }
            }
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
                            Divider().padding(.leading, 40)
                        }
                    }
                }
                .background(KarteHintergrund())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        VStack(alignment: .leading, spacing: 4) {
            Text("\(wert)")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.subheadline)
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

private struct TerminZeile: View {
    let termin: DashboardTermin
    @State private var hovered = false

    private static let datumFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy"
        return f
    }()

    private var datumText: String {
        let heute = Calendar.autoupdatingCurrent.startOfDay(for: Date())
        if Calendar.autoupdatingCurrent.isDate(termin.datum, inSameDayAs: heute) {
            return "heute"
        }
        return TerminZeile.datumFormatter.string(from: termin.datum)
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(termin.titel)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(termin.fachName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let hinweis = termin.hinweis {
                    Text(hinweis)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(datumText)
                .font(.callout.bold())
                .foregroundStyle(datumText == "heute" ? Color.orange : Color.primary)
                .fixedSize()
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .background {
            if hovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            }
        }
    }
}

private struct DateiZeile: View {
    let datei: DashboardDatei
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: datei.icon)
                .font(.title3)
                .foregroundStyle(.secondary)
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
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .background {
            if hovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            }
        }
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
                    .symbolRenderingMode(.hierarchical)
                    .font(.body)
                    .foregroundStyle(tint)
                Text(titel)
                    .font(.headline)
            }
            inhalt()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KarteHintergrund())
    }
}

private struct KarteHintergrund: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .shadow(color: .black.opacity(0.12), radius: 5, x: 0, y: 2)
    }
}