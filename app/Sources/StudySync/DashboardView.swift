import SwiftUI

/// Reine Daten einer extrahierten Abgabefrist für die Dashboard-Karte.
struct DashboardTermin: Identifiable {
    let fachName: String
    let datum: Date
    let ganztags: Bool
    let titel: String
    let hinweis: String?
    /// Quelldatei des Termins (Bug 121): Zwei Übungen mit gleichem Titel im
    /// selben Fach stammen aus verschiedenen Dateien – ohne sie in der ID
    /// kollidieren die Zeilen in der SwiftUI-Liste.
    let quelle: String

    var id: String { "\(fachName)/\(titel)/\(quelle)/\(datum.timeIntervalSince1970)" }
}

/// Die wählbaren Dashboard-Bereiche (Einstellungen → Dashboard).
enum DashboardKartenArt: String, CaseIterable, Identifiable {
    case sync = "sync"
    case autoSync = "autoSync"
    case statistik = "statistik"
    case abgaben = "abgaben"

    var id: String { rawValue }
}

/// Startseite der App: Sync-Status, nächster Auto-Sync und Abgabefristen.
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
        if model.syncRunning || model.letzterSyncFehlgeschlagen { return model.letzterSyncInfo }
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

    private var zeigeStatistik: Bool { AppEinstellungen.dashboardStatistikKarte }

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
                if !model.quellenOhneAnmeldung.isEmpty {
                    anmeldungKarte
                }
                if !model.aktiveWartungen.isEmpty {
                    wartungKarte
                }
                if !infoKarten.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(infoKarten) { karte in
                            kartenInhalt(karte)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
                if zeigeStatistik {
                    statistikKarte
                }
            }
            .id(kartenVersion)
            .padding(.top, D.kopfAbstandOben)
            .padding(.horizontal, D.inhaltRand)
            .padding(.bottom, D.inhaltRand)
        }
        // Gleiche Kanten wie die Fach-Detailansicht: die Übersicht ist der
        // Startzustand vor jedem Fach, darf beim Rein- und Herausgehen aber
        // nicht springen. Ohne das ignoriert sie die durchsichtige Titelleiste
        // und klebt 38pt tiefer als die Fachansicht.
        .ignoresSafeArea(edges: .top)
        .dHintergrund()
        .onReceive(NotificationCenter.default.publisher(for: .dashboardEinstellungGeaendert)) { _ in
            kartenVersion = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .statistikGeaendert)) { _ in
            kartenVersion = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .anmeldungGeaendert)) { _ in
            kartenVersion = UUID()
        }
    }

    /// Nennt nur die Quellen, die der Nutzer wirklich braucht (also von einem
    /// seiner Fächer benutzt werden) und für die noch kein Passwort hinterlegt
    /// ist. Wer nur Nextcloud-Fächer hat, sieht die Karte nie.
    ///
    /// Der Wortlaut hängt daran, ob die Quelle ohne Anmeldung komplett dicht
    /// ist (ILIAS) oder ob öffentliche Dateien weiterhin kommen (DaphneTF) –
    /// sonst verspricht die Karte etwas, das nicht stimmt.
    private var anmeldungKarte: some View {
        let fehlend = model.quellenOhneAnmeldung
        let ohneOeffentlichenZugriff = fehlend.filter { !$0.oeffentlicherZugriff }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.badge.key.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(fehlend.count == 1
                     ? "Anmeldung für \(fehlend[0].label) fehlt"
                     : "Anmeldungen für \(fehlend.map(\.label).joined(separator: ", ")) fehlen")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text(erklaerungFuer(fehlend, ohneOeffentlichenZugriff: ohneOeffentlichenZugriff))
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    model.zeigeAnmeldungen()
                } label: {
                    Label("Jetzt anmelden", systemImage: "key.fill")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.22), lineWidth: 1)
        )
    }

    /// Hinweis auf laufende Wartungsfenster (z. B. ILIAS-Sicherheitsupdate).
    /// Der Sync pausiert für die Quelle bis zur genannten Endzeit und holt den
    /// offenen Plan-Slot danach automatisch nach.
    private var wartungKarte: some View {
        let fenster = model.aktiveWartungen
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.system(size: 20))
                .foregroundStyle(.blue)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(fenster) { w in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(w.label) ist gerade in Wartung")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Text("Voraussichtlich wieder verfügbar ab \(w.bisText()). "
                             + "StudySync pausiert den Sync bis dahin und holt ihn danach automatisch nach.")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !w.grund.isEmpty {
                            Text(w.grund)
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.blue.opacity(0.22), lineWidth: 1)
        )
    }

    private func erklaerungFuer(_ fehlend: [QuellenEintrag],
                              ohneOeffentlichenZugriff: [QuellenEintrag]) -> String {
        if !ohneOeffentlichenZugriff.isEmpty {
            // Bei ILIAS blockiert die fehlende Anmeldung die ganze Quelle –
            // das muss klar sein, sonst denkt der Nutzer, es läuft ja teilweise.
            return "Ohne Anmeldung laden aus \(ohneOeffentlichenZugriff.map(\.label).joined(separator: " und ")) gar keine Dateien. Passwörter landen ausschließlich im Apple Schlüsselbund."
        }
        return "StudySync lädt aus \(fehlend.map(\.label).joined(separator: " und ")) weiterhin öffentliche Dateien. Für geschützte Kursmaterialien und Altklausuren wird die Anmeldung gebraucht. Passwörter landen ausschließlich im Apple Schlüsselbund."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Übersicht")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Sync-Status und anstehende Fristen auf einen Blick.")
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(Color.secondary)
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
        }
    }

    private var syncKarte: some View {
        DashboardKarte(icon: "arrow.triangle.2.circlepath", titel: "Letzter Sync") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: syncStatusIcon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(syncFarbe)
                    Text(syncStatusText)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                }
                Text(letzterSyncText)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(Color.secondary)
                if model.syncRunning {
                    Label("Sync läuft gerade …", systemImage: "hourglass")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
    }

    private var autoSyncKarte: some View {
        DashboardKarte(icon: "clock", titel: "Nächster Auto-Sync") {
                Text(model.autoSyncInfo)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(Color.secondary)
        }
    }

    private var statistikKarte: some View {
        DashboardKarte(icon: "chart.bar", titel: "Statistik") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], alignment: .leading, spacing: 14) {
                statistikEintrag("Geladen", wert: AppStatistiken.pdfsGeladen)
                statistikEintrag("Aktualisiert", wert: AppStatistiken.pdfsAktualisiert)
                statistikEintrag("Syncs OK", wert: AppStatistiken.syncsErfolgreich)
                statistikEintrag("Syncs fehlgeschlagen", wert: AppStatistiken.syncsFehlgeschlagen)
            }
            Text("Zählung begann \(zeitText).")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(Color.secondary)
                .padding(.top, 6)
        }
    }

    private var abgabenKarte: some View {
        DashboardKarte(icon: "calendar.badge.exclamationmark", titel: "Nächste Fristen") {
            let termine = kommendeTermine
            if termine.isEmpty {
                Text("Keine anstehenden Fristen.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(Color.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(termine.prefix(8).enumerated()), id: \.element.id) { index, termin in
                        TerminZeile(termin: termin)
                        if index < min(termine.count, 8) - 1 {
                            Divider().opacity(0.3).padding(.leading, 32)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Statistik-Zahlen

    private func statistikEintrag(_ label: String, wert: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(wert)")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.secondary)
        }
    }

    private var syncStatusIcon: String {
        if model.syncRunning { return "arrow.triangle.2.circlepath" }
        if letzterSync != nil && !model.letzterSyncFehlgeschlagen { return "checkmark.circle.fill" }
        return "exclamationmark.circle.fill"
    }

    private var syncFarbe: Color {
        if model.syncRunning { return .blue }
        if letzterSync != nil && !model.letzterSyncFehlgeschlagen { return .green }
        return .orange
    }

    private var syncStatusText: String {
        if model.syncRunning { return "Läuft" }
        if model.letzterSyncFehlgeschlagen { return "Fehlgeschlagen" }
        if letzterSync != nil { return "Erfolgreich" }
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
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(termin.titel)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(termin.fachName)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Color.secondary)
                if let hinweis = termin.hinweis {
                    Text(hinweis)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(datumText)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(datumText == "heute" ? Color.white : D.text2)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(datumText == "heute" ? AnyShapeStyle(D.akzentFuellung) : AnyShapeStyle(D.flaecheListe))
                )
                .overlay(
                    Capsule().strokeBorder(datumText == "heute" ? D.akzentFuellung.opacity(0.4) : D.randKarte, lineWidth: 1)
                )
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovered = $0 }
        .background {
            if hovered {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            }
        }
    }
}

private struct DashboardKarte<Inhalt: View>: View {
    let icon: String
    let titel: String
    @ViewBuilder let inhalt: () -> Inhalt

    init(icon: String, titel: String, @ViewBuilder inhalt: @escaping () -> Inhalt) {
        self.icon = icon
        self.titel = titel
        self.inhalt = inhalt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(D.akzent)
                Text(titel)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
            }
            inhalt()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassCard(padding: D.kartenInnenrand)
    }
}
