# StudySync · Fehlerbericht vom 20. November 2026

**Geprüfter Stand:** Arbeitskopie auf Basis von Git-Commit `5a79300`, einschließlich der bereits vorhandenen Änderungen an AppEntry, TerminExtraktor, Timeline und TimelineTests. Die Zeilenangaben beziehen sich auf diesen Stand. Swift-Dateien ohne Verzeichnisangabe liegen unter `app/Sources/StudySync/`.

**Ergebnis:** 88 dokumentierte Befunde mit Lösungsvorschlägen, davon 19 mit hoher, 55 mit mittlerer und 14 mit niedriger Priorität.

Die umgesetzten Korrekturen und Hinweise zur Nachprüfung stehen im [Umsetzungsprotokoll](#umsetzung-der-korrekturen).

## Wegweiser

| Bereich | Inhalt |
|---|---|
| [Dateien, Datenverlust und Zuordnung](#dateien) | F01–F13 |
| [Synchronisierung und Quellen](#quellen) | F14–F26 |
| [Einstellungen, Drag-and-drop und Zeitplanung](#einstellungen) | F27–F39 |
| [Suche, Timeline, Versionsvergleich und Statusanzeige](#anzeige) | F40–F52 |
| [Altklausuren und Fachschaftskatalog](#klausuren) | F53–F60 |
| [Installation, Selbstupdate und lokale Daten](#installation) | F61–F72 |
| [Weitere Robustheits- und Diagnosebefunde](#robustheit) | F73–F88 |
| [Abnahme der wichtigsten Korrekturen](#abnahme) | Prüffälle |
| [Durchgeführte Prüfung und Grenzen](#pruefumfang) | Testprotokoll |

## Umsetzung der Korrekturen

Die Fundstellen im ursprünglichen Bericht beziehen sich auf den oben genannten Prüfstand. Die folgende Liste beschreibt den korrigierten Stand im Arbeitsverzeichnis. Die App wurde als macOS-Paket in einer separaten Testkopie gebaut. Die lokalen Prüfläufe verwendeten Testdateien und simulierte Antworten.

| Nr. | Umsetzung |
|---|---|
| F01 | Der Updater prüft den lokalen Git-Stand und baut den Zielstand in einer separaten Arbeitskopie. Abruf- und Buildfehler lassen den Projektstand stehen. Das Rollback nach einem Austausch prüft den erwarteten Git-Stand und verwendet `reset --keep`. |
| F02 | Vor dem Austausch wird der lokale Inhalt gegen den Besitzstand geprüft. Lokal bearbeitete Dateien behalten ihren Inhalt. Ein abweichender Download erhält einen parallelen Zielpfad. |
| F03 | Der Austausch folgt erst nach erfolgreicher Sicherung des Vorgängers. Eine unvollständige Sicherung wird entfernt und der Schreibfehler weitergemeldet. |
| F04 | Die Stapelsortierung überträgt den Besitzvermerk nur für zuvor verwaltete Dateien mit passendem Inhalt. |
| F05 | Die Verschiebefunktion meldet den tatsächlich belegten Zielpfad. Protokoll und Besitzstand verwenden diesen Pfad. |
| F06 | Anlegen und Umbenennen prüfen bereits eingetragene Fachpfade. Beim Umbenennen bricht ein belegtes Ziel vor der Änderung des Fachnamens ab. |
| F07 | Übertragungen erhalten eindeutige, versteckte StudySync-Temporärnamen. Die Bereinigung sucht nur nach diesem Muster und entfernt hinreichend alte Dateien. |
| F08 | Fachbefehle sperren Lesen, Ändern und Speichern gemeinsam. Die Kursliste und Kursauswahl übernehmen die jeweilige Teiländerung in den frisch gelesenen Stand. |
| F09 | Das Manifest prüft, ob an der Stelle weiterhin derselbe symbolische Link liegt. Die App prüft dessen Ziel vor dem Verschieben in den Papierkorb erneut. |
| F10 | Eine lokale Zuordnung reserviert je Dokumentquelle einen stabilen Zielpfad. Weitere gleichnamige Quellen erhalten getrennte Pfade. Die Herkunft älterer Dateien kann nur soweit berücksichtigt werden, wie sie in den vorhandenen Zustandsdateien erfasst wurde. |
| F11 | Die Bereinigung behält Besitznachweise für Dateien, deren Elternordner zurzeit nicht verfügbar ist. |
| F12 | Beide Ordnermerkmale werden in Python und Swift auf ihren Dateityp geprüft. Der Modus für vorhandene Fachordner wird weiterhin anhand der Ordnerstruktur erkannt. |
| F13 | Erneutes Anlegen einer vorhandenen ID weist Änderungen am effektiven Fachordner zurück. Für diese Änderungen sind Umbenennen und Zielordnerwechsel zuständig. |
| F14 | Die Adapter geben fehlgeschlagene Downloads an den aufrufenden Sync zurück. ILIAS behandelt Netzfehler, Zeitüberschreitungen, ungültige Antworten und Serverüberlastung als fehlgeschlagene Übertragungen. |
| F15 | Der zentrale Leser und der Klausurdownload prüfen die angekündigte Länge vor dem Übernehmen der Datei. |
| F16 | Die Erreichbarkeit einer Quelle ergibt sich aus ihrem eigenen Abruf. Vorprüfungen blockieren keine ganze Quellengruppe mehr. |
| F17 | Abrufe verwenden das Protokoll und den Port der Quellenadresse. Der Scheduler verwendet den allgemeinen Netzwerkstatus. |
| F18 | Website und Daphne lesen echte Ankerattribute mit einem HTML-Parser. Der Parser dekodiert HTML-Entitäten. |
| F19 | Website-URLs werden bei verlinkten und direkten Dateien kodiert. |
| F20 | Website und Daphne berücksichtigen explizit zugelassene Endungen bei der Linkauswahl. ILIAS reicht die ausdrückliche Auswahl bis zum Downloader durch. |
| F21 | Die Versionsprüfung und Terminsuche verwenden den eingerichteten Übungsordner. |
| F22 | Nextcloud übernimmt das Installationspräfix in die Anfragen und berücksichtigt es bei DAV-Antworten. |
| F23 | Nextcloud gibt den vollständigen relativen Dateinamen an die URL-Kodierung weiter. |
| F24 | Parallele Downloads schreiben in getrennte temporäre Dateien. Die Übernahme, Namenswahl und Vorgängersicherung laufen serialisiert. |
| F25 | Website-Links verwenden die endgültige Antwortadresse und berücksichtigen ein HTML-Basiselement. |
| F26 | Daphne dedupliziert Unterseiten in der Reihenfolge der Links und meldet die Begrenzung. |
| F27 | Die Fachansicht sendet auch die leere Liste eigener Regeln. |
| F28 | Die Fachansicht bestätigt die Speicherung und startet Folgeaktionen erst nach erfolgreichem Speichern. |
| F29 | Der Drop-Dialog übernimmt die automatische Klassifizierung einschließlich Wochenordner. |
| F30 | Empfohlene eigene Ordner erscheinen unter ihrem Namen und lassen sich übernehmen. |
| F31 | Fächerwechsel und Abbruch beenden die alte Drop-Analyse. Abgebrochene Aufgaben können den Dialogzustand nicht übernehmen. |
| F32 | Der Regelparser prüft den Eingabetyp und den bereinigten Namen gegen reservierte Ordner und doppelte Regeln. |
| F33 | Eine Null im Elternordner verdeckt keine gültige Blattnummer aus dem Dateinamen. |
| F34 | Der CLI-Scheduler liest pro Quelle dieselben Schlüsselbundkonten wie die App und gibt Anmeldedaten per JSON an den Sync weiter. |
| F35 | Der CLI-Scheduler lässt jede Quelle ihre eigene Verbindung prüfen. |
| F36 | Ein fehlgeschlagener fälliger Lauf führt zu einem Fehlerstatus und lässt den Termin offen. |
| F37 | Die Wiederholungsfrist beginnt nach Abschluss des fehlgeschlagenen Versuchs. |
| F38 | Abgelehnte Fachbefehle im geprüften Umfang geben einen Fehlercode zurück. |
| F39 | Die Konfiguration prüft das JSON-Wurzelobjekt und die Fächerliste vor der Migration. |
| F40 | Die Fachsuche prüft Begriffe, die im Titel fehlen, im PDF-Inhalt. |
| F41 | Ab dem 201. Treffer erklärt die Ansicht, dass die ersten 200 Treffer angezeigt werden. |
| F42 | Suchabbruch erreicht die Hintergrundaufgabe und wird beim Durchlaufen der Dateien und PDF-Seiten geprüft. |
| F43 | Die Timeline erfasst eigene Regelordner unter Sonstiges. Mehrfach erfasste Pfade erscheinen einmal. |
| F44 | Eine Datei wie `Formelsammlung.v2.pdf` ohne gleichnamiges Original bleibt sichtbar. Existiert ein Original mit passendem Basisnamen daneben, deutet der Scanner das Muster weiterhin als Sicherung. |
| F45 | Der Timeline-Volltext wird bei geänderten Dateimetadaten neu ermittelt. Der gemeinsame PDF-Cache berücksichtigt Änderungszeit, Erstellungszeit und Dateiidentität. |
| F46 | Ein Scan räumt verwaiste Datumseinträge erreichbarer Fachordner auf. Beim Entfernen eines Fachs in der App wird dessen Pfadbestand gelöscht. Bei einem externen Austausch unter demselben Pfad zwischen zwei Scans bleibt das erste Datum erhalten. |
| F47 | Die Timeline hasht Kandidaten mit mehrfach vorkommendem Namen und verwendet Ergebnisse erneut, solange die Dateimetadaten übereinstimmen. |
| F48 | Der Vergleich kennzeichnet die Teilansicht, wenn eine Fassung länger als 1.200 Textzeilen ist. |
| F49 | Die Zusammenfassung zählt Wörter auch in mehrzeiligen bzw. längeren Diff-Segmenten. |
| F50 | Eine strukturierte Versionsmeldung erhält den vollständigen Dateinamen und Zielpfad. Die Benachrichtigung verweist auf die Vorgängerdatei im selben Ordner. Der Versionswähler liest die Nummer aus dem letzten Suffix. |
| F51 | Das Dashboard hält den Ausgang des letzten Versuchs getrennt vom Zeitpunkt des letzten Erfolgs und zeigt den laufenden Sync vorrangig an. |
| F52 | Die Statistik und die Website-Downloadanzeige sprechen von Dateien. |
| F53 | Der Katalogcache trennt ungefilterte und nach Dozent gefilterte Kataloge. |
| F54 | Abgelaufene Kataloge werden vollständig neu gelesen. Auch Korrekturen auf älteren Seiten gelangen in den Cache. |
| F55 | Die Klausurdatei-ID bestimmt das eindeutige Ziel. Ein vorhandener, StudySync zugeordneter Pfad wird nur bei passendem Inhalt übersprungen. Ältere Bestände ohne Datei-ID können beim ersten Abgleich eine zusätzliche Kopie ergeben. |
| F56 | Die Links in der Übersicht erhalten bei weiteren Namenskonflikten eine Nummer. |
| F57 | Ein PDF-Download prüft Inhalt und Antworttyp. Login-Antworten gehen in den Anmeldepfad und HTML-Fehlerseiten werden nicht als PDFs gespeichert. |
| F58 | Die Größenbegrenzung gilt für jede Antwort einschließlich der Antwort nach erneutem Login. |
| F59 | Klausurdateien werden auf zulässige Dateinamen und auf einen aufgelösten Pfad innerhalb des Fachordners geprüft. |
| F60 | Der Katalogcache liest, ergänzt und schreibt unter derselben Sperre. |
| F61 | Fehlt ein Entwicklerzertifikat, erreicht der Installer die Ad-hoc-Signierung und prüft deren Ergebnis. |
| F62 | Der Installer installiert bzw. repariert die Python-Abhängigkeiten und Chromium bei einem erneuten Lauf. |
| F63 | Bei geänderten Abhängigkeiten bereitet das Update eine neue Python-Umgebung vor. Die alte Umgebung bleibt bis zum bestätigten Start für das Rollback erhalten. |
| F64 | Der Update-Helfer meldet den Abschluss an die laufende App. Die Statusdatei dient zusätzlich der Zustellung beim Start. |
| F65 | Das Selbstupdate verwendet denselben konkreten Bundle-Pfad für Einbau und Neustart. Fehlt dort das Schreibrecht, meldet der Helfer den Grund. |
| F66 | Der Updater prüft Build, Python-Umgebung und eine Startbestätigung mit eindeutiger Kennung für den erwarteten Bundle-Pfad. Ein Fehler führt zu einer Fehlermeldung aus dem jeweiligen Schritt. |
| F67 | Die Updateprüfung berücksichtigt Zweig, lokale Änderungen und beide Richtungen des Git-Vergleichs. Ein abweichender lokaler Stand wird im Menü angezeigt. |
| F68 | Die zuletzt angelegte Konfigurationskopie erhält private Dateirechte. |
| F69 | Datierte Konfigurationskopien sind von Git ausgeschlossen. Der neue Updater erstellt sie beim Abruf nicht mehr. |
| F70 | `--alles` umfasst bekannte Konfigurationskopien, Sitzungen, Kataloge, Besitz- und Timeline-Zustände im Projekt. Der Downloadordner im Projekt gehört weiterhin zum ausdrücklich gewählten Löschumfang. |
| F71 | Die Anleitung nennt den Befehl zum Öffnen nach der Erstinstallation. |
| F72 | Die CLI-Hilfe beschreibt `install` als Migration vom alten LaunchAgent und `run` als einmaligen Lauf. |
| F73 | Konfigurationstests verwenden eigene Pfade. Die Testvorrichtung stellt keine Momentaufnahme über die echte Konfiguration zurück. |
| F74 | ILIAS speichert den Sitzungsstand atomar mit privaten Dateirechten. |
| F75 | Die Kursaktualisierung nutzt eine vorhandene Sitzung auch ohne hinterlegtes Passwort. |
| F76 | Die Stapelsortierung prüft unmittelbar im Fachordner liegende Dateien. |
| F77 | Der PDF-Vergleich meldet, welche Fassung nicht lesbar ist oder keinen extrahierbaren Text enthält. |
| F78 | Ein Drop auf dieselbe Datei meldet „Bereits am Ziel“. |
| F79 | Die veralteten Aufrufe und die im Bericht genannten Compilerwarnungen wurden korrigiert. |
| F80 | Mehrere Dozentenfilter werden aufgelöst. Die Ergebnisse werden anhand der Eintrag-ID vereinigt. |
| F81 | Schlägt das Entfernen im Schlüsselbund fehl, meldet die App den Fehler. Sie behält das bisherige Konto bei und behandelt einen fehlgeschlagenen Kontowechsel gesondert. |
| F82 | Mehrfach-Drops werden abgelehnt. Die Fachkachel fordert eine einzelne Datei an. |
| F83 | Ein fehlgeschlagener Vorschauaufruf zeigt einen Dialog mit dem Dateinamen. |
| F84 | Nextcloud weist Weiterleitungen auf unverschlüsseltes HTTP ab und entfernt sensible Header bei einem Wechsel der Herkunft. |
| F85 | Die Konfigurationsanzeige unterscheidet Dateizugriffsfehler, ungültige JSON-Daten und unpassende Felder. |
| F86 | Die Dateitypermittlung führt Cacheänderungen unter einer gemeinsamen Sperre zusammen. |
| F87 | Die Updateprüfung behält bei Git-Fehlern ihren letzten bestätigten Stand. Das Menü kann den Fehler anzeigen. |
| F88 | Eine Prozesssperre umfasst Abruf, Build, Installation und Startprüfung. Das Menü zeigt währenddessen den laufenden Vorgang an. |

### Ergebnisse der Nachprüfung

- 538 Python-Tests bestanden. 33 Fälle wurden zusätzlich zu den beiden ausgelassenen Testdateien durch den Filter für Abgabe und Upload ausgeschlossen.
- 25 Swift-Tests bestanden. Geprüft wurden die Python-Anbindung, Sync-Wiederaufnahme und Timeline.
- Das macOS-Release-Paket wurde gebaut. Seine Ad-hoc-Signatur und die Paketinformationen wurden erfolgreich geprüft.
- Für das Selbstupdate wurden der Schutz vor lokalen Änderungen, ein fehlgeschlagener Abruf, ein Buildfehler und die Rückkehr zum vorherigen Paket nach einem simulierten Startfehler geprüft.

### Grenzen der Nachprüfung

Das Abgabe- und Upload-Tool war vom Prüfauftrag ausgenommen. Externe Anmeldung, Schlüsselbundberechtigungen sowie ein echtes Selbstupdate mit Austausch der laufenden App wurden nicht ausgeführt. Die Update-Tests verwendeten separate Git-Repositories und simulierte App-Pakete.

## Wie der Bericht zu lesen ist

**Beobachtet** bedeutet, dass der beschriebene Effekt mit lokalem Beispielmaterial im Programmcode auftrat. Bei simulierten Netzwerkantworten oder Schreibfehlern steht die Simulation ausdrücklich dabei. **Codebefund** bedeutet, dass sich Auslöser und Wirkung aus den angegebenen Programmstellen ergeben. Aussagen zu möglichen Schäden beschreiben die Folge, falls die genannten Voraussetzungen eintreten. **Hoch** bezeichnet möglichen Datenverlust, falsche Datenzuordnung, einen Installationsblocker oder einen erheblichen unbemerkten Funktionsausfall. **Mittel** bezeichnet einen falschen oder ausgefallenen Arbeitsablauf. **Niedrig** bezeichnet begrenzte Anzeige-, Diagnose- oder Wartungsmängel.

<a id="dateien"></a>

## Dateien, Datenverlust und Zuordnung

### F01 · Hoch · Ein fehlgeschlagenes Selbstupdate verwirft lokale Projektänderungen

**Codebefund.** Schon ein fehlgeschlagener Abruf, etwa bei Netzverlust oder wegen kollidierender Änderungen, setzt den Rollback-Schalter. Das Skript führt daraufhin einen harten Reset auf den vor dem Abruf ermittelten Commit aus. Damit gehen ungesicherte Änderungen an versionierten Dateien verloren, auch wenn das Update selbst nichts geändert hat. Der Dialog warnt vor offenen Einstellungen. Im geprüften Arbeitsstand lagen tatsächlich vier geänderte Quelldateien bzw. Tests. Das Update wurde nicht ausgelöst. **Korrektur:** Bei fehlgeschlagenem Abruf ohne Änderung sofort beenden. Updates in einer eigenen sauberen Arbeitskopie bauen und nur das fertige Paket austauschen. Fundstellen: `AppUpdate.swift:90–133,154–159`, `AppEntry.swift:891–903`.

### F02 · Hoch · Lokal bearbeitete Downloads können ohne Sicherung verschwinden

**Beobachtet.** Eine verwaltete Datei enthielt ursprünglich „online“. Nach einer lokalen Bearbeitung zu „meine Annotation“ lieferte die Quelle wieder „online“. Das Ergebnis der Versionsfunktion lautete `unveraendert`. Auf der Platte stand danach „online“, eine Vorgängerversion gab es nicht. Der Vergleich verwendet den früheren Download-Hash und den neuen Serverinhalt. Der tatsächliche lokale Inhalt fehlt in der Entscheidung, anschließend ersetzt die Funktion die Datei. **Korrektur:** Vor dem Ersetzen den aktuellen lokalen Hash gegen den letzten Download prüfen. Bei lokaler Änderung beide Fassungen erhalten. Fundstelle: `iliascore/versions.py:497–515`.

### F03 · Hoch · Eine fehlgeschlagene Versionssicherung verhindert das Überschreiben nicht

**Beobachtet mit simuliertem Kopierfehler.** Beim Einspielen einer neuen Version scheiterte das Anlegen der Sicherung. Die Funktion meldete trotzdem `update`, ersetzte das Original und hinterließ keine Sicherung. Das kann etwa relevant sein, wenn für die zusätzliche Kopie kein Platz mehr ist, die neue Datei aber schon temporär vorliegt. **Korrektur:** Sicherungsfehler an den Aufrufer zurückgeben. Das Original erst ersetzen, wenn die Sicherung vollständig geschrieben ist. Fundstelle: `iliascore/versions.py:419–431,504–514`.

### F04 · Hoch · Stapelsortierung erklärt private Dateien zu StudySync-Eigentum

**Beobachtet.** Eine selbst angelegte, zuvor unregistrierte `Notiz.txt` lag lose im Fachordner. Nach „sortieren --ausfuehren“ stand `Sonstiges/Notiz.txt` im Manifest der beim Entfernen des Fachs aufräumbaren Dateien. Die Stapelsortierung registriert jedes erfolgreich verschobene Ziel pauschal als eigenen Download. Der Nutzer kann die Notiz beim späteren Entfernen des Fachs mit in den Papierkorb verschieben. **Korrektur:** Die Herkunft vor dem Verschieben prüfen und nur bereits verwalteten Dateien ihren Besitzvermerk an den neuen Ort mitgeben. Fundstellen: `run.py:3249–3274`, `iliascore/manifest.py:114–148`, `AppModel.swift:1117–1142`.

### F05 · Hoch · Ein Namenskonflikt beim Stapelsortieren registriert die falsche Datei

**Beobachtet.** Im Ziel lag bereits eine private `Konflikt.txt` mit anderem Inhalt. Die einsortierte Datei erhielt korrekt `Konflikt (1).txt`. Protokoll und gespeicherter Hash-Eintrag nannten jedoch `Konflikt.txt`. Dadurch wird gerade das private Original als aufräumbar behandelt. Anders als F04 tritt diese Verwechslung auch bei einer berechtigt verwalteten Quelldatei auf. **Korrektur:** Den tatsächlich verwendeten Zielpfad aus `move_file` zurückgeben und ausschließlich diesen Pfad protokollieren und registrieren. Fundstellen: `iliascore/organize.py:216–233`, `run.py:3251–3263`.

### F06 · Hoch · Umbenennen auf einen belegten Fachordner verbindet zwei Fächer

**Beobachtet.** Zwei Fächer „Alt“ und „Neu“ hatten jeweils einen gefüllten Ordner. Beim Umbenennen von „Alt“ in „Neu“ warnte das Programm vor dem belegten Ziel, meldete anschließend Erfolg und speicherte beide Fach-IDs unter „Neu“. Die alten Dateien lagen noch in „Alt“, während beide Fächer künftig „Neu“ verwendeten. Auch das Anlegen prüft die Fach-ID, nicht die Eindeutigkeit des effektiven Ordners. Unterschiedliche Namen können nach der Bereinigung identisch werden. **Korrektur:** Einen belegten Zielpfad vor jeder Konfigurationsänderung ablehnen. Beim Anlegen die aufgelösten Fachpfade über alle IDs vergleichen. Fundstellen: `run.py:2979–3009`, `iliascore/config.py:790–835`, `iliascore/organize.py:25–32,71–78`.

### F07 · Hoch · Die Download-Bereinigung löscht auch fremde Teildateien

**Beobachtet.** Eine selbst angelegte `private.part` verschwand bei der Bereinigung des Fachordners. Vor dem ILIAS-Sync entfernt StudySync rekursiv jede Datei mit dieser Endung. Alter, Herkunft und laufende Schreibvorgänge prüft die Routine nicht. Das erfasst auch Teildownloads anderer Programme oder eines parallel gestarteten Syncs. **Korrektur:** Temporäre Dateien in einem eigenen Verzeichnis führen und nur nachweislich verwaiste eigene Übertragungen aufräumen. Fundstellen: `run.py:527–542,870–881,1488`.

### F08 · Hoch · Gleichzeitiges Speichern verliert bereits bestätigte Fachänderungen

**Beobachtet durch nachgestellte Reihenfolge zweier Schreiber.** Zwei Vorgänge lasen denselben Ausgangsstand. Der erste speicherte den Montagsplan von Fach A, der zweite den Dienstagsplan von Fach B. Am Ende war der Plan von A wieder leer. Lesen und Speichern sind einzeln gesperrt. Die Sperre umfasst nicht den gesamten Lese-, Änderungs- und Schreibvorgang. Zwei App-Fenster oder App und Kommandozeile können diese Reihenfolge erzeugen. **Korrektur:** Änderungen innerhalb einer gemeinsamen Transaktion anwenden oder anhand einer Revision gezielt zusammenführen. Fundstellen: `iliascore/config.py:88–96,170–180`, `run.py:2334,2902–2920`.

### F09 · Hoch · Ein früherer Übersichtslink kann eine neue private Datei in den Papierkorb ziehen

**Codebefund.** Der Besitzspeicher kennt einen Altklausuren-Übersichtspfad noch als symbolischen Link. Ersetzt man ihn später durch ein normales Dokument, übernimmt das Manifest allein wegen des gespeicherten Markers weiterhin „Symlink“. Die App verschiebt den aktuellen Eintrag ohne erneute Typ- oder Inhaltsprüfung in den Papierkorb. **Korrektur:** Linktyp und erwartetes Linkziel sowohl beim Erzeugen des Manifests als auch unmittelbar beim Aufräumen prüfen. Fundstellen: `iliascore/manifest.py:116–130`, `AppModel.swift:1122–1129`.

### F10 · Hoch · Gleichnamige Dokumente aus verschiedenen Quellen landen auf demselben Ziel

**Codebefund.** Die Zielberechnung verwendet Kategorie, gegebenenfalls Woche und Dateinamen. Die Quelle selbst ist kein Identitätsmerkmal. Zwei unterschiedliche Skripte namens `Einführung.pdf` aus zwei Quellen derselben Kategorie erhalten denselben Pfad. Die zweite Quelle kann die erste als ältere Fassung behandeln. Ein weiterer Lauf kann wieder zurückwechseln und weitere Versionen erzeugen. **Korrektur:** Quellenbindung und stabile Dokument-ID bzw. URL dem Ziel zuordnen. Unterschiedliche Dokumente brauchen selbst bei gleichem Titel getrennte Ziele. Fundstellen: `iliascore/organize.py:119–147`, `iliascore/versions.py:449–459,497–515`, `iliascore/quellen/website.py:250–265`.

### F11 · Mittel · Ein zeitweise fehlender Datenträger verliert seinen Besitznachweis

**Codebefund.** Die globale Bereinigung prüft alle bekannten Pfade nach jedem Fach-Sync. Bei nicht angeschlossener externer Platte gelten deren Dateien als verschwunden, selbst wenn gerade ein anderes Fach synchronisiert wurde. Nach dem Wiederanschließen können vorhandene Downloads als private Dateien behandelt werden. Updates erzeugen unter Umständen Parallelkopien, die spätere Bereinigung bleibt unvollständig. **Korrektur:** Nur nachweislich erreichbare Fachwurzeln bereinigen und vorübergehend fehlende Volumes gesondert behandeln. Fundstellen: `iliascore/versions.py:268–287`, `run.py:1891–1896,1949–1955`.

### F12 · Mittel · Zwei gewöhnliche Dateien reichen für eine falsche Fachordner-Erkennung

**Beobachtet im Python-Backend, gleiche Prüfung in Swift.** Ein gewählter Elternordner enthielt zwei reguläre Dateien namens `Folien` und `Uebungen`. StudySync stufte den Elternordner selbst als früheren Fachordner ein. Spätere Schreibversuche unter den vermeintlichen Unterordnern können dann scheitern. Die Heuristik ist selbst bei echten gleichnamigen Unterordnern mehrdeutig. **Korrektur:** Mindestens den Verzeichnistyp prüfen. Für neue Konfigurationen explizit festhalten, ob der Pfad Fach- oder Elternordner ist. Fundstellen: `iliascore/organize.py:48–77`, `Models.swift:481–506`.

### F13 · Mittel · Erneutes Anlegen einer vorhandenen Fach-ID kann Dateien zurücklassen

**Codebefund.** Ein erneutes „fach add“ mit derselben ID aktualisiert Name und gegebenenfalls Zielpfad direkt. Anders als beim ausdrücklichen Umbenennen oder Verschieben wandern bestehende Dateien und Besitzvermerke nicht mit. Die App kann anschließend einen leeren Ordner öffnen, obwohl das Material am vorherigen Ort liegt. **Korrektur:** Bei einer bestehenden ID dieselbe fachbezogene Verschiebeoperation verwenden oder Änderungen des Speicherorts in diesem Befehl ablehnen. Fundstellen: `iliascore/config.py:790–807`, `run.py:2351–2356,2973–2984`.

<a id="quellen"></a>

## Synchronisierung und Quellen

### F14 · Hoch · Fehlgeschlagene Downloads können einen ganzen Termin als erfolgreich abschließen

**Beobachtet am Website-Adapter mit simuliertem Lesefehler.** Ein Fach enthielt genau eine Datei. Der Download meldete einen Fehler, die Zusammenfassung lautete „0 neu geladen, 0 übersprungen“, und der Adapter gab Erfolg zurück. ILIAS gibt bei Netzwerkfehlern ebenfalls `True` zurück. Nextcloud zählt Einzelfehler, reicht den Zähler am Ende nicht weiter. Daphne protokolliert Fehler und fährt fort. Damit kann der Erfolgsmarker gesetzt werden, obwohl Material fehlt. **Korrektur:** Erfolgreiche, bewusst ausgelassene und fehlgeschlagene Dateien getrennt zählen. Teilerfolge bis zur Oberfläche und zum Scheduler durchreichen. Fundstellen: `iliascore/quellen/website.py:260–265,290`, `iliascore/quellen/nextcloud.py:550–555,578`, `iliascore/quellen/daphne.py:595–600,629`, `iliascore/quellen/__init__.py:295–305`, `run.py:1064–1066,1104–1108,1875–1896`.

### F15 · Hoch · Zu kurze Übertragungen werden als fertige Dateien angenommen

**Beobachtet mit einer lokalen Antwortattrappe.** Die Antwort kündigte 40 Bytes an und endete nach acht Bytes. Sowohl der zentrale Leser als auch der Altklausuren-Download akzeptierten die acht Bytes. Der zweite speicherte sie als fertige PDF-Datei. Die Existenzprüfung kann diese beschädigte Kopie dauerhaft als bereits vorhanden behandeln. **Korrektur:** Bei zuverlässig angegebener Inhaltslänge vor dem Ersetzen die empfangene Länge prüfen und einen vorzeitigen Abbruch melden. Fundstellen: `iliascore/downloadlimit.py:117–132`, `iliascore/fachschaft_db.py:551–556,590–605,1329–1336`.

### F16 · Mittel · Ein unerreichbarer Website-Host blockiert andere erreichbare Hosts

**Codebefund.** Beim Sync mehrerer Fächer gruppiert das Backend nach Quellentyp. Es prüft nur den Host des ersten Fachs jeder Gruppe. Fällt dessen Website aus, überspringt die Schleife auch Fächer, deren Websites auf anderen Servern liegen. Dasselbe gilt für unterschiedliche Nextcloud-Instanzen. **Korrektur:** Erreichbarkeit pro tatsächlichem Endpunkt berücksichtigen oder jeden Abruf seinen eigenen Fehler melden lassen. Fundstelle: `run.py:1849–1860`.

### F17 · Mittel · Der Erreichbarkeitstest prüft immer Port 443

**Codebefund.** Das Website-Plugin akzeptiert HTTP und HTTPS, auch mit explizitem Port. Die Vorprüfung extrahiert nur den Hostnamen und öffnet eine TCP-Verbindung auf 443. Ein korrekt eingerichteter HTTP-Server auf Port 80 oder ein HTTPS-Angebot nur auf einem anderen Port fällt dadurch vor dem eigentlichen Abruf durch. Der App-Scheduler verwendet denselben festen Port. **Korrektur:** Schema und expliziten Port aus der konkreten Quellen-URL ableiten. Fundstellen: `iliascore/quellen/website.py:65–67`, `iliascore/quellen/__init__.py:248–267`, `run.py:1783–1791,1852–1860`, `AppModel.swift:2054–2066`.

### F18 · Mittel · Gültige Website-Links fehlen, andere werden falsch erkannt

**Beobachtet.** Links mit Leerzeichen um das Gleichheitszeichen oder ohne Anführungszeichen lieferten keine Treffer. Ein Attribut `data-href` ohne echten Link wurde dagegen als Download erkannt. Ein korrekt als `&amp;` geschriebener Parametertrenner blieb im Ziel wörtlich erhalten. Links mit mehreren Parametern können so die falsche Ressource aufrufen. Auch Daphne verarbeitet Links mit einem ähnlichen regulären Ausdruck. **Korrektur:** Einen HTML-Parser verwenden und nur das dekodierte `href` des tatsächlichen Ankerelements auswerten. Fundstellen: `iliascore/quellen/website.py:27,81–99`, `iliascore/quellen/daphne.py:46,463–475`.

### F19 · Mittel · Sonderzeichen in Website-URLs werden nur teilweise kodiert

**Beobachtet an der Linkauflösung.** Ein Link auf „Übung.pdf“ erzeugte eine Anfrageadresse mit unkodiertem „Ü“. Der Helfer kodiert Leer- und Steuerzeichen. Nicht-ASCII-Pfade können damit bereits beim Erzeugen der HTTP-Anfrage scheitern. Der Direktdateipfad führt nicht einmal die Leerzeichenbehandlung aus. **Korrektur:** URL-Bestandteile einheitlich kodieren und gültige Prozentkodierung bewahren. Fundstelle: `iliascore/quellen/website.py:36–46,87,107–116`.

### F20 · Mittel · Eine explizite Dateitypauswahl greift je nach Quelle nicht

**Beobachtet für Website, Codebefund für Daphne und ILIAS.** Der Website-Parser ließ eine verlinkte `.mp4` bereits bei der Aufzählung weg. Die spätere Benutzerauswahl kann sie nicht zurückholen. Daphne benutzt ebenfalls vorab die feste Standardliste. Bei ILIAS kann ein gewähltes Video im Downloader nochmals als Medium aussortiert werden. Damit hängen Auswahl und tatsächlicher Download von der Quelle ab. **Korrektur:** Die Ermittlung soll vorhandene Endungen erfassen. Eine explizite Auswahl muss bis zum Download als solche erhalten bleiben. Fundstellen: `iliascore/filetypes.py:149–175`, `iliascore/quellen/website.py:91–93,219–223`, `iliascore/quellen/daphne.py:468–478`, `run.py:971–975,1035–1044,1306–1315`.

### F21 · Mittel · Eigene Übungsordner verhindern Aktualisierungen und Terminerkennung

**Beobachtet für den ILIAS-Update-Schalter, Codebefund für das Dashboard.** Ein Blatt im konfigurierten Ordner „Aufgaben“ und im Quellordner „Material“ ergab `pruefe_version = False`. StudySync entscheidet anhand der Zeichenfolge „uebung“ bzw. „übung“ im Pfad. Ein vorhandenes verwaltetes Blatt kann dann ohne weitere Prüfung übersprungen werden. Der automatische Terminleser sucht außerdem ausdrücklich unter `Uebungen`, selbst wenn das Fach einen anderen Zielnamen verwendet. **Korrektur:** Kategorie und konfigurierten Zielordner aus dem Fachmodell durchreichen. Fundstellen: `run.py:884–888,975–979,1315–1319`, `AppModel.swift:179,1557,1569`, `Timeline.swift:253–259`.

### F22 · Mittel · Nextcloud-Freigaben unter einem Installationspräfix verlieren ihren Basispfad

**Beobachtet an der Pfadbildung.** Bei einer Installation unter `/cloud/` behielt die Hostfunktion nur Schema und Server. Der DAV-Parser erkannte eine Antwort unter `/cloud/public.php/…` nicht. Auch der Download-Endpunkt wird ab der Serverwurzel gebaut. Betroffene Freigaben können leer erscheinen oder Fehler liefern. **Korrektur:** Den Installationspräfix aus der Freigabe ableiten und für Prüfung, Aufzählung und Download wiederverwenden. Fundstellen: `iliascore/quellen/nextcloud.py:91–102,149–163,239–248,465–471`.

### F23 · Mittel · Nextcloud schneidet echte Fragezeichen im Dateinamen ab

**Beobachtet.** Für den aus der DAV-Liste dekodierten Dateinamen „Tipps?.pdf“ fragte der Downloader nur „Tipps“ an. Die Eingabe ist an dieser Stelle bereits ein relativer Dateipfad. Ein Fragezeichen darin ist Teil des Namens. **Korrektur:** Beim Aufbau der Downloadparameter den vollständigen Dateinamen an die Parameterkodierung übergeben. Fundstelle: `iliascore/quellen/nextcloud.py:159–163,239–248`.

### F24 · Hoch · Parallele Übertragungen teilen sich dieselbe temporäre Datei

**Codebefund.** Website, Nextcloud, Daphne und die Altklausurenfunktion benutzen für dasselbe Ziel jeweils einen festen Namen mit `.part`. App und Kommandozeile können parallel laufen. In diesem Fall können zwei Schreiber dieselbe Datei öffnen, während einer sie schon als fertiges Dokument verschiebt. Die zweite Übertragung kann fehlschlagen oder den Inhalt der vermeintlich fertigen Datei verändern. **Korrektur:** Eindeutige temporäre Dateien verwenden und die abschließende Prüfung und Übernahme pro Ziel koordinieren. Fundstellen: `iliascore/quellen/website.py:194–200`, `iliascore/quellen/nextcloud.py:299–304`, `iliascore/quellen/daphne.py:328`, `iliascore/fachschaft_db.py:520,590–605`.

### F25 · Mittel · Korrigierte Quellenlinks nach einer Weiterleitung können ins Leere zeigen

**Codebefund.** Beim Abruf einer Website gibt der Lesehelfer nur den HTML-Text zurück. Relative Dateilinks werden anschließend gegen die ursprünglich eingetragene URL aufgelöst. Leitet diese in ein anderes Verzeichnis oder auf einen anderen Host weiter, beziehen sich die Links im Browser auf die endgültige Seite. StudySync baut andere Ziele. Auch ein explizites HTML-Basiselement wird nicht ausgewertet. **Korrektur:** Endgültige Antwort-URL behalten und ein gültiges Basiselement bei der Auflösung berücksichtigen. Fundstelle: `iliascore/quellen/website.py:70–88,119–130`.

### F26 · Mittel · Bei vielen Daphne-Unterseiten wechselt die Auswahl zwischen Läufen

**Codebefund.** Die internen Unterseiten werden erst in eine ungeordnete Menge umgewandelt, dann auf 20 gekürzt. Bei mehr als 20 Kandidaten hängt die Auswahl von der Iterationsreihenfolge des Python-Prozesses ab. Identische Kursseiten können bei zwei Starts unterschiedliche Materialien liefern. **Korrektur:** Quellenreihenfolge beim Deduplizieren bewahren und den Nutzer auf eine abgeschnittene Aufzählung hinweisen. Fundstelle: `iliascore/quellen/daphne.py:41–44,510–526`.

<a id="einstellungen"></a>

## Einstellungen, Drag-and-drop und Zeitplanung

### F27 · Mittel · Die letzte eigene Ordnerregel lässt sich in der Fachansicht nicht löschen

**Codebefund.** Nach dem Entfernen der letzten Regel überspringt Swift das Argument für eigene Regeln, weil die Liste leer ist. Das Backend deutet ein fehlendes Argument ausdrücklich als „bestehende Regeln beibehalten“. Nach dem Speichern und Neuladen kann die gelöschte Regel also wieder erscheinen. **Korrektur:** Auch eine leere Liste explizit als `[]` übertragen. Fundstellen: `FachDetailView.swift:1631–1639`, `run.py:2908–2917,3033–3046`.

### F28 · Hoch · Die Fachansicht behandelt gescheitertes Speichern als abgeschlossen

**Codebefund.** Der Abschlussaufruf wird bei Erfolg, bei Fehler und bei vorzeitigem Verlassen ausgeführt. Die Fachansicht entfernt damit die Kennzeichnung ungesicherter Änderungen und startet gegebenenfalls den angehängten Sync. Wenn etwa der Prozessstart oder ein Schreibvorgang scheitert, kann der Nutzer mit den alten Regeln synchronisieren. Bei Planänderungen ist der vergangene Termin sogar bereits vor dem Schreibversuch als erledigt markiert. **Korrektur:** Ein explizites Ergebnis übergeben. Bearbeitungszustand, Slot-Markierung und nachgelagerte Aktion erst bei bestätigter Speicherung abschließen. Fundstellen: `AppModel.swift:1235–1242,1305–1326`, `FachDetailView.swift:1643–1653,1665–1672`.

### F29 · Mittel · Drag-and-drop verspricht einen Wochenordner und speichert eine Ebene höher

**Beobachtet mit derselben Befehlsfolge wie im Dialog.** Für „Blatt 03.pdf“ zeigte die Vorschau `Uebungen/Woche 03/Blatt 03.pdf`. Nach Bestätigen der Empfehlung landete die Datei unter `Uebungen/Blatt 03.pdf`. Der Dialog übermittelt die empfohlene Kategorie als manuelle Übersteuerung. Das Backend lässt in diesem Zweig die Wochenerkennung aus. **Korrektur:** Die Bestätigung des ermittelten Ziels von der bewussten Wahl eines anderen Ordners unterscheiden. Fundstellen: `DropFlow.swift:35–39,167–173,357–360`, `run.py:3118–3132`.

### F30 · Mittel · Drag-and-drop kann einen eigenen Zielordner vorschlagen, aber nicht verwenden

**Beobachtet.** Für „Formel.pdf“ ergab die Vorschau die Kategorie `eigen` und den Ordner „Formeln“. Der Swift-Dialog nennt unbekannte Kategorien „Sonstiges“ und übermittelt beim Bestätigen `--ziel eigen`. Die Kommandozeile wies dies mit Status 2 zurück. Die Datei wurde nicht einsortiert. **Korrektur:** Eigene Ordner als Ziel mit ihrer tatsächlichen Bezeichnung abbilden oder die automatische Zuordnung beim Bestätigen beibehalten. Fundstellen: `DropFlow.swift:35–50,140–146,167–176`, `run.py:4164–4167`.

### F31 · Mittel · Eine ältere Drag-and-drop-Analyse kann einen neueren Dialog ersetzen

**Codebefund.** Beim Fachwechsel startet die Analyse in einer separaten Aufgabe. Nur die spätere Ausführungsaufgabe wird gespeichert und abgebrochen. Eine verspätete Analyse kann den Zustand deshalb noch auf die vorherige Datei und das vorherige Fach setzen, sogar nach einem Zurücksetzen des Dialogs. **Korrektur:** Auch die Analyse abbrechen und vor jeder Zustandsübernahme die aktuelle Anfrage-ID prüfen. Fundstelle: `DropFlow.swift:112–146,191–194`.

### F32 · Mittel · Ungültige eigene Regeln werden zu gültigen, aber anderen Regeln

**Beobachtet.** Der Ordnername „..“ wurde bei der Normalisierung zu „kurs“. „Folien.“ wurde als frei akzeptiert, die spätere Pfadbildung ergab jedoch den reservierten Ordner „Folien“. Ein als Text übergebenes Stichwort „blatt“ wurde zu fünf Einzelzeichen. Letzteres betrifft insbesondere von Hand gepflegte oder importierte Konfigurationen. **Korrektur:** Eingabetyp, endgültigen Ordnernamen, Reservierung und Duplikate in derselben Reihenfolge mit derselben Normalisierung prüfen. Ungültige Eingaben verständlich zurückmelden. Fundstellen: `iliascore/config.py:895–921`, `iliascore/organize.py:25–32,102–116`, `README.md:66`.

### F33 · Niedrig · Eine Null im Ordnernamen verdeckt eine gültige Blattnummer

**Beobachtet.** Die Wochenerkennung gab für „Blatt 0 / Blatt 03“ keinen Wert zurück. Pro Muster wird nur der erste Treffer geprüft. Nach der Null folgt der Wechsel zum nächsten Muster, der zweite gültige Treffer desselben Musters bleibt ungelesen. Das Blatt landet im allgemeinen Übungsordner. **Korrektur:** Innerhalb jedes Musters weiter nach einem positiven Treffer suchen. Fundstelle: `iliascore/weekdetect.py:25–51`.

### F34 · Mittel · Der automatische Kommandozeilenlauf liest die alte Anmeldung

**Codebefund.** Die App speichert Benutzernamen und Schlüsselbundkonten getrennt je Quelle. Der One-Shot-Scheduler liest noch die alten Werte `autoLoginAktiv`, `autoLoginBenutzer` und ein Schlüsselbundkonto nur unter dem Benutzernamen. Nach Ablauf der Sitzung kann der geplante CLI-Lauf daher trotz erfolgreich in der App eingerichteter Anmeldung scheitern. Sind noch alte Daten vorhanden, überträgt er sie im älteren, quellenübergreifenden Format. **Korrektur:** Dieselbe Anmeldelogik und denselben quellenbezogenen Datenblock wie im App-Sync verwenden. Fundstellen: `autosync.py:207–232,382–391`, `AppEinstellungen.swift:159–170`, `Schluesselbund.swift:63–81`, `iliascore/quellen/_support.py:45–75`.

### F35 · Mittel · Der CLI-Scheduler prüft für Daphne den ILIAS-Server

**Beobachtet an der Hostauswahl.** Für ein Daphne-Fach mit eigenem Link lieferte der Scheduler `ilias.uni-freiburg.de`. Er erkennt an dieser Stelle nur die Quellencodes „web“ und „html“. Ein separater ILIAS-Ausfall blockiert so einen möglichen Daphne-Sync. Bei mehreren Bindungen betrachtet er nur die alten Felder am Fach. **Korrektur:** Die gemeinsame Quellenregistrierung und die aktiven Bindungen für die Prüfung nutzen. Fundstellen: `autosync.py:43–65,369–372`, `iliascore/quellen/__init__.py:248–267`.

### F36 · Mittel · CLI-Autosync meldet einen fehlgeschlagenen Durchlauf als erfolgreich

**Codebefund.** Der One-Shot-Scheduler erkennt den Fehlercode des gestarteten Syncs und aktualisiert seine Wartefrist. Sein eigener Rückgabewert bleibt trotzdem 0. Ein externer Starter kann dadurch einen komplett fehlgeschlagenen Lauf als Erfolg protokollieren. **Korrektur:** Fehler fälliger Aufträge sammeln und im Abschlussergebnis abbilden. Fundstellen: `autosync.py:391–416`, `run.py:3064–3069`.

### F37 · Mittel · Die Wiederholungsfrist kann beim Fehlschlag bereits abgelaufen sein

**Codebefund.** Der CLI-Scheduler erfasst die Uhrzeit einmal vor der gesamten Fächerschleife. Dauert ein fehlgeschlagener Versuch fünf Minuten, wird die erste einminütige Wartefrist trotzdem ab dem damaligen Start berechnet. Beim nächsten Aufruf darf er sofort erneut anfangen. Spätere Fächer derselben Schleife verwenden ebenfalls die alte Uhrzeit. **Korrektur:** Die Wartefrist ab dem tatsächlichen Fehlerzeitpunkt berechnen und die Zeit für jedes Fach aktualisieren. Fundstelle: `autosync.py:334,351–370,395–406`.

### F38 · Mittel · Mehrere Fachbefehle melden Fehler mit Status 0

**Beobachtet.** Das Umbenennen einer nicht existierenden ID gab „Fach nicht gefunden“ aus und endete mit Status 0. Auch abgelehnte Zielordner kehren regulär zurück. Dadurch können Skripte und die Oberfläche fachliche Ablehnungen als erfolgreiche Ausführung werten. **Korrektur:** Abgelehnte Anforderungen mit einem einheitlichen Fehlerstatus beenden und den Rückgabewert durch alle Aufrufer reichen. Fundstellen: `run.py:2844–2852,3023–3030,4212–4214`, `EngineClient.swift:296`.

### F39 · Mittel · Gültiges JSON mit falscher Struktur erzeugt einen Programmabsturz

**Beobachtet.** „fach list“ erzeugte bei `[]`, `null` und einer Fächerliste mit einem einzelnen `null` jeweils einen Python-Traceback. Das Programm fängt syntaktisch ungültiges JSON ab, prüft aber vor der Migration und vor späteren Fachzugriffen die Struktur unvollständig. **Korrektur:** Wurzelobjekt und Facheinträge vor der Migration prüfen. Die Fehlermeldung sollte das betroffene Feld nennen und die Daten zur Wiederherstellung erhalten. Fundstellen: `iliascore/config.py:88–96,183–205`, `run.py:4175–4186`.

<a id="anzeige"></a>

## Suche, Timeline, Versionsvergleich und Statusanzeige

### F40 · Mittel · Die Volltextsuche übersieht Treffer über Dateiname und Inhalt hinweg

**Beobachtet mit einem erzeugten PDF.** „Mathe.pdf“ enthielt das Wort „Integralrechnung“. „Mathe“ und „Integralrechnung“ fanden die Datei einzeln, „Mathe Integralrechnung“ lieferte null Treffer. Die Fachsuche verlangt alle Wörter gemeinsam im Namen oder gemeinsam im Text. Die Timeline prüft dagegen jedes Wort gegen beide Bereiche. **Korrektur:** Eine gemeinsame Suchregel verwenden, die jedes einzelne Suchwort im Namen oder Inhalt zulässt. Fundstellen: `SuchService.swift:56–66,108–114`, `Timeline.swift:680–692`.

### F41 · Niedrig · Die Fachsuche zeigt höchstens 200 Treffer ohne Begrenzungshinweis

**Codebefund.** Die Suche beendet den Verzeichnisdurchlauf nach Treffer 200. Die Ergebnisansicht präsentiert diese Anzahl ohne Hinweis auf weitere Dateien. Nutzer können deshalb bei breiten Suchbegriffen Dokumente übersehen. **Korrektur:** Mindestens „200+“ bzw. einen Begrenzungshinweis anzeigen und eine Möglichkeit zum Fortsetzen anbieten. Fundstellen: `SuchService.swift:66–76`, `FachSucheErgebnisView.swift:12–16`.

### F42 · Mittel · Abgebrochene Suchen lesen weiterhin sämtliche PDFs

**Codebefund.** Eine neue Suche bricht die äußere Swift-Aufgabe ab. Die eigentliche Suche läuft als abgetrennte Aufgabe weiter. Weder der Verzeichnisdurchlauf noch die PDF-Extraktion prüfen einen Abbruch. Das alte Ergebnis wird verworfen, CPU- und Dateizugriffe laufen weiter. In der Timeline können mehrere Eingaben gleichzeitig dieselben noch fehlenden Volltexte einlesen. **Korrektur:** Suchauftrag und Indexaufbau abbrechbar machen und laufende Indexierungen für dieselbe Datei zusammenführen. Fundstellen: `FachDetailView.swift:1584–1595`, `SuchService.swift:48–74`, `Timeline.swift:657–660,696–719`.

### F43 · Mittel · Die Timeline verschweigt Dateien in eigenen Regelordnern

**Beobachtet.** Im Test lagen eine Datei in „Folien“ und eine zweite in einem eigenen Zielordner. Der Scanner lieferte nur die erste. Die Wochenübersicht durchsucht ausschließlich Übungen, Folien und Sonstiges. Material, das die App selbst nach einer benutzerdefinierten Regel einsortiert, taucht dadurch auch als Neuzugang nicht auf. **Korrektur:** Alle konfigurierten Regelordner in die Wochenansicht einbeziehen und ihnen eine sichtbare Kategorie geben. Fundstellen: `Timeline.swift:157–161,187–197`, `iliascore/organize.py:123–127`.

### F44 · Mittel · Ein echter Dateiname mit Versionssuffix verschwindet vollständig

**Beobachtet.** Eine eigenständige Datei `Original.v2.txt` im Folienordner war in der Timeline unsichtbar. Das Namensmuster genügt für die Behandlung als lokale Sicherung. Fehlt eine zugehörige Originaldatei, wird der vermeintliche Vorgänger keinem Eintrag zugeordnet. **Korrektur:** Herkunft bzw. Zuordnung der Version berücksichtigen und verwaiste oder von der Quelle so benannte Dateien eigenständig anzeigen. Fundstelle: `Timeline.swift:280–297,314–322`.

### F45 · Mittel · Die Timeline findet nach einem Update weiter den alten PDF-Inhalt

**Codebefund.** Der Volltextindex der offenen Timeline verwendet nur den Pfad. Nach einer inhaltlichen Ersetzung unter demselben Namen gilt die Datei als bereits indexiert. Selbst bei konkurrierenden Ergebnissen gewinnt der vorhandene Text. Neue Begriffe können fehlen und entfernte Begriffe weiter erscheinen. **Korrektur:** Änderungsstand oder Inhaltskennung in den Indexschlüssel aufnehmen und Änderungen des Dateibestands beobachten. Fundstelle: `Timeline.swift:657–670,696–719`.

### F46 · Mittel · Ein neuer Download kann die Kalenderwoche eines gelöschten Dokuments erben

**Codebefund.** Der Timeline-Speicher nimmt pro absolutem Pfad immer das frühere Datum und entfernt verwaiste Schlüssel nicht. Löscht man beispielsweise ein Fach und richtet es ein Semester später unter gleichem Namen wieder ein, kann das neue „Blatt 01.pdf“ in der alten Woche erscheinen. Der Datumsbestand wächst mit jedem neuen Pfad. **Korrektur:** Den Verlauf an eine Dokument- oder Fachidentität binden, echte Versionswechsel erhalten und beim Entfernen eines Fachs aufräumen. Fundstellen: `TimelineDatumsSpeicher.swift:9–22`, `Timeline.swift:157–161`.

### F47 · Mittel · Jeder Timeline-Scan liest alle erfassten Dateiinhalte erneut

**Codebefund.** Für die Erkennung identischer Kopien berechnet der Scan für jede Datei einen vollständigen SHA-256-Hash, auch bei eindeutigem Namen und unveränderten Metadaten. Ein Bestand von 2 GB erfordert damit allein für den Vergleich einen Lesedurchlauf über ungefähr 2 GB pro Scan. Das ist eine Abschätzung aus dem Ablauf, keine gemessene Laufzeit. **Korrektur:** Erst nach Kategorie, Namen und Größe gruppieren. Nur echte Kandidaten hashen und Ergebnisse mit kontrollierter Gültigkeit wiederverwenden. Fundstelle: `Timeline.swift:198–207,323–332`.

### F48 · Mittel · Änderungen nach Zeile 1.200 fehlen im PDF-Vergleich

**Beobachtet.** Zwei Eingaben mit 1.200 identischen Zeilen und unterschiedlicher Zeile 1.201 erhielten die Meldung „Keine inhaltlichen Unterschiede in den extrahierten Texten.“ Das Programm kürzt beide Texte still. Zudem liest es zunächst alle PDF-Seiten vollständig ein, sodass die Begrenzung die Extraktionskosten nicht begrenzt. **Korrektur:** Den gesamten Inhalt abschnittsweise prüfen oder sichtbar ausweisen, bis wohin verglichen wurde. Fundstelle: `DateiDiffView.swift:38–57,83–99`.

### F49 · Niedrig · Der PDF-Vergleich zählt bei großen Änderungen Zeilen als Wörter

**Beobachtet.** Eine hinzugefügte Textzeile mit 4.001 Wörtern wurde als „1 Wort/Wörter hinzugefügt“ angezeigt. Ab einer Blockgröße von 4.000 Wörtern erzeugt die Ausweichlogik ein Segment je Zeile. Die Zusammenfassung zählt weiterhin Segmente als einzelne Wörter. **Korrektur:** Die Wortzahlen vor dem vereinfachten Rendering bestimmen oder die Ausweichanzeige in Zeilen beschriften. Fundstelle: `DateiDiffView.swift:83–118`.

### F50 · Niedrig · Versionsnummer und Sicherungsname werden falsch angezeigt

**Codebefund.** Bei der Meldung zu „Blatt 03.pdf“ trennt der Parser an Leerzeichen und liest nur „Blatt“. Die Meldung nennt immer eine `.v1.pdf`-Sicherung, auch bei späteren Versionen oder einem anderen Dateityp. Zusätzlich sucht der Versionswähler im ganzen Namen nach dem ersten „v“ mit Ziffern. Bei `Skript_v2.v10.pdf` kann er daher „v2“ anzeigen und Sicherungen falsch sortieren. **Korrektur:** Dateiname und wirklichen Sicherungspfad strukturiert übertragen. Die Versionsnummer nur aus dem letzten Versionssuffix lesen. Fundstellen: `AppModel.swift:1595–1608`, `FachDetailView.swift:1568–1572`, `Timeline.swift:295–297,335–337`, `DateiDiffView.swift:342–345`.

### F51 · Mittel · Das Dashboard bleibt nach dem ersten Erfolg grün

**Codebefund.** Der letzte Erfolgszeitpunkt bleibt bei einem Fehler gespeichert. Text, Farbe und Symbol der Statuskarte leiten sich aus dessen bloßer Existenz ab. Nach einem erfolgreichen und einem gescheiterten Lauf kann die Karte weiterhin „Erfolgreich“ zeigen. Selbst die Prüfung auf einen laufenden Sync erfolgt erst danach. Wenn der allererste Lauf scheitert, steht dort „Noch nie gesynct“. **Korrektur:** Laufzustand, Ausgang des letzten Versuchs und Zeitpunkt des letzten Erfolgs getrennt speichern und beschriften. Fundstellen: `DashboardView.swift:38–45,271–285`, `StatistikView.swift:54–61`.

### F52 · Niedrig · Die PDF-Statistik und mehrere Downloadtexte zählen beliebige Dateitypen als PDF

**Codebefund.** Jede eingerückte Download-Erfolgszeile erhöht „PDFs geladen“, auch bei ZIP, Quellcode oder Präsentationen. Der Website-Adapter nennt seine Funde ebenfalls „PDF-Dateien“ und behauptet bei leerer Liste, er lese nur PDF-Links, obwohl er die allgemeine Dateitypliste verwendet. **Korrektur:** Entweder typunabhängig „Dateien“ schreiben oder für eine echte PDF-Statistik die konkrete Endung auswerten. Fundstellen: `AppModel.swift:1600–1614`, `StatistikView.swift:104–105`, `iliascore/quellen/website.py:92,244–253`.

<a id="klausuren"></a>

## Altklausuren und Fachschaftskatalog

### F53 · Mittel · Der Dozentenfilter kann den Katalog einer anderen Person anzeigen

**Beobachtet.** Im frischen Cache für einen Beispielkurs lag ein Eintrag von Person A. Eine Anfrage für denselben Kurs mit der ID einer anderen Person lieferte unmittelbar den Eintrag von A. Der Cache-Schlüssel enthält nur die Kurs-ID, während die Anfrage zusätzlich nach Dozent filtert. Auch umgekehrt kann ein gefilterter Cache eine spätere unbeschränkte Liste verkürzen. **Korrektur:** Entweder Kurs und Dozent gemeinsam als Schlüssel verwenden oder nur vollständige Kurskataloge cachen und danach lokal filtern. Fundstellen: `iliascore/fachschaft_db.py:954–965,1022–1036,1081–1082`, `run.py:3427–3433`.

### F54 · Mittel · Korrekturen im Fachschaftskatalog können dauerhaft veralten

**Codebefund.** Der Fingerabdruck enthält nur die erste ID, die Seitenzahl und die Anzahl der Einträge auf Seite eins. Ändern sich Semester, Titel, Dozent oder eine andere ID weiter unten, kann der Fingerabdruck identisch bleiben. Dann erneuert StudySync die Gültigkeit des alten Inhalts. Der angezeigte Eintrag und die Filterung bleiben falsch, auch über mehrere Ablaufzeiten hinweg. **Korrektur:** Relevante Daten der ersten Seite vergleichen und in größeren Abständen einen vollständigen Abgleich durchführen. Fundstelle: `iliascore/fachschaft_db.py:942–951,1053–1061`.

### F55 · Mittel · Gleichnamige Klausuren werden als ein bereits geladener Download behandelt

**Codebefund.** Das lokale Ziel besteht aus Kategorie, Semester und Dateiname. Zwei verschiedene Datenbankeinträge mit demselben Namen im selben Fach und Semester erhalten denselben Pfad. Jede beliebige dort liegende Datei mit mehr als null Bytes wird als „bereits vorhanden“ übernommen. Damit kann die zweite Klausur fehlen, obwohl der Verlauf sie als vorhanden ausweist. **Korrektur:** Die eindeutige Datei-ID im lokalen Manifest ablegen und bei Namenskonflikten einen eigenen Zielnamen vergeben. Fundstelle: `iliascore/fachschaft_db.py:1313–1336`.

### F56 · Mittel · In der Klausurübersicht fehlen Dateien nach dem zweiten Namenskonflikt

**Beobachtet.** Drei Kategorien enthielten jeweils „Blatt.pdf“ im gleichnamigen Semesterordner. Die Übersicht erzeugte nur zwei Verweise. Nach dem ersten Konflikt versucht die Funktion ausschließlich den Namen mit Semesterzusatz. Ist auch dieser belegt, wird der Fehler verschluckt. Die drei Originale waren weiterhin vorhanden. **Korrektur:** Einen weiteren eindeutigen Namensbestandteil verwenden, etwa Kategorie, ID oder fortlaufende Nummer, und fehlgeschlagene Verknüpfungen ausweisen. Fundstelle: `iliascore/fachschaft_db.py:1422–1453`.

### F57 · Hoch · Eine HTML-Fehlerseite wird als fertige Klausur-PDF gespeichert

**Beobachtet mit simulierter Wartungsseite.** Ein Download von „Blatt.pdf“ erhielt eine HTML-Antwort ohne die erwarteten Login-Wörter. Die Funktion speicherte 20 Bytes mit dem Beginn `<html` als PDF und meldete den Pfad zurück. Wegen der späteren reinen Größenprüfung kann diese Datei sogar nach Ende der Störung als vorhanden gelten. **Korrektur:** Für erwartete PDFs Inhalt und Antworttyp vor dem Umbenennen prüfen. Bereits vorhandene Dateien mit unpassender Signatur erneut laden. Fundstelle: `iliascore/fachschaft_db.py:559–588,1329–1336`.

### F58 · Hoch · Für bestimmte Klausurantworten greift die konfigurierte Größenbegrenzung nicht

**Codebefund.** Bei HTML ohne angekündigte Länge liest der Sonderzweig die gesamte Antwort ungeprüft in den Speicher. Nach einem erneuten Login existiert ein weiterer solcher Leseweg. Damit kann gerade bei unbekannter Größe die eingestellte Obergrenze für Speicher und Download überschritten werden. **Korrektur:** Alle Antwortpfade über denselben begrenzten Leser führen, nur einen kleinen Anfang zur Erkennung prüfen und die Header nach jedem erneuten Abruf neu auswerten. Fundstellen: `iliascore/fachschaft_db.py:551–588`, `iliascore/downloadlimit.py:103–132`.

### F59 · Hoch · Dateinamen aus dem Klausurkatalog werden ungeprüft als lokaler Pfad verwendet

**Codebefund, defensiv geprüft.** Beim Auslesen werden Leerraum und HTML-Zeichen behandelt. Es fehlt die verbindliche Prüfung, dass der gelieferte Name genau ein zulässiger Dateiname ist und das tatsächliche Schreibziel im gewünschten Klausurordner liegt. Ein unerwarteter Katalogwert kann einen falschen lokalen Zielpfad ergeben. **Korrektur:** Nur einen bereinigten Dateinamen zulassen, das aufgelöste Ziel vor dem Schreiben gegen den Semesterordner prüfen und unplausible Namen als Einzelfehler melden. Fundstellen: `iliascore/fachschaft_db.py:1169–1179,1313–1320,1345–1349`.

### F60 · Niedrig · Gleichzeitiges Speichern zweier Kataloge kann einen Cache-Eintrag verlieren

**Codebefund.** Jeder Schreiber liest die gesamte Cache-Datei, ergänzt seinen Kurs und ersetzt die Datei atomar. Zwischen den beiden Lese- und Schreibvorgängen gibt es keine gemeinsame Sperre. Der zuletzt schreibende Prozess kann so den frisch geladenen Katalog eines anderen Fachs entfernen. Folge sind neue Anfragen oder eine fehlende Offline-Ansicht. **Korrektur:** Den vollständigen Vorgang sperren oder eine Cache-Datei je Kurs und Filter verwenden. Fundstelle: `iliascore/fachschaft_db.py:971–996`.

<a id="installation"></a>

## Installation, Selbstupdate und lokale Daten

### F61 · Hoch · Die Installation kann ohne Entwicklerzertifikat vor der Ersatzsignatur abbrechen

**Beobachtet mit der tatsächlichen Shell-Zeile und einer simulierten leeren Zertifikatsliste.** Die Auswahl des Zertifikats endete mit Status 1. Wegen der Skriptoptionen `errexit` und `pipefail` erreichte die Shell den vorgesehenen Ad-hoc-Zweig nicht. Gerade ein Mac ohne Entwickleridentität kann so beim Installieren scheitern, obwohl die App erfolgreich kompiliert. **Korrektur:** „Keine passende Identität“ an dieser Abfragestelle als erwartetes Ergebnis behandeln. Die Signatur und deren abschließende Verifikation weiterhin streng prüfen. Fundstelle: `app/build_app.sh:4,91–109`.

### F62 · Mittel · Eine unterbrochene Python-Installation lässt sich mit dem Installer nicht reparieren

**Codebefund.** Schon die Existenz des Ordners `venv` reicht, um die Installation aller Pakete und des Chromium-Browsers zu überspringen. Wird die erste Installation nach Anlegen des Ordners unterbrochen, baut der zweite Lauf gegebenenfalls eine App mit unbrauchbarem Backend. Dasselbe Problem betrifft eine geänderte Anforderungsliste bei vorhandener Umgebung. **Korrektur:** Python, Paketstand und Browser prüfen und die fehlenden Installationsschritte bei jedem Lauf wiederholbar nachholen. Fundstelle: `install.sh:17–26`.

### F63 · Mittel · Das Selbstupdate installiert geänderte Python-Abhängigkeiten nicht

**Codebefund.** Nach dem Abruf startet das Selbstupdate ausschließlich das Swift-Bauskript. Neue Python-Pakete oder eine dazu passende Chromium-Version werden nicht eingerichtet. Als erfolgreicher Start zählt ein neuer App-Prozess. Ein Fehler kann sich deshalb erst beim nächsten Sync zeigen, obwohl das Update als erfolgreich gilt. **Korrektur:** Abhängigkeiten aus dem neuen Stand vorbereiten, einen lokalen Backend-Selbsttest ausführen und erst dann auf den neuen Stand umschalten. Fundstellen: `AppUpdate.swift:98–121,136–152`, `app/build_app.sh:12–21`, `install.sh:17–26`.

### F64 · Mittel · Update-Benachrichtigungen kommen einen App-Start zu spät

**Codebefund.** Der neue Prozess wird geöffnet, anschließend wartet das Update-Skript fünf Sekunden und schreibt erst danach den Erfolgsmarker. StudySync liest den Marker beim Start einmal. Wenn die App ihren Lesezugriff vorher ausführt, sieht der Nutzer die Meldung erst beim nächsten Start. Analog kann der zurückgestartete alte Prozess die Fehlermeldung verpassen. **Korrektur:** Das laufende Programm nach Abschluss gezielt benachrichtigen oder den Marker bis zur Zustellung beobachten und quittieren. Fundstellen: `AppUpdate.swift:119,136–159,178–191`, `AppEntry.swift:146`.

### F65 · Mittel · Update und Installer können verschiedene App-Kopien auswählen

**Codebefund.** Der Installer wählt anhand des Schreibrechts zwischen dem systemweiten und dem persönlichen Programme-Ordner. Der Updater bevorzugt dagegen allein aufgrund ihrer Existenz die systemweite Kopie. Liegt dort eine ältere, nicht beschreibbare Installation, kann die neue Kopie persönlich installiert, aber die alte geöffnet und als erfolgreicher Neustart gewertet werden. **Korrektur:** Den tatsächlich installierten Pfad vom Installer zurückgeben. Beim Neustart genau dieses Bundle und dessen Versionsstand prüfen. Fundstellen: `app/build_app.sh:73–86`, `AppUpdate.swift:98–100,119,139–152`.

### F66 · Mittel · Das Update behauptet Sicherung oder Wiederherstellung auch bei Fehlern

**Codebefund.** Nach dem Kopieren der Konfiguration schreibt das Skript unabhängig vom Erfolg „gesichert“. Beim Rollback kann eine Erfolgsaussage über die Wiederherstellung ausgegeben werden, selbst wenn Zurücksetzen, Bauen oder Öffnen fehlgeschlagen sind. Ein neuer Prozessname reicht als Funktionsprüfung. Bei einem langsamen Start gibt es nur eine Bestandsaufnahme nach fünf Sekunden. **Korrektur:** Jeden notwendigen Schritt prüfen, Spielraum für den Start lassen, den tatsächlich laufenden Build und das Backend verifizieren und den letzten nachweislich erreichten Zustand melden. Fundstelle: `AppUpdate.swift:93–97,126–159`.

### F67 · Mittel · Der Updater kann inkompatible Entwicklungsstände als installierbares Update anbieten

**Codebefund.** Die Prüfung zählt, welche Commits von `origin/main` lokal fehlen. Auch bei auseinanderentwickelten Zweigen kann die Zahl positiv sein. Der spätere Abruf verlangt allerdings einen reinen Vorwärtsschritt. Das angebotene Update scheitert dann vorhersehbar und gelangt in den unter F01 beschriebenen Rollback. **Korrektur:** Vor dem Angebot Zweig, unveränderten Arbeitsstand und die Möglichkeit eines Vorwärtsschritts prüfen. Einen abweichenden Entwicklungsstand als solchen anzeigen. Fundstelle: `AppUpdate.swift:98–105,245–257`.

### F68 · Mittel · Die jüngste Konfigurationssicherung hat weiter gefasste Dateirechte

**Beobachtet anhand der Dateimetadaten.** Im geprüften Projekt hatte die Hauptkonfiguration Modus `0600`, die zugehörige Sicherung `0644`. Der Kopieraufruf erzwingt keine privaten Rechte. Die Sicherung kann bei zugänglichem Elternverzeichnis lokale Pfade, Fachinformationen und gegebenenfalls private Freigabelinks weiter offenlegen. Inhalte der persönlichen Dateien wurden für diesen Nachweis nicht benötigt. **Korrektur:** Sicherungen direkt mit privaten Rechten temporär anlegen, atomar ersetzen und bereits vorhandene Sicherungsrechte korrigieren. Fundstelle: `iliascore/config.py:150–180`.

### F69 · Mittel · Datierte Konfigurationskopien können versehentlich in Git aufgenommen werden

**Beobachtet an den Git-Regeln.** Die normale Sicherung ist ausgeschlossen. Die vom Updater erzeugten Namen mit Datum fallen nicht unter diese Regel. Die Prüfung eines beispielhaften datierten Namens mit Git zeigte keinen Ausschluss durch die aktiven Regeln. Damit werden private Einstellungen als neue versionierbare Dateien sichtbar. **Korrektur:** Sicherungen bevorzugt in einem privaten Datenverzeichnis anlegen, zusätzlich das tatsächliche Namensmuster ausschließen und die Anzahl alter Sicherungen begrenzen. Fundstellen: `AppUpdate.swift:93–96`, `.gitignore:1–10`.

### F70 · Mittel · Das Bereinigen persönlicher Daten lässt Konfigurations- und Sitzungskopien zurück

**Codebefund.** Die Deinstallation mit „--alles“ entfernt die Hauptkonfiguration und die Hauptsitzung. Die normale und datierte Konfigurationssicherung sowie weitere Quellensitzungen können im Projekt verbleiben. Auch Besitz- und Timeline-Dateien mit alten lokalen Pfaden gehören nicht zur Löschliste. Wer bewusst eigene Daten entfernen wollte, findet danach weiterhin einen Teil davon auf dem Rechner. **Korrektur:** Den Umfang der vollständigen Bereinigung eindeutig benennen und die bekannten anwendungseigenen Daten, Backups und Sitzungen gezielt aufnehmen. Frei gewählte externe Ordner nur mit einer gesonderten Bestätigung berücksichtigen. Fundstellen: `uninstall.sh:54–69`, `iliascore/config.py:175–180`, `AppUpdate.swift:95`, `iliascore/quellen/daphne.py:38–39`, `Timeline.swift:157–161`.

### F71 · Niedrig · Die Installationsanleitung verspricht einen automatischen Erststart

**Codebefund.** Das README verspricht die Installation nach `/Applications` und einen automatischen Start. Ohne Schreibrecht verwendet das Skript den persönlichen Programme-Ordner. Beim ersten Installieren öffnet es die App nicht. Der Startbefehl wird lediglich ausgegeben. **Korrektur:** README und Abschlussmeldung auf denselben tatsächlichen Ablauf bringen oder den angekündigten Erststart implementieren. Fundstellen: `README.md:18–23`, `install.sh:47–55`, `app/build_app.sh:73–83,142–148`.

### F72 · Niedrig · Die Hilfe zum Scheduler empfiehlt einen Installationsbefehl, der den alten Dienst entfernt

**Codebefund.** Die Hilfe zu „autosync install“ verspricht die Einrichtung eines minütlichen Hintergrunddienstes. Die Implementierung führt denselben Aufräumpfad wie „uninstall“ aus. Das kann zu der falschen Erwartung führen, dass die Synchronisierung auch bei geschlossener App geplant läuft. **Korrektur:** Den alten Befehl ausdrücklich als Migrationshilfe kennzeichnen. Für regulären Betrieb auf das App-Anmeldeobjekt und für Skripte auf „autosync run“ verweisen. Fundstelle: `run.py:3056–3090,4168–4172`.

<a id="robustheit"></a>

## Weitere Robustheits- und Diagnosebefunde

### F73 · Hoch · Die Tests können parallele Änderungen an der echten Konfiguration zurücksetzen

**Codebefund.** Eine automatisch eingesetzte Testvorrichtung liest vor jedem Test die reale Konfiguration und vergleicht sie danach erneut. Jede Abweichung wird durch die vorherigen Bytes ersetzt. Speichert ein Nutzer währenddessen in der App, behandelt die Vorrichtung diese legitime Änderung wie eine Testverunreinigung. War die Datei zu Beginn nicht vorhanden, kann eine zwischenzeitlich neu angelegte Konfiguration entfernt werden. Die hier ausgeführten Tests liefen deshalb in einer separaten Projektkopie. **Korrektur:** Für jeden Test einen eigenen temporären Konfigurationspfad verwenden und Zugriffe auf den echten Pfad verhindern. Fundstelle: `tests/conftest.py:34–57`.

### F74 · Mittel · Der Login-Sitzungsstand wird direkt in seine endgültige Datei geschrieben

**Codebefund.** Playwright schreibt die Sitzung direkt an den Zielpfad. Erst anschließend werden die Rechte eingeschränkt, Fehler dabei bleiben ohne Meldung. Bei einem Abbruch ist eine unvollständige Sitzung möglich. Bei einer Neuanlage kann abhängig von den Standardrechten außerdem vorübergehend ein zu weit lesbarer Zustand entstehen. **Korrektur:** Den Zustand in eine bereits privat angelegte temporäre Datei schreiben und erst nach vollständigem Erfolg atomar ersetzen. Fundstelle: `run.py:53–65`.

### F75 · Mittel · Das Auffrischen der ILIAS-Kursliste verlangt in der App unnötig ein gespeichertes Passwort

**Codebefund.** Das Backend versucht zuerst, eine bestehende Sitzung wiederzuverwenden. Die App beendet „Kurse aktualisieren“ aber bereits dann, wenn kein Passwort im Schlüsselbund hinterlegt ist. Wer sich zuvor interaktiv angemeldet hat und noch eine gültige Sitzung besitzt, kann diese Funktion über die App dadurch nicht benutzen. **Korrektur:** Die bestehende Sitzung ohne sichtbaren Browser ausprobieren. Erst nach einem tatsächlichen Anmeldefehler die Einrichtung von Zugangsdaten anbieten. Fundstellen: `AppModel.swift:1245–1281`, `run.py:312–327,1958–1974`.

### F76 · Niedrig · Bei großen Beständen durchsucht die Stapelsortierung unnötig private Unterordner

**Codebefund.** Die Sortierung soll nur lose Dateien der obersten Ebene erfassen, läuft aber rekursiv durch den gesamten Fachbaum und verwirft tiefer liegende Dateien erst danach. Ein großes Archiv, ein Netzlaufwerk oder umfangreiche persönliche Mitschriften verlängern sogar eine Vorschau, obwohl daraus nichts sortiert wird. **Korrektur:** Direkt die Kinder des Fachordners auflisten und nur geeignete Dateien der ersten Ebene prüfen. Fundstelle: `iliascore/organize.py:161–189`.

### F77 · Mittel · Der PDF-Vergleich kann bei einer unlesbaren Fassung irreführen

**Codebefund.** Ein PDF ohne Textschicht und eine fehlgeschlagene PDF-Öffnung werden beide als leere Zeilenliste zurückgegeben. Hat die andere Version Text, entsteht ein scheinbar gültiger Vergleich, in dem der gesamte Text hinzugekommen oder verschwunden ist. Der Extraktionsfehler wird nur gemeldet, wenn auch das gesamte Vergleichsergebnis leer ist. **Korrektur:** Für jede Fassung getrennt den Zustand „lesbarer Text“, „keine Textschicht“ oder „Lesefehler“ zurückgeben und den Vergleich entsprechend kennzeichnen. Fundstelle: `DateiDiffView.swift:38–48,359–376`.

### F78 · Niedrig · Die Ergebnisbeschriftung nach einem Drop auf dieselbe Datei ist falsch

**Codebefund.** Liegen Quelle und Ziel auf derselben Datei, beendet die Verschiebefunktion den Vorgang mit „skip“. Die Kommandozeile übersetzt das pauschal in „Duplikat aufgeräumt“. Es wurde zu Recht nichts entfernt. Die Meldung vermittelt dennoch, dass ein Duplikat existierte und gelöscht wurde. **Korrektur:** „Bereits am Ziel“ getrennt von „identische zweite Datei entfernt“ zurückgeben und im Dialog anzeigen. Fundstellen: `iliascore/organize.py:195–215`, `run.py:3209–3224`, `DropFlow.swift:178–185`.

### F79 · Niedrig · Compilerwarnungen betreffen drei veraltete Aufrufe und zwei weitere Stellen

**Beobachtet im Debug- und im Release-Bau.** Drei Änderungsbeobachter nutzen die seit macOS 14 als veraltet markierte Ein-Parameter-Variante. An einer weiteren Stelle bleibt das Ergebnis einer Animation ungenutzt. Im Erinnerungsprotokoll wird ein optionaler Titel direkt interpoliert und kann deshalb mit einer technischen „Optional(…)“-Darstellung erscheinen. Der Build war erfolgreich. **Korrektur:** Die aktuelle Null- oder Zwei-Parameter-Variante verwenden, den Animationsblock explizit ohne Ergebnis beenden und dem optionalen Titel vor der Protokollierung einen Fallback geben. Fundstellen: `FachAnbindungen.swift:696,722,728`, `FachDetailView.swift:87`, `ErinnerungenStore.swift:99`.

### F80 · Mittel · Der zweite Dozentenfilter wird bei der Klausurliste ignoriert

**Codebefund.** Der Listenbefehl bewirbt „--prof“ als mehrfach verwendbar. Die Auflösung verwendet ausschließlich das erste Element. Der Downloadbefehl verarbeitet dagegen die ganze Liste. Vorschau und Download können dadurch unterschiedliche Auswahlmengen verwenden. **Korrektur:** Für Auflistung und Download dieselbe Filterauflösung verwenden und das Verhalten mit zwei unterschiedlichen Personen prüfen. Fundstelle: `run.py:3374–3393,3486–3498,3909,3918`.

### F81 · Mittel · Vom Benutzer gelöschte Schlüsselbunddaten können zurückbleiben

**Codebefund.** Die Löschfunktion verwirft den Rückgabestatus des Schlüsselbunds. Der Anmeldespeicher entfernt danach den Benutzernamen und aktualisiert die Oberfläche. Bei verweigertem Zugriff kann „entfernt“ erscheinen, obwohl der Schlüsselbundeintrag weiter existiert. Beim Kontowechsel ist auch das Entfernen des alten Eintrags davon betroffen. **Korrektur:** Den Status prüfen. „Nicht gefunden“ als bereits erledigt behandeln und bei anderen Fehlern den Zustand samt verständlicher Rückmeldung beibehalten. Fundstellen: `Schluesselbund.swift:49–56,84–87`, `AnmeldeSpeicher.swift:69–85`.

### F82 · Mittel · Mehrere aus dem Finder gezogene Dateien werden still auf eine reduziert

**Codebefund.** Sowohl die native Drag-Erkennung als auch das Drop-Ziel der Fachkachel entnehmen nur das erste Objekt. Der Drop wird angenommen, während die übrigen Dateien der Auswahl unberücksichtigt bleiben. **Korrektur:** Entweder jede Datei als eigenen Auftrag anzeigen oder Mehrfachauswahl vor dem Annehmen mit einer eindeutigen Meldung ablehnen. Fundstelle: `DropFlow.swift:102–108,271–280`.

### F83 · Niedrig · Ein fehlgeschlagener PDF-Vorschauaufruf gibt keine sichtbare Rückmeldung

**Codebefund.** Lässt sich ein Dokument nicht als PDF öffnen, schreibt das Vorschaufenster nur eine Protokollzeile und kehrt zurück. Für den Nutzer wirkt der Klick wirkungslos. Auch ein nach der Benachrichtigung verschobenes Blatt kann diesen Rücksprung ohne sichtbare Erklärung auslösen. **Korrektur:** Den Aufrufer über den Fehler informieren und dort eine sichtbare Meldung mit Dateiname und der Möglichkeit zum Öffnen des Ordners anzeigen. Fundstellen: `VorschauFenster.swift:18–23`, `AppModel.swift:267–270`.

### F84 · Mittel · Nextcloud kann Sitzungsheader bei einem Wechsel auf unverschlüsseltes HTTP beibehalten

**Codebefund, defensiv geprüft.** Die Weiterleitungsprüfung vergleicht die Netzwerkadresse, berücksichtigt aber nicht das Protokoll. Bei unverändertem Host und Wechsel von HTTPS auf HTTP kann der Schutz für manuell gesetzte Sitzungsheader ausbleiben. **Korrektur:** Weiterleitungen von HTTPS auf HTTP bei authentifizierten Abrufen ablehnen. Sensible Header nur innerhalb derselben sicheren Herkunft beibehalten. Fundstelle: `iliascore/quellen/nextcloud.py:29–56,129–135`.

### F85 · Mittel · Fehler beim Öffnen der Konfiguration werden als ungültiges JSON gemeldet

**Codebefund.** Scheitern alle Leseversuche der App und ergibt die Schlüsseldiagnose keinen konkreten Treffer, lautet die Hauptmeldung „Die Datei ist kein gültiges JSON.“ Darunter fallen auch Dateirechte und syntaktisch gültige Daten mit einem falschen Feldtyp. Der Nutzer kann deshalb eine intakte Datei für beschädigt halten. **Korrektur:** Dateizugriff, JSON-Syntax und Modellvalidierung unterscheiden. Bei einem Modellfehler den konkreten Schlüsselpfad und erwarteten Typ nennen. Fundstelle: `EngineClient.swift:359–388`.

### F86 · Niedrig · Gleichzeitige Ermittlung von Dateitypen kann Ergebnisse anderer Fächer wieder verlieren

**Codebefund.** Die Dateitypermittlung lädt alle Bindungen, ergänzt einen Eintrag und ersetzt die gesamte Cache-Datei. Zwischen Lesen und Ersetzen können ein Hintergrund-Sync und „Neu ermitteln“ denselben Ausgangsstand lesen. Danach bleibt nur die zuletzt gespeicherte Ergänzung. Der Dialog muss erneut ermitteln oder zeigt einen älteren Stand. **Korrektur:** Das Zusammenführen der Änderungen sperren oder je Bindung separat speichern. Fundstelle: `iliascore/ermittlung.py:95–106,277–290,385`.

### F87 · Niedrig · Der Status der Updateprüfung kann einen Git-Fehler als aktuellen Stand ausgeben

**Codebefund.** Gelingt der Abruf, aber das Auslesen einer der beiden Revisionen scheitert, setzt die Prüfung trotzdem `ok = true`. Bei fehlgeschlagener Zählung bleibt derselbe Erfolgswert mit null neuen Commits stehen. In der Oberfläche kann dadurch ein bereits sichtbares Update verschwinden. **Korrektur:** Erfolg erst setzen, wenn beide Revisionen und der erforderliche Vergleich vollständig ausgewertet sind. Andernfalls den letzten gesicherten Stand behalten und den Prüffehler kenntlich machen. Fundstelle: `AppUpdate.swift:45–57,245–257`.

### F88 · Mittel · Parallel gestartete Selbstupdates konkurrieren um dieselben Dateien

**Codebefund.** Nach dem Start des getrennten Updateprozesses ist keine Sperre für die Gesamtdauer sichtbar. Solange die alte App läuft, kann ein zweiter bestätigter Aufruf starten. Beide verwenden denselben Projektstand, dieselbe Logdatei und dieselben Installationszwischenziele. Ein Lauf kann dem anderen die vorbereitete App oder seinen Status überschreiben. **Korrektur:** Eine pro Installation geltende Prozesssperre für Abruf, Bau, Austausch und Prüfung setzen. Den Update-Menüeintrag bis zum Abschluss deaktivieren. Fundstellen: `AppEntry.swift:880–903`, `AppUpdate.swift:71–90,160–172`, `app/build_app.sh:83–90,125–135`.

<a id="abnahme"></a>

## Abnahme der wichtigsten Korrekturen

Diese Prüfungen beschreiben das gewünschte Verhalten nach einer Reparatur. Sie lassen sich mit eigens angelegten Dateien, Testkonten bzw. simulierten Antworten durchführen.

| Befunde | Prüfaufbau | Erfolgskriterium |
|---|---|---|
| F01, F65–F67, F88 | In einer wegwerfbaren Projektkopie eine lokale Änderung hinterlegen. Abruf, Build und Neustart getrennt scheitern lassen. Zwei Update-Anforderungen auslösen. | Die Änderung bleibt bytegenau erhalten. Genau ein Update arbeitet. Status, gestartete App und tatsächliche Version stimmen überein. |
| F02, F03 | Eine verwaltete Datei lokal bearbeiten. Einmal dieselbe und einmal eine neue Serverfassung liefern. Zusätzlich das Schreiben der Sicherung fehlschlagen lassen. | Die lokale Bearbeitung bleibt zugänglich. „Unverändert“ beschreibt wirklich identischen Inhalt. Jede angekündigte Sicherung existiert und ist lesbar. |
| F04, F05, F09 | Eine private und eine verwaltete Datei mit gleichem Zielnamen sortieren. Einen früheren Übersichtslink durch ein privates Dokument ersetzen. Anschließend das Löschmanifest erzeugen. | Das Manifest enthält ausschließlich die tatsächlich verwalteten Objekte. Protokoll und Manifest nennen den tatsächlich gewählten Konfliktnamen. |
| F06, F10, F13 | Zwei Fach-IDs und zwei Materialquellen mit gleichnamigen Dokumenten anlegen. Namenswechsel und zweiten Sync versuchen. | Jede Fach-ID bleibt mit ihrem bisherigen Bestand verbunden. Verschiedene Dokumente haben verschiedene Ziele, ein identischer zweiter Sync erzeugt keine neuen Versionen. |
| F07, F24 | Eine private Teildatei, eine alte eigene Teildatei und zwei parallele Testübertragungen im selben Kurs verwenden. | Die private und die aktive Teildatei bleiben erhalten. Jede fertige Kopie hat den erwarteten Inhalt. Nur die verwaiste eigene Teildatei wird entfernt. |
| F08, F28, F73 | Zwei Fachänderungen verzahnt speichern. Bei einer weiteren Änderung einen Schreibfehler simulieren. Testlauf und separate Änderung in einer Wegwerfkopie überlappen lassen. | Unabhängige Änderungen bleiben erhalten. Nach einem echten Schreibfehler bleiben die Bearbeitung offen und der betroffene Zeitplan unerledigt. Die Tests berühren keine parallel gespeicherten Daten. |
| F14, F15, F57–F59 | Eine Quelle mit zwei Dateien simulieren. Die zweite liefert nacheinander einen Fehler, einen zu kurzen Inhalt, HTML, eine zu große Antwort oder einen unzulässigen Namen. | Die erste Datei bleibt korrekt. Für die zweite wird kein fertiger Download gemeldet. Das Ziel bleibt innerhalb des Fachordners, der Auftrag kann sinnvoll wiederholt werden. |
| F27, F29, F30 | Die letzte eigene Regel löschen und die Ansicht neu öffnen. Danach ein Blatt mit Nummer sowie eine Datei mit eigener Ordnerregel per Drop einsortieren. | Die gelöschte Regel bleibt weg. Bei jedem bestätigten Vorschlag stimmt der angezeigte Pfad mit dem tatsächlichen Pfad überein. |
| F40, F45, F48, F49 | Einen Teil des Suchbegriffs in den Dateinamen und den anderen ins PDF setzen. Den PDF-Text ersetzen. Bei zwei langen Fassungen nur Zeile 1.201 ändern. | Fachsuche und Timeline finden dasselbe aktuelle Dokument. Der Vergleich meldet die Änderung oder eine ausdrücklich begrenzte Prüfung. Die angezeigte Zähleinheit stimmt. |
| F61–F64 | Erstinstallation ohne Entwickleridentität, unterbrochene Python-Einrichtung und Update mit geänderten Anforderungen jeweils in einem Testsystem durchführen. | Erneutes Ausführen repariert die Einrichtung. Die vorgesehene Ersatzsignatur funktioniert. Eine Erfolgsmeldung erscheint erst nach benutzbarem App- und Backend-Start. |

<a id="pruefumfang"></a>

## Durchgeführte Prüfung und Grenzen

| Bereich | Vorgehen und Ergebnis |
|---|---|
| Python-Backend | Aktuelle Arbeitsdateien in eine getrennte Projektkopie übernommen, ohne produktive Konfiguration, Sitzungen oder Downloads. Mit Python 3.14.7 und pytest 9.1.1 bestanden **525 Tests**. Die beiden Abgabe-Testdateien wurden ausgeschlossen, weitere 33 Tests durch den Namensfilter abgewählt. |
| Native App | Swift 6.4, macOS auf Apple Silicon. Alle **23 ausgewählten vorhandenen Swift-Tests** zu EngineClient, Sync-Wiederaufnahme und Timeline bestanden im gemeinsamen Kontrolllauf mit normalen Prozessrechten. Beim ersten eingeschränkten Lauf dauerte ein Abbruchtest 15 Sekunden und überschritt sein 8-Sekunden-Limit. Einzeln und im gemeinsamen Kontrolllauf bestand derselbe Test in rund 4,5 bzw. 4,6 Sekunden. Der erste Lauf ist kein bestätigter Produktfehler. |
| Bau und Installation | Debug- und Release-Bau erfolgreich. Beim ersten Release-Bau verweigerte die Prüfumgebung das Erzeugen der Debug-Symbole. Der normale Kontrollbau lief durch. Sechs mitgelieferte Shellskripte bestanden die Syntaxprüfung. Der Fall „kein Entwicklerzertifikat“ wurde gesondert mit der Original-Abfrage geprüft. Eine vollständige Neuinstallation, ein Selbstupdate und die Deinstallation wurden auf dem genutzten Mac nicht ausgelöst. |
| Zusätzliche Funktionsproben | Wegwerf-Fächer und Dateien für Umbenennen, Dateiregeln, Konflikte, Eigentum, Versionswechsel, Sicherungsfehler und Konfigurationszugriffe. Lokale Antwortattrappen für Downloadfehler, Kurzübertragungen und HTML. In einer temporären Swift-Prüfung wurden ein durchsuchbares PDF erzeugt und Fachsuche, Timeline sowie Versionsvergleich direkt aufgerufen. |
| Abgedeckte Abläufe | Oberfläche und Schnittstelle zum Python-Prozess, Fächer und Einstellungen, Materialquellen ILIAS, DaphneTF, Nextcloud und Website, Ordner und Dateiregeln, Auto-Sync, Anmeldespeicherung, Klausurkatalog, Suche, Timeline, Dokumentvergleich, Dashboard sowie Bau-, Update- und Verwaltungsabläufe. |
| Reichweite | Keine Live-Anmeldung bei Hochschuldiensten, kein Zugriff auf echte Schlüsselbundwerte, kein Versand von Dateien und keine echten Systemerinnerungen. Die installierte App wurde nicht durch sämtliche grafischen Dialoge geklickt. Aussagen zu diesen Oberflächen ergeben sich aus ihren Aufrufen und Zustandsübergängen. Die maschinelle Terminextraktion wurde nicht gegen einen repräsentativen Bestand echter Vorlesungsunterlagen bewertet. |
| Ausgenommen | Das Abgabe-Tool einschließlich Einreichung, Upload, seiner dedizierten Implementierung und seiner eigenen Tests. Der native Build kompiliert die gesamte App als ein gemeinsames Ziel. Allgemeine Materialsuche, Dokumentversionen und das Lesen von Fristen aus bereits heruntergeladenen Blättern gehören zu den separat untersuchten App-Funktionen. |
