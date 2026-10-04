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
            eigene.remove(at: index)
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
                        .fill(hovered ? Color.primary.opacity(0.05) : Color.clear)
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
                    .background(.ultraThinMaterial, in: Capsule())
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
                .background(.ultraThinMaterial, in: Capsule())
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
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    /// Akzentfarbe der Tab-Leiste (aktiver Text + Unterstrich). In beiden
    /// Farbmodi lesbar – der Kopf hat keinen Material-Hintergrund mehr, auf
    /// dem ein weißer Text im Light Mode verschwände.
    private static let tabAkzent = Color(red: 0.15, green: 0.58, blue: 1.0)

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
    @State private var zeigeSuchPopover = false
    @State private var planSpeicherTimer: Timer?
    @State private var timelineWochen: [TimelineWoche] = []
    @State private var timelineSichtbar = AppEinstellungen.timelineAnzeigen
    @State private var cacheUpdateTrigger = UUID()
    @State private var idKopiert = false
    // Doppelklick auf die Überschrift benennt das Fach um.
    @State private var nameWirdBearbeitet = false
    @State private var neuerName: String = ""
    @FocusState private var nameFeldFokus: Bool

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

    private var naechsteAbgabe: IliasAssignmentEntry? {
        offeneAbgaben.first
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
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Speicherort nicht geändert")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.orange)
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
            .background(Color.orange.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.25))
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
            // 1. Header (Titel, Website, Aktionen & Tabs)
            VStack(alignment: .leading, spacing: 14) {
                kopfBereich
                tabLeiste
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 6)

            // 2. Aktiver Tab-Inhalt (Pin to top!)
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
        .background {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea(edges: .top)
        }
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
        .fileImporter(isPresented: $zeigeOrdnerPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                frageNachVerschieben(neu: url.path)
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
            planSpeicherTimer?.invalidate()
            planSpeicherTimer = nil
            speichern()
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

    // MARK: - 1. Kopfbereich (Apple Native Hero Header)

    private var kopfBereich: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 10) {
                    // Klick auf den Namen benennt um – wie in Finder/Notizen.
                    if nameWirdBearbeitet {
                        TextField("Name", text: $neuerName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .focused($nameFeldFokus)
                            .onSubmit { umbenennenUebernehmen() }
                            .onExitCommand { nameBearbeitungAbbrechen() }
                    } else {
                        Text(fach.name)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { nameBearbeitungStarten() }
                            .help("Doppelklicken zum Umbenennen – auch im Rechtsklick-Menü der Seitenleiste. Der Download-Ordner wandert mit.")
                    }

                    quelleBadge
                }

                if let browserURL {
                    Text(browserURL.host ?? browserURL.absoluteString)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help("Fachseite – öffnen über das Menü „···“ neben der Suche")
                }
            }

            Spacer()

            // Aktionen rechts: Suche, Überlauf-Menü, primäre Sync-Aktion
            HStack(spacing: 8) {
                suchFeld
                aktionsMenue
                syncButton
            }
        }
    }

    private var syncButton: some View {
        Button {
            sync()
        } label: {
            HStack(spacing: 5) {
                if model.syncRunning {
                    ProgressView().controlSize(.small)
                        .frame(width: 45)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .bold))
                    Text("Sync")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(red: 0.1, green: 0.48, blue: 1.0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: Color(red: 0.1, green: 0.48, blue: 1.0).opacity(0.45), radius: 6, y: 1)
        }
        .buttonStyle(.plain)
        .disabled(model.syncRunning)
        .help("Fach synchronisieren und neu sortieren")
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
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 22)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Weitere Aktionen")
    }

    // Removed: kopiereID() helper (no longer exposing the ID at the top)

    /// Badge mit Name und Symbol der Quelle – kommt aus dem Quellen-Plugin,
    /// damit eine neu ergänzte Quelle ohne App-Update korrekt beschriftet ist.
    private var quelleBadge: some View {
        Group {
            if let eintrag = model.quelle(fuer: fach) {
                HStack(spacing: 4) {
                    Image(systemName: eintrag.symbol)
                        .font(.system(size: 9, weight: .bold))
                    Text(eintrag.label)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(Quellen.farbe(eintrag.farbe))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Quellen.farbe(eintrag.farbe).opacity(0.15), in: Capsule())
                .overlay(Capsule().stroke(Quellen.farbe(eintrag.farbe).opacity(0.3), lineWidth: 0.5))
            }
        }
    }

    private var suchFeld: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Dateien & PDFs suchen …", text: $sucheText)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .rounded))
                .frame(width: 150)
                .onSubmit { starteSuche() }

            if suchtLaeuft {
                ProgressView().controlSize(.mini)
            } else if !sucheText.isEmpty {
                Button {
                    sucheText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        .help("Enter startet Volltextsuche in PDFs & Dateinamen")
        .popover(isPresented: $zeigeSuchPopover, arrowEdge: .bottom) {
            if let suchbegriff = suchSuche {
                FachSucheErgebnisView(suchbegriff: suchbegriff, treffer: suchTreffer, ordner: model.fachOrdner(fuer: fach))
            }
        }
    }

    // MARK: - 2. Underline-Tab-Leiste (Apple Style wie Screenshot 1 & 3)

    private var tabLeiste: some View {
        // Kein festes Breitenmaß: die Leiste wächst mit ihren Beschriftungen mit
        // und scrollt nur, wenn das Fenster wirklich zu schmal ist. Eine feste
        // Breite hätte die Texte shrinking – und damit unlesbar – gemacht.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(verfuegbareTabs, id: \.self) { tab in
                    let aktiv = ausgewaehlterTab == tab
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            ausgewaehlterTab = tab
                        }
                    } label: {
                        VStack(spacing: 7) {
                            HStack(spacing: 5) {
                                Text(tab.kurztitel)
                                    .font(.system(size: 14, weight: aktiv ? .semibold : .regular, design: .rounded))
                                    // `fixedSize` verbietet das Beschneiden und
                                    // Herunterskalieren – die Leiste darf
                                    // scrollen, der Text darf nicht leiden.
                                    .fixedSize()
                                    .foregroundStyle(aktiv ? Self.tabAkzent : Color.secondary)

                                if tab == .abgaben && offeneAbgaben.count > 0 {
                                    Text("\(offeneAbgaben.count)")
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange, in: Capsule())
                                }
                            }

                            // Indikator-Unterstrich
                            RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                                .fill(aktiv ? Self.tabAkzent : Color.clear)
                                .frame(height: 2.5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tab.rawValue)
                }
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Tab 1: Übersicht (Glanceable Apple Dashboard)

    private var uebersichtTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 3 Liquid Glass Metric-Kacheln
                HStack(spacing: 12) {
                    // Kachel 1: Abgabe-Status – nur wenn wirklich abgegeben
                    // wird. Der Reiter existiert auch ohne Abgabe-Ort (dort
                    // richtet man ihn ein), aber „Alle Blätter abgegeben ✓"
                    // wäre dann eine Behauptung, die niemand belegen kann.
                    if model.hatAbgabeZiel(fuer: fach) {
                        QuickMetricCard(
                            icon: "tray.and.arrow.up.fill",
                            iconColor: offeneAbgaben.isEmpty ? .green : .orange,
                            title: "Nächste Frist",
                            value: naechsteAbgabe?.title ?? "Keine offenen",
                            subtitle: naechsteAbgabe?.deadlineStr ?? "Alle Blätter abgegeben ✓",
                            badgeText: offeneAbgaben.isEmpty ? "Erledigt" : "Offen (\(offeneAbgaben.count))",
                            badgeColor: offeneAbgaben.isEmpty ? .green : .orange
                        ) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                ausgewaehlterTab = .abgaben
                            }
                        }
                    } else {
                        QuickMetricCard(
                            icon: "slider.horizontal.3",
                            iconColor: .teal,
                            title: "Sortier-Status",
                            value: "Aktiv",
                            subtitle: "\(fach.regeln.folie.count) Folien- / \(fach.regeln.uebung.count) Übungs-Regeln",
                            badgeText: "Bereit",
                            badgeColor: .teal
                        ) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                ausgewaehlterTab = .regeln
                            }
                        }
                    }

                    // Kachel 2: Vorlesungsmaterial
                    QuickMetricCard(
                        icon: "folder.fill",
                        iconColor: .blue,
                        title: "Materialien",
                        value: "\(dateienAnzahl) Dateien",
                        subtitle: "\(timelineWochen.count) Semester-Wochen",
                        badgeText: "Lokal",
                        badgeColor: .blue
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            ausgewaehlterTab = .dateien
                        }
                    }

                    // Kachel 3: Altklausuren
                    QuickMetricCard(
                        icon: "graduationcap.fill",
                        iconColor: .purple,
                        title: "Prüfungen",
                        value: "KlaDaBa",
                        subtitle: "Klausuren & Protokolle",
                        badgeText: "Verfügbar",
                        badgeColor: .purple
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            ausgewaehlterTab = .altklausuren
                        }
                    }
                }

                // Statuskarte: Synchronisation + lokaler Speicherort.
                // Bewusst ohne Buttons – die Aktionen liegen im Kopf-Menü und
                // im Regeln-Tab. Hier steht nur der Zustand zum Ablesen.
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 12) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(model.syncRunning ? Color.orange : Color.green)
                                .frame(width: 8, height: 8)
                            Text(model.syncRunning ? "Synchronisation läuft …" : "Synchronisation bereit")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                                .fixedSize()
                        }

                        Spacer(minLength: 12)

                        Label {
                            Text(aktiveTagePlanText)
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "clock.arrow.2.circlepath")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("Automatischer Sync-Zeitplan – anpassen im Tab „Regeln & Sync“")
                    }

                    Divider()
                        .opacity(0.3)

                    // Klartext statt Fachbegriff. „Anbindung" sagt dem Nutzer
                    // nichts, und die Plaketten-Kette „A → B" liest sich wie ein
                    // Ablauf, obwohl Quelle und Abgabe-Ort zwei unabhängige
                    // Einstellungen sind. Zwei beschriftete Zeilen – „lädt von"
                    // und „gibt ab bei" – sagen genau das.
                    VStack(alignment: .leading, spacing: 8) {
                        statusZeile(symbol: "arrow.down.circle.fill", titel: "Lädt von") {
                            if fach.bindungen.isEmpty {
                                Text("keine Quelle gewählt")
                                    .font(.system(size: 12, design: .rounded))
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(fach.bindungen.prefix(2)) { bindung in
                                    statusPlakete(
                                        systemImage: model.quelle(fur: bindung.quelle)?.symbol ?? "arrow.down.circle",
                                        text: model.quelle(fur: bindung.quelle)?.label ?? bindung.quelle,
                                        tint: Quellen.farbe(model.quelle(fur: bindung.quelle)?.farbe ?? "gray"))
                                }
                            }
                        }

                        statusZeile(symbol: "tray.and.arrow.up.fill", titel: "Gibt ab bei") {
                            if let bindung = fach.abgabeBindung {
                                statusPlakete(
                                    systemImage: model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.symbol
                                        ?? "tray.and.arrow.up",
                                    text: model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.label
                                        ?? bindung.abgabe,
                                    tint: Quellen.farbe(model.abgabeorte.first { $0.abgabe == bindung.abgabe }?.farbe
                                        ?? "orange"))
                            } else {
                                Text("nichts – Abgabe-Ort in „Regeln & Sync“ wählen")
                                    .font(.system(size: 12, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Divider()
                        .opacity(0.3)

                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("Lokaler Speicherort")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            zeigeOrdnerPicker = true
                        } label: {
                            Label("Ändern …", systemImage: "folder")
                        }
                        .controlSize(.small)
                        .help("Anderen Speicherort wählen")
                    }

                    Text(zielText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                        pfadHinweisKarte

                    if !syncEintraege.isEmpty {
                        Divider()
                            .opacity(0.3)
                        syncKacheln
                        syncVerlauf
                    }

                }
                .liquidGlassCard(cornerRadius: 14, padding: 16)
            }
            .padding(24)
        }
    }

    private var aktiveTagePlanText: String {
        let tage = WOCHENTAGE_KEYS.filter { !(edit.plan[$0] ?? []).isEmpty }
        if tage.isEmpty { return "Kein automatischer Sync-Zeitplan konfiguriert" }
        return "Automatischer Sync: " + tage.map { $0.prefix(2).capitalized }.joined(separator: ", ")
    }

    /// Eine Zeile der Statuskarte: festes Label links, Plaketten dahinter. Die
    /// feste Labelbreite hält die Werte in einer Spalte – ohne sie springt der
    /// Wert beim Wechsel zwischen einer und zwei Quellen nach links.
    private func statusZeile<Inhalt: View>(symbol: String, titel: String,
                                           @ViewBuilder inhalt: () -> Inhalt) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label {
                Text(titel)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
            } icon: {
                Image(systemName: symbol)
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .frame(width: 96, alignment: .leading)

            inhalt()

            Spacer(minLength: 0)
        }
    }

    /// Wert-Plakette der Statuskarte (Quelle bzw. Abgabe-Ort).
    private func statusPlakete(systemImage: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, design: .rounded))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.12)))
    }

    // MARK: - Tab 2: Dateien & Historie (Timeline in voller Höhe)

    private var dateienTab: some View {
        Group {
            if timelineSichtbar {
                TimelinePanel(wochen: timelineWochen, sucheText: sucheText)
                    .padding(20)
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
                .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 4: Altklausuren (KlaDaBa)

    private var altklausurenTab: some View {
        ScrollView {
            AltklausurenPanel(fach: fach, zustand: model.altklausurenZustand(fuer: fach))
                .padding(20)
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
                               tint: .blue,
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
                .liquidGlassCard(cornerRadius: 14, padding: 18)

                // 2. Automatischer Sync-Zeitplan
                VStack(alignment: .leading, spacing: 12) {
                    KartenKopf(systemImage: "clock.arrow.2.circlepath",
                               tint: .green,
                               titel: "Sync-Zeitplan")

                    Text(model.autoSyncInfo)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    PlanEditor(plan: $edit.plan, onAenderung: speicherePlanSofort)
                }
                .liquidGlassCard(cornerRadius: 14, padding: 18)

                // 3. Zielordner – kanonischer Ort für die Ablage-Einstellung
                VStack(alignment: .leading, spacing: 12) {
                    KartenKopf(systemImage: "folder.fill",
                               tint: .teal,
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
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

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
                .liquidGlassCard(cornerRadius: 14, padding: 18)
            }
            .padding(24)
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
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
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
        for teil in rest.split(separator: " ") where teil.hasPrefix("datei=") {
            return String(teil.dropFirst("datei=".count))
        }
        return nil
    }

    private func starteSuche(_ text: String? = nil) {
        let begriff = (text ?? sucheText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !begriff.isEmpty else {
            zeigeSuchPopover = false
            return
        }
        suchSuche = begriff
        suchtLaeuft = true
        zeigeSuchPopover = true
        let ordner = model.fachOrdner(fuer: fach)
        Task {
            let ergebnisse = await Task.detached(priority: .userInitiated) {
                SuchService().begriffeSuche(in: ordner, begriff: begriff)
            }.value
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
        edit.uebernehmeGerade = false
        edit.ungespeichert = false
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
        if !edit.eigene.isEmpty {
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
        model.runFach(args) {
            if edit.editZaehler == zaehlerBeimStart {
                edit.ungespeichert = false
            }
            kette?()
        }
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
        Task.detached(priority: .utility) {
            let wochen = TimelineScanner.scan(fach: fach, engine: engine)
            await MainActor.run {
                self.timelineWochen = wochen
            }
        }
    }
}

// MARK: - UI Bausteine (Liquid Glass & Apple Native)

private struct QuickMetricCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let value: String
    let subtitle: String?
    let badgeText: String?
    let badgeColor: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    ZStack {
                        Circle()
                            .fill(iconColor.opacity(0.12))
                            .frame(width: 28, height: 28)
                        Image(systemName: icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(iconColor)
                    }

                    Spacer()

                    if let badgeText, let badgeColor {
                        Text(badgeText)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(badgeColor.opacity(0.2), lineWidth: 0.5))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12, padding: 12, interaktiv: true)
        }
        .buttonStyle(.plain)
    }
}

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
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(farbe.opacity(0.2), lineWidth: 0.8)
        )
    }
}
