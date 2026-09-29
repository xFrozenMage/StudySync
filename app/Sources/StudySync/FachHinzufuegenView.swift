import SwiftUI

struct FachHinzufuegenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlt: Kurs.ID?
    @State private var webLink = ""
    @State private var webName = ""
    @State private var daphneName = ""
    @State private var daphneLink = ""
    @State private var modus = 0
    @State private var vorlageAnwenden = false

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header (Minimalist & ruhig)
            HStack(spacing: 8) {
                Image(systemName: "plus.circle")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Fach hinzufügen")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Spacer()
            }

            Picker("Quelle", selection: $modus) {
                Text("ILIAS").tag(0)
                Text("DaphneTF").tag(1)
                Text("Nextcloud").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            Picker("Quelle", selection: $modus) {
                Text("Website").tag(3)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            ZStack(alignment: .top) {
                if modus == 0 {
                    // ILIAS
                    if kurse.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "tray")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary)
                            Text("Noch keine Kursliste gespeichert.\nKlicke unten auf „Kurse aktualisieren“.")
                                .font(.system(size: 13, design: .rounded))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: 230)
                    } else {
                        List(selection: $gewaehlt) {
                            ForEach(kurse) { kurs in
                                HStack(spacing: 8) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                            .frame(width: 22, height: 20)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                            )
                                        Image(systemName: "book.closed")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(kurs.name)
                                        .font(.system(size: 13, design: .rounded))
                                }
                                .tag(kurs.id)
                                .padding(.vertical, 2)
                            }
                        }
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                } else if modus == 1 {
                    // DaphneTF (Informatik / TF Freiburg)
                    VStack(alignment: .leading, spacing: 11) {
                        Text("Name des Daphne-Kurses")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("z. B. Programmieren in C++", text: $daphneName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Daphne-Link")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("https://daphne.tf.uni-freiburg.de/ss2026/ProgrammierenCplusplus/", text: $daphneLink)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Lädt Übungsblätter, Starter-Code & Vorlesungsfolien automatisch von DaphneTF und den verlinkten Lehrstuhl-Seiten herunter.")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .frame(height: 230, alignment: .top)
                } else if modus == 2 {
                    // Nextcloud (öffentlicher Share)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Name des Fachs")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("z. B. Algorithmen & Datenstrukturen", text: $webName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Nextcloud-Link")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("https://nextcloud.uni-freiburg.de/s/<token>", text: $webLink)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Lädt alle Dateien eines öffentlichen Nextcloud-Share herunter. Regeln, Abgabe-Erkennung & Sync funktionieren wie gewohnt.")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .frame(height: 230, alignment: .top)
                } else {
                    // Allgemeine Website mit PDF-Dateien
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Name des Fachs")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("z. B. Algorithmen & Datenstrukturen", text: $webName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Website-Link (mit PDF-Dateien)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("https://vorlesung.uni.de/material", text: $webLink)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.1), lineWidth: 0.8))

                        Text("Dateien werden direkt von der Website geladen – kein Login nötig. Regeln, Abgabe-Erkennung & Sync funktionieren wie gewohnt.")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .frame(height: 230, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider().opacity(0.4)

            HStack {
                if modus == 0 {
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

                if model.vorlageVorhanden {
                    Toggle("Vorlage übernehmen", isOn: $vorlageAnwenden)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11, design: .rounded))
                        .help("Übernimmt Regeln, Abgabe-Stichworte und Sync-Zeitplan der gespeicherten Vorlage auf das neue Fach")
                }

                Spacer()

                Button("Abbrechen", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button("Hinzufügen") {
                    if modus == 0, let id = gewaehlt, let kurs = kurse.first(where: { $0.id == id }) {
                        model.runFach(["fach", "add", "--id", "\(kurs.id)", "--name", kurs.name])
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", kurs.name])
                        }
                    } else if modus == 1 {
                        model.addFachDaphne(name: daphneName, link: daphneLink)
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", daphneName])
                        }
                    } else if modus == 2 {
                        model.addFach(quelle: "web", name: webName, link: webLink)
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", webName])
                        }
                    } else {
                        model.addFach(quelle: "html", name: webName, link: webLink)
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", webName])
                        }
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(istHinzufuegenDeaktiviert)
            }
        }
        .padding(20)
        .frame(width: 540, height: 470)
    }

    private var istHinzufuegenDeaktiviert: Bool {
        switch modus {
        case 0:
            return gewaehlt == nil
        case 1:
            return daphneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                   daphneLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return webName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                   webLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}