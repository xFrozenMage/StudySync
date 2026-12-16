import AppKit
import SwiftUI

/// Plugin „Dateien“: alle Folien, Übungen und sonstigen Dateien aller Fächer
/// an einer Stelle.
///
/// Aufbau wie im Hauptfenster: links die Fächerwahl, daneben die drei
/// Kategoriespalten mit denselben Paket-Karten (Vorschau, Hauptdatei und
/// ausklappbaren Beilagen). Bewusst ohne Wochenraster und ohne
/// Folienvarianten – in der Insel geht es nur um „schnell an die Datei“.
struct DateienInselView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var index: DateienIndexStore
    @ObservedObject var einlagerung: DropFlowModel

    @State private var fachFilter: Int?
    @State private var suche = ""
    /// Hält die Suche vom automatischen Fokus fern: Ohne diese Bindung macht
    /// macOS das erste Textfeld beim Öffnen der Insel zum First Responder –
    /// dann landen die Ziffern 1–9 in der Suche statt im Plugin-Wechsel.
    @FocusState private var sucheFokussiert: Bool
    @State private var offeneBeilagen: Set<DynamicIslandPaket.ID> = []
    /// Zeigt die gestrichelte Fläche, solange eine Datei über dem Plugin schwebt.
    @State private var dropAktiv = false
    /// Fachzeile unter dem schwebenden Drag – wird hervorgehoben.
    @State private var dropZielFach: Int?

    private var suchWoerter: [Substring] {
        suche.lowercased().split(whereSeparator: \.isWhitespace)
    }

    private var gefiltert: [DynamicIslandPaket] {
        let woerter = suchWoerter
        let basis = index.pakete.filter { fachFilter == nil || $0.fachId == fachFilter }
        let treffer = basis.filter { $0.passt(woerter) }
        guard fachFilter == nil else { return treffer }
        // Bei „Alle Fächer“ liegt keine Paket-Reihenfolge eines Faches vor –
        // dort sortiert das Neueste zuerst.
        return treffer.sorted { links, rechts in
            let a = links.paket.hauptdatei.datum
            let b = rechts.paket.hauptdatei.datum
            if a != b { return a > b }
            return links.paket.hauptdatei.name.localizedStandardCompare(rechts.paket.hauptdatei.name)
                == .orderedAscending
        }
    }

    private var dateienAnzahl: Int {
        gefiltert.reduce(0) { $0 + $1.dateienAnzahl }
    }

    var body: some View {
        VStack(spacing: 10) {
            kopfzeile

            HStack(alignment: .top, spacing: 10) {
                fachSpalte
                    .frame(width: 172)
                ForEach(TimelineKategorie.allCases, id: \.self) { kategorie in
                    kategorieSpalte(kategorie)
                }
            }
            // Klick in die Liste beendet die Sucheingabe: Danach gehören die
            // Ziffern wieder dem Plugin-Wechsel.
            .simultaneousGesture(TapGesture().onEnded { sucheFokussiert = false })
        }
        // Eine gezogene Datei landet entweder direkt auf einer Fachzeile
        // (dort ist das Fach sofort klar) oder irgendwo im Plugin – dann
        // fragt die Karte zuerst nach dem Fach und danach nach der Kategorie.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            dateiAnnehmen(urls)
        } isTargeted: { aktiv in
            dropAktiv = aktiv
        }
        .overlay {
            if einlagerung.zeigtFlow {
                InselEinlagerungView(
                    einlagerung: einlagerung,
                    faecher: model.aktiveFaecher,
                    aktivesFach: fachFilter
                )
            }
        }
        .overlay {
            if dropAktiv && !einlagerung.zeigtFlow {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(D.akzent.opacity(0.75),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .overlay(alignment: .bottom) {
                        Text("Datei ablegen")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(D.akzent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.75)))
                            .padding(.bottom, 10)
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: einlagerung.zeigtFlow)
        .onAppear {
            // Nicht automatisch in die Suche springen – die Ziffern sollen
            // dem Plugin-Wechsel gehören, bis der Nutzer das Feld anklickt.
            sucheFokussiert = false
            // Nach dem Einsortieren springt die Ansicht auf das Fach und liest
            // den Ordner neu ein, damit die Datei sofort an ihrem Platz steht.
            einlagerung.beiErfolg = { fach, _ in
                fachFilter = fach.id
                suche = ""
                Task {
                    await index.aktualisiereNachAblage(faecher: model.aktiveFaecher,
                                                       engine: model.engine)
                }
            }
        }
        .task {
            await index.aktualisiere(faecher: model.aktiveFaecher, engine: model.engine)
        }
        .onChange(of: model.faecher) { _, neue in
            Task {
                await index.aktualisiere(faecher: neue.filter { !$0.archiviert }, engine: model.engine)
            }
        }
        .onReceive(index.$pakete) { neue in
            offeneBeilagen.formIntersection(Set(neue.map(\.id)))
        }
    }

    // MARK: - Kopfzeile

    private var kopfzeile: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.4))
                TextField("Dateien durchsuchen", text: $suche)
                    .textFieldStyle(.plain)
                    .focused($sucheFokussiert)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(Color.white)
                if !suche.isEmpty {
                    Button {
                        suche = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 240, height: 30)
            .background(Capsule().fill(Color.white.opacity(0.07)))

            Text("\(dateienAnzahl) Dateien")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.38))

            Spacer(minLength: 6)

            if index.laedt {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
            }

            Button {
                Task {
                    await index.aktualisiere(faecher: model.aktiveFaecher, engine: model.engine, erzwingen: true)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(index.laedt ? 0.25 : 0.7))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(index.laedt)
            .help("Dateien neu einlesen")
        }
    }

    // MARK: - Fächer

    private var fachSpalte: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Fächer")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.38))
                .padding(.leading, 3)

            ScrollView {
                VStack(spacing: 3) {
                    fachZeile(fach: nil, name: "Alle Fächer",
                              anzahl: index.pakete.reduce(0) { $0 + $1.dateienAnzahl })
                    ForEach(model.aktiveFaecher) { fach in
                        fachZeile(
                            fach: fach,
                            name: fach.name,
                            anzahl: index.pakete.filter { $0.fachId == fach.id }
                                .reduce(0) { $0 + $1.dateienAnzahl }
                        )
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    /// Eine Zeile der Fächerspalte. Einzelne Fächer sind zugleich Drop-Ziele:
    /// Wer die Datei direkt auf „Analysis“ zieht, spart den ersten Schritt.
    @ViewBuilder
    private func fachZeile(fach: Fach?, name: String, anzahl: Int) -> some View {
        let aktiv = fachFilter == fach?.id
        let ziel = fach != nil && dropZielFach == fach?.id
        let zeile = Button {
            fachFilter = fach?.id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: fach == nil ? "square.stack.3d.up" : "book.closed")
                    .font(.system(size: 9.5, weight: .medium))
                    .frame(width: 13)
                Text(name)
                    .font(.system(size: 10.5, weight: aktiv ? .semibold : .regular, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 3)
                Text("\(anzahl)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(aktiv ? 0.55 : 0.3))
                    .monospacedDigit()
            }
            .foregroundStyle(ziel ? D.akzent : (aktiv ? Color.white : Color.white.opacity(0.58)))
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(ziel ? D.akzent.opacity(0.20)
                          : (aktiv ? Color.white.opacity(0.10) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(ziel ? D.akzent.opacity(0.65) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(ziel ? "Datei in \(name) einsortieren" : name)

        if let fach {
            zeile
                .dropDestination(for: URL.self) { urls, _ in
                    dateiAnnehmen(urls, fach: fach)
                } isTargeted: { aktiv in
                    if aktiv {
                        dropZielFach = fach.id
                    } else if dropZielFach == fach.id {
                        dropZielFach = nil
                    }
                }
        } else {
            zeile
        }
    }

    /// Nimmt einen Drop an. Ohne Fach öffnet sich die Fachauswahl, mit Fach
    /// geht es direkt zur Kategorie. Mehrere Dateien lehnt die Karte ab,
    /// statt eine davon stillschweigend auszuwählen.
    @discardableResult
    private func dateiAnnehmen(_ urls: [URL], fach: Fach? = nil) -> Bool {
        // Solange die Karte offen ist, gehört der nächste Drop ihr – ein
        // zweiter Vorgang würde den laufenden nur überschreiben.
        guard !einlagerung.zeigtFlow else { return false }
        guard urls.count == 1, let url = urls.first else {
            einlagerung.melde("Bitte genau eine Datei ablegen.")
            return true
        }
        if let fach {
            einlagerung.starte(fach: fach, datei: url)
        } else {
            einlagerung.starteMitDatei(url)
        }
        return true
    }

    // MARK: - Kategoriespalten

    private func kategorieSpalte(_ kategorie: TimelineKategorie) -> some View {
        let eintraege = gefiltert.filter { $0.paket.kategorie == kategorie }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(kategorie.farbe.opacity(0.9))
                    .frame(width: 3, height: 11)
                Text(kategorie.titel)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                Text("·  \(zaehler(kategorie, eintraege))")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.38))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2)

            ScrollView {
                LazyVStack(spacing: 10) {
                    if eintraege.isEmpty {
                        leerHinweis(kategorie)
                    } else {
                        ForEach(eintraege) { eintrag in
                            InselPaketKarte(
                                eintrag: eintrag,
                                fachZeigen: fachFilter == nil,
                                offen: Binding(
                                    get: { offeneBeilagen.contains(eintrag.id) },
                                    set: { offen in
                                        if offen {
                                            offeneBeilagen.insert(eintrag.id)
                                        } else {
                                            offeneBeilagen.remove(eintrag.id)
                                        }
                                    }
                                )
                            )
                        }
                    }
                }
                .padding(.bottom, 2)
            }
            .scrollIndicators(.hidden)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func zaehler(_ kategorie: TimelineKategorie, _ eintraege: [DynamicIslandPaket]) -> String {
        if kategorie == .uebung {
            let blaetter = eintraege.reduce(0) { $0 + $1.paket.blattAnzahl }
            if blaetter > 0 { return blaetter == 1 ? "1 Blatt" : "\(blaetter) Blätter" }
        }
        if !eintraege.isEmpty, eintraege.allSatisfy({ $0.paket.kalenderwoche == nil }) {
            return eintraege.count == 1 ? "1 Kapitel" : "\(eintraege.count) Kapitel"
        }
        return eintraege.count == 1 ? "1 Paket" : "\(eintraege.count) Pakete"
    }

    private func leerHinweis(_ kategorie: TimelineKategorie) -> some View {
        VStack(spacing: 5) {
            if index.laedt {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
            } else {
                Image(systemName: "tray")
                    .font(.system(size: 16, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.18))
            }
            Text(index.laedt ? "Wird geladen …" : leerText(kategorie))
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.015))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
        )
    }

    private func leerText(_ kategorie: TimelineKategorie) -> String {
        if !suche.isEmpty { return "Keine Treffer" }
        switch kategorie {
        case .uebung: return "Noch keine Übungen"
        case .folie: return "Noch keine Folien"
        case .sonstiges: return "Noch keine weiteren Dateien"
        }
    }
}

// MARK: - Paket-Karte

/// Kompakte Fassung der Paket-Karte aus dem Hauptfenster: Kopfzeile,
/// Vorschau, Dateiname und darunter die Beilagen-Leiste.
private struct InselPaketKarte: View {
    let eintrag: DynamicIslandPaket
    let fachZeigen: Bool
    @Binding var offen: Bool

    @State private var hover = false

    private static let form = RoundedRectangle(cornerRadius: 14, style: .continuous)

    private var paket: TimelinePaket { eintrag.paket }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(paket.titel)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .tracking(0.5)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    if paket.blatt != nil, let woche = paket.kalenderwoche {
                        Text("KW \(woche)")
                            .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                }
                .frame(height: 12)

                if offen, !paket.beilagen.isEmpty {
                    beilagenListe
                        .frame(height: 70)
                        .clipped()
                } else {
                    Button {
                        NSWorkspace.shared.open(paket.hauptdatei.url)
                    } label: {
                        InselPaketVorschau(paket: paket)
                            .frame(height: 70)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("„\(paket.hauptdatei.name)“ öffnen")
                    .onDrag { NSItemProvider(object: paket.hauptdatei.url as NSURL) }
                }

                Button {
                    NSWorkspace.shared.open(paket.hauptdatei.url)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(paket.hauptdatei.name)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(paket.hauptdatei.name)
                        Text(fachZeigen ? "\(datum) · \(eintrag.fachName)" : datum)
                            .font(.system(size: 9, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.36))
                            .lineLimit(1)
                            .help(eintrag.fachName)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)

            beilagenLeiste
        }
        .background(
            Self.form.fill(LinearGradient(
                colors: [Color.white.opacity(hover ? 0.088 : 0.072),
                         Color.white.opacity(hover ? 0.052 : 0.042)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
        )
        .overlay(alignment: .topLeading) {
            Capsule()
                .fill(paket.kategorie.farbe.opacity(0.92))
                .frame(width: 3, height: 18)
                .padding(.top, 9)
                .allowsHitTesting(false)
        }
        .clipShape(Self.form)
        .overlay(
            Self.form.strokeBorder(Color.white.opacity(hover ? 0.20 : 0.10), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(hover ? 0.30 : 0.16), radius: hover ? 8 : 4, y: hover ? 4 : 2)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .contextMenu {
            Button("Öffnen") { NSWorkspace.shared.open(paket.hauptdatei.url) }
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([paket.hauptdatei.url])
            }
            Button("Pfad kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(paket.hauptdatei.url.path, forType: .string)
            }
            ShareLink(item: paket.hauptdatei.url)
        }
    }

    // MARK: Beilagen

    @ViewBuilder
    private var beilagenLeiste: some View {
        if paket.beilagen.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "paperclip")
                Text("Keine Beilagen")
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(Color.white.opacity(0.28))
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Color.white.opacity(0.028))
            .overlay(alignment: .top) { trennlinie }
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { offen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "paperclip")
                    Text(paket.beilagen.count == 1 ? "1 Beilage" : "\(paket.beilagen.count) Beilagen")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(offen ? 180 : 0))
                }
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(offen ? 0.88 : 0.6))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.white.opacity(offen ? 0.075 : 0.04))
            .overlay(alignment: .top) { trennlinie }
            .help(offen ? "Beilagen ausblenden" : "Beilagen anzeigen")
        }
    }

    private var trennlinie: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .allowsHitTesting(false)
    }

    private var beilagenListe: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(paket.beilagen) { beilage in
                    InselBeilageZeile(beilage: beilage)
                }
            }
            .padding(.vertical, 3)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, 4)
        .background(Color.white.opacity(0.028))
    }

    private var datum: String {
        Self.relativ.localizedString(for: paket.hauptdatei.datum, relativeTo: Date())
    }

    private static let relativ: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.unitsStyle = .short
        return formatter
    }()
}

// MARK: - Vorschau

/// Lädt das PDF-Vorschaubild erst beim Erscheinen und abseits des
/// Hauptthreads. So bleibt das Öffnen der Insel auch bei vielen Paketen flott.
private struct InselPaketVorschau: View {
    let paket: TimelinePaket

    @State private var bild: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.22))
            if let bild {
                Image(nsImage: bild)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                    .padding(5)
            } else {
                Image(systemName: paket.hauptdatei.dateiSymbol)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.32))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: paket.hauptdatei.url) {
            let url = paket.hauptdatei.url
            let geladen = await Task.detached(priority: .utility) {
                TimelineVorschauen.bild(url, maximaleKante: 320)
            }.value
            if !Task.isCancelled { bild = geladen }
        }
    }
}

// MARK: - Beilagenzeile

private struct InselBeilageZeile: View {
    let beilage: TimelineBeilage

    @State private var hover = false

    private var datei: TimelineDatei { beilage.datei }

    var body: some View {
        Button {
            NSWorkspace.shared.open(datei.url)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: datei.dateiSymbol)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .frame(width: 13)
                Text(datei.name)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(beilage.groesse)
                    .font(.system(size: 8.5, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.3))
                    .fixedSize()
            }
            .padding(.horizontal, 5)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(hover ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(datei.name) öffnen")
        .contextMenu {
            Button("Öffnen") { NSWorkspace.shared.open(datei.url) }
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
            Button("Pfad kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(datei.url.path, forType: .string)
            }
            ShareLink(item: datei.url)
        }
    }
}
