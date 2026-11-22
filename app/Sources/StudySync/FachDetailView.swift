import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Alle noch nicht gespeicherten Editierwerte der Fachansicht.
/// Als KLASSE (Referenztyp) gehalten: Der Debounce-Timer und die Save-
/// Completion-Closures fangen so nie eine veraltete struct-Kopie der View
/// ein. Wenn der Nutzer innerhalb der 0,6-s-Debouncezeit weitere Felder
/// (z. B. Stichworte) ändert, liest der Timer über dieses Objekt IMMER den
/// aktuellen Stand und speichert nicht den Zustand von vorher.
final class FachEditiertState: ObservableObject {
    @Published var folieWoerter: [String] = []
    @Published var uebungWoerter: [String] = []
    @Published var ausschlussWoerter: [String] = []
    @Published var abgabeWoerter: [String] = []
    @Published var plan: [String: [String]] = [:]
    /// Selbst benannte Zielordner. Reihenfolge = Priorität, siehe Fach.EigeneRegel.
    @Published var eigene: [Fach.EigeneRegel] = []
    /// True, solange der Nutzer ungespeicherte Änderungen in den Editierfeldern
    /// hat. Verhindert, dass `.onChange(of: fach)` (nach jedem runFach-reloadAll)
    /// die frischen Eingaben mit dem Stand von der Platte überschreibt, bevor der
    /// Debounce-Save lief. Wird nach erfolgreichem Speichern zurückgesetzt.
    @Published var ungespeichert = false
    /// Zählt jede Nutzer-Änderung (markiereDirty). Beim Speichern wird der Zähler
    /// geschnappschusst; der Completion setzt ungespeichert nur zurück, wenn in
    /// der Zwischenzeit keine NEUE Änderung dazukam (sonst würde ein Edit, der
    /// während des Speicherns getippt wurde, fälschlich als gespeichert gelten).
    @Published var editZaehler = 0
    /// Erlaubt das Übernehmen von Modellwerten, ohne jedes Feld als "geändert"
    /// zu markieren (Schutz gegen Selbstauslösung der Feld-onChange-Handler).
    @Published var uebernehmeGerade = false
}

/// Welches Eingabefeld in der Zeile eines eigenen Ordners gerade aktiv ist.
/// Beim Anlegen wird erst der Name abgefragt (Enter) und danach springt der
/// Cursor in die Stichworteingabe - so ist der Ablauf selbsterklärend.
private enum EigenordnerFokus: Hashable {
    case name
    case wort
}

/// Editor für selbst benannte Zielordner (regeln.eigene).
/// Ablauf: Ordnernamen eingeben + Enter, danach Stichworte als Chips.
/// Die Reihenfolge der Zeilen ist die Priorität – der oberste passende
/// Ordner gewinnt, sichtbar über "1., 2., 3." und verschiebbar per Pfeil.
struct EigenenOrdnerEditor: View {
    @Binding var eigene: [Fach.EigeneRegel]
    /// Die Zielordner-Namen dieses Fachs. Ein eigener Ordner darf keinen
    /// Namen tragen, den das Fach schon für Folien/Übungen/Sonstiges belegt.
    let belegteNamen: [String]
    let markiereDirty: () -> Void

    @State private var offen = false
    @State private var hovered = false
    @State private var neuerName = ""
    @FocusState private var fokus: EigenordnerFokus?

    private var zusammenfassung: String {
        if eigene.isEmpty { return "keine" }
        return eigene.count == 1 ? "1 eigener Ordner" : "\(eigene.count) eigene Ordner"
    }

    /// Legt einen Ordner an und springt direkt in dessen Stichworteingabe.
    private func anlegen() {
        let name = neuerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            eigene.append(Fach.EigeneRegel(ordner: name, stichworte: []))
        }
        neuerName = ""
        markiereDirty()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            fokus = .wort
        }
    }

    private func verschieben(_ index: Int, um delta: Int) {
        let ziel = index + delta
        guard eigene.indices.contains(index), eigene.indices.contains(ziel) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            eigene.swapAt(index, ziel)
        }
        markiereDirty()
    }

    private func loeschen(_ index: Int) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            _ = eigene.remove(at: index)
        }
        markiereDirty()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    offen.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(offen ? Color.accentColor : Color.secondary)
                        .frame(width: 16)

                    Text("Eigene Zielordner")
                        .font(.system(size: 12, weight: .medium, design: .rounded))

                    Spacer()

                    LiquidGlassPill(text: zusammenfassung, tint: .accentColor, aktiv: offen)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(offen ? 90 : 0))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovered ? D.flaecheListe : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.easeInOut(duration: 0.15), value: hovered)
            .help("Eigene Ordner: Dateien mit einem der Stichworte landen direkt dort. Gilt für neue Downloads – zum Nachsortieren alter Bestände: run.py sortieren.")

            if offen {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Dateien mit einem passenden Stichwort landen in diesem Ordner – flach, ohne Wochenunterordner. Oberster Treffer gewinnt. Gilt für neue Downloads; zum Umsortieren bereits abgelegter Dateien: „Sortieren“ in der Dateien-Ansicht.")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .fixedSize(horizontal: false, vertical: true)

                    if eigene.isEmpty {
                        Text("Noch keine eigenen Ordner. Gib unten einen Namen ein und drücke Enter.")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }

                    ForEach(eigene.indices, id: \.self) { idx in
                        EigenordnerZeile(
                            ordner: $eigene[idx].ordner,
                            stichworte: $eigene[idx].stichworte,
                            position: idx + 1,
                            gesamt: eigene.count,
                            belegteNamen: belegteNamen,
                            istErste: idx == eigene.count - 1,
                            onHoch: { verschieben(idx, um: -1) },
                            onRunter: { verschieben(idx, um: 1) },
                            onLoeschen: { loeschen(idx) }
                        )
                    }

                    Divider().opacity(0.3).padding(.leading, 8)

                    // Neuer Ordner: Name tippen + Enter
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor)
                        TextField("Neuer Ordner – Name eingeben, dann Enter", text: $neuerName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .rounded))
                            .onSubmit { anlegen() }
                        if !neuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(action: anlegen) {
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("Ordner anlegen und Stichworte hinzufügen")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(D.flaecheListe, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
                }
                .padding(.top, 4)
                .padding(.bottom, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Eine Zeile der eigenen Ordner: Prioritätsziffer, Ordnername, Chips, Aktionen.
/// Die Stichworte liegen immer sichtbar darunter, damit klar ist, wofür der
/// Ordner steht – kein Aufklappen nötig.
private struct EigenordnerZeile: View {
    @Binding var ordner: String
    @Binding var stichworte: [String]
    let position: Int
    let gesamt: Int
    let belegteNamen: [String]
    let istErste: Bool
    let onHoch: () -> Void
    let onRunter: () -> Void
    let onLoeschen: () -> Void

    @State private var eingabe = ""
    @FocusState private var wortFokus: Bool

    /// Prüft den Ordnernamen gegen die Regeln des Backends, damit der Nutzer
    /// eine Ablehnung sieht, statt still zu erfahren, dass sein Ordner fehlt.
    private var nameProblem: String? {
        let n = ordner.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "Ordnername fehlt – Dateien ohne Stichworte landen in Sonstiges/." }
        if n.hasPrefix(".") { return "Punkt-Namen sind nicht erlaubt." }
        if belegteNamen.contains(n) { return "\"\(n)\" ist für dieses Fach bereits als Zielordner belegt – bitte anderen Namen wählen." }
        if stichworte.isEmpty { return "Noch kein Stichwort – dieser Ordner greift nie." }
        return nil
    }

    private func hinzufuegen() {
        let w = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty && !stichworte.contains(w) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                stichworte.append(w)
            }
        }
        eingabe = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                // Priorität
                Text("\(position)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.accentColor.opacity(0.85)))
                    .help("Priorität: Datei wandert in den ersten Ordner, auf den eines ihrer Stichworte passt.")

                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                TextField("Ordnername", text: $ordner)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .onSubmit { wortFokus = true }

                LiquidGlassPill(
                    text: stichworte.isEmpty ? "keine Stichworte" : (stichworte.count == 1 ? "1 Stichwort" : "\(stichworte.count) Stichworte"),
                    tint: stichworte.isEmpty ? .orange : .accentColor,
                    aktiv: wortFokus
                )

                // Priorität ändern
                Button(action: onHoch) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .disabled(position == 1)
                .foregroundStyle(position == 1 ? Color.secondary.opacity(0.4) : Color.secondary)
                .help("Nach oben – höher priorisieren")

                Button(action: onRunter) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .disabled(position == gesamt)
                .foregroundStyle(position == gesamt ? Color.secondary.opacity(0.4) : Color.secondary)
                .help("Nach unten – geringer priorisieren")

                Button(action: onLoeschen) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help("Diesen eigenen Ordner entfernen")
            }

            if let problem = nameProblem {
                Text(problem)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(stichworte.isEmpty && !ordner.isEmpty ? .orange : .secondary)
                    .padding(.leading, 22)
            }

            // Stichworte: bestehende Chips + Eingabefeld (wie bei Folie/Übung)
            VStack(alignment: .leading, spacing: 8) {
                if !stichworte.isEmpty {
                    FlowLayout {
                        ForEach(stichworte, id: \.self) { wort in
                            Chip(text: wort) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    stichworte.removeAll { $0 == wort }
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Stichwort hinzufügen …", text: $eingabe)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .rounded))
                        .focused($wortFokus)
                        .onSubmit { hinzufuegen() }
                    if !eingabe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(action: hinzufuegen) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(D.flaecheListe, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
                .frame(maxWidth: 240)
            }
            .padding(.leading, 22)
            .onAppear {
                if istErste { wortFokus = true }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Fach-Tabs (Apple Native Tab-Navigation)

enum FachTab: String, CaseIterable, Identifiable {
    case uebersicht = "Übersicht"
    case dateien = "Dateien"
    case abgaben = "Abgaben"
    case altklausuren = "Altklausuren"
    case regeln = "Regeln & Sync"

    var id: String { rawValue }

    /// Kürzere Beschriftung für die Tab-Leiste. `rawValue` ist die ausführliche
    /// Bezeichnung (Tooltip, Fenstertitel); in der Leiste würden "Altklausuren"
    /// und "Regeln & Sync" so viel Breite erzwingen, dass die Beschriftung
    /// schrumpft oder abgeschnitten wird.
    var kurztitel: String {
        switch self {
        case .uebersicht: return "Übersicht"
        case .dateien: return "Dateien"
        case .abgaben: return "Abgaben"
        case .altklausuren: return "Klausuren"
        case .regeln: return "Regeln"
        }
    }

    var icon: String {
        switch self {
        case .uebersicht: return "square.grid.2x2"
        case .dateien: return "folder"
        case .abgaben: return "tray.and.arrow.up"
        case .altklausuren: return "graduationcap"
        case .regeln: return "slider.horizontal.3"
        }
    }
}

// MARK: - Hauptansicht

struct FachDetailView: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    private let WOCHENTAGE_KEYS = ["montag", "dienstag", "mittwoch", "donnerstag",
                                   "freitag", "samstag", "sonntag"]

    @StateObject private var edit = FachEditiertState()
    @State private var ausgewaehlterTab: FachTab = .uebersicht
    @State private var syncEintraege: [SyncEintrag] = []
    /// Räumt den Sync-Verlauf nach dem Abschluss von selbst ab (siehe
    /// `planeSyncZuruecksetzen`).
    @State private var syncZuruecksetzen: Task<Void, Never>?
    @State private var zeigeOrdnerPicker = false
    /// Neuer Speicherort, auf den der Nutzer gerade zeigt – noch nicht gesetzt.
    /// Leerer String heißt „zurücksetzen auf den Standardordner“.
    @State private var pfadVorschlag: String?
    @State private var zeigeVerschiebenFrage = false
    @State private var pfadHinweis: String?
    @State private var sucheText = ""
    @State private var suchTreffer: [SuchTreffer] = []
    @State private var suchSuche: String?
    @State private var suchtLaeuft = false
    /// Bug 94: Der laufende Suchtask – vor jedem Neustart abbrechen.
    @State private var suchTask: Task<Void, Never>?
    @State private var zeigeSuchPopover = false
    @State private var planSpeicherTimer: Timer?
    @State private var timelineWochen: [TimelineWoche] = []
    @State private var timelinePakete: [TimelinePaket]?
    @AppStorage private var timelineFolienNachKapitel: Bool
    /// Bug 93: Der laufende Scan wird vor einem Neustart abgebrochen, damit
    /// sich nicht mehrere Scans überschneiden und ein langsamer Alt-Lauf das
    /// frische Ergebnis überschreibt.
    @State private var timelineTask: Task<Void, Never>?
    @State private var timelineSichtbar = AppEinstellungen.timelineAnzeigen
    @State private var cacheUpdateTrigger = UUID()
    // Doppelklick auf die Überschrift benennt das Fach um.
    @State private var nameWirdBearbeitet = false
    @State private var neuerName: String = ""
    @FocusState private var nameFeldFokus: Bool

    init(fach: Fach) {
        self.fach = fach
        _timelineFolienNachKapitel = AppStorage(wrappedValue: true, "timeline.folienNachKapitel.\(fach.id)")
    }

    // MARK: Berechnete Werte

    private var verfuegbareTabs: [FachTab] {
        // Welche Tabs es gibt, entscheidet die Quelle selbst (Fähigkeiten aus
        // dem Plugin) – nicht eine Liste fester Kennungen hier im Code.
        var tabs: [FachTab] = [.uebersicht, .dateien]
        if model.kannAbgabe(fuer: fach) { tabs.append(.abgaben) }
        tabs += [.altklausuren, .regeln]
        return tabs
    }

    private var dateienAnzahl: Int {
        timelineWochen.reduce(0) { sum, woche in
            sum + woche.uebungen.count + woche.folien.count + woche.sonstiges.count
        }
    }

    private var offeneAbgaben: [IliasAssignmentEntry] {
        _ = cacheUpdateTrigger
        // Nur mit eingerichtetem Ort: ohne ihn gibt es nichts abzugeben, und
        // der Cache liefert für eine ILIAS-Kurs-ID, die gar nicht diesem Fach
        // gehört, Fremdes.
        guard model.hatAbgabeZiel(fuer: fach),
              let daten = model.gecachteIliasAbgaben(fuer: fach) else { return [] }
        return daten.assignments.filter { $0.isOpen && !$0.isAbgegeben }
    }

    

    private var zielText: String {
        model.fachOrdner(fuer: fach).path
    }

    // MARK: - Speicherort wechseln

    /// Wohin der Ordner wandern würde, wenn der aktuelle Vorschlag bestätigt wird.
    private var pfadZielordner: URL {
        // Der gewählte Ordner ist der *übergeordnete*: aus „Desktop“ wird
        // „Desktop/Mathe II“. Hier den rohen Pfad anzuzeigen hieße, im Dialog
        // einen Ordner zu versprechen, den es nicht gibt.
        fach.zielordner(pfad: pfadVorschlag, standard: model.downloadDir)
    }

    /// Der Ordner, der beim Wechsel mitwandern würde – der jetzige.
    private var pfadAlterOrdner: URL {
        model.fachOrdner(fuer: fach)
    }

    /// Gibt es überhaupt etwas zu tragen? Ohne Inhalt frage ich nicht nach,
    /// das wäre eine reine Rückfrage ohne Konsequenz.
    private var ordnerHatInhalt: Bool {
        model.enthaeltDateien(pfadAlterOrdner)
    }

    private var verschiebenTitel: String {
        pfadVorschlag?.isEmpty == false
            ? "Ordner mit nach „\(pfadZielordner.lastPathComponent)“ verschieben?"
            : "Ordner zurück in „\(pfadZielordner.path)“ verschieben?"
    }

    private var verschiebenText: String {
        let alt = pfadAlterOrdner.path
        let neu = pfadZielordner.path
        return """
        „\(fach.name)“ hat schon einen Ordner an einem anderen Ort:
        \(alt)

        Soll er nach
        \(neu)
        mitwandern? Die Dateien bleiben dabei erhalten. „Nur Pfad ändern“ lässt \
        den Ordner stehen – dann lädt die App beim nächsten Sync alles noch einmal.
        """
    }

    /// Merkt den Wunsch vor und fragt nach, wenn wirklich Dateien betroffen sind.
    private func frageNachVerschieben(neu pfad: String) {
        pfadHinweis = nil
        let gleichesZiel = (pfad.isEmpty
            ? model.standardOrdner(fuer: fach).path
            : pfad) == pfadAlterOrdner.path
        pfadVorschlag = pfad
        if gleichesZiel {
            // Nichts zu tun – das Backend würde es nur mit einer Meldung quittieren.
            pfadVorschlag = nil
            return
        }
        if ordnerHatInhalt {
            zeigeVerschiebenFrage = true
        } else {
            setzePfadMitOrdner()
        }
    }

    private func setzePfadMitOrdner() {
        setzePfad(ohneOrdner: false)
    }

    private func setzePfadOhneOrdner() {
        setzePfad(ohneOrdner: true)
    }

    /// Warum der Speicherort nicht gewechselt wurde.
    ///
    /// Steht im Übersicht-Tab genau dort, wo der Pfad angezeigt wird – nicht
    /// versteckt im Regeln-Tab, denn wer den Speicherort wechselt, schaut auf
    /// die Übersicht. Der Text kommt vom Backend, damit Anzeige und Grund
    /// nicht auseinanderlaufen können.
    @ViewBuilder
    private var pfadHinweisKarte: some View {
        if let hinweis = pfadHinweis {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(D.statusRot)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Speicherort nicht geändert")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(D.statusRot)
                    Text(hinweis)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button {
                    pfadHinweis = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Meldung schließen")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(D.statusRot.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(D.statusRot.opacity(0.25))
            )
        }
    }

    private func setzePfad(ohneOrdner: Bool) {
        let pfad = pfadVorschlag ?? fach.pfad ?? ""
        pfadVorschlag = nil
        var args = ["fach", "set-pfad", "--id", "\(fach.id)", "--pfad", pfad]
        if ohneOrdner {
            args.append("--ohne-ordner")
        }
        // Kein `completion`, das den Hinweis wieder löscht: der Rückweg läuft
        // nach der letzten Ausgabezeile, der orange Kasten wäre damit eine
        // Augeblicke lang zu sehen und dann weg.
        model.runFach(args, onAusgabe: { zeile in
            guard zeile.hasPrefix("[!]") else { return }
            let text = zeile
                .replacingOccurrences(of: "[!] ", with: "")
                .trimmingCharacters(in: .whitespaces)
            pfadHinweis = text
            Benachrichtigung.senden(
                titel: "Speicherort nicht geändert",
                body: "\(fach.name): \(text)"
            )
        })
    }

    /// Die Zielordner, die dieses Fach schon belegt. Ein eigener Ordner darf
    /// keinen dieser Namen verwenden, sonst ist hinterher nicht mehr
    /// erkennbar, welche Regel gegriffen hat.
    private var belegteZielordner: [String] {
        fach.sortierOrdner
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Kopf: Titel links, Aktionen rechts – alles in einer Zeile.
            kopfZeile

            // 2. Tabs mit durchlaufender Trennlinie
            tabLeiste

            // 3. Aktiver Tab-Inhalt (Pin to top!)
            Group {
                switch ausgewaehlterTab {
                case .uebersicht:
                    uebersichtTab
                case .dateien:
                    dateienTab
                case .abgaben:
                    abgabenTab
                case .altklausuren:
                    altklausurenTab
                case .regeln:
                    regelnTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Der Verlauf gehört in die Spalte selbst: der Split-View darum malt
        // seinen eigenen undurchsichtigen Hintergrund. Die durchsichtige
        // Titelleiste darf den Inhalt nicht noch einmal um ihre Höhe
        // herunterdrücken – darum bis an den oberen Fensterrand.
        .ignoresSafeArea(edges: .top)
        .safeAreaPadding(.bottom, D.inhaltRand)
        .dHintergrund()
        .onAppear {
            uebernehmeNeu(fach)
            ladeTimeline()
        }
        .onChange(of: fach) { _, neuerFach in
            // Solange ungespeichert, NICHT übernehmen (siehe ungespeichert).
            guard !edit.ungespeichert else { return }
            uebernehmeNeu(neuerFach)
            ladeTimeline()
        }
        .onChange(of: edit.folieWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.uebungWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.ausschlussWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.abgabeWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.eigene) { _, _ in markiereDirty() }
        .onChange(of: edit.plan) { _, _ in markiereDirty() }
        .onChange(of: model.syncRunning) { _, laeuft in
            if !laeuft {
                ladeTimeline()
            }
        }
        .onChange(of: timelineFolienNachKapitel) { _, _ in ladeTimeline() }
        .fileImporter(isPresented: $zeigeOrdnerPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                if url.startAccessingSecurityScopedResource() {
                    defer { url.stopAccessingSecurityScopedResource() }
                    frageNachVerschieben(neu: url.path)
                } else {
                    frageNachVerschieben(neu: url.path)
                }
            }
        }
        .confirmationDialog(
            verschiebenTitel,
            isPresented: $zeigeVerschiebenFrage,
            titleVisibility: .visible
        ) {
            Button("Ordner mitverschieben", action: setzePfadMitOrdner)
            Button("Nur Pfad ändern", action: setzePfadOhneOrdner)
            Button("Abbrechen", role: .cancel) { pfadVorschlag = nil }
        } message: {
            Text(verschiebenText)
        }
        .onDisappear {
            timelineTask?.cancel()
            planSpeicherTimer?.invalidate()
            planSpeicherTimer = nil
            if edit.ungespeichert {
                speichern()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .timelineAnzeigenGeaendert)) { _ in
            timelineSichtbar = AppEinstellungen.timelineAnzeigen
            if timelineSichtbar {
                ladeTimeline()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .abgabenCacheAktualisiert)) { _ in
            cacheUpdateTrigger = UUID()
        }
    }

    // MARK: - Umbenennen über die Überschrift

    private func nameBearbeitungStarten() {
        neuerName = fach.name
        nameWirdBearbeitet = true
        // Erst nach dem Aufbau des Feldes fokussieren, sonst hängt der Cursor
        // in einem noch nicht existierenden TextField fest.
        DispatchQueue.main.async { nameFeldFokus = true }
    }

    private func nameBearbeitungAbbrechen() {
        nameWirdBearbeitet = false
        neuerName = fach.name
    }

    private func umbenennenUebernehmen() {
        let name = neuerName.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { nameBearbeitungAbbrechen() }
        // Unverändert ist kein Fehler, aber auch kein Grund für einen Aufruf:
        // der würde den Ordner unnötig anfassen.
        guard !name.isEmpty, name != fach.name else { return }
        model.benenneFachUm(id: fach.id, neuerName: name)
    }

    // MARK: - 1. Kopfbereich (Aktionen + Titel)

    /// Kopf in einer Zeile: Titel und Seite links, Suchfeld, Menü und Sync
    /// rechts – auf Höhe der Überschrift, nicht in einer eigenen Leiste darüber.
    /// Der Titel bekommt genau die Restbreite und kappt darin; die rechten
    /// Aktionen haben feste Größen und bleiben deshalb immer an derselben
    /// Stelle, egal wie lang der Fachname ist.
    private var kopfZeile: some View {
        HStack(alignment: .center, spacing: 10) {
            titelBlock
                // Ohne diesen Rahmen meldet der Text seine volle Breite als
                // Idealbreite an und schiebt das Suchfeld und den Sync-Button
                // aus der Leiste.
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 24)
            // Das Suchfeld darf schrumpfen (200 → 140), aber erst nach dem
            // Titel: mit eigenem Vorrang behält es seine Breite, solange
            // Platz für den Titel übrig bleibt.
            suchFeld
                .layoutPriority(1)
            aktionsMenue
            syncButton
                // Nie zusammendrücken lassen: Der Button sitzt immer rechts.
                .fixedSize()
        }
        .padding(.top, D.kopfAbstandOben)
        .frame(minHeight: D.kopfHoehe, alignment: .top)
        .padding(.horizontal, D.inhaltRand)
    }

    private var titelBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Klick auf den Namen benennt um – wie in Finder/Notizen.
            if nameWirdBearbeitet {
                TextField("Name", text: $neuerName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(D.text)
                    .focused($nameFeldFokus)
                    .onSubmit { umbenennenUebernehmen() }
                    .onExitCommand { nameBearbeitungAbbrechen() }
            } else {
                Text(fach.name)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(D.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { nameBearbeitungStarten() }
                    .help("Doppelklicken zum Umbenennen – auch im Rechtsklick-Menü der Seitenleiste. Der Download-Ordner wandert mit.")
            }

            // Keine Quellen-Pille mehr: dieselbe Information steht weiter unten
            // in der Zeile „Lädt von" – zweimal dieselbe Angabe ist einmal zu viel.
            if let browserURL {
                Text(browserURL.host ?? browserURL.absoluteString)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(D.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Fachseite – öffnen über das Menü „···“ neben der Suche")
            }
        }
    }

    private var syncButton: some View {
        Button {
            sync()
        } label: {
            HStack(spacing: 6) {
                // Das Icon behält seine 14px, damit der Button beim Sync nicht
                // breiter wird und die Leiste springen lässt.
                if model.synct(fachId: fach.id) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 14, height: 14)
                }
                Text("Sync")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: D.inhaltHoehe)
            .background(D.akzentFuellung, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.syncRunning)
        .help(model.syncRunning && !model.synct(fachId: fach.id)
              ? "Es läuft bereits ein Sync für ein anderes Fach."
              : "Fach synchronisieren und neu sortieren")
    }

    /// Zulässige Browserseite des Faches (Daphne/Website/ILIAS) – Quelle des
    /// Hinweistexts im Kopf und des Menüeintrags.
    private var browserURL: URL? {
        guard let link = fach.link, !link.isEmpty else { return nil }
        return URL(string: link)
    }

    /// Sammelmenü für alle sekundären Fach-Aktionen. Der Sync-Button bleibt als
    /// einzige hervorgehobene Aktion im Kopf, der Rest ist hier gebündelt –
    /// gleiches Rezept wie die Gruppenauswahl in IliasAbgabePanel.
    private var aktionsMenue: some View {
        Menu {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                    ausgewaehlterTab = .regeln
                }
            } label: {
                Label("Quellen & Abgabe-Ort einrichten …", systemImage: "square.stack.3d.up")
            }

            Divider()
            Button {
                model.oeffneImFinder(fach: fach)
            } label: {
                Label("Im Finder anzeigen", systemImage: "folder")
            }

            if let browserURL {
                Link(destination: browserURL) {
                    Label("Im Browser öffnen", systemImage: "arrow.up.right.square")
                }
            }

            Divider()

            Button {
                zeigeOrdnerPicker = true
            } label: {
                Label("Zielordner wählen …", systemImage: "folder.badge.gearshape")
            }

            if fach.pfad != nil {
                Button {
                    frageNachVerschieben(neu: "")
                } label: {
                    Label("Zielordner zurücksetzen", systemImage: "arrow.uturn.backward")
                }
            }

            Button {
                model.runFach(["fach", "set-vorlage", "--id", "\(fach.id)"])
            } label: {
                Label("Als Vorlage speichern", systemImage: "square.and.arrow.down")
            }

            Divider()

            // Removed: ID копieren action to prevent exposing the internal ID in header
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(D.text2)
                .frame(width: D.inhaltHoehe, height: D.inhaltHoehe)
                .background(D.flaecheSuche, in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Weitere Aktionen")
    }

    // Removed: kopiereID() helper (no longer exposing the ID at the top)

    private var suchFeld: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(D.text2)
            TextField("Suchen", text: $sucheText)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(D.text)
                // Nimmt die Restbreite im Feld, damit das Feld selbst seine
                // 200 behalten kann und nur der Text kürzer wird.
                .frame(minWidth: 60)
                .onSubmit { starteSuche() }

            if suchtLaeuft {
                ProgressView()
                    .controlSize(.mini)
                    .tint(D.text2)
            } else if !sucheText.isEmpty {
                Button {
                    sucheText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(D.text2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        // 200 im Normalfall, bis 140 bei Platzmangel – der Sync-Button links
        // davon darf nie schrumpfen, das Suchfeld schon.
        .frame(minWidth: 140, idealWidth: 200, maxWidth: 200)
        .frame(height: D.inhaltHoehe)
        .background(D.flaecheSuche, in: Capsule())
        .help("Enter startet Volltextsuche in PDFs & Dateinamen")
        .popover(isPresented: $zeigeSuchPopover, arrowEdge: .bottom) {
            if let suchbegriff = suchSuche {
                FachSucheErgebnisView(suchbegriff: suchbegriff, treffer: suchTreffer, ordner: model.fachOrdner(fuer: fach))
            }
        }
    }

    // MARK: - 2. Tab-Leiste

    /// Beschriftungen und Trennlinie liegen beide im 36er-Innenabstand, damit
    /// die Linie mit den Kartenkanten fluchtet und nicht als durchlaufender
    /// Streifen bis an den Fensterrand läuft.
    private var tabLeiste: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: D.tabAbstand) {
                    ForEach(verfuegbareTabs, id: \.self) { tab in
                        tabKnopf(tab)
                    }
                }
                .padding(.top, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle()
                .fill(D.trennTabs)
                .frame(height: 1)
        }
        .padding(.horizontal, D.inhaltRand)
    }

    private func tabKnopf(_ tab: FachTab) -> some View {
        let aktiv = ausgewaehlterTab == tab
        // Einmal pro Knopf, nicht zweimal: `offeneAbgaben` liest die
        // Abgaben-Cache-Datei von der Platte und dekodiert sie vollständig,
        // und das für jeden Tab bei jedem Rendern der Ansicht. Als `let`
        // einmal berechnet, kostet es statt vier Datei-Reads pro Render nur
        // noch zwei.
        let anzahlOffen = tab == .abgaben ? offeneAbgaben.count : 0
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                ausgewaehlterTab = tab
            }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Text(tab.kurztitel)
                        .font(.system(size: 14, weight: aktiv ? .semibold : .regular, design: .rounded))
                        // Nur die Linie ist blau. Färbt man auch den Text, konkurriert
                        // er mit dem Underline und der aktive Tab wirkt doppelt.
                        .foregroundStyle(aktiv ? D.text : D.text2)
                    if anzahlOffen > 0 {
                        // Als Zahl im Akzent, nicht als Pille – eine Pille wäre
                        // eine zweite Farbfläche im Kopf.
                        Text("\(anzahlOffen)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(D.akzent)
                    }
                }
                .fixedSize()
                .padding(.horizontal, 2)
                .padding(.bottom, 10)
                .overlay(alignment: .bottom) {
                    // Exakt so breit wie das Wort (Overlay der Beschriftung) und
                    // 1px in die graue Linie hinein, damit sie sie überlappt statt
                    // darüber zu stehen.
                    Rectangle()
                        .fill(aktiv ? D.akzent : .clear)
                        .frame(height: 2)
                        .offset(y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tab.rawValue)
    }

    // MARK: - Tab 1: Übersicht

    /// Zwei Spalten im Verhältnis 1,7 : 1. Unterhalb von 760px Breite
    /// stapeln sie sich, damit die Zeilen der Sync-Karte nicht gequetscht
    /// werden – eine Zeile mit Label und Wert braucht ihre Mindestbreite.
    ///
    /// Der Innenabstand sitzt *außerhalb* der Geometrie: sonst würde
    /// `geo.size.width` weiter die volle Breite melden und das 1,7 : 1 würde
    /// über den rechten Rand hinausrechnen.
    private var uebersichtTab: some View {
        GeometryReader { geo in
            // Der Reiter war der einzige der fünf ohne ScrollView: unterhalb
            // von `D.einspaltBreite` stapeln sich die Spalten, der Inhalt
            // wurde dann unten abgeschnitten und war nicht erreichbar.
            ScrollView(.vertical) {
                spalten(breite: geo.size.width)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(.horizontal, D.inhaltRand)
        .padding(.top, D.inhaltRand)
    }

    @ViewBuilder
    private func spalten(breite: CGFloat) -> some View {
        let spaltenAbstand: CGFloat = 16
        if breite >= D.einspaltBreite {
            HStack(alignment: .top, spacing: spaltenAbstand) {
                syncKarte
                    .frame(width: (breite - spaltenAbstand) * 1.7 / 2.7)
                kennzahlSpalte
                    .frame(width: (breite - spaltenAbstand) / 2.7)
            }
        } else {
            VStack(alignment: .leading, spacing: spaltenAbstand) {
                syncKarte
                kennzahlSpalte
            }
        }
    }

    // MARK: - Linke Spalte: Synchronisation

    private var syncKarte: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusPunkt)
                    .frame(width: 8, height: 8)
                Text("Synchronisation")
                    .dLabel()
            }

            Text(statusText)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .tracking(-0.02)
                .foregroundStyle(D.text)
                .lineLimit(1)
                .padding(.top, 8)

            Text(zeitplanText)
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(D.text2)
                .lineLimit(1)
                .padding(.top, 4)

            // Der Container trägt Weiß 8 %, die Zeilen deckend #202227. Dadurch
            // bleiben zwischen den Zeilen genau 1px vom Container sichtbar –
            // das sind die Trennlinien, ohne eine einzige Linie zu zeichnen.
            VStack(spacing: 1) {
                statusZeile("Lädt von") {
                    Text(quellenText)
                        .dZeilenWert()
                }

                statusZeile("Gibt ab bei") {
                    if let abgabeName {
                        Text(abgabeName)
                            .dZeilenWert()
                    } else {
                        // „Nicht festgelegt" ist der Zustand, „Auswählen" der
                        // Weg dorthin – beides in einer Zeile.
                        HStack(spacing: 4) {
                            Text("Nicht festgelegt")
                                .dZeilenWert()
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    ausgewaehlterTab = .regeln
                                }
                            } label: {
                                Text("· Auswählen")
                                    .dLink()
                            }
                            .buttonStyle(.plain)
                            .help("Abgabe-Ort in „Regeln & Sync“ festlegen")
                        }
                    }
                }

                statusZeile("Speicherort") {
                    Button {
                        zeigeOrdnerPicker = true
                    } label: {
                        Text("Ändern …")
                            .dLink()
                    }
                    .buttonStyle(.plain)
                    .help("Anderen Speicherort wählen")
                }
            }
            .background(D.flaecheListe)
            .clipShape(RoundedRectangle(cornerRadius: D.zeilenRadius, style: .continuous))
            .padding(.top, 24)

            Text(pfadAnzeige)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(D.textPfad)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(D.pfadBox, in: RoundedRectangle(cornerRadius: D.pfadRadius, style: .continuous))
                .padding(.top, 12)

            pfadHinweisKarte
                .padding(.top, 12)

            // Bleibt erhalten: der Sync-Verlauf ist die einzige Stelle, die
            // zeigt, welche Dateien der letzte Lauf tatsächlich geschrieben
            // hat. Er erscheint nur, wenn es Einträge gibt.
            if !syncEintraege.isEmpty {
                syncKacheln
                    .padding(.top, 16)
                syncVerlauf
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dKarte(padding: 26)
    }

    /// Eine Zeile der Liste: Label links, Wert rechts, 44 hoch.
    private func statusZeile<Inhalt: View>(_ label: String,
                                           @ViewBuilder inhalt: () -> Inhalt) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .dZeilenLabel()
            Spacer(minLength: 0)
            inhalt()
        }
        .padding(.horizontal, 16)
        .frame(height: D.zeilenHoehe)
        .frame(maxWidth: .infinity)
        .background(D.zeile)
    }

    private var statusPunkt: Color {
        if model.synct(fachId: fach.id) { return D.akzent }
        return syncZaehler.fehler > 0 ? D.statusRot : D.statusGruen
    }

    private var statusText: String {
        if model.synct(fachId: fach.id) { return "Synchronisiert …" }
        return syncZaehler.fehler > 0 ? "Fehler" : "Bereit"
    }

    /// „Kein automatischer Zeitplan eingerichtet" bzw. die Wochentage. Steht
    /// hier unter dem Status und nicht mehr rechts oben mit Uhr-Icon.
    private var zeitplanText: String {
        let tage = WOCHENTAGE_KEYS.filter { !(edit.plan[$0] ?? []).isEmpty }
        if tage.isEmpty { return "Kein automatischer Zeitplan eingerichtet" }
        return "Automatisch: " + tage.map { $0.prefix(2).capitalized }.joined(separator: ", ")
    }

    /// Die Quellen als eine Zeile Text. Mit zwei Quellen stehen beide da –
    /// stillschweigend eine zu verschweigen hieße, eine falsche Angabe zu
    /// machen.
    private var quellenText: String {
        let namen = fach.bindungen.map { bindung in
            model.quelle(fur: bindung.quelle)?.label ?? bindung.quelle
        }
        return namen.isEmpty ? "Nicht festgelegt" : namen.joined(separator: " · ")
    }

    private var abgabeName: String? {
        guard let bindung = fach.abgabeBindung else { return nil }
        return model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.label ?? bindung.abgabe
    }

    /// Pfad mit `~` statt des Benutzerordners – der Name ist an keiner Stelle
    /// Information, ärgert aber, sobald er länger wird als der Rest.
    private var pfadAnzeige: String {
        let pfad = zielText
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if pfad == home { return "~" }
        guard pfad.hasPrefix(home + "/") else { return pfad }
        return "~" + pfad.dropFirst(home.count)
    }

    // MARK: - Rechte Spalte: Kennzahlen

    private var kennzahlSpalte: some View {
        VStack(spacing: 16) {
            kennzahlKarte(
                label: "Sortier-Status",
                wert: "Aktiv",
                zusatz: "\(fach.regeln.folie.count) Folien- / \(fach.regeln.uebung.count) Übungs-Regeln",
                sprung: .regeln
            )
            kennzahlKarte(
                label: "Materialien",
                wert: "\(dateienAnzahl) Dateien",
                zusatz: "\(timelineWochen.count) Semester-Wochen",
                sprung: .dateien
            )
            kennzahlKarte(
                label: "Prüfungen",
                wert: "KlaDaBa",
                zusatz: "Klausuren & Protokolle",
                sprung: .altklausuren
            )
        }
    }

    /// Drei Zeilen: Label, Wert, Zusatz. Ohne Icon-Kreis und ohne Status-Pille –
    /// beides wäre Farbe ohne Information, und die Pille wiederholte nur den
    /// Wert, der direkt darunter steht.
    private func kennzahlKarte(label: String, wert: String, zusatz: String,
                               sprung: FachTab) -> some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                ausgewaehlterTab = sprung
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .dLabel()
                Text(wert)
                    .dKennzahl()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 4)
                Text(zusatz)
                    .dLabel()
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .dKarte(padding: 0)
            .contentShape(RoundedRectangle(cornerRadius: D.kartenRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Öffnet „\(sprung.rawValue)“")
    }

    // MARK: - Tab 2: Dateien & Historie (Timeline in voller Höhe)

    private var dateienTab: some View {
        Group {
            if timelineSichtbar {
                TimelinePanel(
                    pakete: timelinePakete ?? [],
                    laedt: timelinePakete == nil,
                    sucheText: sucheText,
                    termine: model.dashboardTermine.filter { $0.fachName == fach.name },
                    abgaben: model.hatAbgabeZiel(fuer: fach)
                        ? model.gecachteIliasAbgaben(fuer: fach)?.assignments ?? [] : [],
                    folienNachKapitel: $timelineFolienNachKapitel
                )
                    .padding(.horizontal, D.inhaltRand)
                    .padding(.top, D.inhaltRand)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "chart.bar.doc.horizontal")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("Semester-Historie ist deaktiviert")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text("Du kannst die Historie in den Einstellungen aktivieren.")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 3: Abgaben (ILIAS)

    private var abgabenTab: some View {
        ScrollView {
            IliasAbgabePanel(fach: fach) {
                ausgewaehlterTab = .regeln
            }
                .padding(.horizontal, D.inhaltRand)
                .padding(.top, D.inhaltRand)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 4: Altklausuren (KlaDaBa)

    private var altklausurenTab: some View {
        ScrollView {
            AltklausurenPanel(fach: fach, zustand: model.altklausurenZustand(fuer: fach))
                .padding(.horizontal, D.inhaltRand)
                .padding(.top, D.inhaltRand)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 5: Regeln & Einstellungen (macOS Grouped Form)

    private var regelnTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 0. Material-Quellen (1:n) und Abgabe-Ort (1:1) – zwei
                // getrennte Bausteine in zwei getrennten Karten, oben, weil
                // alle Regeln darunter nur auf Material einwirken, das
                // überhaupt erst heruntergeladen wird. Die Trennung ist nicht
                // kosmetisch: die Materialien einer Vorlesung liegen oft auf
                // ILIAS, abgegeben wird über SVN, Daphne, Jupyter oder per
                // Mail an das Tutorat.
                MaterialQuellenKarte(fach: fach)
                AbgabeOrtKarte(fach: fach)

                // 1. Sortier- und Erkennungsregeln (früher zwei separate Karten)
                VStack(alignment: .leading, spacing: 12) {
                    KartenKopf(systemImage: "tray.full.fill",
                               titel: "Sortier- & Erkennungsregeln")

                    Text("Dateien mit diesen Stichworten werden beim Download automatisch in Folien/ oder Übungen/ verschoben, alles andere nach Sonstiges/.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 0) {
                        RegelChipsZeile(
                            icon: "doc.text",
                            titel: "Stichworte für Folien",
                            hinweis: "Treffer wandern nach Folien/ – z. B. Folie, Folien, Skript, Slide.",
                            woerter: $edit.folieWoerter
                        )
                        Divider().opacity(0.3).padding(.leading, 8)

                        RegelChipsZeile(
                            icon: "pencil.and.outline",
                            titel: "Stichworte für Übungen",
                            hinweis: "Treffer wandern nach Uebungen/ – z. B. Übung, Blatt, Aufgabe.",
                            woerter: $edit.uebungWoerter
                        )
                        Divider().opacity(0.3).padding(.leading, 8)

                        RegelChipsZeile(
                            icon: "nosign",
                            titel: "Ausschluss (nach Sonstiges/)",
                            hinweis: "Diese Begriffe überschreiben die beiden Regeln darüber und landen immer in Sonstiges/.",
                            woerter: $edit.ausschlussWoerter
                        )
                        Divider().opacity(0.3).padding(.leading, 8)

                        EigenenOrdnerEditor(eigene: $edit.eigene, belegteNamen: belegteZielordner, markiereDirty: markiereDirty)
                        Divider().opacity(0.3).padding(.leading, 8)

                        RegelChipsZeile(
                            icon: "calendar.badge.clock",
                            titel: "Abgabe- & Fristenerkennung",
                            hinweis: "Worte, nach denen das Abgabedatum im PDF steht (z. B. „Abgabe“ oder „Deadline“). Wird vor Regex und KI bevorzugt.",
                            woerter: $edit.abgabeWoerter
                        )
                    }
                    .liquidGlassGruppe()
                }
                .liquidGlassCard(padding: D.kartenInnenrand)

                // 2. Automatischer Sync-Zeitplan
                VStack(alignment: .leading, spacing: 12) {
                    KartenKopf(systemImage: "clock.arrow.2.circlepath",
                               titel: "Sync-Zeitplan")

                    Text(model.autoSyncInfo)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    PlanEditor(plan: $edit.plan, onAenderung: speicherePlanSofort)
                }
                .liquidGlassCard(padding: D.kartenInnenrand)

                // 3. Zielordner – kanonischer Ort für die Ablage-Einstellung
                VStack(alignment: .leading, spacing: 12) {
                    KartenKopf(systemImage: "folder.fill",
                               titel: "Zielordner auf der Festplatte")

                    Text("Folien/, Uebungen/ und Sonstiges/ entstehen direkt in diesem Verzeichnis.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    pfadHinweisKarte

                    VStack(alignment: .leading, spacing: 8) {
                        Text(zielText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 8) {
                            Button("Auswählen …") {
                                zeigeOrdnerPicker = true
                            }
                            .controlSize(.small)
                            .help("Anderen Zielordner wählen")

                            if fach.pfad != nil {
                                Button("Zurücksetzen") {
                                    frageNachVerschieben(neu: "")
                                }
                                .controlSize(.small)
                                .help("Auf den Standardpfad aus den Einstellungen zurücksetzen")
                            }

                            Spacer()
                        }
                    }
                }
                .liquidGlassCard(padding: D.kartenInnenrand)
            }
            .padding(.horizontal, D.inhaltRand)
            .padding(.top, D.inhaltRand)
        }
    }

    // MARK: - Grafischer Sync-Verlauf

    private struct SyncEintrag: Identifiable {
        let id = UUID()
        let status: SyncStatus
        let name: String
    }

    private enum SyncStatus {
        case neu, aktualisiert, uebersprungen, fehler

        var symbol: String {
            switch self {
            case .neu: return "arrow.down.circle.fill"
            case .aktualisiert: return "arrow.triangle.2.circlepath.circle.fill"
            case .uebersprungen: return "minus.circle.fill"
            case .fehler: return "xmark.circle.fill"
            }
        }

        var farbe: Color {
            switch self {
            case .neu: return .green
            case .aktualisiert: return .blue
            case .uebersprungen: return .orange
            case .fehler: return .red
            }
        }

        var kurz: String {
            switch self {
            case .neu: return "neu"
            case .aktualisiert: return "aktualisiert"
            case .uebersprungen: return "übersprungen"
            case .fehler: return "fehler"
            }
        }
    }

    private struct SyncZaehler {
        var neu = 0
        var aktualisiert = 0
        var uebersprungen = 0
        var fehler = 0
    }

    private var syncZaehler: SyncZaehler {
        syncEintraege.reduce(into: SyncZaehler()) { z, eintrag in
            switch eintrag.status {
            case .neu: z.neu += 1
            case .aktualisiert: z.aktualisiert += 1
            case .uebersprungen: z.uebersprungen += 1
            case .fehler: z.fehler += 1
            }
        }
    }

    private var syncKacheln: some View {
        let z = syncZaehler
        return HStack(spacing: 8) {
            SyncKachel(icon: "arrow.down.circle.fill", farbe: .green, zahl: z.neu, label: "Neu")
            SyncKachel(icon: "arrow.triangle.2.circlepath.circle.fill", farbe: .blue, zahl: z.aktualisiert, label: "Aktualisiert")
            SyncKachel(icon: "minus.circle.fill", farbe: .orange, zahl: z.uebersprungen, label: "Übersprungen")
            SyncKachel(icon: "xmark.circle.fill", farbe: .red, zahl: z.fehler, label: "Fehler")
        }
    }

    private var syncVerlauf: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(syncEintraege.reversed()) { eintrag in
                    HStack(spacing: 8) {
                        Image(systemName: eintrag.status.symbol)
                            .font(.system(size: 11))
                            .foregroundStyle(eintrag.status.farbe)
                        Text(eintrag.name)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(eintrag.status.kurz)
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
            .padding(10)
        }
        .frame(maxHeight: 180)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(D.randKarte, lineWidth: 0.5)
        )
    }

    private func parseSyncZeile(_ zeile: String) -> SyncEintrag? {
        guard zeile.hasPrefix("  [") else { return nil }
        let inhalt = String(zeile.dropFirst(3))
        guard let end = inhalt.firstIndex(of: "]") else { return nil }
        let marker = String(inhalt[..<end])
        let rest = String(inhalt[inhalt.index(after: end)...]).trimmingCharacters(in: .whitespaces)

        switch marker {
        case "ok", "neu":
            return SyncEintrag(status: .neu, name: syncDateiname(aus: rest, marker: marker))
        case "version":
            return SyncEintrag(status: .aktualisiert, name: syncVersionDatei(aus: rest) ?? rest)
        case "überspringen":
            var name = rest
            if let c = rest.range(of: ": ") {
                name = String(rest[c.upperBound...])
            }
            return SyncEintrag(status: .uebersprungen, name: name)
        case "fehler":
            return SyncEintrag(status: .fehler, name: rest)
        default:
            return nil
        }
    }

    private func syncDateiname(aus rest: String, marker: String) -> String {
        var name = rest
        if let pfeil = rest.range(of: " ->"), marker == "neu" {
            name = String(rest[..<pfeil.lowerBound]).trimmingCharacters(in: .whitespaces)
        } else if let klammer = rest.range(of: " ("), marker == "ok" {
            name = String(rest[..<klammer.lowerBound])
        }
        return name
    }

    private func syncVersionDatei(aus rest: String) -> String? {
        AppModel.versionsDateiname(rest)
    }

    private func starteSuche(_ text: String? = nil) {
        let begriff = (text ?? sucheText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !begriff.isEmpty else {
            suchTask?.cancel()
            suchtLaeuft = false
            zeigeSuchPopover = false
            return
        }
        suchSuche = begriff
        suchtLaeuft = true
        zeigeSuchPopover = true
        let ordner = model.fachOrdner(fuer: fach)
        // Bug 94: Ein früherer, langsamerer Suchlauf darf das neuere
        // Ergebnis nicht mehr überschreiben – also vor jedem Neustart
        // abbrechen und nur noch den jeweils letzten schreiben lassen.
        suchTask?.cancel()
        suchTask = Task {
            let worker = Task.detached(priority: .userInitiated) {
                SuchService.geteilt.begriffeSuche(in: ordner, begriff: begriff)
            }
            let ergebnisse = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            suchTreffer = ergebnisse
            suchtLaeuft = false
        }
    }

    private func markiereDirty() {
        guard !edit.uebernehmeGerade else { return }
        edit.editZaehler += 1
        edit.ungespeichert = true
    }

    private func uebernehmeNeu(_ neuerFach: Fach) {
        edit.uebernehmeGerade = true
        edit.folieWoerter = neuerFach.regeln.folie
        edit.uebungWoerter = neuerFach.regeln.uebung
        edit.ausschlussWoerter = neuerFach.regeln.ausschluss
        edit.abgabeWoerter = neuerFach.extraktion?.suchbegriffe ?? []
        edit.eigene = neuerFach.regeln.eigene
        edit.plan = neuerFach.plan
        // Bug 91: Die Schutzflagge muss stehen bleiben, bis SwiftUI die
        // .onChange-Handler der geänderten Felder ausgeliefert hat – synchron
        // zurückgesetzt sahen die Handler sie nie und markierten jede
        // Übernahme als fremde Bearbeitung.
        DispatchQueue.main.async {
            self.edit.uebernehmeGerade = false
            self.edit.ungespeichert = false
        }
    }

    private func speichern(kette: (() -> Void)? = nil) {
        var args = [
            "fach", "set-all", "--id", "\(fach.id)",
            "--folie", edit.folieWoerter.joined(separator: ", "),
            "--uebung", edit.uebungWoerter.joined(separator: ", "),
            "--ausschluss", edit.ausschlussWoerter.joined(separator: ", "),
            "--woerter", edit.abgabeWoerter.joined(separator: ", "),
        ]
        // Eigene Ordner als JSON
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            if let data = try? encoder.encode(edit.eigene),
               let json = String(data: data, encoding: .utf8) {
                args += ["--eigene-json", json]
            }
        }
        for tag in WOCHENTAGE_KEYS {
            args += ["--\(tag)", (edit.plan[tag] ?? []).joined(separator: ", ")]
        }
        let zaehlerBeimStart = edit.editZaehler
        let gespeicherterPlan = edit.plan
        let planGeaendert = edit.plan != fach.plan
        model.runFach(args, beiErfolg: {
            if planGeaendert {
                model.markiereAutoSyncSlotsErledigt(fachId: fach.id, plan: gespeicherterPlan)
            }
            if edit.editZaehler == zaehlerBeimStart {
                edit.ungespeichert = false
            }
            kette?()
        })
    }

    private func speicherePlanSofort() {
        planSpeicherTimer?.invalidate()
        planSpeicherTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
            Task { @MainActor in
                self.speichern()
            }
        }
    }

    private func sync() {
        let id = fach.id
        syncEintraege = []
        // Ein alter Rückräum-Task würde den frischen Verlauf wegräumen.
        syncZuruecksetzen?.cancel()
        speichern {
            self.model.syncFach(id: id, onLine: { zeile in
                if let eintrag = self.parseSyncZeile(zeile) {
                    self.syncEintraege.append(eintrag)
                }
            }, completion: { _ in
                self.planeSyncZuruecksetzen()
            })
        }
    }

    /// Lässt den Sync-Verlauf noch eine Minute stehen und räumt ihn dann ab.
    ///
    /// Nach dem Sync ist die Liste das Erste, was man lesen will; für immer
    /// im Weg stehen darf sie danach nicht. Ein neuer Sync hebt das auf.
    private func planeSyncZuruecksetzen() {
        syncZuruecksetzen?.cancel()
        syncZuruecksetzen = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self.syncEintraege = []
        }
    }

    private func ladeTimeline() {
        let fach = self.fach
        let engine = self.model.engine
        let folienNachKapitel = timelineFolienNachKapitel
        // Bug 93: Einen noch laufenden Scan abbrechen, bevor ein neuer startet.
        timelineTask?.cancel()
        let task = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let wochen = TimelineScanner.scan(fach: fach, engine: engine)
            let ordner = TimelineScanner.fachOrdner(fach: fach, engine: engine)
                .appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
            let pakete = TimelinePaket.gruppiere(wochen, uebungsordner: ordner, folienNachKapitel: folienNachKapitel)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.timelineWochen = wochen
                self.timelinePakete = pakete
            }
        }
        timelineTask = task
    }
}

// MARK: - UI Bausteine (Liquid Glass & Apple Native)
private struct SyncKachel: View {
    let icon: String
    let farbe: Color
    let zahl: Int
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(farbe)
            Text("\(zahl)")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(farbe.opacity(0.2), lineWidth: 0.8)
        )
    }
}
