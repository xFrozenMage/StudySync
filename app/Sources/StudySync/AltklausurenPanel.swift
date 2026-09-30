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

    // MARK: Kurs
    @State private var gewaehlterKurs: KlaDaBaKurs?
    @State private var kursWaehlenAktiv = false
    @State private var kursSuche = ""
    @State private var kursVorschlaege: [KlaDaBaKurs] = []
    @State private var kursSucheLaeuft = false

    // MARK: Daten
    @State private var daten: KlaDaBaAntwort?
    @State private var laedtKatalog = false
    @State private var meldung: String?

    // MARK: Auswahl & Filter
    @State private var auswahl: Set<Int> = []
    @State private var kategorie: Kategorie = .alle
    @State private var suchText = ""
    /// Laufende Verzögerung, bevor die Auswahl dem Suchbegriff folgt.
    @State private var suchTask: Task<Void, Never>?

    // MARK: Download
    @State private var laeuft = false
    @State private var verlauf: [VerlaufsEintrag] = []
    @State private var bilanz = Bilanz()
    @State private var aktuelleAufgabe: String?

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
    private struct VerlaufsEintrag: Identifiable {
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

    private struct Bilanz {
        var geladen = 0
        var vorhanden = 0
        var fehler = 0
        var uebersprungen = 0

        var summe: Int { geladen + vorhanden + fehler + uebersprungen }
    }

    // MARK: - Datengrundlage

    private var alleEintraege: [KlaDaBaSubmission] {
        daten?.submissions.sorted { lhs, rhs in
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
            guard kategorie.passt(sub) else { return false }
            let begriff = suchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !begriff.isEmpty else { return true }
            return sub.suchbegriff.contains(begriff)
        }
    }

    private var ausgewaehlteEintraege: [KlaDaBaSubmission] {
        // Reihenfolge wie in der Liste, nicht wie im Set – so ist die Anzeige
        // „N Einträge“ auch in der Reihenfolge abzählbar, die man sieht.
        alleEintraege.filter { auswahl.contains($0.id) }
    }

    /// Anzahl Dateien der Auswahl. Ohne Detailabruf kennt die Oberfläche die
    /// Dateien nicht – der Engine meldet sie beim Laden als Ereignis.
    private var ausgewaehlteDateien: Int { 0 }

    private var kursName: String {
        gewaehlterKurs?.name ?? daten?.courseName ?? fach.name
    }

    // MARK: - Körper

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kopfKarte

            if kursWaehlenAktiv {
                kursKarte
            }

            if daten != nil {
                werkzeugleiste
                eintragsKarte
            }

            if laeuft || !verlauf.isEmpty {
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
                    Circle().fill(Color.indigo.opacity(0.14)).frame(width: 34, height: 34)
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.indigo)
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
        .liquidGlassCard(cornerRadius: 14, padding: 0)
    }

    private var quelleZeile: some View {
        HStack(spacing: 6) {
            LiquidGlassPill(text: "db.fachschaft.tf", systemImage: "building.columns", tint: .indigo)
            if laedtKatalog {
                LiquidGlassPill(text: "Katalog wird geladen …", systemImage: "arrow.triangle.2.circlepath")
            } else if let daten {
                LiquidGlassPill(text: "\(daten.count) Dokumente", systemImage: "tray.full")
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
            .disabled(laeuft)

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
                if laeuft {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(aktuelleAufgabe ?? "lädt …")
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
            .disabled(laeuft || ausgewaehlteEintraege.isEmpty)
            .help(ausgewaehlteEintraege.isEmpty
                  ? "Erst Dokumente auswählen"
                  : "Lädt die \(ausgewaehlteEintraege.count) ausgewählten Dokumente"
                    + " mit zusammen \(ausgewaehlteDateien) Dateien")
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
                withAnimation(.easeOut(duration: 0.15)) { auswahl.removeAll() }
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
        guard !auswahl.subtracting(sichtbar).isEmpty else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            auswahl.formIntersection(sichtbar)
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
            auswahl = Set(ids)
        }
    }

    // MARK: - Kurs wählen

    private var kursKarte: some View {
        VStack(alignment: .leading, spacing: 10) {
            KartenKopf(systemImage: "magnifyingglass", tint: .indigo, titel: "Kurs in der Datenbank")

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
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

            if gewaehlterKurs != nil {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Gewählt: \(kursName)").font(.system(size: 11, weight: .semibold, design: .rounded))
                    Spacer()
                    Button("Zurücksetzen") {
                        gewaehlterKurs = nil
                        Task { await ladeKatalog() }
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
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
                                gewaehlterKurs = kurs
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
        .liquidGlassCard(cornerRadius: 14, padding: 0)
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
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

            LiquidGlassCapsuleSlider(items: Self.kategorien,
                                     selection: Binding(
                                        get: { kategorie },
                                        set: { neu in
                                            kategorie = neu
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
        .liquidGlassCard(cornerRadius: 14, padding: 0)
    }

    private var leererZustand: some View {
        VStack(spacing: 8) {
            Image(systemName: daten == nil ? "tray" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text(daten == nil
                 ? (laedtKatalog ? "Katalog wird geladen …" : "Katalog nicht erreichbar.")
                 : "Kein Dokument passt zum Filter.")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.secondary)
            if daten != nil {
                Button("Filter zurücksetzen") {
                    kategorie = .alle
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
        let gewaehlt = auswahl.contains(sub.id)
        let wurzel = model.altklausurenOrdner(fach: fach)

        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                if gewaehlt { auswahl.remove(sub.id) } else { auswahl.insert(sub.id) }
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
                withAnimation(.easeOut(duration: 0.12)) { auswahl = [sub.id] }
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
                KartenKopf(systemImage: laeuft ? "arrow.down.circle" : "checkmark.seal",
                           tint: laeuft ? .blue : (bilanz.fehler > 0 ? .orange : .green),
                           titel: laeuft ? "Wird geladen" : "Abgeschlossen")

                if laeuft {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if !laeuft, let ordner = letzterOrdner {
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
                             zahl: bilanz.geladen, label: "Geladen")
                bilanzKachel(icon: "checkmark.circle.fill", farbe: .secondary,
                             zahl: bilanz.vorhanden, label: "Bereits da")
                bilanzKachel(icon: "minus.circle.fill", farbe: .orange,
                             zahl: bilanz.uebersprungen, label: "Ohne Datei")
                bilanzKachel(icon: "xmark.circle.fill", farbe: .red,
                             zahl: bilanz.fehler, label: "Fehler")
            }

            if !verlauf.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(verlauf.reversed()) { eintrag in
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

            if let meldung {
                Text(meldung)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 14, padding: 0)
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
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(farbe.opacity(0.18), lineWidth: 0.8))
    }

    private var letzterOrdner: URL? {
        guard !verlauf.isEmpty else { return nil }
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
        laedtKatalog = true
        meldung = nil

        // Merkt sich, ob schon ein Stand gemalt wurde: danach darf der
        // frische nachkommen, ohne den Ladezustand noch einmal zu zeigen.
        var ersteAntwortMalt = false

        daten = await model.ladeAltklausuren(
            fuer: fach,
            kladabaKursId: aktiveKursId,
            onZwischenstand: { antwort in
                // Der Callback kommt aus dem Engine-Prozess, also aus dem
                // Hintergrund – die Ansicht darf nur auf dem Hauptthread
                // angefasst werden.
                Task { @MainActor in
                    if !ersteAntwortMalt {
                        ersteAntwortMalt = true
                        laedtKatalog = false
                    }
                    daten = antwort
                    // Einträge, die der frische Stand nicht mehr kennt,
                    // dürfen nicht angehakt bleiben.
                    beschränkeAuswahlAufSichtbares()
                }
            }
        )

        laedtKatalog = false
        if daten == nil {
            meldung = "Die Fachschafts-Datenbank ist gerade nicht erreichbar."
        }
    }


    private var aktiveKursId: Int? { gewaehlterKurs?.id }

    private func starteDownload() {
        guard !laeuft, !ausgewaehlteEintraege.isEmpty else { return }
        laeuft = true
        verlauf = []
        bilanz = Bilanz()
        aktuelleAufgabe = nil
        meldung = nil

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
                meldung = error.localizedDescription
            }
            laeuft = false
            aktuelleAufgabe = nil
        }
    }

    /// Die strukturierten Ereignisse des Engines in Zähler und Liste übersetzen.
    private func verarbeite(_ e: AltklausurEreignis) {
        switch e.event {
        case .neu:
            bilanz.geladen += 1
            verlauf.append(VerlaufsEintrag(status: .geladen,
                                           datei: e.datei ?? "?",
                                           zusatz: pfadKurz(e.pfad)))
        case .vorhanden:
            bilanz.vorhanden += 1
            verlauf.append(VerlaufsEintrag(status: .vorhanden,
                                           datei: e.datei ?? "?",
                                           zusatz: pfadKurz(e.pfad)))
        case .fehler:
            bilanz.fehler += 1
            verlauf.append(VerlaufsEintrag(status: .fehler,
                                           datei: e.datei ?? "Eintrag",
                                           zusatz: e.text))
        case .leer:
            bilanz.uebersprungen += 1
            verlauf.append(VerlaufsEintrag(status: .uebersprungen,
                                           datei: "\(e.semester ?? "") / \(e.typ ?? "")",
                                           zusatz: "keine Datei hinterlegt"))
        case .laedt:
            aktuelleAufgabe = e.datei
        case .auswahl:
            if let fehlend = e.fehlend, !fehlend.isEmpty {
                meldung = "\(fehlend.count) ausgewählte Dokumente sind nicht mehr in der Datenbank."
            }
        case .abbruch:
            meldung = e.grund ?? e.text
        case .start:
            if (e.gesamt ?? 0) == 0 {
                meldung = "Für die Auswahl gibt es keine Dokumente mehr."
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
        return teile.suffix(2).joined(separator: "/")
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
