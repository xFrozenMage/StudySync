import SwiftUI

private enum TimelineFilter: String, CaseIterable {
    case alle = "Alle"
    case uebungen = "Übungen"
    case folien = "Folien"
    case sonstiges = "Sonstiges"
    case updates = "Updates"

    func zeigt(_ kategorie: TimelineKategorie) -> Bool {
        switch self {
        case .alle, .updates: return true
        case .uebungen: return kategorie == .uebung
        case .folien: return kategorie == .folie
        case .sonstiges: return kategorie == .sonstiges
        }
    }
}

struct TimelinePanel: View {
    let pakete: [TimelinePaket]
    var laedt = false
    var sucheText = ""
    var termine: [DashboardTermin] = []
    var abgaben: [IliasAssignmentEntry] = []
    var folienNachKapitel: Binding<Bool>?

    @StateObject private var aktionen = TimelineDateiAktionen()
    @State private var filter = TimelineFilter.alle
    @State private var folienAuswahl = TimelineFolienAuswahl.alle
    @State private var inhaltsIndex: [URL: String] = [:]

    private var dateien: [TimelineDatei] {
        pakete.flatMap { [$0.hauptdatei] + $0.beilagen.map(\.datei) }
    }

    private var suchWoerter: [Substring] {
        sucheText.lowercased().split(whereSeparator: \.isWhitespace)
    }

    private var treffer: Set<URL>? {
        let woerter = suchWoerter
        guard !woerter.isEmpty else { return nil }
        return Set(dateien.compactMap { datei in
            let name = datei.name.lowercased()
            let inhalt = inhaltsIndex[datei.id] ?? ""
            return woerter.allSatisfy { name.contains($0) || inhalt.contains($0) } ? datei.id : nil
        })
    }

    var body: some View {
        VStack(spacing: 12) {
            LiquidGlassCapsuleSlider(items: TimelineFilter.allCases, selection: $filter, title: \.rawValue)
                .accessibilityLabel("Dateien filtern")
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, alignment: .trailing)

            GeometryReader { geometrie in
                let rand: CGFloat = 7
                let abstand: CGFloat = 16
                let spaltenbreite = min(280, max(206, (geometrie.size.width - 2 * (rand + abstand)) / 3))
                let fristen = TimelineAbgabe.zuordnen(pakete: pakete, termine: termine, abgaben: abgaben)
                let treffer = treffer
                let zeigtFolienwahl = filter.zeigt(.folie) && pakete.contains(where: \.hatAnnotierteFolien)
                ScrollView(.horizontal) {
                    TimelineView(.everyMinute) { kontext in
                        HStack(alignment: .top, spacing: abstand) {
                            ForEach(TimelineKategorie.allCases, id: \.self) { kategorie in
                                let auswahl = zeigtFolienwahl && kategorie == .folie ? folienAuswahl : .alle
                                TimelineSpalte(
                                    kategorie: kategorie,
                                    pakete: sichtbarePakete(kategorie, auswahl: auswahl),
                                    abgaben: fristen,
                                    jetzt: kontext.date,
                                    treffer: treffer,
                                    leerText: leerText(kategorie, auswahl: auswahl),
                                    laedt: laedt,
                                    folienNachKapitel: kategorie == .folie ? folienNachKapitel : nil,
                                    platzFuerFolienwahl: zeigtFolienwahl,
                                    folienAuswahl: zeigtFolienwahl && kategorie == .folie ? $folienAuswahl : nil
                                )
                                .frame(width: spaltenbreite)
                            }
                        }
                        .padding(.horizontal, rand)
                        .frame(height: geometrie.size.height, alignment: .top)
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .environmentObject(aktionen)
        .task(id: suchDateien) {
            await ladeInhaltsIndex(suchDateien)
        }
        .sheet(item: $aktionen.diffDatei) { datei in
            TimelineDiffView(datei: datei)
        }
        .alert(item: $aktionen.kopierMeldung) { meldung in
            Alert(title: Text(meldung.titel), message: Text(meldung.text), dismissButton: .default(Text("OK")))
        }
    }

    private func sichtbarePakete(_ kategorie: TimelineKategorie, auswahl: TimelineFolienAuswahl) -> [TimelinePaket] {
        guard filter.zeigt(kategorie) else { return [] }
        return pakete.compactMap { paket in
            guard paket.kategorie == kategorie, let passend = paket.mitFolienauswahl(auswahl),
                  filter != .updates || passend.hatUpdate else { return nil }
            return passend
        }
    }

    private func leerText(_ kategorie: TimelineKategorie, auswahl: TimelineFolienAuswahl) -> String {
        guard filter.zeigt(kategorie) else { return "Ausgeblendet" }
        if filter == .updates { return "Keine Updates" }
        if auswahl == .unannotiert { return "Keine unannotierten Folien" }
        if auswahl == .annotiert { return "Keine annotierten Folien" }
        switch kategorie {
        case .uebung: return "Noch keine Übungen"
        case .folie: return "Noch keine Folien"
        case .sonstiges: return "Noch keine weiteren Dateien"
        }
    }

    private struct SuchDatei: Hashable {
        let url: URL
        let version: Int
    }

    private var suchDateien: [SuchDatei] {
        guard !suchWoerter.isEmpty else { return [] }
        return dateien.filter { $0.url.pathExtension.lowercased() == "pdf" }
            .map { SuchDatei(url: $0.url, version: $0.version) }
    }

    private func ladeInhaltsIndex(_ dateien: [SuchDatei]) async {
        if dateien.isEmpty {
            inhaltsIndex = [:]
            return
        }
        let worker = Task.detached(priority: .utility) {
            var index: [URL: String] = [:]
            for datei in dateien {
                if Task.isCancelled { break }
                index[datei.url] = SuchService.geteilt.pdfText(datei.url)?.lowercased()
            }
            return index
        }
        let index = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled { inhaltsIndex = index }
    }
}

private struct TimelineSpalte: View {
    let kategorie: TimelineKategorie
    let pakete: [TimelinePaket]
    let abgaben: [TimelinePaket.ID: TimelineAbgabe]
    let jetzt: Date
    let treffer: Set<URL>?
    let leerText: String
    let laedt: Bool
    let folienNachKapitel: Binding<Bool>?
    let platzFuerFolienwahl: Bool
    let folienAuswahl: Binding<TimelineFolienAuswahl>?

    private var zaehler: String {
        if kategorie == .uebung {
            let blaetter = pakete.reduce(0) { $0 + $1.blattAnzahl }
            if blaetter > 0 || pakete.isEmpty { return blaetter == 1 ? "1 Blatt" : "\(blaetter) Blätter" }
        }
        if !pakete.isEmpty, pakete.allSatisfy({ $0.kalenderwoche == nil }) {
            return "\(pakete.count) Kapitel"
        }
        return pakete.count == 1 ? "1 Paket" : "\(pakete.count) Pakete"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(kategorie.titel)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(D.text)
                Text("·  \(zaehler)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(D.text2)
            }
            .frame(height: 25)
            .padding(.leading, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if platzFuerFolienwahl {
                Group {
                    if let folienAuswahl {
                        LiquidGlassCapsuleSlider(
                            items: TimelineFolienAuswahl.allCases, selection: folienAuswahl,
                            title: \.rawValue, segmentInnenrand: 6
                        )
                        .accessibilityLabel("Folien nach Anmerkungen filtern")
                    } else {
                        Color.clear.accessibilityHidden(true)
                    }
                }
                .frame(height: 28)
            }

            ScrollView(.vertical) {
                LazyVStack(spacing: 14) {
                    if pakete.isEmpty {
                        platzhalter
                    } else {
                        ForEach(pakete) { paket in
                            TimelinePaketKarte(
                                paket: paket, abgabe: abgaben[paket.id], jetzt: jetzt,
                                treffer: treffer, folienNachKapitel: folienNachKapitel
                            )
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 5)
                .padding(.bottom, 16)
            }
            .padding(.horizontal, -6)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: .infinity)
        }
    }

    private var platzhalter: some View {
        VStack(spacing: 9) {
            if laedt {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "tray")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(D.text2.opacity(0.65))
                    .accessibilityHidden(true)
            }
            Text(laedt ? "Dateien werden geladen …" : leerText)
                .font(.system(size: 12))
                .foregroundStyle(D.text2)
        }
        .frame(maxWidth: .infinity)
        .frame(height: TimelinePaketKarte.grundhoehe)
        .background(Color.white.opacity(0.018), in: TimelinePaketKarte.form)
        .overlay(TimelinePaketKarte.form.strokeBorder(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
    }
}

private enum TimelineBewegung {
    static let feder = Animation.spring(duration: 0.30, bounce: 0.16)

    static func zeile(_ index: Int, reduziert: Bool) -> AnyTransition {
        let eintritt: AnyTransition = reduziert ? .opacity : .offset(y: -6).combined(with: .opacity)
        let animation = reduziert ? Animation.easeOut(duration: 0.15) : feder
        return .asymmetric(
            insertion: eintritt.animation(animation.delay(Double(index) * 0.02)),
            removal: .opacity.animation(animation)
        )
    }
}

private struct TimelinePaketKarte: View {
    static let form = RoundedRectangle(cornerRadius: 16, style: .continuous)
    static let grundhoehe: CGFloat = 292

    let paket: TimelinePaket
    let abgabe: TimelineAbgabe?
    let jetzt: Date
    let treffer: Set<URL>?
    let folienNachKapitel: Binding<Bool>?

    private var dauerhaftOffen: Bool { paket.kategorie == .sonstiges }

    @Environment(\.accessibilityReduceMotion) private var reduziert
    @EnvironmentObject private var aktionen: TimelineDateiAktionen
    @State private var offen = false
    @State private var hover = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(paket.titel)
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.7)
                        .textCase(.uppercase)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(D.text)
                    Spacer(minLength: 3)
                    if paket.blatt != nil, let woche = paket.kalenderwoche {
                        Text("KW \(woche)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(D.text2)
                    }
                    TimelineBadge(datei: paket.hauptdatei)
                }
                .frame(height: 18)

                Button {
                    aktionen.oeffne(paket.hauptdatei)
                } label: {
                    TimelineVorschaubild(paket: paket, zoom: !reduziert && hover)
                        .frame(height: 151)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("„\(paket.hauptdatei.name)“ öffnen")
                .accessibilityLabel("\(paket.hauptdatei.name) öffnen")
                .onDrag { NSItemProvider(object: paket.hauptdatei.url as NSURL) }

                VStack(alignment: .leading, spacing: 4) {
                    Text(paket.hauptdatei.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(D.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(paket.hauptdatei.name)
                    TimelineMetadaten(paket: paket, abgabe: abgabe, jetzt: jetzt)
                        .frame(height: 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(height: Self.grundhoehe - 40)
            .contentShape(Rectangle())
            .timelineDateimenue(paket.hauptdatei, aktionen: aktionen, folienNachKapitel: folienNachKapitel)

            TimelineBeilagenLeiste(
                anzahl: paket.beilagen.count, kapitel: paket.kalenderwoche == nil,
                dauerhaftOffen: dauerhaftOffen, offen: $offen
            )
            if !paket.beilagen.isEmpty {
                TimelineBeilagenListe(paket: paket, treffer: treffer, offen: dauerhaftOffen || offen)
            }
        }
        .background {
            Self.form.fill(LinearGradient(
                colors: [Color.white.opacity(0.082), Color.white.opacity(0.047)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
        }
        .overlay(alignment: .topLeading) {
            Capsule()
                .fill(paket.kategorie.farbe.opacity(0.92))
                .frame(width: 3, height: 22)
                .padding(.top, 12)
                .allowsHitTesting(false)
        }
        .clipShape(Self.form)
        .overlay(Self.form.strokeBorder(Color.white.opacity(hover ? 0.21 : 0.12), lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(hover ? 0.34 : 0.18), radius: hover ? 10 : 5, y: hover ? 5 : 3)
        .offset(y: hover && !reduziert ? -1 : 0)
        .animation(reduziert ? .easeOut(duration: 0.15) : TimelineBewegung.feder, value: hover)
        .onHover { hover = $0 }
        .opacity(paket.hatTreffer(treffer) ? 1 : 0.52)
    }
}

private struct TimelineVorschaubild: View {
    let paket: TimelinePaket
    let zoom: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9)
                .fill(.black.opacity(0.25))
            if let bild = paket.vorschau {
                Image(nsImage: bild)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
                    .padding(9)
                    .scaleEffect(zoom ? 1.02 : 1)
            } else {
                Image(systemName: paket.hauptdatei.dateiSymbol)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(D.text2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
    }
}

private struct TimelineBeilagenLeiste: View {
    let anzahl: Int
    let kapitel: Bool
    let dauerhaftOffen: Bool
    @Binding var offen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduziert
    @State private var hover = false

    private var anzahlText: String {
        if kapitel { return anzahl == 1 ? "1 weitere Datei" : "\(anzahl) weitere Dateien" }
        return anzahl == 1 ? "1 Beilage" : "\(anzahl) Beilagen"
    }

    var body: some View {
        Group {
            if anzahl > 0 && dauerhaftOffen {
                inhalt
            } else if anzahl > 0 {
                Button {
                    withAnimation(reduziert ? nil : TimelineBewegung.feder) { offen.toggle() }
                } label: {
                    inhalt
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 }
                .accessibilityLabel(anzahlText)
                .accessibilityValue(offen ? "Ausgeklappt" : "Eingeklappt")
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "paperclip").accessibilityHidden(true)
                    Text(kapitel ? "Keine weiteren Dateien" : "Keine Beilagen")
                }
                .font(.system(size: 11))
                .foregroundStyle(D.text2.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .frame(height: 40)
            }
        }
        .background(Color.white.opacity(hover ? 0.082 : 0.038))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1).allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.15), value: hover)
    }

    private var inhalt: some View {
        HStack(spacing: 8) {
            miniDateien
            Spacer(minLength: 0)
            Text(anzahlText)
                .font(.system(size: 11, weight: .semibold))
            if !dauerhaftOffen {
                Image(systemName: reduziert && offen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(offen && !reduziert ? 180 : 0))
            }
        }
        .foregroundStyle(hover || offen || dauerhaftOffen ? D.text : D.textPfad)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .contentShape(Rectangle())
    }

    private var miniDateien: some View {
        ZStack {
            ForEach((0..<min(3, anzahl)).reversed(), id: \.self) { index in
                Image(systemName: "doc.fill")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(D.textPfad.opacity(1 - Double(index) * 0.24))
                    .rotationEffect(.degrees(Double(index - 1) * 10))
                    .offset(x: CGFloat(index - 1) * 7, y: CGFloat(index % 2))
            }
        }
        .frame(width: 28, height: 18)
        .accessibilityHidden(true)
    }
}

private struct TimelineBeilagenListe: View {
    let paket: TimelinePaket
    let treffer: Set<URL>?
    let offen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduziert
    @EnvironmentObject private var aktionen: TimelineDateiAktionen

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array((offen ? paket.beilagen : []).enumerated()), id: \.element.id) { index, beilage in
                TimelineBeilagenZeile(beilage: beilage)
                    .opacity(treffer == nil || treffer?.contains(beilage.id) == true ? 1 : 0.58)
                    .transition(TimelineBewegung.zeile(index, reduziert: reduziert))
            }
            if offen {
                Button {
                    aktionen.kopiere(paket.beilagen)
                } label: {
                    Label("Alle in Ordner kopieren", systemImage: "folder")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(D.textPfad)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(aktionen.kopiert)
                .padding(.top, 7)
                .transition(TimelineBewegung.zeile(paket.beilagen.count, reduziert: reduziert))
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, offen ? 4 : 0)
        .padding(.bottom, offen ? 9 : 0)
        .background(Color.white.opacity(0.022))
    }
}

private struct TimelineBeilagenZeile: View {
    let beilage: TimelineBeilage

    @EnvironmentObject private var aktionen: TimelineDateiAktionen
    @State private var hover = false

    var body: some View {
        let datei = beilage.datei
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: datei.dateiSymbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(D.text2)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(datei.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(D.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 28)
            .overlay {
                TimelineDateiZiehen(datei: datei.url, oeffnen: { aktionen.oeffne(datei) })
                    .accessibilityHidden(true)
            }
            TimelineBadge(datei: datei, kompakt: true, zeigtNeu: false)
            Text(beilage.groesse)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(D.text2)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(Color.white.opacity(hover ? 0.085 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .timelineDateimenue(datei, aktionen: aktionen)
        .help("\(datei.name) · Doppelklick zum Öffnen")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { aktionen.oeffne(datei) }
    }
}

private struct TimelineBadge: View {
    let datei: TimelineDatei
    var kompakt = false
    var zeigtNeu = true

    @Environment(\.accessibilityReduceMotion) private var reduziert
    @EnvironmentObject private var aktionen: TimelineDateiAktionen
    @State private var impuls = false

    private var farbe: Color {
        datei.kategorie == .sonstiges ? Color(hex: 0xa3a7ff) : datei.kategorie.farbe
    }

    var body: some View {
        if datei.aktualisiert {
            Button {
                aktionen.diffDatei = datei
            } label: {
                Text("v\(datei.version)")
                    .font(.system(size: kompakt ? 9 : 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(farbe)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(farbe.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Version \(datei.version) · Änderungen anzeigen")
            .accessibilityLabel("Version \(datei.version), Änderungen anzeigen")
            .keyframeAnimator(initialValue: 1.0, trigger: impuls) { inhalt, skala in
                inhalt.scaleEffect(skala)
            } keyframes: { _ in
                CubicKeyframe(1.12, duration: 0.14)
                CubicKeyframe(1.0, duration: 0.16)
            }
            .task(id: "\(datei.id.path)#\(datei.version)") {
                if aktionen.siehtVersion(datei) && !reduziert { impuls.toggle() }
            }
        } else if zeigtNeu && aktionen.istNeu(datei) {
            HStack(spacing: 5) {
                Text("NEU")
                    .font(.system(size: kompakt ? 8 : 9, weight: .bold))
                    .tracking(0.7)
                Circle()
                    .fill(farbe)
                    .frame(width: 5, height: 5)
                    .shadow(color: farbe.opacity(0.63), radius: 4)
            }
            .foregroundStyle(farbe)
            .accessibilityLabel("Neu")
        }
    }
}

private struct TimelineMetadaten: View {
    let paket: TimelinePaket
    let abgabe: TimelineAbgabe?
    let jetzt: Date

    private static let datumFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "de_DE")
        format.dateFormat = "EE dd.MM."
        return format
    }()

    private var status: (text: String, farbe: Color, haken: Bool)? {
        guard let abgabe else {
            let datumsText = Self.datumFormat.string(from: paket.hauptdatei.datum)
            return ("Hinzugefügt \(datumsText)", D.text2, false)
        }
        if abgabe.abgegeben {
            return ("Abgegeben", D.statusGruen, true)
        }
        guard let datum = abgabe.datum else { return ("Keine Abgabefrist", D.text2, false) }
        let kalender = Calendar.autoupdatingCurrent
        guard !abgabe.istUeberfaellig(jetzt: jetzt, kalender: kalender) else { return nil }
        let text = Self.datumFormat.string(from: datum)
        let tage = kalender.dateComponents([.day], from: kalender.startOfDay(for: jetzt),
                                           to: kalender.startOfDay(for: datum)).day ?? 0
        let rest = tage == 0 ? "heute" : (tage == 1 ? "morgen" : "\(tage) Tage")
        let nah = abgabe.ganztags ? tage < 3 : datum.timeIntervalSince(jetzt) < 3 * 86_400
        return ("Abgabe \(text) · \(rest)", nah ? Color(hex: 0xffb466) : D.text2, false)
    }

    var body: some View {
        if let status {
            HStack(spacing: 4) {
                Text(status.text)
                    .lineLimit(1)
                    .help(status.text)
                if status.haken {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(status.farbe)
        }
    }
}

private extension TimelinePaket {
    func hatTreffer(_ treffer: Set<URL>?) -> Bool {
        guard let treffer else { return true }
        return treffer.contains(hauptdatei.id) || beilagen.contains { treffer.contains($0.id) }
    }
}
