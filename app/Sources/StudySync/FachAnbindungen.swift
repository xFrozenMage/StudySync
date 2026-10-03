import SwiftUI

// Die beiden Anbindungen eines Faches: Material-Quellen (Download, 1:n) und
// Abgabe-Ort (Upload, 1:1).
//
// Beide stehen als eigene Karte in „Regeln & Sync" und nicht als Chips im
// Abgaben-Reiter. Der Grund ist nicht die Trennung der Begriffe – die stimmt –
// sondern die Erwartung: eine Zeile von ankreuzbaren Chips liest sich wie ein
// Filter, und ein „+ Hinzufügen" rechts oben über zwei Listen lässt offen, für
// welche es gilt. Eine Karte hat einen Kopf, eine Aktion, eine Rolle.
//
// Der Abgabe-Ort ist ein Picker, weil ein Übungsblatt an genau einem Ort
// abgegeben wird. Quellen sind eine Liste mit „+", weil ein Fach beliebig viele
// haben kann.

/// Eine Möglichkeit, wohin dieses Fach abgegeben werden kann.
///
/// Sie ist keine gespeicherte Bindung, sondern eine Ableitung: was das Fach
/// könnte, wenn man es wählt. Deshalb gibt es zu ihr keinen „Hinzufügen"-
/// Knopf – sie zu wählen *ist* das Anlegen, und zwar genau einmal.
struct AbgabeMoeglichkeit: Identifiable, Equatable {
    let plattform: String
    /// Kennung der Quellen-Bindung, über die abgegeben wird – nil für
    /// eigenständige Plattformen (SVN, Jupyter, Mail).
    let quelleBindung: String?
    let titel: String
    let detail: String
    let symbol: String
    let farbe: String
    /// Felder, die noch abgefragt werden müssen. Leer heißt: auswählen genügt.
    let felder: [AbgabeFeld]
    let kursId: Int?

    /// Der Schlüssel, den das Backend zur Wiedererkennung benutzt.
    var id: String { quelleBindung.map { "\(plattform):\($0)" } ?? plattform }

    var brauchtEingabe: Bool { !felder.isEmpty }
}

// MARK: - Material-Quellen (1:n)

/// Die Download-Quellen des Fachs: Liste mit Reihenfolge und je Quelle ihre
/// Datei-Regeln.
struct MaterialQuellenKarte: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    @State private var offeneRegeln: String?
    @State private var zeigeHinzu = false
    @State private var hinweis: String?
    @State private var lokaleReihenfolge: [QuellenBindung] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            KartenKopf(systemImage: "square.stack.3d.down.forward.fill", tint: .indigo,
                       titel: "Material-Quellen",
                       Untertitel: "Woher der Sync lädt – ein Fach kann mehrere haben.",
                      aktion: {
                Button {
                    zeigeHinzu = true
                } label: {
                    Label("Quelle hinzufügen", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.indigo)
            })

            if let hinweis {
                Label(hinweis, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.orange)
            }

            VStack(spacing: 0) {
                ForEach(Array(bindungen.enumerated()), id: \.element.kennung) { index, b in
                    MaterialQuellenZeile(
                        bindung: b,
                        fach: fach,
                        position: index,
                        gesamt: bindungen.count,
                        regelnOffen: offeneRegeln == b.kennung,
                        onRegelnUmschalten: { umschalten(b.kennung) },
                        onNachOben: { verschiebe(b.kennung, um: -1) },
                        onNachUnten: { verschiebe(b.kennung, um: 1) },
                        onEntfernen: { entferne(b) })
                    if b.kennung != bindungen.last?.kennung {
                        Divider().opacity(0.25).padding(.leading, 10)
                    }
                }
            }
            .liquidGlassGruppe()
        }
        .liquidGlassCard(cornerRadius: 14, padding: 18)
        .sheet(isPresented: $zeigeHinzu) {
            QuelleHinzufuegenSheet(fach: fach)
                .environmentObject(model)
        }
    }

    /// Nach dem Umsortieren lokal, sonst der Stand aus config.json.
    private var bindungen: [QuellenBindung] {
        lokaleReihenfolge.count == fach.bindungen.count ? lokaleReihenfolge : fach.bindungen
    }

    private func umschalten(_ kennung: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            offeneRegeln = offeneRegeln == kennung ? nil : kennung
        }
    }

    /// Lokal sofort umsortieren, damit die Pfeile nicht trödeln; geschrieben
    /// wird über `ordneQuellen`, das dieselbe Bindung samt Regeln verschiebt.
    private func verschiebe(_ kennung: String, um richtung: Int) {
        var neu = fach.bindungen
        guard let i = neu.firstIndex(where: { $0.kennung == kennung }) else { return }
        let ziel = i + richtung
        guard neu.indices.contains(ziel) else { return }
        neu.swapAt(i, ziel)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            lokaleReihenfolge = neu
        }
        model.ordneQuellen(fach: fach, in: neu)
    }

    private func entferne(_ bindung: QuellenBindung) {
        guard fach.bindungen.count > 1 else {
            hinweis = "Die letzte Quelle bleibt stehen – ein Fach ohne Quelle kann "
                + "nicht syncen. Eine zweite hinzufügen und die erste entfernen "
                + "geht nicht, deshalb: Quelle anlegen, dann hier wechseln."
            return
        }
        if offeneRegeln == bindung.kennung { offeneRegeln = nil }
        model.entferneBindung(fach: fach, bindung: bindung)
    }
}

/// Eine Quelle als Zeile: woher sie lädt, wohin, und – aufklappbar – ihre
/// Datei-Regeln.
private struct MaterialQuellenZeile: View {
    @EnvironmentObject var model: AppModel
    let bindung: QuellenBindung
    let fach: Fach
    let position: Int
    let gesamt: Int
    let regelnOffen: Bool
    let onRegelnUmschalten: () -> Void
    let onNachOben: () -> Void
    let onNachUnten: () -> Void
    let onEntfernen: () -> Void

    private var quelle: QuellenEintrag? { model.quelle(fur: bindung.quelle) }

    /// Zeigt, dass genau diese Zeile der Abgabe-Kurs ist. Der ILIAS-Abgabe-Ort
    /// ist keine eigene Eingabe, sondern eine Folge dieser Bindung – ohne den
    /// Hinweis wirkt die Datei-Regeln-Zeile zufällig und der Abgabe-Ort
    /// unabhängig.
    private var istAbgabeZiel: Bool {
        guard bindung.quelle == "ilias", let kurs = bindung.kursId else { return false }
        return fach.abgabeBindungen.contains { $0.abgabe == "ilias" && $0.kursId == kurs }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: quelle?.symbol ?? "questionmark.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(Quellen.farbe(quelle?.farbe ?? "gray"))
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(quelle?.label ?? bindung.quelle)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    Text(zielText)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 6)

                if istAbgabeZiel {
                    Label("Abgabe-Ziel", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                        .help("In diesen Kurs wird abgegeben – er hängt fest an "
                              + "diesem ILIAS-Kurs und wird nicht erneut gefragt")
                }

                if bindung.regeln.endungen != nil || bindung.regeln.ausschlussStichworte?.isEmpty == false {
                    Text("Regeln")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.indigo.opacity(0.12)))
                        .help("Diese Quelle hat eine eigene Datei-Auswahl")
                }

                Button {
                    onRegelnUmschalten()
                } label: {
                    Image(systemName: regelnOffen ? "gearshape.fill" : "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(regelnOffen ? .indigo : .secondary)
                }
                .buttonStyle(.plain)
                .help(regelnOffen ? "Datei-Regeln schließen" : "Datei-Regeln dieser Quelle")

                Menu {
                    Button("Nach oben", action: onNachOben).disabled(position == 0)
                    Button("Nach unten", action: onNachUnten).disabled(position == gesamt - 1)
                    Divider()
                    Button("Quelle entfernen", role: .destructive, action: onEntfernen)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Reihenfolge und Quelle verwalten")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if regelnOffen {
                DateiregelnSicht(fach: fach, bindung: bindung)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
    }

    private var zielText: String {
        if let id = bindung.kursId, quelle?.hatKursliste == true {
            return "Kurs #\(id)"
        }
        if let link = bindung.link, !link.isEmpty {
            return link
        }
        return quelle?.label ?? bindung.quelle
    }
}

// MARK: - Abgabe-Ort (1:1)

/// Wohin dieses Fach abgegeben wird – als Liste von Möglichkeiten.
///
/// Der vorherige Aufbau zeigte gespeicherte Bindungen und ein „+ Hinzufügen",
/// und beides zusammen war der Fehler: Jeder Klick auf „Hinzufügen" legte eine
/// neue Bindung an, also wuchsen beim zweiten Mal zwei ILIAS-Zeilen in der
/// Schnellauswahl. Eine Bindung ist aber kein Eintrag, sondern eine *Möglichkeit*
/// – und die wird ausgewählt, nicht angelegt.
///
/// Darum stehen hier keine Kennungen und keine Kurseingabe, sondern Sätze:
/// „ILIAS-Kurs · Softwaretechnik — derselbe Kurs wie beim Laden". Wer eine
/// Plattform ohne passende Quelle wählt, bekommt deren Felder; wer eine
/// installiert, deren Plugin das Fach kennt, sieht sie von selbst.
struct AbgabeOrtKarte: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    /// Welche Zeile gerade ihre Felder zeigt.
    @State private var offeneFelder: String?
    @State private var werte: [String: String] = [:]

    private var moeglichkeiten: [AbgabeMoeglichkeit] {
        model.abgabeMoeglichkeiten(fuer: fach)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            KartenKopf(systemImage: "tray.and.arrow.up.fill", tint: .orange,
                       titel: "Abgabe-Ort",
                       Untertitel: "Wohin abgegeben wird – getrennt von den Quellen oben.")

            VStack(spacing: 0) {
                ForEach(moeglichkeiten) { moeglichkeit in
                    zeile(moeglichkeit)
                    if moeglichkeit.id != moeglichkeiten.last?.id {
                        Divider().opacity(0.25).padding(.leading, 10)
                    }
                }

                Divider().opacity(0.25).padding(.leading, 10)

                keineZeile
            }
            .liquidGlassGruppe()
        }
        .liquidGlassCard(cornerRadius: 14, padding: 18)
    }

    private var aktiveKennung: String? {
        fach.abgabeBindung?.moeglichkeit
    }

    /// Eine Möglichkeit. Ohne Eingabefelder ist ein Klick genug – das ist der
    /// Normalfall und soll sich auch so anfühlen.
    @ViewBuilder
    private func zeile(_ moeglichkeit: AbgabeMoeglichkeit) -> some View {
        let gewaehlt = aktiveKennung == moeglichkeit.id
        VStack(alignment: .leading, spacing: 0) {
            Button {
                waehle(moeglichkeit)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: gewaehlt
                          ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(gewaehlt
                                         ? Quellen.farbe(moeglichkeit.farbe)
                                         : Color.secondary.opacity(0.5))
                        .frame(width: 18)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: moeglichkeit.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(Quellen.farbe(moeglichkeit.farbe))
                            Text(moeglichkeit.titel)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                            if gewaehlt {
                                Text("aktiv")
                                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Quellen.farbe(moeglichkeit.farbe))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule()
                                        .fill(Quellen.farbe(moeglichkeit.farbe).opacity(0.15)))
                            }
                        }
                        Text(moeglichkeit.detail)
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(gewaehlt
                  ? "Dieser Abgabe-Ort ist gewählt"
                  : "In diesem Abgabe-ort abgeben")

            if offeneFelder == moeglichkeit.id && moeglichkeit.brauchtEingabe {
                Divider().opacity(0.25).padding(.leading, 12)
                felderBereich(moeglichkeit)
            }
        }
    }

    /// „Kein Abgabe-Ort" ist eine Zeile wie jede andere und keine Fußnote.
    private var keineZeile: some View {
        let gewaehlt = fach.abgabeBindung == nil
        return Button {
            guard !gewaehlt else { return }
            model.setzeAbgabeort(fach: fach, bindung: nil)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: gewaehlt
                      ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(gewaehlt ? Color.secondary
                                     : Color.secondary.opacity(0.5))
                    .frame(width: 18)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kein Abgabe-Ort")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    Text("In diesem Fach wird nicht abgegeben.")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func felderBereich(_ moeglichkeit: AbgabeMoeglichkeit) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(moeglichkeit.felder) { feld in
                QuellenFeld(titel: feld.titel,
                            platzhalter: feld.platzhalter ?? feld.typ,
                            text: bindung(feld.typ))
            }

            HStack {
                Spacer()
                Button("Speichern") {
                    model.waehleAbgabeMoeglichkeit(
                        fach: fach, moeglichkeit: moeglichkeit,
                        felder: werte)
                    offeneFelder = nil
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(werte.isEmpty || unvollstaendig(moeglichkeit))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .padding(.top, 2)
    }

    private func bindung(_ typ: String) -> Binding<String> {
        Binding(
            get: { werte[typ] ?? "" },
            set: { werte[typ] = $0 })
    }

    private func unvollstaendig(_ moeglichkeit: AbgabeMoeglichkeit) -> Bool {
        moeglichkeit.felder.contains { (werte[$0.typ] ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty }
    }

    private func waehle(_ moeglichkeit: AbgabeMoeglichkeit) {
        if aktiveKennung == moeglichkeit.id {
            // Schon gewählt: nichts tun. Ein zweiter Klick darf keine zweite
            // Zeile erzeugen – das war der Fehler, den es hier zu vermeiden gilt.
            offeneFelder = nil
            return
        }
        if moeglichkeit.brauchtEingabe {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                offeneFelder = moeglichkeit.id
            }
            return
        }
        model.waehleAbgabeMoeglichkeit(fach: fach, moeglichkeit: moeglichkeit,
                                       felder: [:])
        offeneFelder = nil
    }
}

// MARK: - Kurzstatus

/// Die eine Zeile für die Übersicht und den Abgaben-Reiter: „lädt von X, gibt
/// nach Y ab". Keine Bedienelemente außer einem Knopf, der in die Karten
/// springt – auf der Übersicht soll das Ergebnis stehen, nicht die Einrichtung.
struct FachAnbindungsStatus: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    var onKonfigurieren: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            ForEach(fach.bindungen.prefix(2)) { bindung in
                plaket(
                    systemImage: model.quelle(fur: bindung.quelle)?.symbol ?? "arrow.down.circle",
                    text: model.quelle(fur: bindung.quelle)?.label ?? bindung.quelle,
                    tint: Quellen.farbe(model.quelle(fur: bindung.quelle)?.farbe ?? "gray"))
            }

            Image(systemName: "arrow.right")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)

            if let bindung = fach.abgabeBindung {
                plaket(
                    systemImage: model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.symbol
                        ?? "tray.and.arrow.up",
                    text: model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.label
                        ?? bindung.abgabe,
                    tint: Quellen.farbe(model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.farbe
                        ?? "orange"))
            } else {
                Text("kein Abgabe-Ort")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if let onKonfigurieren {
                Button("Ändern", action: onKonfigurieren)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.indigo)
                    .help("Quellen und Abgabe-Ort in „Regeln & Sync“ einrichten")
            }
        }
    }

    private func plaket(systemImage: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage).font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 11, design: .rounded))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.12)))
    }
}

// MARK: - Regeln einer Quelle

/// Endungs-Auswahl und Stichwort-Ausschluss **einer** Bindung.
///
/// Die Endungen kommen als eine Liste aus Python (`run.py dateitypen --json`),
/// nach Typ gruppiert. Ohne Liste (`model.dateitypen == nil`) wird die Auswahl
/// nicht angeboten – eine in Swift gebaute Liste könnte Endungen anbieten, die
/// der Sync nicht kennt.
struct DateiregelnSicht: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    let bindung: QuellenBindung

    /// Arbeitskopie: erst speichern, wenn der Nutzer „Übernehmen" drückt. Beim
    /// localen State würde jeder Klick sofort nach config.json schreiben.
    @State private var endungen: Set<String> = []
    @State private var stichworte: [String] = []
    /// true = die Bindung steht auf „Standard" (keine Auswahl gespeichert).
    ///
    /// Der Wert wird nirgends angezeigt und nirgends umgeschaltet – er
    /// entscheidet nur, was beim „Übernehmen" geschrieben wird. Solange der
    /// Nutzer nichts anfasst, bleibt er true, damit eine unberührte Liste nicht
    /// als explizite Auswahl in config.json landet: `nil` heißt „die Dateimenge
    /// dieser Quelle", eine Liste heißt „genau diese Endungen" – und Nextcloud
    /// hat eine andere Grundmenge als die globale Liste.
    @State private var standard: Bool = true
    /// Hat der Nutzer an den Endungen etwas geändert?
    @State private var angefasst: Bool = false
    @State private var geladen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            endungenSektion
            RegelChipsZeile(
                icon: "text.magnifyingglass",
                titel: "Stichwort-Ausschluss",
                hinweis: "Dateien, deren Name einen dieser Worte enthält, "
                    + "werden von dieser Quelle nicht übernommen.",
                woerter: $stichworte)
            zeile
        }
        .onAppear {
            guard !geladen else { return }
            geladen = true
            standard = bindung.regeln.endungen == nil
            // Bei „Standard" die globale Liste vormerken, damit die Kästchen
            // den Stand zeigen, der heute wirklich läuft – angefasst ist die
            // Auswahl trotzdem noch nicht.
            endungen = bindung.regeln.endungen.map(Set.init)
                ?? Set(model.dateitypen?.standard ?? [])
            stichworte = bindung.regeln.ausschlussStichworte ?? []
        }
    }

    @ViewBuilder
    private var endungenSektion: some View {
        if let typen = model.dateitypen?.typen, !typen.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Endungen")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                    if !angefasst {
                        Text("Kästchen = das, was heute von dieser Quelle kommt")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(alleGewaehlt ? "Alle abwählen" : "Alle wählen") {
                        withAnimation {
                            endungen = alleGewaehlt
                                ? []
                                : Set(model.dateitypen?.standard ?? [])
                            angefasst = true
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.orange)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(typen) { gruppe in
                            endungsGruppe(gruppe)
                        }
                    }
                }
                .frame(height: 150)
                .background(Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        } else {
            // Kein Python-Backend: keine Liste, keine Auswahl. Sonst würden
            // hier Endungen stehen, die der Sync am Ende doch nicht kennt.
            Text("Endungs-Auswahl nicht verfügbar – die Liste kommt aus dem "
                 + "Python-Backend. Auswahl ist aktuell „alles wie bisher“.")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    private func endungsGruppe(_ gruppe: DateitypAntwort.DateitypGruppe) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(gruppe.typ.capitalized)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            FlowLayout {
                ForEach(gruppe.endungen, id: \.self) { endung in
                    EndungsChip(endung: endung, gewaehlt: endungen.contains(endung)) {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            if endungen.contains(endung) {
                                endungen.remove(endung)
                            } else {
                                endungen.insert(endung)
                            }
                            angefasst = true
                            // Eine leere Auswahl ist nicht dasselbe wie
                            // „Standard" – das Backend würde sie als „keine
                            // Dateien" lesen. Beim ersten Abwählen deshalb
                            // bewusst als leere Auswahl stehen lassen, aber
                            // sichtbar machen (siehe `warnung`).
                        }
                    }
                }
            }
        }
    }

    private var alleGewaehlt: Bool {
        guard let standardListe = model.dateitypen?.standard else { return false }
        return standardListe.allSatisfy { endungen.contains($0) }
    }

    /// Der Absenden-Knopf. Hier steht bewusst, was passiert – die leere
    /// Auswahl ist der einzige Weg, aus dem Fach eine Datei-quelle zu machen,
    /// die nichts bringt.
    private var zeile: some View {
        HStack(spacing: 8) {
            if !angefasst {
                Text("Unverändert: es gilt exakt, was vorher galt.")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            } else if endungen.isEmpty {
                Label("Leere Auswahl: von dieser Quelle kommt keine Datei.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.orange)
            } else {
                Text("\(endungen.count) von \(model.dateitypen?.standard.count ?? 0) "
                     + "Endungen gewählt")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Übernehmen") {
                // nil = Standard, nicht []. Sonst hieße das leere Feld
                // „keine Dateien" und das wäre stiller Datenverlust.
                model.setzeDateiregeln(
                    fach: fach, bindung: bindung,
                    endungen: (standard && !angefasst) ? nil : endungen.sorted(),
                    stichworte: stichworte)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }
}

/// Eine Endung als klickbarer Chip.
private struct EndungsChip: View {
    let endung: String
    let gewaehlt: Bool
    let onKlick: () -> Void

    var body: some View {
        Button(action: onKlick) {
            Text(endung)
                .font(.system(size: 10, weight: gewaehlt ? .semibold : .regular,
                              design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(gewaehlt ? Color.accentColor.opacity(0.18)
                             : Color.primary.opacity(0.05))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(gewaehlt ? Color.accentColor.opacity(0.5)
                             : Color.primary.opacity(0.08), lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Quelle hinzufügen

/// Hängt eine weitere Quelle an ein bestehendes Fach an.
///
/// Der Dialog benutzt dieselben Bausteine wie „Fach hinzufügen“ – Quellen-
/// Chips, Kurs-Suchfeld und Material-Felder. Zwei Kopien davon haben den
/// Nutzer schon in die Irre geführt: hier gab es ein nacktes
/// `TextField("Kurs-ID")` ohne Trefferliste, im großen Dialog die
/// Volltextsuche über die Kurse.
///
/// Zwei Dinge fehlen hier absichtlich: der Name (der steht am Fach) und der
/// Speicherort (der gilt für das ganze Fach). Die Abgabe ist auch weg –
/// ein Abgabe-Ort gehört in den Abgabe-Tab, nicht unter die Quellen.
struct QuelleHinzufuegenSheet: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlteQuelle: String = ""
    @State private var gewaehlterKurs: Kurs.ID?
    @State private var kursSuche: String = ""
    @State private var werte: [String: String] = [:]

    private var quelle: QuellenEintrag? {
        model.quellen.first { $0.quelle == gewaehlteQuelle }
    }

    /// Nur die Felder, die diese Quelle zum *Adressieren* braucht. Name und
    /// Kursliste sind nicht dabei: der Name steht am Fach, der Kurs wählt
    /// sich über die Trefferliste.
    private var bindungsFelder: [QuellenEintrag.Feld] {
        (quelle?.formularFelder ?? []).filter { $0.typ != .name }
    }

    /// Ohne Ziel kann die Quelle nichts liefern. Der Knopf bleibt dann aus,
    /// statt das Backend mit einer halben Quelle zu beauftragen.
    private var zielFehlt: Bool {
        guard let quelle else { return true }
        if quelle.hatKursliste { return gewaehlterKurs == nil }
        let link = werte[QuellenEintrag.Feld.Typ.link.rawValue]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return quelle.hatFeldLink ? link.isEmpty : false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Weitere Quelle an „\(fach.name)“")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                Text("Lädt zusätzlich. Die Abgabe bleibt im Abgabe-Tab.")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            QuellenChipAuswahl(quellen: model.quellen, auswahl: $gewaehlteQuelle,
                               belegteQuellen: Set(fach.bindungen.map(\.quelle)))

            if let quelle {
                if quelle.hatKursliste {
                    KursAuswahl(kurse: sortedKurse, auswahl: $gewaehlterKurs,
                               suche: $kursSuche, hoehe: 210)
                } else if !bindungsFelder.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(bindungsFelder) { feld in
                            QuellenFeld(titel: titelFuer(feld, quelle: quelle),
                                        platzhalter: feld.platzhalter,
                                        text: bindung(feld))
                        }
                        QuellenHinweis(quelle: quelle)
                    }
                    .frame(height: 210, alignment: .top)
                }
            }

            HStack {
                // Ohne diesen Knopf ist der Dialog für ILIAS eine Sackgasse:
                // die Trefferliste ist leer, bis jemand die Kurse geladen hat,
                // und der Weg dahin führt durch den großen Dialog, den man
                // erst wieder verlassen müsste.
                if quelle?.hatKursliste == true {
                    Button {
                        model.runFach(["kurse"])
                    } label: {
                        if model.kurseLaeuft {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Kurse aktualisieren", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, design: .rounded))
                        }
                    }
                    .disabled(model.kurseLaeuft)
                }

                Spacer()
                Button("Abbrechen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Hinzufügen") {
                    guard let quelle else { return }
                    let link = (werte[QuellenEintrag.Feld.Typ.link.rawValue] ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    model.haengeQuelleAn(fach: fach, quelle: quelle,
                                         kursId: gewaehlterKurs,
                                         link: link.isEmpty ? nil : link,
                                         abgabe: false)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(quelle == nil || zielFehlt)
            }
        }
        .padding(16)
        .frame(width: 520)
        .onAppear {
            if gewaehlteQuelle.isEmpty {
                gewaehlteQuelle = model.quellen.first?.quelle ?? ""
            }
        }
        .onChange(of: gewaehlteQuelle) { _, _ in
            // Werte gehören zur Quelle – nicht mitnehmen in die nächste.
            werte = [:]
            gewaehlterKurs = nil
            kursSuche = ""
        }
    }

    private var sortedKurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }


    private func bindung(_ feld: QuellenEintrag.Feld) -> Binding<String> {
        Binding(
            get: { werte[feld.typ.rawValue] ?? "" },
            set: { werte[feld.typ.rawValue] = $0 }
        )
    }

    private func titelFuer(_ feld: QuellenEintrag.Feld, quelle: QuellenEintrag) -> String {
        switch feld.typ {
        case .name: return "Name des Fachs"
        case .link: return "\(quelle.label)-Link"
        case .kursliste: return "Kurs"
        case .passwort: return "Passwort"
        }
    }
}

/// Richtet einen Abgabe-Ort ein, ohne eine Download-Quelle zu verändern.
///
/// Das ist der Weg für „von Daphne laden, in ILIAS abgeben“: Die Kurs-ID
/// gehört zum Abgabe-Ziel und nicht zu einer Download-Quelle, die der Nutzer
/// vielleicht gar nicht braucht.
///
/// Die Felder kommen aus demselben Grund wie beim Hinzufügen eines Faches aus
/// dem Quellen-Plugin: der Abgabe-Ort nennt seine Quelle, und die Registry
/// sagt, ob dafür eine Kursliste oder ein Link nötig ist. Für ILIAS ist das
