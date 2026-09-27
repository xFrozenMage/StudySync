import SwiftUI

struct AltklausurenPanel: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    // MARK: Kurs-Picker State
    @State private var gewaehlterKurs: KlaDaBaKurs? = nil       // manuell gewählter Kurs
    @State private var kursPickerAktiv = false                  // Zeigt Picker an
    @State private var kursPickerSuche = ""                     // Suchtext im Picker
    @State private var kursVorschlaege: [KlaDaBaKurs] = []      // Suchergebnisse
    @State private var sucheAktiv = false                       // Suche läuft

    // MARK: Panel State
    @State private var kladabaDaten: KlaDaBaAntwort?
    @State private var istAmLaden = false
    @State private var downloadLaeuft = false
    @State private var downloadLogs: [String] = []
    @State private var zeigeSubmissions = false
    @State private var fehlerMeldung: String?
    @State private var ausgewaehlterFilter = "Alle"
    @State private var suchText = ""
    @State private var lokaleDateien: [String] = []
    @State private var ausgewaehlteProfessoren: Set<String> = []

    private let filterOptionen = ["Alle", "Altklausuren", "Gedächtnisprotokolle", "Material"]

    // MARK: - Berechnete Eigenschaften

    /// Aktuell verwendete Kurs-ID (manuell gewählt oder nil → Fuzzy-Matching)
    private var aktiverKursId: Int? { gewaehlterKurs?.id }

    /// Anzeigename des aktiven Kurses
    private var aktiverKursName: String {
        gewaehlterKurs?.name ?? kladabaDaten?.courseName ?? fach.name
    }

    /// Trennt einen ggf. kommaseparierten Dozenten-String in Einzelnamen auf.
    private func splitProfs(_ raw: String) -> [String] {
        raw.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var alleProfessoren: [(name: String, anzahl: Int)] {
        guard let subs = kladabaDaten?.submissions else { return [] }
        var map: [String: Int] = [:]
        var order: [String] = []
        for s in subs {
            for p in splitProfs(s.lecturerName) {
                if map[p] == nil { order.append(p) }
                map[p, default: 0] += 1
            }
        }
        return order.map { (name: $0, anzahl: map[$0] ?? 0) }
    }

    private var gefilterteSubmissions: [KlaDaBaSubmission] {
        guard let subs = kladabaDaten?.submissions else { return [] }
        return subs.filter { sub in
            // Eine Submission passt, wenn mindestens ein ihrer Dozenten ausgewählt ist
            if !ausgewaehlteProfessoren.isEmpty {
                let subProfs = splitProfs(sub.lecturerName)
                if !subProfs.isEmpty {
                    let hatMatch = subProfs.contains { ausgewaehlteProfessoren.contains($0) }
                    if !hatMatch { return false }
                }
            }
            if ausgewaehlterFilter == "Altklausuren" && !sub.isKlausur { return false }
            if ausgewaehlterFilter == "Gedächtnisprotokolle" && !sub.isProtokoll { return false }
            if ausgewaehlterFilter == "Material" && !sub.isMaterial { return false }
            if !suchText.isEmpty {
                let match = sub.semester.localizedCaseInsensitiveContains(suchText)
                    || sub.typeName.localizedCaseInsensitiveContains(suchText)
                    || sub.lecturerName.localizedCaseInsensitiveContains(suchText)
                if !match { return false }
            }
            return true
        }
    }

    private var anzahlAusgewaehlteSubmissions: Int {
        guard let subs = kladabaDaten?.submissions else { return 0 }
        if ausgewaehlteProfessoren.isEmpty { return 0 }
        if ausgewaehlteProfessoren.count == alleProfessoren.count { return subs.count }
        return subs.filter { sub in
            let subProfs = splitProfs(sub.lecturerName)
            return subProfs.isEmpty || subProfs.contains { ausgewaehlteProfessoren.contains($0) }
        }.count
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBereich

            if kursPickerAktiv {
                kursPickerBereich
            }

            if downloadLaeuft || !downloadLogs.isEmpty {
                logBereich
            }

            if let daten = kladabaDaten, daten.count > 0 {
                if alleProfessoren.count > 1 {
                    professorenAuswahlBereich
                }
                statistikKarten(daten: daten)

                HStack(spacing: 8) {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            zeigeSubmissions.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: zeigeSubmissions ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                            Text(zeigeSubmissions ? "Details ausblenden" : "Gefilterte Einträge anzeigen (\(gefilterteSubmissions.count))")
                        }
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)

                    Spacer()

                    if zeigeSubmissions { filterChips }
                }

                if zeigeSubmissions { submissionsListe }

            } else if istAmLaden {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Suche Altklausuren in der KlaDaBa...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else if let fehler = fehlerMeldung {
                Text(fehler)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !kursPickerAktiv {
                Text("Keine Altklausuren in der Fachschafts-Datenbank für diesen Kurs hinterlegt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .task(id: fach.id) {
            await ladeUebersicht()
        }
    }

    // MARK: - Header

    private var headerBereich: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(aktiverKursName)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .lineLimit(1)

                    Text("db.fachschaft.tf")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.12), in: Capsule())
                }

                if let daten = kladabaDaten {
                    if ausgewaehlteProfessoren.count < alleProfessoren.count && !alleProfessoren.isEmpty {
                        Text("\(anzahlAusgewaehlteSubmissions) von \(daten.count) Dokumenten ausgewählt")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(daten.count) Dokumente verfügbar (inkl. Prüfungen & Protokolle)")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                } else if istAmLaden {
                    Text("Verbindung zur KlaDaBa wird geprüft …")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                // Kurs-Picker Button
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        if kursPickerAktiv {
                            kursPickerAktiv = false
                        } else {
                            kursPickerSuche = ""
                            kursVorschlaege = []
                            kursPickerAktiv = true
                            Task { await suchKurse(query: "") }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: kursPickerAktiv ? "xmark.circle.fill" : "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text(gewaehlterKurs != nil ? "Kurs ändern" : "Kurs wählen")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(kursPickerAktiv ? Color.orange.opacity(0.15) : Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(kursPickerAktiv ? .orange : .secondary)
                }
                .buttonStyle(.plain)
                .help("Kurs in der KlaDaBa-Datenbank manuell auswählen")

                if !lokaleDateien.isEmpty {
                    Button {
                        model.oeffneImFinder(ordner: model.altklausurenOrdner(fach: fach))
                    } label: {
                        Label("Im Finder", systemImage: "folder")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    starteDownload()
                } label: {
                    if downloadLaeuft {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Wird synchronisiert …")
                        }
                    } else {
                        downloadButtonLabel
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(downloadLaeuft || anzahlAusgewaehlteSubmissions == 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.primary.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        )
    }

    @ViewBuilder
    private var downloadButtonLabel: some View {
        let n = anzahlAusgewaehlteSubmissions
        if alleProfessoren.count > 1 && ausgewaehlteProfessoren.count < alleProfessoren.count {
            Label("Ausgewählte laden (\(n))", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
        } else {
            Label(lokaleDateien.isEmpty ? "Alle Altklausuren laden (\(n))" : "Aktualisieren (\(n))", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
        }
    }

    // MARK: - Kurs Picker

    private var kursPickerBereich: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Suchfeld
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                TextField("Kurs suchen (z. B. \"Mathematik II\", \"AlgoDat\" …)", text: $kursPickerSuche)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .rounded))
                    .onChange(of: kursPickerSuche) { _, q in
                        Task { await suchKurse(query: q) }
                    }

                if sucheAktiv {
                    ProgressView().controlSize(.mini)
                }

                if !kursPickerSuche.isEmpty {
                    Button {
                        kursPickerSuche = ""
                        Task { await suchKurse(query: "") }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.indigo.opacity(0.25), lineWidth: 0.8))

            // Aktuell gewählter Kurs
            if let k = gewaehlterKurs {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 11))
                    Text("Gewählt: ")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(k.name)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                    Text("(ID \(k.id))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Auswahl aufheben") {
                        withAnimation { gewaehlterKurs = nil }
                        Task { await ladeUebersicht() }
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.green.opacity(0.2), lineWidth: 0.5))
            }

            // Vorschläge-Liste
            if !kursVorschlaege.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(kursVorschlaege) { kurs in
                            Button {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                    gewaehlterKurs = kurs
                                    kursPickerAktiv = false
                                }
                                Task { await ladeUebersicht(kursId: kurs.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "graduationcap")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.indigo.opacity(0.7))
                                        .frame(width: 16)

                                    Text(kurs.name)
                                        .font(.system(size: 12, design: .rounded))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Spacer()

                                    Text("ID \(kurs.id)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .background(
                                    gewaehlterKurs?.id == kurs.id
                                        ? Color.indigo.opacity(0.12)
                                        : Color.primary.opacity(0.0),
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                            }
                            .buttonStyle(.plain)

                            if kurs.id != kursVorschlaege.last?.id {
                                Divider().padding(.leading, 34)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 220)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            } else if !sucheAktiv && !kursPickerSuche.isEmpty {
                Text("Keine Kurse für \"\(kursPickerSuche)\" gefunden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.vertical, 4)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Professoren Auswahl

    private var professorenAuswahlBereich: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dozenten filtern:")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if ausgewaehlteProfessoren.count == alleProfessoren.count {
                        ausgewaehlteProfessoren.removeAll()
                    } else {
                        ausgewaehlteProfessoren = Set(alleProfessoren.map { $0.name })
                    }
                } label: {
                    Text(ausgewaehlteProfessoren.count == alleProfessoren.count ? "Keine" : "Alle auswählen")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(alleProfessoren, id: \.name) { prof in
                        let gewaehlt = ausgewaehlteProfessoren.contains(prof.name)
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                if gewaehlt {
                                    ausgewaehlteProfessoren.remove(prof.name)
                                } else {
                                    ausgewaehlteProfessoren.insert(prof.name)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: gewaehlt ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(gewaehlt ? Color.indigo : Color.secondary.opacity(0.6))
                                Text(prof.name)
                                    .font(.system(size: 11, weight: gewaehlt ? .semibold : .regular, design: .rounded))
                                    .foregroundStyle(gewaehlt ? Color.primary : Color.secondary)
                                Text("(\(prof.anzahl))")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(gewaehlt ? Color.indigo.opacity(0.12) : Color.primary.opacity(0.04), in: Capsule())
                            .overlay(Capsule().stroke(gewaehlt ? Color.indigo.opacity(0.3) : Color.primary.opacity(0.08), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Statistik Kacheln

    private func statistikKarten(daten: KlaDaBaAntwort) -> some View {
        let relevante = daten.submissions.filter { sub in
            if ausgewaehlteProfessoren.isEmpty { return true }
            let subProfs = splitProfs(sub.lecturerName)
            return subProfs.isEmpty || subProfs.contains { ausgewaehlteProfessoren.contains($0) }
        }
        let klausuren = relevante.filter { $0.isKlausur }.count
        let protokolle = relevante.filter { $0.isProtokoll }.count
        let material = relevante.filter { $0.isMaterial }.count

        return HStack(spacing: 8) {
            statistikBadge(titel: "Klausuren", anzahl: klausuren, icon: "graduationcap.fill", farbe: .indigo)
            statistikBadge(titel: "Gedächtnisprotokolle", anzahl: protokolle, icon: "person.text.rectangle.fill", farbe: .orange)
            statistikBadge(titel: "Zusammenfassungen", anzahl: material, icon: "books.vertical.fill", farbe: .teal)
        }
    }

    private func statistikBadge(titel: String, anzahl: Int, icon: String, farbe: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(farbe)
            Text("\(anzahl)")
                .font(.system(size: 12, weight: .bold, design: .rounded))
            Text(titel)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 0.5))
    }

    // MARK: - Filter Chips

    private var filterChips: some View {
        HStack(spacing: 2) {
            ForEach(filterOptionen, id: \.self) { opt in
                let aktiv = ausgewaehlterFilter == opt
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        ausgewaehlterFilter = opt
                    }
                } label: {
                    Text(opt)
                        .font(.system(size: 11, weight: aktiv ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(aktiv ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background {
                            if aktiv {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(.regularMaterial)
                                    .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    )
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.primary.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        )
    }

    // MARK: - Submissions Liste

    private var submissionsListe: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(gefilterteSubmissions) { sub in
                HStack(spacing: 10) {
                    Image(systemName: sub.isKlausur ? "graduationcap" : (sub.isProtokoll ? "person.text.rectangle" : "doc.text"))
                        .font(.system(size: 12))
                        .foregroundStyle(sub.isKlausur ? .indigo : (sub.isProtokoll ? .orange : .teal))
                        .frame(width: 16)
                    Text(sub.semesterFolder)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(width: 95, alignment: .leading)
                    Text(sub.typeName)
                        .font(.system(size: 11, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                    if !sub.lecturerName.isEmpty {
                        Text(sub.lecturerName)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(sub.category)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.04), lineWidth: 0.5))
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Log Bereich

    private var logBereich: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(downloadLogs.suffix(6).enumerated()), id: \.offset) { _, log in
                        Text(log)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(log.contains("[✓]") ? .green : (log.contains("[!]") ? .orange : .secondary))
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(maxHeight: 100)
            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    // MARK: - Aktionen

    private func suchKurse(query: String) async {
        sucheAktiv = true
        let treffer = await model.suchKlaDaBaKurse(query: query)
        await MainActor.run {
            // Maximal 80 Vorschläge (bei leerem Query alle ~479 Kurse alphabetisch)
            kursVorschlaege = Array(treffer.prefix(80))
            sucheAktiv = false
        }
    }

    private func ladeUebersicht(kursId: Int? = nil) async {
        istAmLaden = true
        fehlerMeldung = nil
        scanneLokaleDateien()
        let ergebnis = await model.ladeAltklausuren(fuer: fach, kladabaKursId: kursId ?? aktiverKursId)
        await MainActor.run {
            self.kladabaDaten = ergebnis
            self.istAmLaden = false
            if ergebnis == nil || ergebnis?.count == 0 {
                self.fehlerMeldung = nil  // Keine Extra-Meldung – leerer Zustand reicht
            }
            self.ausgewaehlteProfessoren = Set(self.alleProfessoren.map { $0.name })
        }
    }

    private func scanneLokaleDateien() {
        let ordner = model.altklausurenOrdner(fach: fach)
        let fm = FileManager.default
        var gefundene: [String] = []
        if let enumerator = fm.enumerator(at: ordner, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    gefundene.append(url.lastPathComponent)
                }
            }
        }
        self.lokaleDateien = gefundene
    }

    private func starteDownload() {
        guard !downloadLaeuft else { return }
        downloadLaeuft = true
        downloadLogs.removeAll()

        let gewaehlte = ausgewaehlteProfessoren
        let profsListe: [String]? = (gewaehlte.count == alleProfessoren.count) ? nil : Array(gewaehlte)
        let kursIdFuerDownload = aktiverKursId

        if let profs = profsListe {
            downloadLogs.append("[*] Starte Download für ausgewählte Dozenten: \(profs.joined(separator: ", ")) …")
        } else {
            downloadLogs.append("[*] Starte Download aller Altklausuren & Materialien …")
        }

        Task {
            do {
                try await model.downloadAltklausuren(fuer: fach, kursId: kursIdFuerDownload, profs: profsListe) { zeile in
                    downloadLogs.append(zeile)
                }
                scanneLokaleDateien()
                downloadLogs.append("[ok] Download erfolgreich abgeschlossen.")
            } catch {
                downloadLogs.append("[!] Fehler: \(error.localizedDescription)")
            }
            downloadLaeuft = false
        }
    }
}
