import AppKit
import SwiftUI

/// Zustand der Sync-Anzeige, geteilt zwischen Fenster und Insel-Kopf.
///
/// `laeuft` steuert, ob überhaupt ein Ring gezeigt wird; `titel` ist der Name
/// des gerade synchronisierten Fachs. `zeigtNamen` wird vom Controller über die
/// Mausposition gesetzt (das Fenster selbst bleibt klickdurchlässig) und
/// klappt unter der Notch den ausgeschriebenen Fachnamen auf.
@MainActor
final class DynamicIslandSyncInfo: ObservableObject {
    @Published var laeuft = false
    @Published var titel = "Alle Fächer"
    @Published var zeigtNamen = false
}

/// Der kleine Ring, der sich während eines Syncs dreht.
///
/// Bewusst über `TimelineView` statt über eine Endlos-SwiftUI-Animation: Die
/// Rotation wird pro Frame aus der Uhrzeit berechnet und kann deshalb nicht
/// mit Layout-Änderungen (Einblenden, Größenwechsel) verschmelzen und dabei
/// seitlich verrutschen. Der Ring bleibt exakt an seinem Platz.
struct DynamicIslandSyncRing: View {
    var groesse: CGFloat = 13

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { kontext in
            let phase = kontext.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0.10, to: 0.78)
                .stroke(
                    Color.white.opacity(0.9),
                    style: StrokeStyle(
                        lineWidth: max(1.4, groesse * 0.14),
                        lineCap: .round
                    )
                )
                .rotationEffect(.degrees(phase * 360))
        }
        .frame(width: groesse, height: groesse)
    }
}

/// Die schwarze Erweiterung links und rechts der Notch, die während eines Syncs
/// erscheint. In der Notch selbst bleibt alles leer; links dreht der Ring,
/// rechts liegt ein Ordner-Symbol. Erst beim Überfahren des Ordners erscheint
/// darunter der vollständige Fachname.
struct DynamicIslandSyncAnzeige: View {
    @ObservedObject var info: DynamicIslandSyncInfo

    let notchBreite: CGFloat
    let erweiterung: CGFloat
    /// Höhe der schwarzen Flügel (Notch-Höhe + kleiner Saum).
    let hoehe: CGFloat
    /// Reservierte Höhe für den Namens-Ballon unter der Notch.
    let tooltipHoehe: CGFloat

    private var fluegelBreite: CGFloat { notchBreite + 2 * erweiterung }
    private var panelBreite: CGFloat { max(fluegelBreite, 420) }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                form.fill(Color.black)

                HStack(spacing: 0) {
                    DynamicIslandSyncRing(groesse: 14)
                        .frame(width: erweiterung, alignment: .center)

                    // Die eigentliche Notch: hier darf nichts stehen.
                    Color.clear
                        .frame(width: notchBreite)

                    Image(systemName: "folder.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(info.zeigtNamen ? 1 : 0.62))
                        .frame(width: erweiterung, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: fluegelBreite, height: hoehe)
            .clipShape(form)

            ZStack(alignment: .top) {
                Color.clear
                if info.zeigtNamen {
                    Text(info.titel)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.94)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .transition(.opacity.combined(with: .offset(y: -3)))
                }
            }
            .frame(width: panelBreite, height: tooltipHoehe, alignment: .top)
            .animation(.easeOut(duration: 0.12), value: info.zeigtNamen)
        }
        .frame(width: panelBreite, height: hoehe + 3 + tooltipHoehe, alignment: .top)
    }

    private var form: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 16,
            bottomTrailingRadius: 16,
            topTrailingRadius: 0,
            style: .continuous
        )
    }
}

/// Reine Geometrie der Sync-Anzeige – testbar ohne echtes Display.
enum DynamicIslandSyncGeometrie {
    /// Rahmen der Sync-Anzeige. Er ist breiter als die Flügel, damit der
    /// ausgeschriebene Fachname darunter Platz hat; sichtbar ist davon nur die
    /// schwarze Fläche an der Notch und – beim Hover – der Namens-Ballon.
    /// `nil`, wenn der Bildschirm keine Notch hat.
    static func rahmen(bildschirmRahmen: NSRect,
                       notchBreite: CGFloat,
                       notchHoehe: CGFloat,
                       erweiterung: CGFloat,
                       tooltipHoehe: CGFloat = 34) -> NSRect? {
        guard notchBreite > 0, notchHoehe > 0, erweiterung > 0 else { return nil }
        let fluegelBreite = notchBreite + 2 * erweiterung
        let breite = max(fluegelBreite, 420)
        let hoehe = notchHoehe + 4 + 3 + tooltipHoehe
        return NSRect(
            x: bildschirmRahmen.midX - breite / 2,
            y: bildschirmRahmen.maxY - hoehe,
            width: breite,
            height: hoehe
        )
    }
}
