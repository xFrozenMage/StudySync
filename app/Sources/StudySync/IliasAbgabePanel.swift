import SwiftUI
import AppKit

struct IliasAbgabePanel: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach
    /// Springt zu den Karten unter „Regeln & Sync" – der Abgabe-Ort wird
    /// dort eingerichtet, nicht hier.
    var onKonfigurieren: (() -> Void)?

    @State private var abgabeDaten: IliasCourseAbgabeResponse?
    @State private var istAmLaden = false
    @State private var uploadLaeuft = false
    @State private var ausgewaehlteGruppe: IliasGroupEntry?
    @State private var uploadLogs: [String] = []
    @State private var letzteQuittungPfad: String?
    @State private var manuellGewaehlteDateien: [String: URL] = [:] // key: woche/title -> file URL
    @State private var zeigeDetails = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Ohne Abgabe-Ort gibt es nichts hochzuladen. Dann stehen hier
            // keine Werkzeuge, keine Liste und keine Fristen: alles, was
            // sichtbar bliebe, würde über einen Kurs sprechen, den es nicht
            // gibt. Stattdessen eine einzige Aussage und ein Weg zum Einrichten.
            if model.hatAbgabeZiel(fuer: fach) {
                abgabeInhalt
            } else {
                leererZustand
            }
        }
        .task(id: fach.id) {
            // Nur den Cache zeigen, nie nachladen – siehe `zeigeCache`.
            guard model.hatAbgabeZiel(fuer: fach) else { return }
            zeigeCache()
        }
        .onReceive(NotificationCenter.default.publisher(for: .abgabenCacheAktualisiert)) { _ in
            if let neu = model.gecachteIliasAbgaben(fuer: fach, gruppeId: ausgewaehlteGruppe?.refId) {
                self.abgabeDaten = neu
            }
        }
    }

    /// Alles, was nur sinnvoll ist, wenn tatsächlich abgegeben wird.
    private var abgabeInhalt: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBereich

            // Wohin abgegeben wird – als Angabe, nicht als Schalter. Die
            // Upload-Liste darunter ist genau eine Liste, kein Filter, deshalb
            // darf hier auch nichts ausgewählt werden. Das Einrichten steht in
            // den Karten unter „Regeln & Sync".
            FachAnbindungsStatus(fach: fach, onKonfigurieren: onKonfigurieren)
                .padding(.horizontal, 2)

            if let daten = abgabeDaten {
                gruppenAuswahlLeiste(daten: daten)

                if istAmLaden && abgabeDaten == nil {
                    ladeIndikator
                } else if !daten.assignments.isEmpty {
                    assignmentsListe(assignments: daten.assignments)
                } else {
                    keineAssignmentsHinweis
                }
            } else if istAmLaden {
                ladeIndikator
            } else {
                startPruefungHinweis
            }

            if uploadLaeuft || !uploadLogs.isEmpty {
                logBereich
            }
        }
    }

    /// Leerer Reiter: kein Abgabe-Ort gewählt, also auch nichts zu tun.
    ///
    /// Der Knopf führt direkt in den Dialog, nicht erst auf den anderen
    /// Reiter – wer ihn hier anklickt, will ihn hier einstellen.
    private var leererZustand: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.up")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)

            Text("Kein Abgabe-Ort gewählt")
                .font(.system(size: 13, weight: .semibold, design: .rounded))

            Text("In diesem Fach wird nicht abgegeben. Ohne Abgabe-Ort gibt es\n"
                 + "hier nichts hochzuladen und keine Fristen zu sehen.")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            // Ein Knopf, der den Weg zeigt – kein eigener Dialog. Der Abgabe-Ort
            // wird in den Karten unter „Regeln & Sync" gewählt, und dort sind
            // alle Möglichkeiten auf einmal sichtbar. Ein zweiter Ort, an dem
            // man denselben Abgabe-Ort einstellen kann, wäre genau die
            // Doppelung, die vorher zwei ILIAS-Einträge erzeugt hat.
            Button {
                onKonfigurieren?()
            } label: {
                Label("Abgabe-Ort einrichten …", systemImage: "arrow.triangle.turn.up.right.circle")
                    .font(.system(size: 12, design: .rounded))
            }
            .controlSize(.small)
            .disabled(onKonfigurieren == nil)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .liquidGlassCard(padding: D.kartenInnenrand)
    }

    // MARK: - Header Bereich

    /// Kopfzeile: Kursname links, Knöpfe rechts. Der Name bekommt genau die
    /// Restbreite und wird darin gekappt – ein langer Kursname darf die
    /// Knöpfe rechts nie mitziehen.
    private var headerBereich: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(abgabeDaten?.courseName ?? fach.name)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("ilias.uni-freiburg.de")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(D.akzent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(D.akzent.opacity(0.12), in: Capsule())
                        // Host-Pille behält ihre Breite, auch bei langem Namen.
                        .fixedSize()
                }

                if let daten = abgabeDaten {
                    HStack(spacing: 6) {
                        Text("\(daten.assignments.count) Übungseinheiten erfasst")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if let stand = daten.letzteAbfrageText {
                            Text(stand)
                                .font(.system(size: 10, design: .rounded))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help("Der Sync schreibt die Liste hierhin; auf Knopfdruck kann jederzeit frisch geholt werden.")
                        }
                    }
                } else {
                    Text("ILIAS-Übungsblätter & Abgabestatus")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            // Die Restbreite liegt hier: Name, Zähler und Abfragezeit kappen
            // darin, statt den Kopf auseinanderzuziehen und die Knöpfe
            // rechts mitzuschieben.
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            Button {
                Task { await ladeUebersicht(refresh: true) }
            } label: {
                HStack(spacing: 5) {
                    if istAmLaden {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(istAmLaden ? "Wird geladen …" : "Neu von ILIAS laden")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(D.flaecheListe, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(istAmLaden || uploadLaeuft)
            .help("Erzwingt einen vollständigen Live-Abgleich mit ILIAS via Browser")
        }
    }

    // MARK: - Gruppen-Auswahl

    private func gruppenAuswahlLeiste(daten: IliasCourseAbgabeResponse) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text("Tutoratsgruppe:")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)

            if !daten.groups.isEmpty {
                Menu {
                    ForEach(daten.groups) { g in
                        Button {
                            ausgewaehlteGruppe = g
                            if let gecacht = model.gecachteIliasAbgaben(fuer: fach, gruppeId: g.refId) {
                                self.abgabeDaten = gecacht
                            }
                        } label: {
                            HStack {
                                Text(g.title)
                                if (ausgewaehlteGruppe?.refId ?? daten.selectedGroup?.refId) == g.refId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(ausgewaehlteGruppe?.title ?? daten.selectedGroup?.title ?? "Gruppe wählen …")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(D.akzent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(D.akzent.opacity(0.2), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)

                Button {
                    Task { await ladeUebersicht(gruppeId: ausgewaehlteGruppe?.refId, refresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Tutoratsgruppen & Fristen frisch von ILIAS neu laden")
                .disabled(istAmLaden || uploadLaeuft)
            } else {
                Text(daten.selectedGroup?.title ?? "Zentrale Kurs-Abgabe (keine Untergruppen)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let exTitle = daten.exerciseTitle, !exTitle.isEmpty {
                if let exRef = daten.exerciseRefId,
                   let url = URL(string: "https://ilias.uni-freiburg.de/ilias.php?baseClass=ilRepositoryGUI&cmd=view&ref_id=\(exRef)") {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 9))
                            Text(exTitle)
                                .font(.system(size: 10, design: .rounded))
                        }
                        .foregroundStyle(D.akzent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(D.akzent.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Öffnet '\(exTitle)' direkt in ILIAS")
                } else {
                    Text(exTitle)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(D.flaecheListe, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(D.flaecheListe, lineWidth: 0.5))
    }

    // MARK: - Assignments Liste

    private func assignmentsListe(assignments: [IliasAssignmentEntry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(assignments) { a in
                assignmentZeile(assignment: a)
            }
        }
    }

    private func assignmentZeile(assignment: IliasAssignmentEntry) -> some View {
        let wocheNr = assignment.week ?? 0
        let lokaleDatei = manuellGewaehlteDateien[assignment.id] ?? model.lokaleAbgabeDatei(fach: fach, woche: wocheNr)

        return HStack(spacing: 10) {
            // Status-Icon
            Image(systemName: assignment.isAbgegeben ? "checkmark.circle.fill" : (assignment.isFristAbgelaufen ? "clock.badge.xmark" : "tray.and.arrow.up.fill"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(assignment.isAbgegeben ? D.statusGruen : (assignment.isFristAbgelaufen ? Color.secondary : D.akzent))
                .frame(width: 18)

            // Woche & Titel
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let w = assignment.week {
                        Text("Woche \(String(format: "%02d", w))")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                    }
                    Text(assignment.title)
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(assignment.week != nil ? Color.secondary : Color.primary)
                }

                if !assignment.deadlineStr.isEmpty {
                    Text("Frist: \(assignment.deadlineStr)")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(assignment.isFristAbgelaufen ? Color.secondary : D.statusRot)
                }
            }

            Spacer()

            // Status Badge
            Text(assignment.statusStr)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(assignment.isAbgegeben ? D.statusGruen : (assignment.isFristAbgelaufen ? Color.secondary : D.akzent))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (assignment.isAbgegeben ? D.statusGruen : (assignment.isFristAbgelaufen ? Color.primary : D.akzent)).opacity(0.08),
                    in: Capsule()
                )

            // Lokale Datei Info / Picker
            if let datei = lokaleDatei {
                HStack(spacing: 4) {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 9))
                    Text(datei.lastPathComponent)
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(D.statusGruen.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(D.statusGruen)
                .help("Lokale Abgabe-PDF bereit: \(datei.path)")
            } else {
                Button {
                    waehleLokaleDatei(fuer: assignment)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus.circle")
                        Text("PDF wählen")
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // Aktions-Buttons
            HStack(spacing: 6) {
                // Direktsprung-Link in den Browser
                if let urlString = assignment.submissionUrl.isEmpty ? (abgabeDaten?.exerciseRefId.map { "https://ilias.uni-freiburg.de/ilias.php?baseClass=ilRepositoryGUI&cmd=view&ref_id=\($0)" }) : assignment.submissionUrl,
                   let url = URL(string: urlString) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(D.akzent)
                    .help("Öffnet diese Übungseinheit direkt in ILIAS")
                }

                // Upload- / Dry-Run-Button
                Button {
                    starteUpload(fuer: assignment, lokaleDatei: lokaleDatei, dryRun: assignment.isFristAbgelaufen)
                } label: {
                    if uploadLaeuft {
                        ProgressView().controlSize(.mini)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: assignment.isFristAbgelaufen ? "flask.fill" : "arrow.up.circle.fill")
                            Text(assignment.isFristAbgelaufen ? "Trockenlauf" : "Abgeben")
                        }
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(assignment.isFristAbgelaufen ? .secondary : D.akzent)
                .disabled(uploadLaeuft || lokaleDatei == nil)
                .help(assignment.isFristAbgelaufen ? "Frist abgelaufen (Semesterpause): Trockenlauf testet die Navigation und erstellt einen Screenshot." : "Lädt deine fertige PDF direkt in ILIAS hoch.")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(D.flaecheListe, lineWidth: 0.5))
    }

    // MARK: - Hinweise & Logs

    private var ladeIndikator: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Durchsuche ILIAS-Kurs nach Gruppen und Übungen (Klappmenüs werden entfaltet) …")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var keineAssignmentsHinweis: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aktuell keine aktiven Übungseinheiten auf ILIAS (Semesterpause)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    Text("ILIAS meldet für dieses Objekt: „Keine Übungseinheiten vorhanden“. Zum Semesterstart erscheinen neue Blätter hier automatisch.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(Color.secondary)
                }
            }

            HStack(spacing: 10) {
                if let exRef = abgabeDaten?.exerciseRefId ?? abgabeDaten?.selectedGroup?.refId,
                   let url = URL(string: "https://ilias.uni-freiburg.de/ilias.php?baseClass=ilRepositoryGUI&cmd=view&ref_id=\(exRef)") {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right.square")
                            Text("In ILIAS öffnen")
                        }
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(D.akzent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(D.akzent.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    starteTrockenlaufFuerBeliebigeDatei()
                } label: {
                    if uploadLaeuft {
                        ProgressView().controlSize(.mini)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "flask.fill")
                            Text("Trockenlauf testen")
                        }
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.secondary)
                .disabled(uploadLaeuft)
                .help("Wählt eine Test-PDF und prüft die Navigation bis zum Abgabeobjekt in ILIAS inklusive Screenshot.")
            }
        }
        .padding(12)
        .background(D.flaecheListe, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(D.flaecheListe, lineWidth: 0.5))
    }

    private var startPruefungHinweis: some View {
        Text("Für dieses Fach sind noch keine Abgabetermine geladen. Der Tab lädt "
             + "nichts von selbst – ein Sync holt die Daten, oder du drückst "
             + "oben auf „Neu von ILIAS laden“.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
    }

    private var logBereich: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(uploadLogs.suffix(6).enumerated()), id: \.offset) { _, log in
                        Text(log)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(log.contains("[✓]") || log.contains("[ok]") ? .green : (log.contains("[!]") ? .orange : .secondary))
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(maxHeight: 100)
            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))

            if let receipt = letzteQuittungPfad, !receipt.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(D.statusGruen)
                    Text("Quittung gesichert:")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                    Button((receipt as NSString).lastPathComponent) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: receipt))
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .buttonStyle(.plain)
                    .foregroundStyle(D.akzent)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Aktionen

    /// Zeigt, was ohne Netzabfrage dasteht – mehr nicht.
    ///
    /// Das Aufrufen des Tabs ist eine Absicht, kein Arbeitsauftrag. Wer hier
    /// nachlädt, startet bei jedem Hinein- und Herauswechseln einen
    /// Playwright-Scrape von ILIAS: mehrere Sekunden bis Zehntelsekunden, ohne
    /// dass jemand danach gefragt hat, und beim zweiten Klick ein zweiter
    /// Browser parallel zum ersten. Der Scan ist teuer, also gehört er an den
    /// Knopf „Neu von ILIAS laden“ und an den Sync, der ihn ohnehin schon
    /// mitschreibt.
    ///
    /// Der Cache-Read bleibt trotzdem: Er kostet unter einer Millisekunde und
    /// zeigt, was der letzte Sync gebracht hat – auch ohne Klick. Liegt nichts
    /// da, sagt `startPruefungHinweis` das dem Nutzer und verweist auf den
    /// Knopf, statt still zu warten.
    private func zeigeCache() {
        guard let gecacht = model.gecachteIliasAbgaben(fuer: fach, gruppeId: ausgewaehlteGruppe?.refId)
        else { return }
        self.abgabeDaten = gecacht
        if ausgewaehlteGruppe == nil {
            self.ausgewaehlteGruppe = gecacht.selectedGroup
        }
    }

    private func ladeUebersicht(gruppeId: Int? = nil, refresh: Bool = false) async {
        istAmLaden = true
        let gid = gruppeId ?? ausgewaehlteGruppe?.refId
        let res = await model.ladeIliasAbgaben(fuer: fach, gruppeId: gid, refresh: refresh)
        await MainActor.run {
            if let res {
                self.abgabeDaten = res
                if let target = res.groups.first(where: { $0.refId == (gid ?? res.selectedGroup?.refId) }) {
                    self.ausgewaehlteGruppe = target
                } else {
                    self.ausgewaehlteGruppe = res.selectedGroup
                }
            }
            self.istAmLaden = false
        }
    }

    private func waehleLokaleDatei(fuer assignment: IliasAssignmentEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "Auswählen"
        panel.message = "Wähle deine fertige Abgabe-PDF für \(assignment.title):"

        if panel.runModal() == .OK, let url = panel.url {
            manuellGewaehlteDateien[assignment.id] = url
        }
    }

    private func starteUpload(fuer assignment: IliasAssignmentEntry, lokaleDatei: URL?, dryRun: Bool) {
        guard !uploadLaeuft, let datei = lokaleDatei else { return }

        if !dryRun && AppEinstellungen.abgabeSicherheitsabfrage {
            let alert = NSAlert()
            alert.messageText = "Übungsblatt verbindlich auf ILIAS einreichen?"
            alert.informativeText = "Datei: \(datei.lastPathComponent)\nZiel: \(fach.name) – \(assignment.title)\n\nDie Datei wird direkt in deinem ILIAS-Account eingereicht."
            alert.addButton(withTitle: "Jetzt verbindlich abgeben")
            alert.addButton(withTitle: "Abbrechen")
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        uploadLaeuft = true
        uploadLogs.removeAll()
        letzteQuittungPfad = nil

        let wocheNr = assignment.week ?? 1
        let gruppeId = ausgewaehlteGruppe?.refId ?? abgabeDaten?.selectedGroup?.refId

        let modusText = dryRun ? "Trockenlauf (Navigation & Formular-Prüfung)" : "Upload"
        uploadLogs.append("[*] Starte \(modusText) für \(assignment.title)...")

        Task {
            do {
                let ergebnis = try await model.uploadIliasAbgabe(
                    fuer: fach,
                    woche: wocheNr,
                    dateiPfad: datei.path,
                    gruppeId: gruppeId,
                    dryRun: dryRun
                ) { zeile in
                    uploadLogs.append(zeile)
                }

                if let res = ergebnis {
                    self.letzteQuittungPfad = res.screenshot
                    uploadLogs.append("[ok] \(res.message)")
                }
            } catch {
                uploadLogs.append("[!] \(error.localizedDescription)")
            }
            uploadLaeuft = false
            await ladeUebersicht(gruppeId: gruppeId)
        }
    }

    private func starteTrockenlaufFuerBeliebigeDatei() {
        let fOrdner = model.fachOrdner(fuer: fach)
        let pdfs = (try? FileManager.default.subpathsOfDirectory(atPath: fOrdner.path))?
            .filter { $0.lowercased().hasSuffix(".pdf") }
            .map { fOrdner.appendingPathComponent($0) }
        let testDatei = pdfs?.first

        if let testDatei {
            uploadLaeuft = true
            uploadLogs.removeAll()
            letzteQuittungPfad = nil
            uploadLogs.append("[*] Starte Trockenlauf mit Test-Datei: \(testDatei.lastPathComponent)...")

            Task {
                do {
                    let ergebnis = try await model.uploadIliasAbgabe(
                        fuer: fach,
                        woche: 1,
                        dateiPfad: testDatei.path,
                        gruppeId: ausgewaehlteGruppe?.refId,
                        dryRun: true
                    ) { zeile in
                        uploadLogs.append(zeile)
                    }
                    if let res = ergebnis {
                        self.letzteQuittungPfad = res.screenshot
                        uploadLogs.append("[ok] \(res.message)")
                    }
                } catch {
                    uploadLogs.append("[!] \(error.localizedDescription)")
                }
                uploadLaeuft = false
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.pdf]
            panel.prompt = "Trockenlauf testen"
            panel.message = "Wähle eine beliebige Test-PDF für den Trockenlauf:"
            if panel.runModal() == .OK, let url = panel.url {
                uploadLaeuft = true
                uploadLogs.removeAll()
                letzteQuittungPfad = nil
                uploadLogs.append("[*] Starte Trockenlauf mit: \(url.lastPathComponent)...")
                Task {
                    do {
                        let ergebnis = try await model.uploadIliasAbgabe(
                            fuer: fach,
                            woche: 1,
                            dateiPfad: url.path,
                            gruppeId: ausgewaehlteGruppe?.refId,
                            dryRun: true
                        ) { zeile in
                            uploadLogs.append(zeile)
                        }
                        if let res = ergebnis {
                            self.letzteQuittungPfad = res.screenshot
                            uploadLogs.append("[ok] \(res.message)")
                        }
                    } catch {
                        uploadLogs.append("[!] \(error.localizedDescription)")
                    }
                    uploadLaeuft = false
                }
            }
        }
    }
}
