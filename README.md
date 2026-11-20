# StudySync

> **Dein intelligenter Uni-Begleiter für macOS (Universität Freiburg)**  
> Automatischer Download von Vorlesungsfolien & Übungen, Altklausuren von der Fachschaft, automatische ILIAS-Abgabe und Abgabefristen direkt in deinen Apple-Erinnerungen.

---

## 🚀 Installation & Start

Mit einem einzigen Befehl im Terminal installierst du die App und alle Abhängigkeiten:

```bash
git clone https://github.com/xFrozenMage/StudySync.git
cd StudySync
./install.sh
```

`install.sh` richtet alles automatisch ein:
1. Erstellt die Python-Umgebung und lädt den Headless-Browser.
2. Kompiliert die native macOS-App und installiert sie im systemweiten oder persönlichen Programme-Ordner.
3. Nennt bei der Erstinstallation den Befehl zum Öffnen. Eine zuvor laufende App wird neu gestartet.

> **Voraussetzung:** Ein Mac mit macOS 14+ und installierten Apple Command Line Tools (`xcode-select --install`).

---

## ✨ Was kann StudySync?

### ⚡ 1. Automatischer Sync im Hintergrund
Nie wieder manuell in ILIAS nach neuen Vorlesungsfolien oder Übungsblättern suchen. StudySync prüft deine Fächer regelmäßig im Hintergrund und lädt neue Materialien sofort herunter.
* **Unterstützte Quellen:**
  * **ILIAS** (`ilias.uni-freiburg.de`) – Reguläre Universitätskurse mit Login.
  * **DaphneTF** (`daphne.tf.uni-freiburg.de`) – Rechnernetze, AlgoDat und Co. an der Technischen Fakultät.
  * **Nextcloud-Shares & Websites** – Für Fächer mit externen Skriptsammlungen oder Dozenten-Websites.

---

### 📂 2. Perfekte Ordnerstruktur (Kein Download-Chaos)
StudySync sortiert alle heruntergeladenen Dateien automatisch in eine saubere, vorlesungsgerechte Struktur auf deiner Festplatte:

```text
StudySync/downloads/
├── Algorithmen und Datenstrukturen/
│   ├── Folien/
│   │   ├── Vorlesung-01.pdf
│   │   └── Vorlesung-02.pdf
│   └── Uebungen/
│       ├── Woche 01/
│       │   ├── uebungsblatt01.pdf
│       │   └── Musterloesung_Blatt01.pdf
│       └── Woche 02/
└── Mathematik II/
    ├── Folien/
    ├── Uebungen/
    └── Altklausuren & Pruefungsmaterial/
```

**Eigene Zielordner (neu):** Zusätzlich zu `Folien/`, `Uebungen/` und `Sonstiges/` kannst du pro Fach **frei benannte Zielordner** anlegen. Dateien, deren Name oder Fachordner eines der definierten Stichworte enthält, landen direkt darin – **ohne Wochenunterordner**, flach abgelegt. Die Reihenfolge der eigenen Ordner bestimmt die Priorität (erster Treffer gewinnt).

Konfiguration (CLI, JSON):
```bash
./venv/bin/python run.py fach set-regeln --id 42 \
  --folie "folie,skript" \
  --eigene-json '[{"ordner": "Muster & Vorlagen", "stichworte": ["muster", "vorlage"]}, {"ordner": "Prüfungsvorbereitung", "stichworte": ["klausur", "exam", "probeklausur"]}]'
```
*Reservierte Namen* werden automatisch verworfen – und zwar die, die das Fach **selbst** belegt. Heißt ein Zielordner z. B. `Slides` statt `Folien`, ist `Slides` als eigener Ordner gesperrt. Ebenso abgelehnt: Punkt-Namen (`..`, versteckte Ordner), Traversal, doppelte Namen und Regeln ohne Stichworte. Die App zeigt einen Grund an, statt still zu schlucken. Pfadtrennzeichen und `..` werden zu `_` sanitisiert.

> Eigene Ordner gelten für **neue** Downloads. Schon abgelegte Dateien rückt die App nicht von allein um – dafür einmalig „Sortieren“ in der Dateien-Ansicht auslösen.

* **Intelligente Versionserkennung:** Wenn ein Dozent ein Übungsblatt korrigiert und neu hochlädt (z. B. `Blatt_03_v2.pdf`), erkennt StudySync die Aktualisierung und informiert dich.

---

### 🎓 3. Altklausuren & Prüfungsmaterial (Fachschaft TF)
Direkt in der Detailansicht eines Fachs kannst du die offizielle **Klausurendatenbank (KlaDaBa)** der Fachschaft TF durchsuchen:
* **Kurs-Suche per Dropdown:** Wähle einfach den passenden Kurs aus der Datenbank.
* **Dozenten-Filter:** Wähle gezielt per Chip-Auswahl nur die Professoren aus, deren Klausuren du rechnen möchtest (z. B. *Prof. Dr. Kuhn* oder *Dr. Ernst August Frhr. v. Hammerstein*).
* **Kategorisierte Ordner:** Lädt Altklausuren, Gedächtnisprotokolle und Zusammenfassungen getrennt nach Semestern herunter.
* **Übersichtsordner:** Erstellt automatisch einen Ordner `Alle Altklausuren (Übersicht)/` mit Symlinks, damit du beim Lernen alle Prüfungen auf einen einzigen Blick hast.

---

### 📤 4. Übungsblatt-Abgabe (ILIAS-Assistent)
Direkt aus der App deine fertigen Übungsblätter einreichen – ohne lästiges Durchklicken auf ILIAS:
* **Akkordeon- & Gruppen-Erkennung:** Findet automatisch alle Tutoratsgruppen deines Kurses – selbst wenn sie in tief verschachtelten Klapp-Menüs liegen.
* **Wochen-Übersicht:** Zeigt alle Aufgaben (Blatt 1 bis 11), Fristen und den aktuellen Status (`Abgegeben`, `Offen`, `Frist abgelaufen`).
* **1-Klick Upload:** Wähle deine fertige PDF (oder lass StudySync deine `Abgabe_Blatt_04.pdf` automatisch erkennen) und lade sie per Klick hoch.
* **Quittungs-Screenshot:** StudySync sichert bei jeder Abgabe einen Bestätigungs-Screenshot als Beleg direkt neben deiner Lösung.
* **Direktsprung-Link:** Über das `🔗`-Symbol springst du mit einem Klick im Browser exakt auf die Abgabeseite deiner Gruppe.
* **Trockenlauf (Dry-Run):** Testet die Navigation und das Formular risikofrei, auch in der Semesterpause.

---

### ⏰ 5. Abgabetermine & Apple-Erinnerungen
* **Automatische Deadline-Erkennung:** StudySync analysiert heruntergeladene Übungs-PDFs nach Datumsangaben (z. B. *„Abgabe bis Donnerstag, 14:00 Uhr“*).
* **macOS-Erinnerungen & Kalender:** Ein Klick übernimmt die Frist direkt in deine Apple-Erinnerungen-App samt Benachrichtigung vor Ablauf der Zeit.
* **Dashboard-Countdown:** Im Dashboard siehst du immer, welche Abgaben als Nächstes fällig sind.

---

### 🎨 6. Pro Minimalist Glass Design
* **Native macOS SwiftUI App:** Entwickelt mit Liebe zum Detail im modernen, ruhigen Glas-Design (inspiriert von Linear, Raycast und Things 3).
* **Menüleisten-Widget:** Sync-Status und letzte Downloads immer unauffällig im Blick.
* **Schnelle Vorschau:** Dateien direkt in der App per Quick-Look einsehen.

---

### 🔒 7. Datenschutz & Sicherheit
* **Apple Schlüsselbund (Keychain):** Deine RZ-Zugangsdaten werden nach modernsten Sicherheitsstandards im macOS-Schlüsselbund verschlüsselt gespeichert.
* **Keine Cloud-Server:** StudySync läuft zu 100 % lokal auf deinem Mac. Es gibt keinen Zwischenserver, kein Tracking und keine Telemetrie.

---

## 📖 Erste Schritte in der App

1. **App starten:** Öffne **StudySync** aus deinem Programme-Ordner.
2. **Anmeldung einrichten:** Klicke auf das Zahnrad (Einstellungen) → Reiter **„Anmeldungen“** und trage dort deine RZ-Benutzerdaten (z. B. `ab123`) ein – getrennt pro Quelle, also auch für DaphneTF, falls du dort geschützte Dateien brauchst. Die Passwörter werden sicher in deinem Apple-Schlüsselbund gespeichert.
3. **Fächer hinzufügen:** Klicke unten in der Seitenleiste auf **„Fach hinzufügen“**. Wähle deine Kurse aus der Liste deiner belegten ILIAS-Veranstaltungen oder füge Daphne-/Web-Links hinzu.
4. **Fertig!** StudySync synchronisiert ab jetzt deine Unterlagen automatisch.

### ✏️ Namen anpassen

Die Namen aus ILIAS sind lang und maschinell (`Mathematik II für Studierende der
Informatik - Vorlesung | SoSe 26`). Du kannst sie auf einen Namen kürzen, mit dem
du selbst arbeitest — an drei Stellen:

* **Beim Anlegen:** Nach „Hinzufügen“ bei ILIAS-Kursen kommt ein Dialog mit dem
  vorbelegten Namen, den du frei überschreiben kannst.
* **Rechtsklick in der Seitenleiste** auf das Fach → **„Umbenennen…“**
* **Doppelklick auf die Überschrift** oben in der Fachansicht

> **Achtung:** Der Name ist auch der Ordnername. Beim Umbenennen wandert der
> Download-Ordner mit, damit die bereits geladenen Dateien nicht zurückbleiben.
> Ist der Zielordner schon vergeben oder hast du im Fach selbst einen eigenen
> gewählt, bleibt der Ordner stehen — StudySync sagt dir dann, wo er geblieben ist.
---

## 🧩 Für Entwickler: Eine neue Quelle hinzufügen

Jede Quelle (ILIAS, DaphneTF, Nextcloud, Website) ist **genau eine Python-Datei**
unter `iliascore/quellen/`. Die App kennt keine Quellen hart verdrahtet – sie liest
die Liste zur Laufzeit aus dem Backend. Eine neue Quelle braucht deshalb
**keine Änderung an `run.py`, `config.py` oder am Swift-Code und keinen App-Rebuild.**

### 1. Datei anlegen

```bash
cp iliascore/quellen/website.py iliascore/quellen/moodle.py   # Vorlage
```

Der Dateiname muss der Kennung entsprechen, die du in `config.json` als
`"quelle"` speicherst (`iliascore/quellen/nextcloud.py` nutzt z. B. `"web"` –
die Kennung darf vom Dateinamen abweichen, die alten Kennungen bleiben so erhalten).

### 2. Pflichtbestandteile

```python
QUELLE = {
    "quelle":      "moodle",              # eindeutig, == Kennung in config.json
    "label":       "Moodle",              # Anzeigename in der App
    "symbol":      "graduationcap.fill",  # SF-Symbol (SwiftUI)
    "farbe":       "orange",              # blue | indigo | teal | orange | purple | green | red
    "reihenfolge": 5,                     # Sortierung in der App
    "auth":        "form_login",          # keine | form_login | browser_login
    "oeffentlicher_zugriff": True,        # geht es ohne Anmeldung (auch nur teilweise)?
    "felder": [
        {"typ": "name", "platzhalter": "z. B. Algorithmentheorie"},
        {"typ": "link", "platzhalter": "https://moodle.uni-freiburg.de/c/1"},
    ],
    "faehigkeiten": ["download"],          # download | abgabe | kursliste
}

def is_supported(text: str) -> bool:
    """Wird benutzt, um einen eingefügten Link automatisch zuzuordnen."""
    return "moodle.uni-freiburg.de" in (text or "")
```

**Felder für das Formular** (`"typ"`):

| Typ | Bedeutung |
|---|---|
| `name` | Anzeigename des Faches (Pflicht) |
| `link` | URL, wird per `is_supported` geprüft |
| `kursliste` | Auswahl aus `list_eintraege()` statt Freitextfeld |
| `passwort` | optionales Feld, nur bei `auth != "keine"` sinnvoll |

`"oeffentlicher_zugriff"` beantwortet die Frage, die nur die Quelle kennen kann:
Kommt der Nutzer ohne Anmeldung überhaupt noch zu Dateien? `False` heißt, die ganze
Quelle ist ohne Login dicht (ILIAS), `True` heißt, öffentlich geht und nur
geschützte Dateien fehlen (DaphneTF). Die App formuliert ihre Hinweise danach.

### 3. Dateien holen

Einfache Quellen reichen **eine** Funktion:

```python
def sync_fach(fach, target_root, on_file=None, pw=None) -> int:
    """Ein Fach, keine eigene Sitzung. Gibt die Anzahl Dateien zurück."""
```

Quellen, die eine eigene Sitzung brauchen oder mehrere Fächer in einem Aufruf
verarbeiten (ILIAS, DaphneTF), nehmen `sync_alle`:

```python
def sync_alle(faecher, cfg, opts) -> bool:
    """Alle Fächer der Quelle in einem Aufruf. True = kein Fehler."""
```

`opts` enthält `creds` (Benutzer, Passwort), `pw` (Playwright oder `None`),
`on_file` (Callback oder `None`) und `no_browser` (bool). `opts["creds"]` kommt
aus dem Apple-Schlüsselbund über stdin – **nie** als Kommandozeilenargument.
Gibt es in `opts` kein `no_browser`, poppt kein Browser auf, wenn etwas fehlt:
Die Quelle meldet sich mit einer lesbaren Meldung und lässt die übrigen Quellen weiterlaufen.

Optional und nur wo die Fähigkeiten es verlangen:

```python
def list_eintraege(creds=None) -> list[dict]:   # für "kursliste"
def pruefe_login(creds) -> tuple[bool, str]:     # für auth != "keine" (Button "Verbindung testen")
```

### 4. Prüfen

```bash
./venv/bin/python run.py quellen list            # Liste + Vertragsfehler
./venv/bin/python run.py quellen list --json     # genau das, was die App liest
./venv/bin/python -m pytest tests -q             # Vertragstests
```

Fehlt ein Pflichtschlüssel oder ist ein Wert unbekannt, meldet die Registry das
als **Fehler der Quelle** (`fehler` in der JSON-Ausgabe, sichtbar in der App) –
statt sie zu überspringen. Der Vertrag steht vollständig im Docstring von
`iliascore/quellen/__init__.py`.

### 5. App neu starten

Danach genügt ein Neustart der App: Sie liest die Registry beim Start und beim
Öffnen der Einstellungen neu ein. Es ist **kein Build und keine Installation**
nötig, weil die App `run.py` und `iliascore/` aus dem Projektordner verwendet.

### Was noch Swift-Arbeit braucht

Für eine Standardquelle: **nichts**. Nur wenn du über den Vertrag hinauswillst:

| Wunsch | Aufwand |
|---|---|
| eigener Feldtyp im Formular (z. B. Semester, Dozent) | `QuellenEintrag.Feld.Typ` + Formular in `FachHinzufuegenView` |
| neue Fähigkeit mit eigener UI (z. B. Upload zu einer Nicht-ILIAS-Plattform) | `FachDetailView` + Upload-Pfad in `run.py` |
| neue Auth-Art | `auth` in `_AUTH_ARTEN`, Sitzungsaufbau, Keychain-Zuordnung |

### Eigene Abgabe-Plattform hinzufügen

Abgabe-Plattformen sind bewusst von Download-Quellen getrennt: Ein Fach kann
Materialien etwa über DaphneTF laden und eine Lösung über ILIAS, Moodle oder
eine spätere Plattform einreichen. Eine Plattform ist eine Datei unter
`iliascore/abgaben/` mit einem `ABGABE`-Dict und einer `Abgabe`-Klasse, die
von `AbgabeAdapter` erbt. Das Muster entspricht den Quellen:

```python
ABGABE = {
    "abgabe": "moodle", "label": "Moodle",
    "symbol": "tray.and.arrow.up.fill", "farbe": "orange",
    "quelle": "moodle", "reihenfolge": 1,
    "dateitypen": [".pdf"],
    "felder": [{"typ": "kurs_id", "platzhalter": "Moodle-Kurs-ID"}],
}
```

Implementiere dazu `einheiten(...)` und `hochladen(...)`; die Registry prüft
den Vertrag beim Start.

Beides wird in der Fachdetailansicht unter **Regeln & Sync** verwaltet, in zwei
getrennten Karten:

* **Material-Quellen** – mehrere Quellen an einem Fach, pro Quelle ihre
  Dateiregeln. Über die Kopf-Aktion der Karte kommt eine weitere dazu.
* **Abgabe-Ort** – eine Liste der Möglichkeiten, aus der **gewählt** wird.
  Einen Knopf zum Hinzufügen gibt es absichtlich nicht: Eine Möglichkeit
  wählen *ist* das Anlegen, und zwar genau einmal. Sie entsteht auf einem von
  zwei Wegen, und welches, steht deklarativ in `ABGABE`:

  | `"quelle"` in `ABGABE` | Woher die Möglichkeit kommt |
  |---|---|
  | `"ilias"` (ein Quellentyp) | Über eine Material-Quelle genau dieses Typs. Der Abgabe-Ort erbt deren Kurs – für ILIAS ist es damit immer der Kurs, aus dem geladen wird. Ohne passende Quelle erscheint die Plattform gar nicht erst. |
  | `""` | Eigenständig. Die Karte fragt dafür die Felder aus `ABGABE["felder"]` ab (`--feld typ=wert` ans CLI). |

  Neue Plattformen erscheinen dadurch von selbst, ohne Änderung an der App.
