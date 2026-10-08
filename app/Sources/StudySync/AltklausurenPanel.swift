import SwiftUI

/// „Altklausuren“ – Einträge der Fachschafts-Datenbank auswählen und laden.
///
/// Der Dialog liest seine Daten aus `run.py altklausuren list` und lädt über
/// `run.py altklausuren download --submission <ID>`. Zwei Konsequenzen daraus:
///
/// 1. **Ausgewählt heißt heruntergeladen.** Die Auswahl wird als Liste von
///    Eintrag-IDs übergeben, nicht als Dozentenname. Ein Eintrag, den man nicht
///    angehakt hat, wird nicht geladen – auch nicht, weil sein Dozent zufällig
///    auch im Feld eines anderen Eintrags steht.
/// 2. **Kein Terminal.** Der Engine liefert strukturierte Ereignisse
///    (`--progress-json`); daraus werden Zähler und Liste gebaut. Es wird
///    keine Zeile Text geraten.
struct AltklausurenPanel: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    /// Der vom Modell gehaltene Zustand. Er überlebt den Tab-Wechsel, ein
    /// `@State` hier nicht: Die Ansicht wird neu aufgebaut und der geladene
    /// Katalog wäre weg, obwohl er im `AppModel` noch stünde.
    @ObservedObject var zustand: AltklausurenZustand

    // MARK: Katalog-Lade-Tracking
    // @State, weil ladeKatalog() die Kennung in einer nicht-mutierenden
    // Methode schreibt und der abgebrochene Ladevorgang über die Ansicht
    // hinweg bestehen bleiben muss.
    @State private var aktuellerKatalogRequest: UUID?

    // MARK: Kurs
    // Nur die Eingabefelder liegen in der Ansicht: eine offene Suche ist ein
    // nebenbei-Spiel und soll den nächsten Tab nicht als Restschleppe begrüßen.
    @State private var kursWaehlenAktiv = false
    @State private var kursSuche = ""
    @State private var kursVorschlaege: [KlaDaBaKurs] = []
    @State private var kursSucheLaeuft = false

    // MARK: Auswahl & Filter
    @State private var suchText = ""
    /// Laufende Verzögerung, bevor die Auswahl dem Suchbegriff folgt.
    @State private var suchTask: Task<Void, Never>?

    // MARK: Datengrundlage
    //
    // Katalog, Auswahl und Verlauf liegen in `zustand` und nicht als `@State`
    // hier: Die Ansicht wird beim Tab-Wechsel neu aufgebaut, ein `@State` wäre
    // danach weg. Über die Referenz geschrieben wird direkt – deshalb können
    // `zustand.auswahl` und `zustand.bilanz` auch an Ort und Stelle verändert werden.
    private static let kategorien: [Kategorie] = [.alle, .altklausuren, .protokolle, .material]

    enum Kategorie: String, CaseIterable, Identifiable {
        case alle, altklausuren, protokolle, material

        var id: String { rawValue }

        var titel: String {
            switch self {
            case .alle: return "Alle"
            case .altklausuren: return "Altklausuren"
            case .protokolle: return "Gedächtnisprotokolle"
            case .material: return "Zusammenfassungen"
            }
        }

        /// Entspricht dem Kategorieordner, den der Engine anlegt.
        var ordner: String? {
            switch self {
            case .alle: return nil
            case .altklausuren: return "Altklausuren"
            case .protokolle: return "Gedaechtnisprotokolle"
            case .material: return "Zusammenfassungen & Material"
            }
        }

        var farbe: Color {
            switch self {
            case .alle: return .accentColor
            case .altklausuren: return .indigo
            case .protokolle: return .orange
            case .material: return .teal
            }
        }

        func passt(_ sub: KlaDaBaSubmission) -> Bool {
            guard let ordner else { return true }
            return sub.category == ordner
        }
    }

    /// Ein Schritt des laufenden Downloads – dieselbe Form wie der Sync-Verlauf
    /// im Fach, damit sich beides gleich anfühlt.
    struct VerlaufsEintrag: Identifiable {
        enum Status {
            case geladen, vorhanden, fehler, uebersprungen

            var symbol: String {
                switch self {
                case .geladen: return "arrow.down.circle.fill"
                case .vorhanden: return "checkmark.circle.fill"
                case .fehler: return "xmark.circle.fill"
                case .uebersprungen: return "minus.circle.fill"
                }
            }

            var farbe: Color {
                switch self {
                case .geladen: return .green
                case .vorhanden: return .secondary
                case .fehler: return .red
                case .uebersprungen: return .orange
                }
            }

            var text: String {
                switch self {
                case .geladen: return "geladen"
                case .vorhanden: return "bereits da"
                case .fehler: return "Fehler"
                case .uebersprungen: return "übersprungen"
                }
            }
        }

        let id = UUID()
        let status: Status
        let datei: String
        let zusatz: String?
    }

    struct Bilanz {
        var geladen = 0
        var vorhanden = 0
        var fehler = 0
        var uebersprungen = 0

        var summe: Int { geladen + vorhanden + fehler + uebersprungen }
    }

    // MARK: - Datengrundlage

    private var alleEintraege: [KlaDaBaSubmission] {
        zustand.daten?.submissions.sorted { lhs, rhs in
            if lhs.semesterFolder != rhs.semesterFolder {
                return lhs.semesterFolder > rhs.semesterFolder
            }
            return lhs.typeName < rhs.typeName
        } ?? []
    }

    /// Was der Filter einblendet – die Auswahl bleibt davon unberührt, damit ein
    /// Filterwechsel nicht unbemerkt die Auswahl leert.
    private var sichtbareEintraege: [KlaDaBaSubmission] {
        alleEintraege.filter { sub in
            guard zustand.kategorie.passt(sub) else { return false }
            let begriff = suchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !begriff.isEmpty else { return true }
            return sub.suchbegriff.contains(begriff)
        }
    }

    private var ausgewaehlteEintraege: [KlaDaBaSubmission] {
        // Reihenfolge wie in der Liste, nicht wie im Set – so ist die Anzeige
        // „N Einträge“ auch in der Reihenfolge abzählbar, die man sieht.
        alleEintraege.filter { zustand.auswahl.contains($0.id) }
    }

    private var kursName: String {
        zustand.gewaehlterKurs?.name ?? zustand.daten?.courseName ?? fach.name
    }

    // MARK: - Körper

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kopfKarte

            if kursWaehlenAktiv {
                kursKarte
            }

            if zustand.daten != nil {
                werkzeugleiste
                eintragsKarte
            }

            if zustand.laeuft || !zustand.verlauf.isEmpty {
                fortschrittsKarte
            }
        }
        .task(id: fach.id) {
            await ladeKatalog()
        }
    }

    // MARK: - Kopf

    private var kopfKarte: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(D.akzent.opacity(0.14)).frame(width: 34, height: 34)
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(D.akzent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(kursName)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    quelleZeile
                }
                // Vorrang vor dem Spacer: eine längere Pill darf die Knöpfe
                // rechts nicht verschieben.
                .layoutPriority(1)

                Spacer(minLength: 8)

                aktionsBereich
            }
        }
        .padding(14)
        .liquidGlassCard(padding: 0)
    }

    private var quelleZeile: some View {
        HStack(spacing: 6) {
            LiquidGlassPill(text: "db.fachschaft.tf", systemImage: "building.columns", tint: D.akzent)
            if zustand.laedtKatalog {
                LiquidGlassPill(text: "Katalog wird geladen …", systemImage: "arrow.triangle.2.circlepath")
            } else if zustand.daten != nil {
                LiquidGlassPill(text: "\(zustand.daten!.count) Dokumente", systemImage: "tray.full")
            }
        }
    }

    private var aktionsBereich: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    kursWaehlenAktiv.toggle()
                    if kursWaehlenAktiv {
                        kursSuche = ""
                        kursVorschlaege = []
                        Task { await sucheKurse("") }
                    }
                }
            } label: {
                Label(kursWaehlenAktiv ? "Abbrechen" : "Kurs wählen",
                      systemImage: kursWaehlenAktiv ? "xmark.circle" : "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
            }
            .buttonStyle(.bordered)
            .disabled(zustand.laeuft)

            Button {
                model.oeffneImFinder(ordner: model.altklausurenOrdner(fach: fach))
            } label: {
                Label("Im Finder", systemImage: "folder")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
            }
            .buttonStyle(.bordered)

            Button {
                starteDownload()
            } label: {
                if zustand.laeuft {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(zustand.aktuelleAufgabe ?? "lädt …")
                            .lineLimit(1)
                            .frame(maxWidth: 190, alignment: .leading)
                    }
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                } else {
                    Label(ladeText, systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(zustand.laeuft || ausgewaehlteEintraege.isEmpty)
            .help(ausgewaehlteEintraege.isEmpty
                  ? "Erst Dokumente auswählen"
                  : "Lädt die \(ausgewaehlteEintraege.count) ausgewählten Dokumente")
                // Bug 101: Der Zusatz „mit zusammen N Dateien“ war hier nie
                // wahr – ohne Detailabruf kennt die Oberfläche die Dateizahl
                // nicht und zeigte dauerhaft „0 Dateien“.
        }
    }

    /// Was der Knopf verspricht – und was passiert. Beides aus derselben
    /// Auswahl, damit die Zahl nicht lügen kann.
    ///
    /// Bewusst nur eine Zahl: „2 Dokumente · 4 Dateien“ beantwortet die Frage
    /// „wie viel kommt jetzt auf die Platte?“ nicht eindeutig. Die Dateizahl
    /// steht eine Zeile darüber, wo sie dazugehört.
    private var ladeText: String {
        let n = ausgewaehlteEintraege.count
        let form = n == 1 ? "Dokument" : "Dokumente"
        return "\(n) \(form) laden"
    }

    /// Kopfbereich der Liste: was ausgewählt ist und die Schnellaktionen.
    /// Gehört zu den Zeilen darunter, nicht in die Karte darüber – dort sucht
    /// man nicht danach.
    private var auswahlZeile: some View {
        HStack(spacing: 8) {
            Text(auswahlBeschreibung)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            auswahlKnopf("Alle", hilfe: "Alle sichtbaren Dokumente auswählen") {
                waehleAlle(sichtbareEintraege.map(\.id))
            }
            auswahlKnopf("Keine", hilfe: "Auswahl aufheben") {
                withAnimation(.easeOut(duration: 0.15)) { zustand.auswahl.removeAll() }
            }
        }
        // Feste Höhe: die Zeile ist immer da, auch wenn sie leer ist. Sonst
        // springt beim Filtern die halbe Ansicht nach oben.
        .frame(height: 18)
    }

    /// Wartet kurz, bis die Eingabe ruht, und schneidet dann die Auswahl auf
    /// das Sichtbare zu.
    ///
    /// Ohne diese Verzögerung würde schon der erste Buchstabe die Auswahl
    /// leeren: „Kuhn“ tippen würde über „K“ alles auswählen, was nicht mit K
    /// beginnt. Nach 0,4 s Pause ist der Begriff fertig getippt.
    private func planeAuswahlNach() {
        suchTask?.cancel()
        suchTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled {
                beschränkeAuswahlAufSichtbares()
            }
        }
    }

    /// Auswahl = Auswahl der gerade sichtbaren Zeilen.
    ///
    /// Grundregel der Ansicht: was angehakt ist, steht auch da. Ein Haken an
    /// einem ausgeblendeten Eintrag wäre nicht sichtbar und damit nicht
    /// kontrollierbar – und die Zahl in der Auswahlzeile könnte nicht mehr
    /// mit dem Lade-Knopf übereinstimmen.
    ///
    /// Der Preis ist, dass ausgeblendete Haken verloren gehen – gewollt und
    /// ohne Rückfrage. `Alle` baut die Auswahl für den neuen Filter neu auf.
    private func beschränkeAuswahlAufSichtbares() {
        let sichtbar = Set(sichtbareEintraege.map(\.id))
        guard !zustand.auswahl.subtracting(sichtbar).isEmpty else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            zustand.auswahl.formIntersection(sichtbar)
        }
    }

    private func auswahlKnopf(_ titel: String, hilfe: String, aktion: @escaping () -> Void) -> some View {
        Button(titel, action: aktion)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help(hilfe)
    }


    private var auswahlBeschreibung: String {
        if ausgewaehlteEintraege.isEmpty {
            return "Nichts ausgewählt – hake eine Zeile an."
        }
        let n = ausgewaehlteEintraege.count
        let form = n == 1 ? "Dokument" : "Dokumente"
        return "\(n) \(form) ausgewählt"
    }


    private func waehleAlle(_ ids: [Int]) {
        withAnimation(.easeOut(duration: 0.15)) {
            zustand.auswahl = Set(ids)
        }
    }

    // MARK: - Kurs wählen

    private var kursKarte: some View {
        VStack(alignment: .leading, spacing: 10) {
            KartenKopf(systemImage: "magnifyingglass", titel: "Kurs in der Datenbank")

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("Kurs suchen, z. B. „Algorithmen“ oder „Kuhn“", text: $kursSuche)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .rounded))
                    .onChange(of: kursSuche) { _, q in
                        Task { await sucheKurse(q) }
                    }
                if kursSucheLaeuft {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

            if zustand.gewaehlterKurs != nil {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(D.statusGruen)
                    Text("Gewählt: \(kursName)").font(.system(size: 11, weight: .semibold, design: .rounded))
                    Spacer()
                    Button("Zurücksetzen") {
                        zustand.gewaehlterKurs = nil
                        zustand.daten = nil
                        zustand.geladeneKursId = nil
                        Task { await ladeKatalog() }
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .buttonStyle(.plain)
                    .foregroundStyle(D.statusRot)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .liquidGlassGruppe()
            }

            if !kursVorschlaege.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(kursVorschlaege) { kurs in
                            Button {
                                zustand.gewaehlterKurs = kurs
                                kursWaehlenAktiv = false
                                Task { await ladeKatalog() }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "graduationcap")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.indigo.opacity(0.7))
                                        .frame(width: 16)
                                    Text(kurs.name)
                                        .font(.system(size: 12, design: .rounded))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("#\(kurs.id)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .liquidGlassGruppe(padding: 0)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 200)
            } else if !kursSucheLaeuft && !kursSuche.isEmpty {
                Text("Kein Kurs für „\(kursSuche)“ gefunden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .liquidGlassCard(padding: 0)
    }

    // MARK: - Werkzeugleiste

    private var werkzeugleiste: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Semester, Typ oder Dozent", text: $suchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .rounded))
                    .onChange(of: suchText) { _, _ in
                        planeAuswahlNach()
                    }
                if !suchText.isEmpty {
                    Button { suchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 200, maxWidth: 300)
            .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

            LiquidGlassCapsuleSlider(items: Self.kategorien,
                                     selection: Binding(
                                        get: { zustand.kategorie },
                                        set: { neu in
                                            zustand.kategorie = neu
                                            // Klick ist eine bewusste Aktion:
                                            // hier darf die Auswahl sofort
                                            // dem Filter folgen.
                                            beschränkeAuswahlAufSichtbares()
                                        }
                                     ),
                                     title: { $0.titel },
                                     badge: { anzahlFuersSegment($0) })

            Spacer()

            if !sichtbareEintraege.isEmpty && sichtbareEintraege.count != alleEintraege.count {
                Text("\(sichtbareEintraege.count) von \(alleEintraege.count)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    /// Zähler über den Filtersegmenten: wie viele Einträge je Kategorie gibt es.
    private func anzahlFuersSegment(_ k: Kategorie) -> Int {
        alleEintraege.filter { k.passt($0) }.count
    }

    // MARK: - Eintragsliste

    private var eintragsKarte: some View {
        VStack(alignment: .leading, spacing: 0) {
            auswahlZeile
                .padding(.bottom, 8)

            if sichtbareEintraege.isEmpty {
                leererZustand
                    .frame(maxWidth: .infinity)
                    // Feste Höhe wie die Liste: sonst hängt die Kartenhöhe vom
                    // Filter ab und alles darunter hüpft beim Wechseln mit.
                    .frame(height: 300)
            } else {
                // Die Liste ist das einzige frei scrollende Element. Feste
                // Höhe aus zwei Gründen: der Tab liegt selbst in einer
                // ScrollView (zwei verschachtelte Scrollviews streiten sich
                // sonst um das Scrollrad), und eine feste Höhe hält die Karten
                // darunter beim Filtern stehen.
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(sichtbareEintraege) { sub in
                            eintragsZeile(sub)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(height: 300)
            }
        }
        .padding(14)
        .liquidGlassCard(padding: 0)
    }

    private var leererZustand: some View {
        VStack(spacing: 8) {
            Image(systemName: zustand.daten == nil ? "tray" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text(zustand.daten == nil
                 ? (zustand.laedtKatalog ? "Katalog wird geladen …" : "Katalog nicht erreichbar.")
                 : "Kein Dokument passt zum Filter.")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.secondary)
            if zustand.daten != nil {
                Button("Filter zurücksetzen") {
                    zustand.kategorie = .alle
                    suchText = ""
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        }
    }

    /// Eine Zeile im Katalog: ankreuzen und gut ist. Kein Dateizähler, kein
    /// Aufklappen – die Liste soll den Katalog zeigen, nicht die Ablage prüfen.
    /// Welche Dateien ein Eintrag hat, steht in der Detailseite; wer das
    /// wissen will, nimmt den Weg über den Katalog.
    private func eintragsZeile(_ sub: KlaDaBaSubmission) -> some View {
        let gewaehlt = zustand.auswahl.contains(sub.id)
        let wurzel = model.altklausurenOrdner(fach: fach)

        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                if gewaehlt { zustand.auswahl.remove(sub.id) } else { zustand.auswahl.insert(sub.id) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: gewaehlt ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(gewaehlt ? Color.accentColor : Color.secondary.opacity(0.55))

                Image(systemName: sub.sSymbol)
                    .font(.system(size: 12))
                    .foregroundStyle(sub.kategorieFarbe)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 2) {
                    Text(sub.semesterFolder.isEmpty ? sub.semester : sub.semesterFolder)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    Text(sub.lecturerName.isEmpty ? "ohne Dozent" : sub.lecturerName)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: 118, alignment: .leading)

                Text(sub.typeName)
                    .font(.system(size: 11, design: .rounded))
                    .lineLimit(1)

                // Der Katalog mischt verwandte Kurse, deshalb gehört der
                // Kursname in die Zeile – sonst ist nicht erkennbar, was man
                // gerade ankreuzt.
                Text(sub.courseName)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(sub.semester)
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(.quaternary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(gewaehlt ? Color.accentColor.opacity(0.09) : .clear)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Nur dieses Dokument auswählen") {
                withAnimation(.easeOut(duration: 0.12)) { zustand.auswahl = [sub.id] }
            }
            Button("Im Finder zeigen") {
                model.oeffneImFinder(ordner: sub.zielordner(in: wurzel))
            }
        }
    }

    // MARK: - Fortschritt

    private var fortschrittsKarte: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                KartenKopf(systemImage: zustand.laeuft ? "arrow.down.circle" : "checkmark.seal",
                           titel: zustand.laeuft ? "Wird geladen" : "Abgeschlossen")

                if zustand.laeuft {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if !zustand.laeuft, let ordner = letzterOrdner {
                    Button {
                        model.oeffneImFinder(ordner: ordner)
                    } label: {
                        Label("Im Finder", systemImage: "folder")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }
            }

            HStack(spacing: 8) {
                bilanzKachel(icon: "arrow.down.circle.fill", farbe: .green,
                             zahl: zustand.bilanz.geladen, label: "Geladen")
                bilanzKachel(icon: "checkmark.circle.fill", farbe: .secondary,
                             zahl: zustand.bilanz.vorhanden, label: "Bereits da")
                bilanzKachel(icon: "minus.circle.fill", farbe: .orange,
                             zahl: zustand.bilanz.uebersprungen, label: "Ohne Datei")
                bilanzKachel(icon: "xmark.circle.fill", farbe: .red,
                             zahl: zustand.bilanz.fehler, label: "Fehler")
            }

            if !zustand.verlauf.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(zustand.verlauf.reversed()) { eintrag in
                            HStack(spacing: 8) {
                                Image(systemName: eintrag.status.symbol)
                                    .font(.system(size: 11))
                                    .foregroundStyle(eintrag.status.farbe)
                                Text(eintrag.datei)
                                    .font(.system(size: 11, design: .rounded))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let zusatz = eintrag.zusatz {
                                    Text(zusatz)
                                        .font(.system(size: 10, design: .rounded))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(eintrag.status.text)
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundStyle(eintrag.status.farbe)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(eintrag.status.farbe.opacity(0.12), in: Capsule())
                            }
                            .padding(.vertical, 2.5)
                            .padding(.horizontal, 6)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 160)
                .liquidGlassGruppe()
            }

            if let meldung = zustand.meldung {
                Text(meldung)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(D.statusRot)
            }
        }
        .padding(14)
        .liquidGlassCard(padding: 0)
    }

    private func bilanzKachel(icon: String, farbe: Color, zahl: Int, label: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(farbe)
            Text("\(zahl)")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(zahl == 0 ? .secondary : .primary)
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(farbe.opacity(0.18), lineWidth: 0.8))
    }

    private var letzterOrdner: URL? {
        guard !zustand.verlauf.isEmpty else { return nil }
        return model.altklausurenOrdner(fach: fach)
    }
    // MARK: - Aktionen

    private func sucheKurse(_ query: String) async {
        kursSucheLaeuft = true
        let treffer = await model.suchKlaDaBaKurse(query: query)
        await MainActor.run {
            // Der Katalog hat ~479 Einträge – die Liste bleibt bei einer
            // überschaubaren Zahl, sonst wird der Picker unbrauchbar.
            kursVorschlaege = Array(treffer.prefix(60))
            kursSucheLaeuft = false
        }
    }

    /// Katalog laden.
    ///
    /// Bewusst **ohne** Dateilisten: die Dateizahl steht nur auf der
    /// Detailseite, und die braucht je Eintrag einen Request mit 0,4 s Abstand
    /// – bei 69 Einträgen gut 30 s Wartezeit für eine Zahl, die niemand
    /// braucht. Der Katalog selbst ist nach vier Requests da.
    ///
    /// Der Engine arbeitet dabei im Hintergrundmodus: Er spuckt den
    /// gespeicherten Stand sofort aus und prüft danach erst die Seite 1. Der
    /// erste Stand beendet den Ladezustand, damit die Liste ohne Leerblitz
    /// steht; der zweite ersetzt ihn still. Bei einem leeren Cache kommt wie
    /// bisher nur eine Antwort – dann warte die vier Sekunden.
    ///
    /// Was schon geladen ist, meldet der Engine beim Herunterladen als
    /// Ereignis; die Dateinamen stehen im Zielordner.
    private func ladeKatalog() async {
        // Beim Zurückkommen in den Tab ist der Katalog noch da – dann wird
        // nichts neu geholt. Sonst schickt jeder Tab-Wechsel eine Anfrage an
        // die Fachschafts-Datenbank und der Nutzer sieht die Liste kurz
        // verschwinden, obwohl sie die ganze Zeit da war.
        if zustand.daten != nil, zustand.geladeneKursId == zustand.gewaehlterKurs?.id {
            return
        }

        zustand.laedtKatalog = true
        zustand.meldung = nil

        // Merkt sich, ob schon ein Stand gemalt wurde: danach darf der
        // frische nachkommen, ohne den Ladezustand noch einmal zu zeigen.
        var ersteAntwortMalt = false

        let kursId = zustand.gewaehlterKurs?.id
        let reqId = UUID()
        aktuellerKatalogRequest = reqId
        zustand.daten = await model.ladeAltklausuren(
            fuer: fach,
            kladabaKursId: aktiveKursId,
            onZwischenstand: { antwort in
                // Der Callback kommt aus dem Engine-Prozess, also aus dem
                // Hintergrund – die Ansicht darf nur auf dem Hauptthread
                // angefasst werden.
                Task { @MainActor in
                    guard self.aktuellerKatalogRequest == reqId else { return }
                    if !ersteAntwortMalt {
                        ersteAntwortMalt = true
                        zustand.laedtKatalog = false
                    }
                    zustand.daten = antwort
                    // Einträge, die der frische Stand nicht mehr kennt,
                    // dürfen nicht angehakt bleiben.
                    beschränkeAuswahlAufSichtbares()
                }
            }
        )
        guard aktuellerKatalogRequest == reqId else { return }
        zustand.laedtKatalog = false
        // Nur eine Antwort, die wirklich zu diesem Kurs gehört, merkt sich
        // ihren Kurs. Sonst hielte ein fehlgeschlagener Versuch den alten
        // Katalog eines anderen Kurses für „geladen“ und der Tab zeigte beim
        // Zurückkommen Daten, die gar nicht mehr zum gewählten Kurs passen.
        if zustand.daten != nil {
            zustand.geladeneKursId = kursId
        }
        if zustand.daten == nil {
            zustand.meldung = "Die Fachschafts-Datenbank ist gerade nicht erreichbar."
        }
    }


    private var aktiveKursId: Int? { zustand.gewaehlterKurs?.id }

    private func starteDownload() {
        guard !zustand.laeuft, !ausgewaehlteEintraege.isEmpty else { return }
        // Ein alter Rückräum-Task würde die gerade aufgefüllte Liste leeren.
        zustand.brecheVerlaufZuruecksetzenAb()
        zustand.laeuft = true
        zustand.verlauf = []
        zustand.bilanz = Bilanz()
        zustand.aktuelleAufgabe = nil
        zustand.meldung = nil

        let ids = ausgewaehlteEintraege.map(\.id)
        Task {
            do {
                try await model.downloadAltklausuren(
                    fuer: fach,
                    kursId: aktiveKursId,
                    submissionIds: ids
                ) { ereignis in
                    verarbeite(ereignis)
                }
            } catch {
                zustand.meldung = error.localizedDescription
            }
            zustand.laeuft = false
            zustand.aktuelleAufgabe = nil
            // Der Verlauf bleibt noch eine Minute stehen und räumt sich dann
            // selbst ab, damit die Kiste nicht für immer das halbe Fenster füllt.
            zustand.planeVerlaufZuruecksetzen()
        }
    }

    /// Die strukturierten Ereignisse des Engines in Zähler und Liste übersetzen.
    private func verarbeite(_ e: AltklausurEreignis) {
        switch e.event {
        case .neu:
            zustand.bilanz.geladen += 1
            zustand.verlauf.append(VerlaufsEintrag(status: .geladen,
                                           datei: e.datei ?? "?",
                                           zusatz: pfadKurz(e.pfad)))
        case .vorhanden:
            zustand.bilanz.vorhanden += 1
            zustand.verlauf.append(VerlaufsEintrag(status: .vorhanden,
                                           datei: e.datei ?? "?",
                                           zusatz: pfadKurz(e.pfad)))
        case .fehler:
            zustand.bilanz.fehler += 1
            zustand.verlauf.append(VerlaufsEintrag(status: .fehler,
                                           datei: e.datei ?? "Eintrag",
                                           zusatz: e.text))
        case .leer:
            zustand.bilanz.uebersprungen += 1
            zustand.verlauf.append(VerlaufsEintrag(status: .uebersprungen,
                                           datei: "\(e.semester ?? "") / \(e.typ ?? "")",
                                           zusatz: "keine Datei hinterlegt"))
        case .laedt:
            zustand.aktuelleAufgabe = e.datei
        case .auswahl:
            if let fehlend = e.fehlend, !fehlend.isEmpty {
                zustand.meldung = "\(fehlend.count) ausgewählte Dokumente sind nicht mehr in der Datenbank."
            }
        case .abbruch:
            zustand.meldung = e.grund ?? e.text
        case .start:
            if (e.gesamt ?? 0) == 0 {
                zustand.meldung = "Für die Auswahl gibt es keine Dokumente mehr."
            }
        case .kurs, .katalog, .gefiltert, .fertig:
            break
        }
    }

    private func pfadKurz(_ pfad: String?) -> String? {
        // "Altklausuren & Pruefungsmaterial/Altklausuren/SoSe 2024/x.pdf"
        // -> "Altklausuren/SoSe 2024"
        guard let pfad else { return nil }
        let teile = pfad.split(separator: "/").map(String.init)
        guard teile.count >= 3 else { return nil }
        // Bug 100: suffix(2) hätte "SoSe 2024/x.pdf" geliefert – der Dateiname
        // fliegt raus, es bleiben die beiden übergeordneten Ordner.
        return teile.dropLast().suffix(2).joined(separator: "/")
    }
}

// MARK: - Anzeigehilfen an KlaDaBaSubmission

private extension KlaDaBaSubmission {
    var sSymbol: String {
        switch category {
        case "Altklausuren": return "graduationcap"
        case "Gedaechtnisprotokolle": return "person.text.rectangle"
        default: return "doc.text"
        }
    }

    var kategorieFarbe: Color {
        switch category {
        case "Altklausuren": return .indigo
        case "Gedaechtnisprotokolle": return .orange
        default: return .teal
        }
    }

    /// Der Ordner, in dem der Engine die Dateien dieses Eintrags ablegt.
    ///
    /// Reihenfolge hier und im Engine müssen übereinstimmen, sonst zählt die
    /// Oberfläche jede Datei als „fehlt“, die längst da ist.
    func zielordner(in wurzel: URL) -> URL {
        wurzel
            .appendingPathComponent(category)
            .appendingPathComponent(semesterFolder)
    }

}

/// Der Zustand des Altklausuren-Tabs eines Faches.
///
/// Bewusst nicht `@State` in der Ansicht: Die Tabs werden bei jedem Wechsel neu
/// aufgebaut, und ein `@State` überlebt das nicht. Der Katalog, die Auswahl und
/// der Download-Verlauf stecken hier stattdessen im `AppModel` – ein Fach, das
/// man kurz verlässt, um in den Folien nachzusehen, ist danach nicht wieder leer,
/// ohne dass erneut zur Fachschafts-Datenbank geconnectet werden muss.
@MainActor
final class AltklausurenZustand: ObservableObject {
    /// Der gewählte KlaDaBa-Kurs. Ohne ihn liefert die Engine eine andere
    /// Antwort, der gespeicherte Stand wäre nach dem Tab-Wechsel nutzlos.
    @Published var gewaehlterKurs: KlaDaBaKurs?
    @Published var daten: KlaDaBaAntwort?
    /// Für welchen Kurs `daten` geholt wurde. Ohne das könnte der Tab nicht
    /// unterscheiden zwischen „schon geladen, einfach nur wieder da“ und
    /// „anderer Kurs, also neu holen“.
    @Published var geladeneKursId: Int?
    @Published var laedtKatalog = false
    @Published var meldung: String?

    @Published var auswahl: Set<Int> = []
    @Published var kategorie: AltklausurenPanel.Kategorie = .alle

    // MARK: Download

    @Published var laeuft = false
    @Published var verlauf: [AltklausurenPanel.VerlaufsEintrag] = []
    @Published var bilanz = AltklausurenPanel.Bilanz()
    @Published var aktuelleAufgabe: String?

    /// Wie lange der Verlauf nach dem Abschluss stehenbleibt.
    ///
    /// Er results beim Nachlesen stören, wenn er für immer bleibt – und nach
    /// einer Minute sagt er nichts Neues mehr.
    static let verlaufStandzeit: Duration = .seconds(60)

    /// Räumt Verlauf und Bilanz nach dem Abschluss von selbst ab.
    ///
    /// Ein neuer Download vor Ablauf der Frist hebt das auf: Sonst würde der
    /// laufende Vorgang nach einer Minute die gerade erst aufgefüllte Liste
    /// wieder wegräumen.
    func planeVerlaufZuruecksetzen() {
        verlaufZuruecksetzen?.cancel()
        verlaufZuruecksetzen = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.verlaufStandzeit)
            guard !Task.isCancelled, let self, !self.laeuft else { return }
            self.verlauf = []
            self.bilanz = AltklausurenPanel.Bilanz()
            self.aktuelleAufgabe = nil
        }
    }

    private var verlaufZuruecksetzen: Task<Void, Never>?

    /// Bricht ein laufendes Aufräumen ab, ohne ein neues zu planen.
    func brecheVerlaufZuruecksetzenAb() {
        verlaufZuruecksetzen?.cancel()
        verlaufZuruecksetzen = nil
    }

    /// Nach einem erfolgreichen Download sind die Einträge, die schon auf der
    /// Platte lagen, nicht mehr "neu" – sonst würde der nächste Sync sie erneut
    /// als frisch heruntergeladen melden.
    var geladeneIDs: Set<Int> = []
}
