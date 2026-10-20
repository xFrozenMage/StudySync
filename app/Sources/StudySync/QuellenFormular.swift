import SwiftUI
import AppKit

/// Bausteine des Quellen-Formulars – benutzt von „Fach hinzufügen“ **und**
/// von „Quelle hinzufügen“ im Quellen-Fenster.
///
/// Der Grund für die eigene Datei ist ein Bug, kein Geschmack: Das Fenster
/// „Quelle hinzufügen“ hatte das Kurs-Feld als nacktes `TextField` mit
/// `Kurs-ID` und das Link-Feld ohne die Material-Optik des großen Dialogs.
/// Dieselbe Quelle sah dadurch an zwei Stellen verschieden aus, und die
/// Kursauswahl ohne Suchfeld war bei mehreren hundert Kursen unbrauchbar.
/// Jetzt gibt es eine Implementierung – die des Hinzufügen-Dialogs.
///
/// Die Höhen für beide Dialoge liegen hier ebenfalls, weil sie dieselbe Zahl
/// brauchen. Ein Dialog, der seine Höhe aus dem Bildschirm rechnet, und einer,
/// der eine feste Vorgabe nimmt, hätten auf einem kleinen Bildschirm zwei
/// verschiedene Enden: einer schneidet ab, der andere wirkt verloren.
enum QuellenDialog {
    /// Wie hoch die Dialoge auf diesem Bildschirm werden dürfen.
    ///
    /// Nach oben greift eine Obergrenze: Auf einem sehr großen Bildschirm wäre
    /// ein Dialog, der die ganze Höhe nutzt, ein Schrank mit einem Feld darin.
    /// Nach unten ist es der sichtbare Bereich minus etwas Luft, plus eine
    /// Untergrenze, unter der das Formular unbrauchbar wird.
    static var hoeheImFenster: CGFloat {
        let sichtbar = NSScreen.main?.visibleFrame.height ?? 900
        return min(750, max(470, sichtbar - 140))
    }

    /// Höhe des Formularteils – die Kursliste oder die Link-Felder.
    ///
    /// Fest, weil ILIAS ein Kurs-Dropdown zeigt und die anderen Quellen ein
    /// Link-Feld: Ohne festen Rahmen wäre der Bereich unterschiedlich hoch und
    /// der Dialog spränge beim Wechsel der Quellen-Chips.
    static let formularHoehe: CGFloat = 280
}

/// Die Quellen als umbrechende Chips. Auswahl über Binding, damit beide
/// Dialoge dieselbe Auswahl-Logik teilen.
struct QuellenChipAuswahl: View {
    let quellen: [QuellenEintrag]
    @Binding var auswahl: String
    /// Quellen, die an diesem Fach schon hängen. Für ILIAS ist das der Grund,
    /// den Chip zu sperren: ein zweiter ILIAS-Kurs hätte keine Bedeutung,
    /// außer dass die Frage entsteht, welcher davon der Abgabe-Kurs ist.
    var belegteQuellen: Set<String> = []

    /// Gesperrt, weil die Quelle schon angehängt ist. Andere Quellen dürfen
    /// mehrfach vorkommen (zwei Webseiten, zwei Repositories) – das ist der
    /// Grund für diese Liste überhaupt.
    ///
    /// Steht hier `static`, weil die Aufrufer dieselbe Frage auch ohne Chip
    /// stellen müssen: „Kann ich diese Quelle hier überhaupt wählen?" Wer die
    /// Regel im Dialog doppelt aufschreibt, sperrt irgendwann an einer Stelle
    /// den Chip und lässt an der anderen das Formular stehen.
    static func gesperrt(_ quelle: String, belegteQuellen: Set<String>) -> Bool {
        quelle == "ilias" && belegteQuellen.contains("ilias")
    }

    private func gesperrt(_ eintrag: QuellenEintrag) -> Bool {
        Self.gesperrt(eintrag.quelle, belegteQuellen: belegteQuellen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Quelle")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(D.text2)
            FlowLayout {
                ForEach(quellen) { eintrag in
                    chip(eintrag)
                }
            }
        }
    }

    private func chip(_ eintrag: QuellenEintrag) -> some View {
        let gewaehlt = eintrag.quelle == auswahl
        let zu = gesperrt(eintrag)
        return Button {
            auswahl = eintrag.quelle
        } label: {
            HStack(spacing: 5) {
                Image(systemName: eintrag.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(eintrag.label)
                    .font(.system(size: 12, weight: gewaehlt ? .semibold : .regular,
                                  design: .rounded))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background {
                Capsule().fill(zu
                    ? D.flaecheListe
                    : (gewaehlt
                       ? Quellen.farbe(eintrag.farbe).opacity(0.18)
                       : D.flaecheListe))
            }
            .overlay {
                Capsule().stroke(gewaehlt
                    ? Quellen.farbe(eintrag.farbe).opacity(0.55)
                    : D.randKarte, lineWidth: 1)
            }
            .opacity(zu ? 0.45 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(zu)
        .help(zu ? "ILIAS ist diesem Fach bereits als Quelle zugeordnet – "
                    + "ein zweiter ILIAS-Kurs ist nicht möglich."
                  : eintrag.label)
    }
}

/// Das Kurs-Dropdown: Suchfeld plus Trefferliste, nach der Auswahl die
/// Zusammenfassung.
///
/// Bewusst fest in der Höhe: ILIAS zeigt ein Kurs-Dropdown, die anderen
/// Quellen ein Link-Feld – ohne festen Rahmen springt der ganze Dialog beim
/// Wechsel des Quellen-Chips.
struct KursAuswahl: View {
    let kurse: [Kurs]
    @Binding var auswahl: Kurs.ID?
    @Binding var suche: String
    var hoehe: CGFloat = 232

    /// Groß-/Kleinschreibung und Umlaute sind egal, weil ILIAS-Kursnamen
    /// maschinell sind („Technische Informatik | SoSe 26“) und der Nutzer
    /// „informatik“ tippt. Die Liste ist bei mehreren hundert Kursen lang –
    /// deshalb werden nur die ersten 60 gezeigt.
    private var treffer: [Kurs] {
        let suchbegriff = suche
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let passend = suchbegriff.isEmpty
            ? kurse
            : kurse.filter {
                $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                locale: .current).contains(suchbegriff)
            }
        return Array(passend.prefix(60))
    }

    private var gewaehlterKurs: Kurs? {
        guard let id = auswahl else { return nil }
        return kurse.first { $0.id == id }
    }

    var body: some View {
        Group {
            if gewaehlterKurs != nil {
                auswahlZeile
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    suchZeile
                    trefferFlaeche
                }
            }
        }
        .frame(height: hoehe, alignment: .top)
    }

    /// Die Liste unter dem Suchfeld. Feste Höhe, damit sie beim Tippen nicht
    /// wächst oder schrumpft – der Dialog soll an seiner Stelle bleiben.
    private var trefferFlaeche: some View {
        Group {
            if kurse.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 28))
                        .foregroundStyle(D.text2)
                    Text("Noch keine Kursliste gespeichert.\nKlicke unten auf „Kurse aktualisieren“.")
                        .font(.system(size: 12, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(D.text2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if treffer.isEmpty {
                Text("Kein Kurs für „\(suche)“ gefunden.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(D.text2)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                trefferListe
            }
        }
        .frame(height: hoehe - 38)
        .background(D.flaecheListe,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(D.randKarte, lineWidth: 1))
    }

    private var suchZeile: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(D.text2)
            TextField("Kurs suchen, z. B. „Informatik“", text: $suche)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(D.text)
            if !suche.isEmpty {
                Button {
                    suche = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(D.text2)
                }
                .buttonStyle(.plain)
                .help("Suche leeren")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(D.randKarte, lineWidth: 1))
    }

    /// Nach der Auswahl: der ganze Formularbereich wird zur Zusammenfassung.
    /// Sie nimmt dieselbe Höhe ein wie Suchfeld plus Liste, damit der Dialog
    /// beim Klick auf einen Kurs nicht springt.
    private var auswahlZeile: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(D.statusGruen)
                Text(gewaehlterKurs?.name ?? "")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Button("Ändern") {
                    auswahl = nil
                    suche = ""
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(D.statusRot)
                .help("Anderen Kurs wählen")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if let id = auswahl {
                Text("Kurs-ID \(id)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(D.text2)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(D.statusGruen.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(D.statusGruen.opacity(0.3), lineWidth: 0.8))
    }

    private var trefferListe: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(treffer) { kurs in
                    trefferZeile(kurs)
                }
            }
            .padding(.vertical, 3)
        }
    }

    private func trefferZeile(_ kurs: Kurs) -> some View {
        Button {
            auswahl = kurs.id
            suche = ""
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "book.closed")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(D.text2)
                    .frame(width: 18)
                Text(kurs.name)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(D.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text("#\(kurs.id)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(D.text2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Diesen Kurs wählen") { auswahl = kurs.id; suche = "" }
        }
    }
}

/// Warum „Kurse aktualisieren" nicht geklappt hat – direkt unter der Liste.
///
/// Ein Alert am Hauptfenster taucht auf macOS erst auf, wenn das Sheet
/// geschlossen ist. Genau deshalb sah der Klick für den Nutzer wie „lädt und
/// dann nichts" aus. Diese Zeile gehört deshalb in beide Sheets, in denen der
/// Knopf sitzt (Fach hinzufügen und Quelle anhängen).
struct KursFehlerZeile: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(D.statusRot)
            Text(text)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(D.statusRot)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kursliste konnte nicht geladen werden: \(text)")
    }
}

/// Ein beschriftetes Eingabefeld in der Optik des Hinzufügen-Dialogs.
///
/// `Text` statt `Label`, weil die Beschriftung über dem Feld steht – so sieht
/// das Formular in beiden Dialogen gleich aus.
struct QuellenFeld: View {
    let titel: String
    var platzhalter: String?
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(titel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(D.text2)
            TextField(platzhalter ?? titel, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(D.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(D.randKarte, lineWidth: 1))
        }
    }
}

/// Der Hinweistext unter dem Formular: ob die Quelle ohne Anmeldung geht.
struct QuellenHinweis: View {
    let quelle: QuellenEintrag

    var body: some View {
        Text(quelle.brauchtAnmeldung
             ? "Lädt automatisch herunter. Die Anmeldung für \(quelle.label) steht oben im Dialog; StudySync merkt sich das Passwort im Schlüsselbund."
             : "Lädt automatisch herunter – kein Login nötig. Regeln, Abgabe-Erkennung & Sync funktionen wie gewohnt.")
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(D.text2)
            .padding(.top, 2)
    }
}

