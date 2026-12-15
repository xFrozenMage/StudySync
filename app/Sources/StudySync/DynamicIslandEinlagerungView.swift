import SwiftUI

/// Overlay im Dateien-Plugin: Datei ablegen, Fach wählen, Kategorie bestätigen.
///
/// Die Karte liegt über der Dateiliste, damit der Zusammenhang sichtbar bleibt
/// und der Wechsel zwischen den Schritten nicht wie ein Fensterwechsel wirkt.
/// Sie nutzt dieselben Flächen und denselben einen Akzent wie die übrige Insel.
struct InselEinlagerungView: View {
    @ObservedObject var einlagerung: DropFlowModel
    let faecher: [Fach]
    let aktivesFach: Int?

    var body: some View {
        ZStack {
            Color.black.opacity(0.52)
            karte
        }
        .transition(.opacity)
    }

    // MARK: - Karte

    private var karte: some View {
        Group {
            switch einlagerung.zustand {
            case .inaktiv:
                EmptyView()
            case .auswahlFach:
                fachWahl
            case .analysiere(let url):
                laeuft(titel: "Analysiere Datei …", datei: url)
            case .bestaetigen(let vorschlag, let url, let fach):
                bestaetigen(vorschlag: vorschlag, url: url, fach: fach)
            case .ausfuehren(let kategorie, let url, _):
                laeuft(titel: "Verschiebe nach \(DropVorschlag.kategoriesText(kategorie)) …",
                       datei: url)
            case .erledigt(let kategorie, let url, _, let ergebnis):
                erledigt(kategorie: kategorie, datei: url, ergebnis: ergebnis)
            case .fehler(let meldung):
                fehler(meldung)
            }
        }
        .padding(16)
        .frame(width: 560)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(hex: 0x16171b))
                .shadow(color: .black.opacity(0.45), radius: 22, y: 9)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func kopf(_ titel: String, datei: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titel)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                if let datei {
                    Text(datei)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(datei)
                }
            }
            Spacer(minLength: 8)
            Button {
                einlagerung.abbrechen()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Abbrechen (Esc)")
        }
    }

    // MARK: - Schritt 1: Fach

    private var fachWahl: some View {
        VStack(alignment: .leading, spacing: 12) {
            kopf("Datei einlagern", datei: einlagerung.wartendeDatei?.lastPathComponent)

            Text("In welches Fach?")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.38))

            if faecher.isEmpty {
                Text("Noch keine Fächer konfiguriert.")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.035))
                    )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(faecher) { fach in
                            fachKnopf(fach)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 132)
            }
        }
    }

    private func fachKnopf(_ fach: Fach) -> some View {
        let aktiv = aktivesFach == fach.id
        return Button {
            einlagerung.waehleFach(fach)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(aktiv ? D.akzent : Color.white.opacity(0.48))
                Text(fach.name)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(D.text.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(aktiv ? 0.10 : 0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(aktiv ? D.akzent.opacity(0.45) : Color.white.opacity(0.07),
                                  lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("In \(fach.name) einsortieren")
    }

    // MARK: - Schritt 2: Kategorie

    private func bestaetigen(vorschlag: DropVorschlag, url: URL, fach: Fach) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            kopf("Ablegen in \(fach.name)", datei: url.lastPathComponent)

            HStack(spacing: 6) {
                Text("Vorschlag")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .textCase(.uppercase)
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.30))
                Text(vorschlag.hinweis)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(D.akzent)
            }

            if vorschlag.kategorie == "eigen" {
                zielKnopf(vorschlag.wahlOptionen[0], url: url, fach: fach)
                Text("Oder in eine feste Kategorie")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.30))
                HStack(spacing: 8) {
                    ForEach(Array(vorschlag.wahlOptionen.dropFirst()), id: \.kategorie) { wahl in
                        zielKnopf(wahl, url: url, fach: fach)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(vorschlag.wahlOptionen, id: \.kategorie) { wahl in
                        zielKnopf(wahl, url: url, fach: fach)
                    }
                }
            }
        }
    }

    private func zielKnopf(_ wahl: DropWahl, url: URL, fach: Fach) -> some View {
        Button {
            einlagerung.waehleZiel(wahl.kategorie, url: url, fach: fach)
        } label: {
            HStack(spacing: 5) {
                if wahl.istVorschlag {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                }
                Text(wahl.titel)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(wahl.istVorschlag ? Color.white : Color.white.opacity(0.82))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(wahl.istVorschlag ? D.akzentFuellung : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(wahl.istVorschlag ? Color.clear : Color.white.opacity(0.08),
                                  lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(wahl.istVorschlag ? "Vorgeschlagenes Ziel" : "In \(wahl.titel) ablegen")
    }

    // MARK: - Läuft & Ergebnis

    private func laeuft(titel: String, datei: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            kopf(titel, datei: datei.lastPathComponent)
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Einen Moment …")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.42))
            }
            .frame(height: 20)
        }
    }

    private func erledigt(kategorie: String, datei: URL, ergebnis: DropErgebnis) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ergebnis == .fehler ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 21))
                .foregroundStyle(ergebnis == .fehler ? D.statusRot : D.statusGruen)
            VStack(alignment: .leading, spacing: 2) {
                Text(ergebnis.text)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                Text("nach \(DropVorschlag.kategoriesText(kategorie)) · \(datei.lastPathComponent)")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 46)
    }

    private func fehler(_ meldung: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.orange)
                Text(meldung)
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Schließen") {
                    einlagerung.abbrechen()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.55))
            }
        }
    }
}
