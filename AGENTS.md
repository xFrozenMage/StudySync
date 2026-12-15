# Hinweise für Agenten

## Swift bauen und testen

Immer aus `app/` und **mit einem Scratch-Pfad außerhalb von `~/Documents`**:

```sh
cd app
swift test --scratch-path "$TMPDIR/opencode/studysync-build"
```

(`$TMPDIR` ist unter macOS `/var/folders/.../T`, also z. B.
`/private/var/folders/nk/cm95w3s57w52h7qm614gwk400000gn/T/opencode`.)

Grund: `~/Documents` hängt an einem File-Provider. Er setzt
`com.apple.fileprovider.fpfs#P` auf die Build-Artefakte, wodurch `codesign`
mit „resource fork, Finder information, or similar detritus not allowed“
scheitert – auch wenn die Quellen in Ordnung sind.

- **Zum Prüfen von Änderungen Debug bauen/testen** (`swift build`, `swift test`).
  Das ist inkrementell und übersetzt nur Betroffenes.
- **`-c release` nicht zum reinen Kompilier-Check verwenden.** Release baut
  whole-module-optimiert: 55 Swift-Dateien in einem Rutsch. Ein frisches
  Build-Verzeichnis kostet ~30 s, eine einzige geänderte Datei ~23 s, ein
  No-op dagegen nur ~1 s.
- Release nur für den echten App-Bau (`./build_app.sh`) oder wenn
  Optimierungsverhalten geprüft werden soll.

## App für den Nutzer bauen

Sobald eine Änderung das laufende Programm betrifft, **immer automatisch**
`./build_app.sh` ausführen – ohne vorher zu fragen. Der Nutzer testet direkt
die installierte App unter `/Applications/StudySync.app`; ohne Neubau sieht er
weiter den alten Stand und hält den Fix für gescheitert.

```sh
cd app
./build_app.sh
```

Das Skript baut Release, schnürt das Bundle und installiert es. Erst danach
dem Nutzer antworten (bzw. wenn der Build im Hintergrund läuft, auf dessen
Abschluss warten und das Ergebnis berichten). Schlägt der Build fehl, den
Fehler beheben statt ihn nur zu melden.

## Tests

`swift test` im Scratch-Pfad ausführen, nicht in `app/.build`.
