# ILIAS Universität Freiburg – Downloader

Lädt deine Vorlesungsfolien, Skripte und Übungsblätter automatisch aus **ILIAS** (`ilias.uni-freiburg.de`), aus **Nextcloud-Shares** und von **beliebigen Websites** herunter, sortiert sie in deine Fächerordner und erinnert dich an Abgaben. Einmal einloggen – danach läuft alles automatisch im Hintergrund, ohne erneutes Einloggen und ohne Passwort-Ablage im Klartext.

> **Nicht nur ILIAS:** Jedes Fach kann aus einer von drei Quellen gespeist werden – ILIAS, Nextcloud-Share oder einer normalen Website mit PDF-Links. Gemischt ganz nach Bedarf.

Enthält:

- **CLI** (`run.py`) für Login, Fächer-Verwaltung, Sync und Sortierung
- **macOS-App** (SwiftUI, `app/`) als grafische Oberfläche mit Einstellungen, Benachrichtigungen und Abgabetermin-Vorschlägen
- **Automatischer Sync** (LaunchAgent `/ Daemon`) nach individuellem Wochenplan pro Fach

---

## Projekt herunterladen & App vollständig reproduzieren

Alles Nötige liegt im Git-Repository – aus einem frischen Checkout lässt sich die komplette Umgebung inklusive App bauen:

```bash
git clone https://github.com/xFrozenMage/StudySync.git
cd StudySync
./install.sh
```

`install.sh` übernimmt dabei automatisch:

1. **Python-Umgebung**: `python3 -m venv venv`, `pip install -r requirements.txt`, `venv/bin/playwright install chromium`
2. **App bauen & installieren**: `app/build_app.sh` → `swift build -c release`, App-Bundle mit Icon und Info.plist erstellen, signieren (Developer-Zertifikat, sonst ad-hoc), nach `/Applications` kopieren
3. **Auto-Sync-Daemon**: LaunchAgent anlegen und laden (`~/Library/LaunchAgents/de.studysync.autosync.plist`)

> Voraussetzung am Ziel-Mac: **Xcode** bzw. die Command-Line-Tools (für `swift build`, `sips`, `iconutil`, `codesign`).

Die Schritt-für-Schritt-Variante ohne `install.sh`:

```bash
git clone https://github.com/xFrozenMage/StudySync.git
cd StudySync
python3 -m venv venv
venv/bin/pip install -r requirements.txt
venv/bin/playwright install chromium
./app/build_app.sh
```

`./ilias.sh <befehl>` ist danach der CLI-Einstieg (Wrapper um `venv/bin/python run.py`).

---

## Funktionen

- **Einmal einloggen, alles synchronisiert** – die Session wird als Cookie-Datei (`session.json`) gespeichert, dein Passwort nie.
- **Optionale Auto-Login-Unterstützung**: Läuft die Session ab, meldet sich die App automatisch headless wieder an – Zugangsdaten liegen dabei **nur im Apple-Schlüsselbund** und werden ausschließlich über stdin übergeben.
- **Fächer-Verwaltung** mit individuellem Wochenplan (`plan`), Stichwort-Regeln für Folien/Übungen (`regeln`) und eigenem Zielordner (`pfad`).
- **3 Quellen pro Fach – ILIAS, Nextcloud oder Website:**
  - `ilias` – Kurs aus ILIAS derselben Uni (mit Login, Session-Cookies)
  - `web` – **Nextcloud-Share** (z. B. `nc.informatik.uni-freiburg.de`) mit PDFs, ohne Login nötig
  - `html` – **beliebige Website** mit direkten PDF-Links (Scans, Skriptsammlungen, …)
- **Automatische Sortierung** in `downloads/<Fach>/Folien` und `downloads/<Fach>/Uebungen` anhand von Stichworten (bereits heruntergeladene Dateien werden nicht erneut geladen).
- **Abgabetermin-Vorschläge** (App): Übungsblätter werden nach Terminen durchsucht und als Benachrichtigung vorgeschlagen – mit „Als Erinnerung übernehmen“-Aktion.

---

## Unterstützte Quellen im Detail

| Quelle | Beschreibung | Beispiel |
|---|---|---|
| **ILIAS** | Kurs aus `ilias.uni-freiburg.de`. Login einmalig, danach automatisch. | Vorlesungs-Kurs „Mathematik II“ |
| **Nextcloud** (`web`) | Ein Freigabe-Link (Share) eines Nextcloud-Ordners mit PDF-Dateien. Kein Login nötig, keine weiteren Konfigurationen. | `nc.informatik.uni-freiburg.de/index.php/s/…` |
| **Website** (`html`) | Eine beliebige Webseite, die PDF-Dateien direkt verlinkt. Die App sammelt alle passenden Links und lädt die Dateien. | Skriptsammlung, Übungsseite eines Dozenten |

Zielordner, Plan und Sortierregeln funktionieren bei allen drei Quellen identisch – der Mix entscheidet nur, **woher** die Dateien kommen, nicht **wohin** sie sortiert werden.

---

## Voraussetzungen

- macOS (App) / Python 3.11+ (CLI)
- Internetzugang zur Uni Freiburg (ILIAS / myLogin)

---

## Installation

```bash
# Python-Umgebung anlegen und Abhängigkeiten installieren
python3 -m venv venv
venv/bin/pip install -r requirements.txt

# Headless-Chromium für Playwright einmalig herunterladen
venv/bin/playwright install chromium

# (optional) Tests ausführen
venv/bin/pip install pytest
venv/bin/python -m pytest tests -q
```

Die CLI ist über `./ilias.sh <befehl>` erreichbar (Wrapper um `venv/bin/python run.py`).

---

## Schnellstart (CLI)

```bash
# 1) Einmalig am Uni-Login anmelden (öffnet ein Browserfenster)
./ilias.sh login

# 2) Kurse anzeigen und auswählen
./ilias.sh list               # alle Kurse aus ILIAS
./ilias.sh select             # interaktiv in config.json speichern

# 3) Ein Fach anlegen
./ilias.sh fach add --id 4165011 --name "Mathematik II | SoSe 26"

# 4) Herunterladen
./ilias.sh sync               # alle in config.json gespeicherten Fächer
./ilias.sh sync --all         # alle Fächer
./ilias.sh sync --faechtner --fach-id 4165011   # nur dieses Fach
```

---

## CLI-Referenz

### Einloggen & Anzeigen

| Befehl | Beschreibung |
|---|---|
| `run.py login` | Einmalig im Browser anmelden, Session als `session.json` speichern. |
| `run.py list` | Alle Kurse aus ILIAS auflisten. |
| `run.py kurse` | Kursliste von der Website holen und offline in der config speichern (nutzt optional Auto-Login). |
| `run.py inspect` | Diagnose: Struktur der eingeloggten ILIAS-Seite anzeigen. |
| `run.py select` | Kurse interaktiv auswählen und in der config speichern. |

### Sync

| Befehl | Beschreibung |
|---|---|
| `run.py sync` | Alle gespeicherten Fächer herunterladen. |
| `run.py sync --all` | Alle Fächer laden. |
| `run.py sync --faechtner` | Fächer aus `config.json` (`fach`) laden und direkt sortiert speichern. |
| `run.py sync --fach-id <ID>` | Nur dieses Fach synchronisieren (mit `--faechtner`). |
| `run.py sync --auto-login` | Bei abgelaufener Session automatisch anmelden (Zugangsdaten über stdin: `Benutzer\nPasswort`). |
| `run.py sync --no-browser` | Bei fehlgeschlagenem Auto-Login **kein** sichtbares Browserfenster öffnen (strikt, für Daemon/Hintergrund). |

### Sortierung

| Befehl | Beschreibung |
|---|---|
| `run.py sortieren` | Sortier-Plan anzeigen (ohne zu verschieben). |
| `run.py sortieren --fach <Name>` | Nur dieses Fach (Plan anzeigen). |
| `run.py sortieren --ausfuehren` | Dateien wirklich in Folien/Übungen verschieben. |

---

## Fächer-Verwaltung

Fächer werden in `config.json` unter `fach` geführt. Jedes Fach hat:

- `id` und `name`
- `quelle`: `ilias` (Standard), `web` (Nextcloud-Share) oder `html` (Website)
- `link` (nur bei `web`/`html`)
- `plan`: Wochenplan, z. B. `{"montag": "07:00"}`
- `regeln`: Stichworte für Folien/Übungen/Ausschluss
- `ziel`: Ziel-Unterordner (`Uebungen`, `Folien`)
- `pfad`: optional eigener Zielordner (Standard: `downloads/<Fachname>`)

### Befehle

```bash
# Fach aus ILIAS anlegen (mit Login)
run.py fach add --id 4165011 --name "Mathematik II | SoSe 26"

# Fach aus einem Nextcloud-Share (kein Login nötig)
run.py fach add --quelle web --link "https://nc.informatik.uni-freiburg.de/index.php/s/xYz123" --name "Technische Informatik"

# Fach aus einer beliebigen Website mit PDF-Links
run.py fach add --quelle html --link "https://www.dozent.de/skriptseite" --name "Lineare Algebra"

# Fächer auflisten / entfernen
run.py fach list
run.py fach remove --id 4165011          # oder --name "…"

# Sortierregeln setzen (kommagetrennte Stichworte)
run.py fach set-regeln --name "Mathe" --folie "folie,skript,vorlesung" --uebung "uebung,blatt,aufgabe" --ausschluss "alt,loesung"

# Zeitplan pro Fach (Wochentag = Uhrzeit HH:MM, leeres Argument entfernt den Tag)
run.py fach set-plan --id 4165011 --montag 07:00 --mittwoch ""

# Eigener Zielordner
run.py fach set-pfad --name "Technik" --pfad "/Users/du/Studium/Technik"   # leerer Pfad = Standard
```

---

## Auto-Login & Sicherheit

Falls gewünscht, kann die App eine abgelaufene Session **automatisch und ohne sichtbaren Browser** erneuern:

1. In der App: **Einstellungen → Auto-Login aktivieren**, Benutzername eingeben, Passwort speichern.
2. Das Passwort landet **ausschließlich im Apple-Schlüsselbund** (Service `de.studysync`).
3. Beim Ablaufen übernimmt die App die Anmeldung über den Uni-Login (Shibboleth), komplett headless.

**Sicherheitsdesign (verifiziert):**

- Das Passwort wird **nie in Dateien, Logs, UserDefaults oder Git** geschrieben.
- Die Übergabe an die Engine erfolgt **nur über stdin** (`Benutzer\nPasswort\n`) – nie als Kommandozeilenargument, also nie in der Prozessliste sichtbar.
- Nur die Session (Cookies) wird in `session.json` gespeichert – kein Passwort.
- `session.json`/`config.json`/`logs/` stehen in `.gitignore`.
- Der Daemon liest das Passwort direkt aus dem Schlüsselbund (`security find-generic-password`) und reicht es per stdin weiter.

> **Tipp:** Ohne Auto-Login öffnet `run.py login` einfach einmalig ein Browserfenster zum manuellen Anmelden, sobald die Session abläuft.

---

## macOS-App

### Build & Installation

```bash
./app/build_app.sh
```

Das Skript kompiliert die SwiftUI-App (`app/Package.swift`), erstellt das App-Bundle mit Icon und Info.plist, trägt den Projektpfad als `ILIASProjectDir` ein, signiert (bevorzugt Developer-Zertifikat, sonst ad-hoc) und installiert nach `/Applications` bzw. `~/Applications`.

### App-Funktionen

- **Fächer-Liste** mit Status (leere Zielordner werden als „(leer)“ markiert).
- **Kurse aktualisieren** (Fach hinzufügen) direkt aus der App – nutzt Auto-Login headless.
- **Fach-Detail** mit Wochenplan (`PlanEditor`, Änderungen werden sofort gespeichert), Regeln und Zielordner.
- **Entfernen-Dialog** mit der Bestätigung, dass nur der Eintrag entfernt wird (Downloads bleiben).
- **Einstellungen**: Abgabevorschläge, Ton, automatischer Sync, Login-Item, Auto-Login mit Schlüsselbund-Statusanzeige (gespeichert / nicht gespeichert / Fehler).
- **Abgabetermin-Vorschläge** aus Übungsblättern sowie Sync-Benachrichtigungen.
- **Verteilung auf anderen Mac**: Quellcode + `install.sh`/`uninstall.sh` unter `/tmp/ilias_paket/` bündeln (ohne venv/session/config/downloads), dann `./install.sh` auf dem Ziel-Mac ausführen.

---

## Automatischer Sync (LaunchAgent)

Für jedes Fach kann ein Wochenplan (z. B. montags 07:00) gesetzt werden. Ein schlafender Daemon wacht zum nächsten Termin auf (spätestens alle 5 Minuten, um Plan-Änderungen zu bemerken) und führt typische, wirklich fällige Fächer nur einmal pro Tag aus.

```bash
# LaunchAgent einrichten (prüft laufend auf fällige Fächer)
./ilias.sh autosync install

# Einmalige Fälligkeitsprüfung direkt ausführen (zum Testen)
./ilias.sh autosync run

# LaunchAgent entfernen
./ilias.sh autosync uninstall
```

- Deduplicaion pro Fach/Tag über `.autosync_ausgefuehrt.json`.
- Laufende Syncs werden über Marker-Dateien (`logs/`) vor Doppel-Ausführung geschützt.
- Mit Auto-Login läuft der Sync strikt headless (`--auto-login --no-browser`).
- Daemon-Logs liegen unter `logs/`.

---

## Konfiguration

Alle Daten liegen im Projektordner:

| Datei | Inhalt | Git |
|---|---|---|
| `config.json` | Ausgewählte Kurse, Fächer, Regeln, Pläne, `download_dir` | ignoriert |
| `session.json` | Session-Cookies (nur Cookies, kein Passwort) | ignoriert |
| `downloads/` | Heruntergeladene Ordnerstruktur | ignoriert |
| `logs/` | Sync-/Daemon-Logs | ignoriert |
| `.autosync_ausgefuehrt.json` | Sync-Dedupe-Status | ignoriert |

Standard-Zielordner: `downloads/` (änderbar über `download_dir` in `config.json` bzw. pro Fach über `pfad`).

Selbst platzierte Dateien in den Zielordnern (z. B. eigene Dateien in den
Wochen-Ordnern) werden vom Sync nie überschrieben: Er aktualisiert nur
Dateien, die er selbst zuvor geladen hat (erkennbar am Hash-Cache). Legst du
selbst eine Datei ab, deren Name einer ILIAS-Datei entspricht (PDF oder
sonstiges Format), bleibt deine Datei unangetastet und der Sync legt die
geladene Version als „`<Name> (1)`“ daneben ab (Ausgabe „`[ok] … (eigene
Datei … belegt den Namen)`“). Seit dieser Version werden alle vom Sync
geladenen Dateien im Hash-Cache registriert; beim ersten Sync nach dem Update
werden bereits vorhandene Dateien einmalig nachgetragen.

---

## Projektstruktur

```
.
├── run.py                 # CLI-Engine (Login, Fächer, Sync, Sortierung)
├── autosync.py            # Fälligkeitslogik + Zustand für den Auto-Sync
├── autosync_daemon.py     # Schlafender Daemon (LaunchAgent-Variante)
├── ilias.sh               # CLI-Wrapper (venv)
├── requirements.txt       # Python-Abhängigkeiten (playwright, certifi, …)
├── iliascore/             # Download-/Sortier-/TLS-Module
│   ├── tls.py             # SSL-Stack mit certifi-CA-Bundle (macOS)
│   ├── htmlpage.py        # Seiten-Handling (Link-Fächer)
│   ├── weblink.py         # Nextcloud-Share/Website-Handling
│   ├── classify.py        # Stichwort-Klassifizierung (Folien/Übungen)
│   ├── organize.py        # Sortierung/Umbenennen
│   ├── config.py          # Konfigurations-Lesen/Schreiben
│   └── weekdetect.py      # Wochentag-/Zeit-Umrechnung
├── app/                   # SwiftUI-App
│   ├── Package.swift
│   ├── Sources/StudySync/   # App: AppModel, Views, Schlüsselbund, …
│   ├── build_app.sh       # Build → /Applications
│   ├── make_icon.swift    # Icon-Generator (Fallback)
│   └── icon/              # AppIcon (png/icns/iconset)
└── tests/                 # 47 pytest-Tests
```

---

## Tests

```bash
venv/bin/python -m pytest tests -q
```

Derzeit **47 Tests**, abgedeckt sind u. a. Fälligkeitslogik, Wochentags-Umrechnung, Klassifizierung, Sortierung, Konfiguration, HTML-Parsing und Daemon (Mocks).

---

## Fehlerbehandlung

| Problem | Lösung |
|---|---|
| SSL/Certificate-Fehler bei Link-Fächern | `venv/bin/pip install certifi` (in `requirements.txt` enthalten) – `iliascore/tls.py` nutzt das certifi-Bundle automatisch. |
| „session.json ist leer/kaputt“ | Wird von `run.py` als „keine Session“ behandelt (kein Crash) – einfach einmal `run.py login` ausführen. |
| „Weißes Browserfenster“ beim Start | Session-Prüfung läuft headless; ein sichtbarer Browser öffnet sich nur noch beim manuellen Login-Fallback. |
| Auto-Login im Hintergrund zeigt Browser | Mit `--no-browser` (strikt) abbrechen statt Fenster zu öffnen – so verhält sich der Daemon. |
| Kein Dein Login mehr erkannt | `run.py login` im Browser ausführen oder Auto-Login in den Einstellungen konfigurieren. |

---

## Lizenz / Hinweis

Privates Projekt für den persönlichen Gebrauch an der Albert-Ludwigs-Universität Freiburg. Keine offizielle ILIAS-Schnittstelle – bitte nur in Übereinstimmung mit den Nutzungsbedingungen der Uni und des ILIAS einsetzen.