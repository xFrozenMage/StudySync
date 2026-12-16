# StudySync installieren

Anleitung für macOS. Rechne mit 10–20 Minuten – der größte Teil ist Warten
(Command Line Tools und Chromium werden einmalig geladen).

**Kurzfassung:** Klonen, im Finder auf **`Installieren.command`** doppelklicken
(oder `./install.sh` im Terminal). Der Installer prüft selbst, was fehlt, bietet
an, fehlende Tools zu installieren, und bleibt am Ende mit der Meldung offen.
Die Schritte 1 und 2 kannst du also auch überspringen und es einfach probieren.

## Was du brauchst

- Mac mit **macOS 14 (Sonoma) oder neuer**
- **Internet** (für die Pakete und für den Sync)
- **ca. 3 GB freier Speicher**
- Terminal (Programme → Dienstprogramme → Terminal)
- Deine **RZ-Kennung** der Uni Freiburg (für ILIAS/DaphneTF)

## 1. Xcode Command Line Tools installieren

Damit wird die App auf deinem Mac gebaut.

```sh
xcode-select --install
```

Es öffnet sich ein Dialog → **Installieren**. Das dauert je nach Leitung
10–30 Minuten. Prüfen, ob es fertig ist:

```sh
swift --version
```

Kommt eine Versionsnummer, ist alles gut.

## 2. Python 3.10 oder neuer installieren

macOS bringt nur Python 3.9 mit – zu alt für Playwright. Prüfen:

```sh
python3 --version
```

Steht da `3.10` oder höher, überspringe diesen Schritt. Sonst:

```sh
brew install python
```

(ohne Homebrew: Installer von <https://www.python.org/downloads/macos/>).
Danach das Terminal **neu öffnen** und nochmal `python3 --version` prüfen.

## 3. Projekt holen

```sh
git clone https://github.com/xFrozenMage/StudySync.git
cd StudySync
```

Hast du das Projekt als ZIP bekommen: entpacken, im Terminal in den Ordner
wechseln und einmal `chmod +x Installieren.command install.sh app/*.sh`
ausführen (im ZIP fehlen die Ausführrechte).

> Wichtig: Der Ordner muss danach **bleiben, wo er ist**. Die App merkt sich
> beim Bauen den Pfad und startet die Engine von dort. Wenn du ihn später
> verschiebst, einfach `./install.sh` im neuen Pfad erneut ausführen.

## 4. Installieren

Im **Finder** im Projektordner auf **`Installieren.command`** doppelklicken – es
öffnet sich ein Terminal, das alles macht und am Ende offen bleibt. Alternativ
im Terminal:

```sh
./install.sh
```

Der Installer prüft zuerst die Voraussetzungen (macOS-Version, Command Line
Tools, Netz), richtet die Python-Umgebung ein (inkl. Chromium, ca. 150 MB), baut
die App und legt sie in `/Applications` (oder `~/Applications`). Fehlt etwas,
sagt er es nicht nur, sondern fragt auch, ob er es installieren soll.

Alles wird nach `logs/install.log` mitgeschrieben. Bricht etwas ab, einfach
Ursache beheben und erneut starten – bereits erledigte Schritte werden
übersprungen, ein zweiter Lauf dauert nur wenige Sekunden.

Die App ist nicht notarisiert, wird aber lokal auf deinem Mac gebaut – deshalb
startet sie ganz normal per Doppelklick.

## 5. Einrichten

1. App starten. Sie hat **kein Dock-Symbol**, sondern ein Symbol in der
   **Menüleiste** – dort findest du „App öffnen“, „App schließen“ und die
   letzten Folien bzw. Übungsblätter je Fach.
2. Das Willkommensfenster führt durch die Einrichtung.
3. **Anmeldungen:** RZ-Benutzername (z. B. `ab123`) und Passwort eintragen –
   getrennt pro Quelle, also auch für DaphneTF. Die Passwörter landen im
   **Schlüsselbund**, nicht in einer Datei.
4. **Fächer hinzufügen:** unten in der Seitenleiste auf „Fach hinzufügen“.
5. Mit **⌥D** öffnest du die Dynamic Island (Ablage, Dateien, Sync-Status).

## Was macOS dich fragen wird

- **Dokumente-Ordner:** Ja – dort liegt das Projekt und die Downloads.
- **Erinnerungen/Kalender:** nur wenn du Fristen übernehmen willst.
- **Mitteilungen:** für „neue Datei“ und „Frist läuft ab“.

Alles läuft lokal. Es gibt keinen Server, kein Tracking, keine Telemetrie –
nur die Abrufe bei ILIAS/DaphneTF/den Kursseiten selbst.

## Wenn etwas schiefgeht

| Meldung | Lösung |
|---|---|
| `Abgebrochen in Schritt …` | Ursache beheben, Launcher erneut starten; Details in `logs/install.log` |
| `StudySync braucht Python 3.10 oder neuer` | Schritt 2, dann Terminal neu öffnen |
| `Die Xcode Command Line Tools fehlen` | `xcode-select --install`, warten, erneut versuchen |
| `xcrun: error: invalid active developer path` | `sudo xcode-select --reset` |
| `command not found: brew` | Homebrew installieren oder Python von python.org nehmen |
| App startet, zeigt aber keine Dateien | Einstellungen → Anmeldungen: „Verbindung testen“ |
| App findet die Engine nicht | Projektordner verschoben → `./install.sh` erneut ausführen |

## Deinstallieren

```sh
./uninstall.sh
```

Ohne Zusatz bleiben deine Fächer und Downloads erhalten; mit
`./uninstall.sh --alles` wird zusätzlich `config.json`, `session.json` und
`downloads/` gelöscht.
