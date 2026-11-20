import SwiftUI
import PDFKit

enum DiffKategorie {
    case gleich
    case entfernt
    case hinzugefuegt
}

struct DiffSegment: Identifiable {
    let id = UUID()
    let text: String
    let kategorie: DiffKategorie
}

struct DiffEintrag: Identifiable {
    let id: UUID
    let art: Art

    enum Art {
        case zeile(String)
        case block([DiffSegment])
    }

    init(zeile: String) {
        id = UUID()
        art = .zeile(zeile)
    }

    init(block: [DiffSegment]) {
        id = UUID()
        art = .block(block)
    }
}

enum DiffEngine {

    static let zeilenLimit = 1200

    static func extrahiereZeilen(_ url: URL) -> [String]? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        var zeilen: [String] = []
        for i in 0..<doc.pageCount {
            if Task.isCancelled { return nil }
            guard let text = doc.page(at: i)?.string else { continue }
            for zeile in text.split(whereSeparator: \.isNewline) {
                let sauber = zeile.trimmingCharacters(in: .whitespaces)
                if !sauber.isEmpty { zeilen.append(sauber) }
                if zeilen.count > zeilenLimit { return zeilen }
            }
        }
        return zeilen
    }

    static func diff(alt: [String], neu: [String]) -> [DiffEintrag] {
        let a = Array(alt.prefix(zeilenLimit))
        let b = Array(neu.prefix(zeilenLimit))
        let an = a.map { normalisiert($0) }
        let bn = b.map { normalisiert($0) }
        let ops = lcsOps(a, an, b, bn, { $0 == $1 })

        var ergebnis: [DiffEintrag] = []
        var blockAlt: [String] = []
        var blockNeu: [String] = []
        for op in ops {
            switch op.typ {
            case .gleich:
                if !blockAlt.isEmpty || !blockNeu.isEmpty {
                    ergebnis.append(blockAus(blockAlt: blockAlt, blockNeu: blockNeu))
                    blockAlt = []
                    blockNeu = []
                }
                ergebnis.append(DiffEintrag(zeile: op.alt ?? ""))
            case .del:
                if let t = op.alt { blockAlt.append(t) }
            case .ins:
                if let t = op.neu { blockNeu.append(t) }
            }
        }
        if !blockAlt.isEmpty || !blockNeu.isEmpty {
            ergebnis.append(blockAus(blockAlt: blockAlt, blockNeu: blockNeu))
        }
        return ergebnis
    }

    static func zusammenfassung(_ eintraege: [DiffEintrag]) -> String {
        var entfernt = 0
        var hinzugefuegt = 0
        for eintrag in eintraege {
            guard case .block(let segmente) = eintrag.art else { continue }
            for segment in segmente {
                switch segment.kategorie {
                case .entfernt: entfernt += segment.text.split(whereSeparator: \.isWhitespace).count
                case .hinzugefuegt: hinzugefuegt += segment.text.split(whereSeparator: \.isWhitespace).count
                case .gleich: break
                }
            }
        }
        if entfernt == 0 && hinzugefuegt == 0 {
            return "Keine inhaltlichen Unterschiede in den extrahierten Texten."
        }
        return "\(entfernt) Wort/Wörter entfernt · \(hinzugefuegt) Wort/Wörter hinzugefügt"
    }

    private static func blockAus(blockAlt: [String], blockNeu: [String]) -> DiffEintrag {
        let altText = blockAlt.joined(separator: "\n")
        let neuText = blockNeu.joined(separator: "\n")
        let altWorte = altText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let neuWorte = neuText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)

        if altWorte.count + neuWorte.count > 4000 {
            var segmente: [DiffSegment] = []
            for zeile in blockAlt {
                segmente.append(DiffSegment(text: zeile, kategorie: .entfernt))
            }
            for zeile in blockNeu {
                segmente.append(DiffSegment(text: zeile, kategorie: .hinzugefuegt))
            }
            return DiffEintrag(block: segmente)
        }

        let al = altWorte.map { $0.lowercased() }
        let nl = neuWorte.map { $0.lowercased() }
        let ops = lcsOps(altWorte, al, neuWorte, nl, { $0 == $1 })
        var segmente: [DiffSegment] = []
        for op in ops {
            switch op.typ {
            case .gleich:
                if let t = op.alt { segmente.append(DiffSegment(text: t, kategorie: .gleich)) }
            case .del:
                if let t = op.alt { segmente.append(DiffSegment(text: t, kategorie: .entfernt)) }
            case .ins:
                if let t = op.neu { segmente.append(DiffSegment(text: t, kategorie: .hinzugefuegt)) }
            }
        }
        return DiffEintrag(block: segmente)
    }

    private static func normalisiert(_ s: String) -> String {
        s.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private struct Op {
        enum Typ { case gleich, del, ins }
        let typ: Typ
        let alt: String?
        let neu: String?
    }

    private static func lcsOps(_ a: [String], _ an: [String], _ b: [String], _ bn: [String], _ gleich: (String, String) -> Bool) -> [Op] {
        let n = a.count
        let m = b.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                if gleich(an[i], bn[j]) {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var ops: [Op] = []
        var i = 0
        var j = 0
        while i < n && j < m {
            if gleich(an[i], bn[j]) {
                ops.append(Op(typ: .gleich, alt: a[i], neu: nil))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                ops.append(Op(typ: .del, alt: a[i], neu: nil))
                i += 1
            } else {
                ops.append(Op(typ: .ins, alt: nil, neu: b[j]))
                j += 1
            }
        }
        while i < n {
            ops.append(Op(typ: .del, alt: a[i], neu: nil))
            i += 1
        }
        while j < m {
            ops.append(Op(typ: .ins, alt: nil, neu: b[j]))
            j += 1
        }
        return ops
    }
}

struct TimelineDiffView: View {
    let datei: TimelineDatei

    @Environment(\.dismiss) private var dismiss
    @State private var zielIndex = 0
    @State private var eintraege: [DiffEintrag] = []
    @State private var laedt = true
    @State private var fehler: String?
    /// Bug 109: Der laufende Diff wird vor einem Neustart abgebrochen und
    /// sein Ergebnis nicht mehr übernommen – sonst überschreibt ein
    /// abgebrochener (langsamer) Lauf das neue Ergebnis.
    private struct Vergleich {
        var eintraege: [DiffEintrag] = []
        var gekuerzt = false
        var fehler: String?
    }

    @State private var gekuerzt = false
    @State private var diffTask: Task<Vergleich?, Never>?

    private var backups: [URL] { datei.backups }

    private var vergleichsTitel: String {
        guard backups.isEmpty == false, backups.indices.contains(zielIndex) else {
            return "Keine frühere Version vorhanden"
        }
        return "Aktuelle Version  ↔  \(versionsLabel(backups[zielIndex].lastPathComponent))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(datei.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(vergleichsTitel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if backups.count > 1 {
                    Picker("Vergleichen mit:", selection: $zielIndex) {
                        ForEach(Array(backups.enumerated()), id: \.offset) { index, url in
                            Text(versionsLabel(url.lastPathComponent)).tag(index)
                        }
                    }
                    .pickerStyle(MenuPickerStyle())
                    .frame(maxWidth: 180)
                }
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }

            if let fehler, laedt == false {
                Text(fehler)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if laedt {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Vergleiche PDFs …")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if gekuerzt {
                    Text("Teilansicht. Pro Fassung wurden die ersten \(DiffEngine.zeilenLimit) Textzeilen verglichen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(DiffEngine.zusammenfassung(eintraege))
                    .font(.caption)
                    .foregroundStyle(.primary)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(eintraege) { eintrag in
                            eintragAnsicht(eintrag)
                        }
                    }
                    .padding(6)
                }
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
            }
        }
        .padding()
        .frame(minWidth: 620, minHeight: 460)
        // Dieselben drei Vorgaben wie die beiden Quellen-Dialoge. Ohne sie
        // bekam dieses Sheet den hellen Systemstandard und stand als graue,
        // fremde Box im dunklen Fenster.
        .background {
            DVerlauf()
        }
        .preferredColorScheme(.dark)
        .tint(D.akzentFuellung)
        .task(id: zielIndex) {
            await ladeDiff()
        }
    }

    @ViewBuilder
    private func eintragAnsicht(_ eintrag: DiffEintrag) -> some View {
        switch eintrag.art {
        case .zeile(let text):
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(Color.primary.opacity(0.15))
                    .frame(width: 3)
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 1)
        case .block(let segmente):
            HStack(alignment: .top, spacing: 0) {
                Rectangle()
                    .fill(Color.green.opacity(0.4))
                    .frame(width: 3)
                Text(attributed(segmente))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .background(Color.green.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .padding(.vertical, 2)
        }
    }

    private func attributed(_ segmente: [DiffSegment]) -> AttributedString {
        var ergebnis = AttributedString()
        for segment in segmente {
            var tell = AttributedString(segment.text + " ")
            tell.font = .system(size: 12, design: .monospaced)
            switch segment.kategorie {
            case .gleich:
                tell.foregroundColor = .primary
            case .entfernt:
                tell.foregroundColor = .red
                tell.strikethroughStyle = .single
            case .hinzugefuegt:
                tell.foregroundColor = .green
                tell.underlineStyle = .single
            }
            ergebnis += tell
        }
        return ergebnis
    }

    private func versionsLabel(_ name: String) -> String {
        guard let treffer = name.range(of: #"(?<=\.)v\d+(?=\.[^.]+$)"#, options: .regularExpression) else { return name }
        return String(name[treffer])
    }

    private func ladeDiff() async {
        laedt = true
        eintraege = []
        fehler = nil
        guard let ziel = backups[safe: zielIndex] else {
            laedt = false
            fehler = "Keine frühere Version gefunden."
            return
        }
        // Bug 109: Einen noch rechnenden Diff abbrechen, bevor ein neuer
        // startet – und sein Ergebnis später nicht mehr übernehmen.
        diffTask?.cancel()
        let aktuell = datei.url
        let task = Task.detached(priority: .userInitiated) { () -> Vergleich? in
            let alt = DiffEngine.extrahiereZeilen(ziel)
            let neu = DiffEngine.extrahiereZeilen(aktuell)
            guard !Task.isCancelled else { return nil }
            guard let alt, let neu else {
                let name = alt == nil ? ziel.lastPathComponent : aktuell.lastPathComponent
                return Vergleich(fehler: "„\(name)“ lässt sich nicht als PDF lesen.")
            }
            guard !alt.isEmpty, !neu.isEmpty else {
                let name = alt.isEmpty ? ziel.lastPathComponent : aktuell.lastPathComponent
                return Vergleich(fehler: "„\(name)“ enthält keinen extrahierbaren Text.")
            }
            return Vergleich(eintraege: DiffEngine.diff(alt: alt, neu: neu),
                             gekuerzt: max(alt.count, neu.count) > DiffEngine.zeilenLimit)
        }
        diffTask = task
        let ergebnis = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard let ergebnis, !task.isCancelled, !Task.isCancelled else { return }
        eintraege = ergebnis.eintraege
        gekuerzt = ergebnis.gekuerzt
        fehler = ergebnis.fehler
        laedt = false
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}