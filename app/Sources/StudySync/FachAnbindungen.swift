import SwiftUI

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
            KartenKopf(systemImage: "square.stack.3d.down.forward.fill",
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
                .foregroundStyle(D.akzent)
            })

            if let hinweis {
                Label(hinweis, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(D.statusRot)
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
        .liquidGlassCard(padding: D.kartenInnenrand)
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
        var neu = bindungen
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

                if bindung.regeln.endungen != nil || bindung.regeln.ausschlussStichworte?.isEmpty == false {
                    Text("Regeln")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(D.akzent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(D.akzent.opacity(0.12)))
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

// MARK: - Regeln einer Quelle

/// Endungs-Auswahl und Stichwort-Ausschluss **einer** Bindung.
///
/// Die Endungen kommen aus zwei Quellen, und die Reihenfolge ist Absicht:
///
/// 1. **Was diese Bindung wirklich hergibt** – aus `run.py endungen --json`,
///    also aus dem Kursbaum dieser einen Quelle. Steht das im Cache, ist es
///    das, was im Fenster steht: ein Share mit `.pdf`, `.py` und `.zip` zeigt
///    genau diese drei und sonst nichts.
/// 2. **Die globale Liste** aus `run.py dateitypen --json` – nur als
///    Rückfall, wenn noch nichts ermittelt wurde (frisches Fach, offline,
///    kein Login). Mit sichtbarem Hinweis, denn das ist ein Schätzwert und
///    kein Befund.
///
    /// Ohne Python-Backend (`model.dateitypen == nil`) fällt die Auswahl auf den
    /// Ermittlungsstand der Bindung zurück – der ist aus derselben Engine, ist
    /// aber der *bessere* Beleg. Erst wenn beides fehlt, wird nichts angeboten:
    /// eine in Swift gebaute Liste könnte Endungen nennen, die der Sync nicht
    /// kennt.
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
    /// entscheidet nur, was beim Speichern geschrieben wird. Solange der
    /// Nutzer nichts anfasst, bleibt er true, damit eine unberührte Liste nicht
    /// als explizite Auswahl in config.json landet: `nil` heißt „die Dateimenge
    /// dieser Quelle", eine Liste heißt „genau diese Endungen" – und Nextcloud
    /// hat eine andere Grundmenge als die globale Liste.
    @State private var standard: Bool = true
    /// Hat der Nutzer an den Endungen etwas geändert?
    @State private var includeStichworte: Bool = false
    @State private var angefasst: Bool = false
    @State private var geladen = false
    /// Der laufende Schreibvorgang – für den Debounce.
    @State private var speichernTask: Task<Void, Never>?
    /// Liegt eine Änderung im Debounce, die noch nicht geschrieben ist?
    @State private var ausstehend = false
    /// Zuletzt geschrieben? Steuert nur das „Gespeichert" in der Zeile.
    @State private var gespeichert = false

    /// Schreibt die Auswahl sofort – ohne Knopf, ohne „Übernehmen".
    ///
    /// Gebündelt statt pro Klick: jeder Aufruf startet einen Python-Prozess, und
    /// sechs angeklickte Endungen wären sechs Schreibvorgänge auf dieselbe
    /// config.json. Der Task wartet deshalb kurz und fasst zusammen, was in
    /// diesem Fenster passiert ist – die 0,4 s sind kürzer, als ein Klick auf
    /// den nächsten Chip braucht.
    ///
    /// `flush` schreibt ohne Warten: das passiert beim Schließen des Fensters,
    /// damit die letzte Änderung nicht in der Warteschlange bleibt.
    private func speichern(flush: Bool = false) {
        gespeichert = false
        ausstehend = true
        speichernTask?.cancel()
        let endungen = self.endungen
        let stichworte = self.stichworte
        let include = self.includeStichworte
        // nil = Standard, nicht []. Sonst hieße das leere Feld „keine Dateien"
        // und das wäre stiller Datenverlust.
        let alsStandard = standard && !angefasst
        speichernTask = Task {
            if !flush {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            guard !Task.isCancelled else { return }
            model.setzeDateiregeln(
                fach: fach, bindung: bindung,
                endungen: alsStandard ? nil : endungen.sorted(),
                stichworte: stichworte,
                includeStichworte: include)
            ausstehend = false
            gespeichert = true
        }
    }

    /// Der Ermittlungsstand dieser Bindung, falls vorhanden.
    private var ermittlung: EndungsEintrag? {
        model.endungsEintrag(fach: fach, bindung: bindung)
    }

    /// Die Endungen, die dieses Fenster zeigen darf.
    ///
    /// Ermittelt heißt: exakt das, was die Quelle hergibt – auch wenn es nur
    /// eine Endung ist, und auch wenn es keine sind. „Keine" wird hier nicht
    /// als „leer" umgedeutet, denn der Unterschied entscheidet, ob der Nutzer
    /// eine leere Auswahl wählt oder gar keine.
    private var sichtbareEndungen: [String] {
        if let ermittlung, ermittlung.istErmittelt {
            return (ermittlung.endungen ?? []).sorted()
        }
        return (model.dateitypen?.typen.flatMap(\.endungen) ?? [])
            .sorted()
    }

    /// Die Audio- und Video-Endungen, aus den Typgruppen des Backends.
    ///
    /// Die Liste kommt bewusst aus `typen` und nicht aus einer eigenen Swift-
    /// Liste: `filetypes.py` führt sie, und eine zweite Kopie hier würde beim
    /// nächsten Python-Update still abweichen – die Oberfläche griffe dann
    /// Endungen aus, die der Sync nicht kennt.
    private var medienEndungen: Set<String> {
        let gruppen = ermittlung?.istErmittelt == true
            ? (ermittlung?.typen ?? [])
            : (model.dateitypen?.typen ?? [])
        return Set(gruppen
            .filter { $0.typ == "video" || $0.typ == "audio" }
            .flatMap(\.endungen))
    }

    /// Die Medien-Endungen, die in dieser Liste auch stehen. Nur die zählen für
    /// den Hinweis – eine angebotene `.mp4`, die der Kurs gar nicht enthält,
    /// ist kein Grund für eine Zeile Text.
    private var sichtbareMedienEndungen: Set<String> {
        medienEndungen.intersection(sichtbareEndungen)
    }

    /// Die Vorauswahl: alles Ermittelte **ohne** Medien.
    ///
    /// Vorher war „alles angeklickt", und der Kurs mit einem `.mp4` und einem
    /// `.pdf` sah damit aus, als läge das Video beim Sync neben dem Skript.
    /// Genau das ist es aber nicht: `run.py` bricht bei Medien **vor** dem
    /// Transfer ab („Mediendatei wird übersprungen") – ein nachträglicher
    /// Skip spart nichts, weil die Datei dann schon gelaufen wäre. Die Kästchen
    /// haben also etwas behauptet, was nie eintritt.
    ///
    /// Medien sind hier abgewählt, aber anklickbar: bei Nextcloud, Daphne und
    /// Website führen eigene Download-Wege an diesem Skip vorbei, dort ist die
    /// Auswahl also wirksam.
    private var vorauswahl: Set<String> {
        Set(sichtbareEndungen).subtracting(medienEndungen)
    }

    /// Ohne Ermittlung wird die globale Liste gezeigt – das ist eine Annahme,
    /// und der Nutzer soll wissen, dass er gerade eine sieht.
    private var zeigtGlobalListe: Bool {
        !(ermittlung?.istErmittelt ?? false)
    }

    /// Gibt es überhaupt etwas, was dieses Fenster zeigen kann?
    ///
    /// Die ermittelte Liste zählt auch dann, wenn sie leer ist: „diese Quelle
    /// hat keine Dateien" ist ein Befund und muss zum Speichern einer leeren
    /// Auswahl führen können – sonst wäre `endungen: []` im Dialog nicht
    /// erreichbar, obwohl es genau der Fall ist, den die Regeln unterscheiden.
    private var hatEndungenQuelle: Bool {
        ermittlung != nil || !(model.dateitypen?.typen.isEmpty ?? true)
    }

    private var ermitteltGerade: Bool {
        model.ermittelt(fach: fach, bindung: bindung)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            endungenSektion
            VStack(alignment: .leading, spacing: 6) {
                RegelChipsZeile(
                    icon: "text.magnifyingglass",
                    titel: "Stichworte",
                    hinweis: includeStichworte
                        ? "Nur Dateien, deren Name einen dieser Worte enthält, "
                        + "werden von dieser Quelle übernommen."
                        : "Dateien, deren Name einen dieser Worte enthält, "
                        + "werden von dieser Quelle nicht übernommen.",
                    woerter: $stichworte)
                Toggle("Nur Dateien mit Stichworten einschließen", isOn: $includeStichworte)
                    .font(.system(size: 10, design: .rounded))
                    .toggleStyle(.switch)
                    .onChange(of: includeStichworte) { _, _ in
                        // Nicht beim Laden: `onAppear` setzt den Wert aus der
                        // Bindung, und das darf nichts speichern.
                        guard geladen else { return }
                        angefasst = true
                        speichern()
                    }
            }
            zeile
        }
        .onAppear {
            guard !geladen else { return }
            // Initialwerte laden, aber die .onChange-Handler (endungen?,
            // includeStichworte, stichworte) müssen nicht sofort als
            // „Benutzer hat was geändert" feuern (Bug 88). Verzögere laden=true.
            standard = bindung.regeln.endungen == nil
            endungen = bindung.regeln.endungen.map(Set.init) ?? vorauswahl
            stichworte = bindung.regeln.ausschlussStichworte ?? []
            includeStichworte = bindung.regeln.includeStichworte ?? false
            DispatchQueue.main.async {
                self.geladen = true
            }
        }
        // Nach einer Ermittlung die Arbeitskopie nachziehen – aber nur solange
        // der Nutzer nichts angefasst hat. Sonst würde ein Klick auf
        // „Neu ermitteln" seine Auswahl verschieben.
        .onChange(of: ermittlung?.geprueft ?? 0) { _, _ in
            guard !angefasst else { return }
            endungen = vorauswahl
        }
        // Die Stichworte kommen als Binding aus dem Chips-Feld; für den
        // Speichern brauchen sie denselben Weg wie die Endungen.
        .onChange(of: stichworte) { _, _ in
            guard geladen else { return }
            angefasst = true
            speichern()
        }
        // Beim Schließen sofort schreiben: die letzte Änderung darf nicht in
        // der Warteschlange hängen bleiben, weil das Fenster gleich weg ist.
        //
        // Nur wenn wirklich etwas wartet. `runFach` lädt danach die Fachliste neu
        // – ohne diese Bedingung würde jeder Durchlauf hier wieder schreiben und
        // den nächsten auslösen.
        .onDisappear {
            guard ausstehend else { return }
            speichern(flush: true)
        }
    }

    @ViewBuilder
    private var endungenSektion: some View {
        if hatEndungenQuelle {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Endungen")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                    if !angefasst {
                        Text(zeigtGlobalListe
                             ? "Kästchen = die üblichen, nicht ermittelt"
                             : "Kästchen = das, was diese Quelle hergibt")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(zeigtGlobalListe ? D.statusRot : .secondary)
                    }
                    Spacer()
                    Button(alleGewaehlt ? "Alle abwählen" : "Alle wählen") {
                        withAnimation {
                            endungen = alleGewaehlt ? [] : Set(sichtbareEndungen)
                            angefasst = true
                            speichern()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(D.statusRot)
                    .disabled(sichtbareEndungen.isEmpty)

                    if model.kannEndungenErmitteln(fach: fach, bindung: bindung) {
                        Button {
                            Task { await model.ermittleEndungenNeu(fach: fach, bindung: bindung) }
                        } label: {
                            if ermitteltGerade {
                                // Dasselbe Zahnrad wie beim Klick – es bedeutet
                                // „läuft", nicht „fertig". Ohne das stand hier ein
                                // aktiver Knopf, während das Anlegen oder der
                                // erste Sync dieses Fachs gerade ermittelte.
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.small)
                                    Text("Ermittelt…")
                                }
                            } else {
                                Label("Neu ermitteln", systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(ermitteltGerade ? D.akzent : .secondary)
                        .disabled(ermitteltGerade)
                        .help(ermitteltGerade
                              ? "Ermittelt gerade – StudySync fragt die Quelle ab."
                              : "Fragt die Quelle erneut ab. Läuft ohne Download – "
                                + "gelesen wird nur die Dateiliste.")
                    }
                }

                hinweis

                if !sichtbareMedienEndungen.isEmpty {
                    Label("Grau ausgewählt sind Audio und Video ("
                          + "\(sichtbareMedienEndungen.count) von "
                          + "\(sichtbareEndungen.count)): große Dateien, "
                          + "die den Sync lang machen. Sie sind nicht vorgewählt.",
                          systemImage: "speaker.slash")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                }

                if sichtbareEndungen.isEmpty {
                    Text(zeigtGlobalListe
                         ? "Es wurden keine Dateien gefunden."
                         : "Diese Quelle hat keine Dateien – jede Auswahl bleibt leer.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        FlowLayout {
                            ForEach(sichtbareEndungen, id: \.self) { endung in
                                EndungsChip(endung: endung,
                                            gewaehlt: endungen.contains(endung),
                                            medien: medienEndungen.contains(endung)) {
                                    withAnimation(.easeInOut(duration: 0.12)) {
                                        if endungen.contains(endung) {
                                            endungen.remove(endung)
                                        } else {
                                            endungen.insert(endung)
                                        }
                                        angefasst = true
                                        speichern()
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: 150)
                    .background(D.flaecheListe,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        } else {
            // Weder Ermittlungsstand noch globale Liste: das Python-Backend
            // antwortet nicht und es gibt keinen Cache. Keine Auswahl anbieten,
            // sonst stünden hier Endungen, die der Sync am Ende nicht kennt.
            Text("Endungs-Auswahl nicht verfügbar – die Liste kommt aus dem "
                 + "Python-Backend. Auswahl ist aktuell „alles wie bisher“.")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    /// Erklärt, woher die sichtbare Liste kommt – und warnt, wenn sie nur
    /// geraten ist. Ohne diesen Hinweis könnte der Nutzer ein Kästchen
    /// ausklicken und sich auf eine Zahl verlassen, die nie ermittelt wurde.
    @ViewBuilder
    private var hinweis: some View {
        if zeigtGlobalListe {
            Label(ermittlung?.fehler
                  ?? "Noch nicht ermittelt – das ist die übliche Liste, nicht die dieser Quelle. "
                     + "Nach dem Sync oder per Klick ermittelbar.",
                  systemImage: "exclamationmark.circle")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(D.statusRot)
        } else if ermittlung?.veraltet == true {
            Label("Letzter Stand ist veraltet" + (ermittlung?.fehler.map { " (\($0))" } ?? "") + ".",
                  systemImage: "clock.badge.exclamationmark")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    private var alleGewaehlt: Bool {
        let liste = sichtbareEndungen
        return !liste.isEmpty && liste.allSatisfy { endungen.contains($0) }
    }

    /// Der Absenden-Knopf. Hier steht bewusst, was passiert – die leere
    /// Auswahl ist der einzige Weg, aus dem Fach eine Datei-quelle zu machen,
    /// die nichts bringt.
    ///
    /// Kein „Übernehmen" mehr: jeder Klick speichert sofort (siehe `speichern`).
    /// Diese Zeile ist nur noch die Ansage, was gerade gilt.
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
                    .foregroundStyle(D.statusRot)
            } else {
                // Zähler gegen die Liste, die das Fenster zeigt – nicht gegen
                // die globale: bei einer ermittelten Quelle wäre „3 von 90"
                // irreführend, weil 87 davon gar nicht existieren.
                Text("\(endungen.count) von \(sichtbareEndungen.count) "
                     + "Endungen gewählt")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if angefasst {
                Label(gespeichert ? "Gespeichert" : "Speichert …",
                      systemImage: gespeichert ? "checkmark" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(gespeichert ? D.statusGruen : .secondary)
                    // Ohne Farbwechsel bliebe bei einer schnellen Änderung keine
                    // Spur – der Nutzer soll sehen, dass es gespeichert ist.
                    .transition(.opacity)
            }
        }
    }
}

/// Eine Endung als klickbarer Chip.
private struct EndungsChip: View {
    let endung: String
    let gewaehlt: Bool
    /// Ausgegraut: eine Medien-Endung, die nicht angeklickt ist. Sie bleibt
    /// anklickbar – bei manchen Quellen ist die Auswahl wirksam –, sieht aber
    /// aus, wie sie gemeint ist: standardmäßig läuft sie nicht mit.
    ///
    /// Ohne Vorgabewert: ein `let` mit Initialisierung taucht nicht im
    /// Memberwise-Init auf, der Parameter wäre beim Aufruf nicht setzbar.
    let medien: Bool
    let onKlick: () -> Void

    private var zurueckgestellt: Bool { medien && !gewaehlt }

    var body: some View {
        Button(action: onKlick) {
            Text(endung)
                .font(.system(size: 10, weight: gewaehlt ? .semibold : .regular,
                              design: .monospaced))
                .foregroundStyle(zurueckgestellt ? D.text2.opacity(0.55) : D.text)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(gewaehlt ? Color.accentColor.opacity(0.18)
                             : D.flaecheListe)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(gewaehlt ? Color.accentColor.opacity(0.5)
                             : D.randKarte, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(zurueckgestellt
              ? "\(endung) ist Audio/Video und standardmäßig nicht ausgewählt – "
                + "große Dateien, die den Sync lang machen. Bei ILIAS werden sie "
                + "ohnehin nie übertragen."
              : endung)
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
/// Name und Speicherort gelten für das gesamte Fach.
struct QuelleHinzufuegenSheet: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlteQuelle: String = ""
    @State private var gewaehlterKurs: Kurs.ID?
    @State private var kursSuche: String = ""
    @State private var werte: [String: String] = [:]
    /// Der gemeinsame Anmeldezustand; beobachtet, damit „Hinzufügen" nach dem
    /// Speichern der Zugangsdaten frei wird.
    @ObservedObject private var anmelden = AnmeldeSpeicher.shared

    private var quelle: QuellenEintrag? {
        model.quellen.first { $0.quelle == gewaehlteQuelle }
    }

    /// Die Quellen, die an diesem Fach schon hängen. Für ILIAS sperrt das den
    /// Chip – siehe `QuellenChipAuswahl.gesperrt`.
    private var belegteQuellen: Set<String> {
        Set(fach.bindungen.map(\.quelle))
    }

    /// Die erste Quelle, die sich hier überhaupt wählen lässt.
    ///
    /// Wichtig, weil `quellen.first` hier fast immer ILIAS ist: Dann zeigte das
    /// Formular die ILIAS-Kursliste, während ihr Chip grau und nicht klickbar
    /// war – man kam nicht heraus, außer ILIAS doch anzuklicken.
    private var ersteFreiQuelle: String {
        let frei = model.quellen.first {
            !QuellenChipAuswahl.gesperrt($0.quelle, belegteQuellen: belegteQuellen)
        }
        return (frei ?? model.quellen.first)?.quelle ?? ""
    }

    /// Springt auf die erste wählbare Quelle, falls die aktuelle Auswahl nicht
    /// mehr geht. Läuft beim Erscheinen und beim Nachladen der Quellen, weil
    /// die Liste aus dem Backend kommt und beim ersten Aufbau noch leer ist.
    private func waehleErsteFrei() {
        let bekannt = model.quellen.contains(where: { $0.quelle == gewaehlteQuelle })
        let gesperrt = QuellenChipAuswahl.gesperrt(gewaehlteQuelle, belegteQuellen: belegteQuellen)
        if gewaehlteQuelle.isEmpty || !bekannt || gesperrt {
            gewaehlteQuelle = ersteFreiQuelle
        }
    }

    /// Nur die Felder, die diese Quelle zum *Adressieren* braucht. Name und
    /// Kursliste sind nicht dabei: der Name steht am Fach, der Kurs wählt
    /// sich über die Trefferliste.
    private var bindungsFelder: [QuellenEintrag.Feld] {
        (quelle?.formularFelder ?? []).filter { $0.typ != "name" }
    }

    /// Ohne Ziel kann die Quelle nichts liefern. Der Knopf bleibt dann aus,
    /// statt das Backend mit einer halben Quelle zu beauftragen.
    private var zielFehlt: Bool {
        guard let quelle else { return true }
        // Anmeldung zuerst, genau wie im Anlegen-Dialog: Eine Quelle ohne
        // Zugangsdaten anzuhängen erzeugt eine Bindung, die nichts lädt.
        if brauchtAnmeldung { return true }
        if quelle.hatKursliste { return gewaehlterKurs == nil }
        let link = werte["link"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return quelle.hatFeldLink ? link.isEmpty : false
    }

    /// Muss sich der Nutzer für die gewählte Quelle zuerst anmelden?
    ///
    /// Kein Ausweg, genau wie im Anlegen-Dialog: Eine Bindung ohne Zugangsdaten
    /// lädt dauerhaft nichts und lässt sich nur durch Entfernen und Neuanhängen
    /// wieder retten.
    private var brauchtAnmeldung: Bool {
        guard let quelle, quelle.brauchtAnmeldung else { return false }
        return !anmelden.hatAnmeldung(quelle)
    }

    /// Der Anmeldeblock. Bewusst derselbe Aufbau wie im Anlegen-Dialog, damit
    /// man ihn dort nicht erst suchen muss.
    private var anmeldeBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(D.akzent)
                Text("Für \(quelle?.label ?? "diese Quelle") anmelden")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                Spacer(minLength: 0)
            }

            if let quelle {
                AnmeldeFormular(quelle: quelle, engine: model.engine, kompakt: true)
            }

            // Der Hinweis mit dem Link „Einstellungen → Anmeldungen“ steht
            // im Formular selbst – dort, wo er vor den Feldern gelesen wird.
            Text("Pflicht für diese Quelle – ohne Anmeldung lässt sich die Quelle "
                 + "nicht anhängen.")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(D.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(D.flaecheKarte, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(D.akzent.opacity(0.35), lineWidth: 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(D.akzent)
                Text("Weitere Quelle an „\(fach.name)“")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                Spacer()
            }

            QuellenChipAuswahl(quellen: model.quellen, auswahl: $gewaehlteQuelle,
                               belegteQuellen: belegteQuellen)

            // Ganz oben, direkt über den Eingabefeldern – dieselbe Stelle wie
            // im Anlegen-Dialog. Die Anmeldung ist die Voraussetzung für alles
            // Weitere und soll nicht unter einem Formular stehen, das man schon
            // ausfüllt.
            // Der mittlere Teil scrollt. Mit dem Anmeldeblock über den Feldern
            // ist das Sheet auf einem kleinen Bildschirm sonst höher als das
            // Fenster und die Knöpfe rutschen aus dem Bild.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if brauchtAnmeldung {
                        anmeldeBlock
                    }

                    if let quelle {
                        if quelle.hatKursliste {
                            KursAuswahl(kurse: sortedKurse, auswahl: $gewaehlterKurs,
                                       suche: $kursSuche, hoehe: QuellenDialog.formularHoehe)
                        } else if !bindungsFelder.isEmpty {
                            VStack(alignment: .leading, spacing: 11) {
                                ForEach(bindungsFelder) { feld in
                                    QuellenFeld(titel: titelFuer(feld, quelle: quelle),
                                                platzhalter: feld.platzhalter,
                                                text: bindung(feld))
                                }
                                QuellenHinweis(quelle: quelle)
                            }
                            .frame(height: QuellenDialog.formularHoehe,
                                   alignment: .top)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)

            if let fehler = model.kursFehler {
                KursFehlerZeile(text: fehler)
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
                            Label(brauchtAnmeldung
                                  ? "Nach Anmeldung: Kurse aktualisieren"
                                  : "Kurse aktualisieren",
                                  systemImage: "arrow.clockwise")
                                .font(.system(size: 12, design: .rounded))
                        }
                    }
                    // Ohne Anmeldung liefert der Lauf nichts. Der Knopf bleibt
                    // sichtbar – mit dem Hinweis, was zuerst zu tun ist – aber
                    // tot.
                    .disabled(model.kurseLaeuft || brauchtAnmeldung)
                    .help(brauchtAnmeldung
                          ? "Erst oben anmelden – ohne Zugangsdaten kann StudySync die Kursliste nicht laden."
                          : "Lädt die Kursliste aus ILIAS.")
                }

                Spacer()
                Button("Abbrechen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Hinzufügen") {
                    guard let quelle else { return }
                    let link = (werte["link"] ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    model.haengeQuelleAn(fach: fach, quelle: quelle,
                                         kursId: gewaehlterKurs,
                                         link: link.isEmpty ? nil : link)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(quelle == nil || zielFehlt)
            }
        }
        .padding(16)
        // Feste Breite, Höhe aus dem Bildschirm. Ohne die Höhenangabe wuchs
        // das Sheet nur so weit, wie der Inhalt es gerade brauchte: Das sah
        // aus, als würde der Formularteil fehlen, und die Knöpfe klebten direkt
        // unter dem letzten Feld. `hoeheImFenster` ist dieselbe Rechnung wie im
        // Anlegen-Dialog – siehe `QuellenDialog`.
        .frame(width: 520, height: QuellenDialog.hoeheImFenster)
        // Dieselben drei Vorgaben wie im Anlegen-Dialog. Ohne sie malt das
        // System seinen hellen Standardhintergrund – das Sheet kam dadurch als
        // graue, fremde Box im dunklen Fenster zu stehen, mit neutralen Knöpfen
        // statt der Akzentfarbe.
        .background {
            DVerlauf()
        }
        .preferredColorScheme(.dark)
        .tint(D.akzentFuellung)
        // Wie im Anlegen-Dialog: der Hinweis auf eine fehlende Anmeldung muss
        // hier im Sheet erscheinen, nicht erst nach dem Schließen.
        .anmeldeDialog()
        .onAppear {
            model.kursFehler = nil
            waehleErsteFrei()
        }
        // Die Quellenliste kommt aus dem Backend. Trifft sie nach dem ersten
        // Aufbau ein, muss die Auswahl nachgezogen werden – sonst bleibt sie
        // leer und das Formular zeigt gar nichts.
        .onChange(of: model.quellen) { _, _ in
            waehleErsteFrei()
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
            get: { werte[feld.typ] ?? "" },
            set: { werte[feld.typ] = $0 }
        )
    }

    private func titelFuer(_ feld: QuellenEintrag.Feld, quelle: QuellenEintrag) -> String {
        switch feld.typ {
        case "name": return "Name des Fachs"
        case "link": return "\(quelle.label)-Link"
        case "kursliste": return "Kurs"
        case "passwort": return "Passwort"
        default: return feld.beschriftet
        }
    }
}
