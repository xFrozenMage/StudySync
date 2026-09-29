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
2. Kompiliert die native macOS-App und installiert sie direkt in deinen **/Applications**-Ordner.
3. Startet die App automatisch.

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

