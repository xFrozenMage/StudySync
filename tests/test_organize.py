import unittest
from pathlib import Path

from iliascore import organize
from iliascore import versions

FACH = {
    "name": "Test/Mathe",
    "regeln": {
        "folie": ["folie", "vorlesung"],
        "uebung": ["uebung", "blatt"],
        "ausschluss": ["musterloesung"],
    },
    "ziel": {"folie": "Folien", "uebung": "Uebungen"},
}


class OrganizeTest(unittest.TestCase):
    def test_sanitize(self):
        self.assertEqual(organize.sanitize("a/b:c*?"), "a_b_c__")

    def test_course_dir(self):
        self.assertEqual(
            organize.course_dir(Path("/root"), FACH),
            Path("/root/Test_Mathe"),
        )

    def test_course_dir_mit_eigenem_pfad(self):
        """Der gewählte Ordner ist der übergeordnete, nicht der Fachordner.

        Wer „Desktop“ wählt, will `Desktop/Mathe II/` haben – nicht, dass ihm
        `Folien/` und `Uebungen/` direkt auf den Desktop gelegt werden.
        """
        fach = {**FACH, "pfad": "/Benutzer/Peter/Desktop"}
        self.assertEqual(
            organize.course_dir(Path("/root"), fach),
            Path("/Benutzer/Peter/Desktop/Test_Mathe"),
        )

    def test_target_path_mit_eigenem_pfad(self):
        fach = {**FACH, "pfad": "/Benutzer/Peter/Desktop"}
        p = organize.target_path(fach, organize.course_dir(Path("/root"), fach), "folien", "vorlesung-01.pdf")
        self.assertEqual(p, Path("/Benutzer/Peter/Desktop/Test_Mathe/Folien/vorlesung-01.pdf"))

    def test_folie(self):
        p = organize.target_path(FACH, Path("/r"), "folien", "vorlesung-01.pdf")
        self.assertEqual(p, Path("/r/Folien/vorlesung-01.pdf"))

    def test_uebung_mit_woche(self):
        p = organize.target_path(FACH, Path("/r"), "uebungen", "ueblatt03.pdf")
        self.assertEqual(p, Path("/r/Uebungen/Woche 03/ueblatt03.pdf"))

    def test_uebung_mit_woche_null(self):
        sorter = organize.Sorter(FACH, Path("/r"))
        self.assertEqual(
            sorter.final_dest("Übungen/Woche 0", "Material.zip"),
            sorter.cdir / "Uebungen/Woche 00/Material.zip",
        )
        self.assertEqual(
            sorter.final_dest("", "Blatt0.pdf"),
            sorter.cdir / "Uebungen/Woche 00/Blatt0.pdf",
        )
        self.assertEqual(
            sorter.final_dest("Übungen", "Material.zip"),
            sorter.cdir / "Uebungen/Material.zip",
        )

    def test_aussgeschlossen(self):
        p = organize.target_path(FACH, Path("/r"), "uebungen", "Musterloesung Blatt 3-Aufgabe 1.pdf")
        self.assertEqual(p, Path("/r/Sonstiges/Musterloesung Blatt 3-Aufgabe 1.pdf"))

    def test_sonstiges(self):
        p = organize.target_path(FACH, Path("/r"), "", "Infos.pdf")
        self.assertEqual(p, Path("/r/Sonstiges/Infos.pdf"))

    def test_move_file_gleicher_inhalt(self):
        import tempfile
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "src.txt"
            dst = Path(td) / "dst.txt"
            src.write_text("Hello World")
            dst.write_text("Hello World")
            res = organize.move_file(src, dst)
            self.assertEqual(res, "skip")
            self.assertFalse(src.exists())
            self.assertTrue(dst.exists())

    def test_move_file_gleiche_groesse_anderer_inhalt(self):
        import tempfile
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "src.txt"
            dst = Path(td) / "dst.txt"
            src.write_text("Hello ABC")
            dst.write_text("Hello 123")
            self.assertEqual(src.stat().st_size, dst.stat().st_size)
            res = organize.move_file(src, dst)
            self.assertEqual(res, "ok")
            # src wurde verschoben, nicht gelöscht
            self.assertFalse(src.exists())
            # dst bleibt unberührt
            self.assertEqual(dst.read_text(), "Hello 123")
            # neue Datei mit (1) wurde angelegt
            cand = Path(td) / "dst (1).txt"
            self.assertTrue(cand.exists())
            self.assertEqual(cand.read_text(), "Hello ABC")


if __name__ == "__main__":
    unittest.main()

# --- verschiebe_fach_ordner --------------------------------------------------
#
# Auslöser ist der Wunsch, beim Wechsel des Speicherorts nicht bei null
# anzufangen: Wer „Mathematik II“ nach /Volumes/Uni legt, will die vorhandenen
# Folien dort haben und nicht ein zweites Mal geladen bekommen.


def test_verschiebt_den_ordner_mitsamt_inhalt(tmp_path):
    alt = tmp_path / "downloads" / "Mathe"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Folien" / "w1.pdf").write_text("a")
    (alt / "Uebungen").mkdir()
    neu = tmp_path / "Uni" / "Mathe"

    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    assert not alt.exists(), "der alte Ordner darf nicht als Kopie zurückbleiben"
    assert (neu / "Folien" / "w1.pdf").read_text() == "a"
    assert (neu / "Uebungen").is_dir()


def test_verschiebt_auch_wenn_der_zielordner_noch_nicht_existiert(tmp_path):
    alt = tmp_path / "Mathe"
    alt.mkdir()
    (alt / "x.pdf").write_text("a")
    neu = tmp_path / "tief" / "versteckt" / "Mathe"

    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    assert (neu / "x.pdf").read_text() == "a"


def test_ohne_inhalt_gibt_es_nichts_zu_tun(tmp_path):
    status, meldung, _ = organize.verschiebe_fach_ordner(tmp_path / "gibtsnicht", tmp_path / "hier")
    assert status == "nichts"
    assert "nichts zu verschieben" in meldung


def test_gleiches_ziel_ist_kein_vorgang(tmp_path):
    d = tmp_path / "Mathe"
    d.mkdir()
    (d / "x.pdf").write_text("a")

    status, _, _ = organize.verschiebe_fach_ordner(d, d)

    assert status == "gleich"
    assert (d / "x.pdf").exists(), "nichts anfassen, wenn das Ziel das Quellverzeichnis ist"


def test_belegter_zielordner_bleibt_unangetastet(tmp_path):
    """Der Kernfall: am Ziel liegt schon etwas Eigenes.

    Es wird **nicht** gemischt. Zusammenführen hieße, bei gleichem Dateinamen
    zu überschreiben – und ein Sync in die andere Richtung würde das wiederum
    zurückspielen.
    """
    alt = tmp_path / "downloads" / "Mathe"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Folien" / "w1.pdf").write_text("meine")
    neu = tmp_path / "Uni"
    neu.mkdir()
    (neu / "wichtig.txt").write_text("fremd")

    status, meldung, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "belegt"
    assert "nicht leer" in meldung
    # Nichts angefasst – auf beiden Seiten ist alles wie vorher.
    assert (alt / "Folien" / "w1.pdf").read_text() == "meine"
    assert (neu / "wichtig.txt").read_text() == "fremd"
    assert not (neu / "Folien").exists()


def test_leerer_zielordner_ist_kein_konflikt(tmp_path):
    """Ein selbst angelegter leerer Ordner ist genau das gewünschte Ziel."""
    alt = tmp_path / "downloads" / "Mathe"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Folien" / "w1.pdf").write_text("a")
    neu = tmp_path / "Uni"
    neu.mkdir()

    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    assert (neu / "Folien" / "w1.pdf").read_text() == "a"


def test_zieldatei_statt_ordner_ist_auch_ein_konflikt(tmp_path):
    alt = tmp_path / "Mathe"
    alt.mkdir()
    (alt / "x.pdf").write_text("a")
    neu = tmp_path / "Uni"
    neu.write_text("ich bin eine Datei")

    status, meldung, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "belegt"
    assert "liegt bereits eine Datei" in meldung
    assert (alt / "x.pdf").exists()


def test_absolute_symlinks_werden_umgehaengt(tmp_path):
    """Der Übersichtsordner der Altklausuren besteht aus absoluten Links.

    Ohne Nacharbeit zeigten die nach dem Verschieben ins Leere – der Ordner
    sähe aus wie gefüllt, wäre aber tot.
    """
    alt = tmp_path / "downloads" / "Mathe"
    quelle = alt / "Altklausuren & Pruefungsmaterial" / "Altklausuren" / "SoSe 2024"
    quelle.mkdir(parents=True)
    echt = quelle / "klausur.pdf"
    echt.write_text("pdf")
    uebersicht = alt / "Altklausuren & Pruefungsmaterial" / "Alle Altklausuren (Übersicht)"
    uebersicht.mkdir(parents=True)
    link = uebersicht / "klausur.pdf"
    link.symlink_to(echt.resolve())
    neu = tmp_path / "Uni" / "Mathe"

    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    neuer_link = neu / "Altklausuren & Pruefungsmaterial" / "Alle Altklausuren (Übersicht)" / "klausur.pdf"
    assert neuer_link.is_symlink()
    assert neuer_link.resolve() == (neu / "Altklausuren & Pruefungsmaterial" / "Altklausuren" / "SoSe 2024" / "klausur.pdf").resolve()
    assert neuer_link.read_text() == "pdf", "der Link muss wieder auf eine Datei zeigen"


def test_fremde_symlinks_bleiben_unangetastet(tmp_path):
    """Nur Links in den alten Ordner werden umgehängt, nicht beliebige."""
    alt = tmp_path / "downloads" / "Mathe"
    (alt / "Sonstiges").mkdir(parents=True)
    fremd_ziel = tmp_path / "woanders.pdf"
    fremd_ziel.write_text("fremd")
    (alt / "Sonstiges" / "link.pdf").symlink_to(fremd_ziel)
    neu = tmp_path / "Uni"

    organize.verschiebe_fach_ordner(alt, neu)

    assert (neu / "Sonstiges" / "link.pdf").resolve() == fremd_ziel.resolve()


def test_verschiebung_ueber_laufwerksgrenzen_wird_versucht(tmp_path, monkeypatch):
    """`Path.rename` scheitert über Plattengrenzen, `shutil.move` nicht.

    Der Nutzer wählt den Speicherort ja gerade deshalb aus, weil er woanders
    liegt – auf einer externen Platte. Der Umweg über `move` ist der einzige,
    der dort überhaupt funktioniert.
    """
    alt = tmp_path / "Mathe"
    (alt / "Folien").mkdir(parents=True)
    (alt / "Folien" / "w1.pdf").write_text("a")
    neu = tmp_path / "anderswo" / "Mathe"

    aufrufe = []
    echtes_move = organize.shutil.move

    def beobachte(src, dst, *a, **k):
        aufrufe.append((str(src), str(dst)))
        return echtes_move(src, dst, *a, **k)

    monkeypatch.setattr(organize.shutil, "move", beobachte)
    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    assert aufrufe == [(str(alt), str(neu))]
    assert (neu / "Folien" / "w1.pdf").read_text() == "a"


def test_fehlschlag_liefert_status_und_ruest_nicht_auf(tmp_path, monkeypatch):
    """Bei einem Fehler wird nichts „repariert“ und nichts geraten."""
    alt = tmp_path / "Mathe"
    alt.mkdir()
    (alt / "x.pdf").write_text("a")

    def scheitern(src, dst, *a, **k):
        raise OSError("Read-only volume")

    monkeypatch.setattr(organize.shutil, "move", scheitern)
    status, meldung, _ = organize.verschiebe_fach_ordner(alt, tmp_path / "Neu")

    assert status == "fehler"
    assert "Read-only volume" in meldung
    assert (alt / "x.pdf").exists(), "der alte Ordner steht noch – der Aufrufer bricht ab"


def test_symlinks_ueber_einen_verweisenden_pfad(tmp_path):
    """Regression: der Vergleich lief gegen den nicht aufgelösten Pfad.

    Auf macOS ist `/var` ein Link auf `/private/var`, und jeder Temporary-Ordner
    liegt darunter. Die Altklausuren-Links werden mit `resolve()` **aufgelöst**
    angelegt – ein Vergleich gegen den rohen Pfad schlug deshalb still fehl und
    die Links zeigten nach dem Verschieben ins Leere.

    Der Test baut den Fall bewusst nach: der gesamte Pfad läuft über einen
    selbst angelegten Link, wie es `/var` → `/private/var` auf jedem macOS tut.
    """
    echt = tmp_path / "echt"
    echt.mkdir()
    link_wurzel = tmp_path / "verweis"
    link_wurzel.symlink_to(echt, target_is_directory=True)

    alt = link_wurzel / "downloads" / "Mathe"
    echt_datei = alt / "Altklausuren & Pruefungsmaterial" / "Altklausuren" / "SoSe 2024" / "k.pdf"
    echt_datei.parent.mkdir(parents=True)
    echt_datei.write_text("pdf")
    uebersicht = alt / "Altklausuren & Pruefungsmaterial" / "Alle Altklausuren (Übersicht)"
    uebersicht.mkdir(parents=True)
    (uebersicht / "k.pdf").symlink_to(echt_datei.resolve())

    neu = link_wurzel / "Uni" / "Mathe"
    status, _, _ = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    neuer_link = neu / "Altklausuren & Pruefungsmaterial" / "Alle Altklausuren (Übersicht)" / "k.pdf"
    assert neuer_link.is_symlink()
    # Ohne die Auflösung wäre `read_text` hier mit FileNotFoundError abgebrochen.
    assert neuer_link.read_text() == "pdf"
    assert neuer_link.resolve().exists()


def test_besitzstand_wandert_mit_ohne_zweiten_aufrufer(tmp_path):
    """Der Besitzstand ist Teil des Verschiebens, nicht Sache des Aufrufers.

    Er hängt an absoluten Pfaden. Musste ihn der Aufrufer zusätzlich
    umschreiben, wäre das nur eine Sache, die man vergessen kann – und genau
    das Vergessen ist beim Umbenennen eines Faches lange passiert: die Dateien
    blieben liegen, galten aber als Nutzerdateien. Dieser Test ruft deshalb
    bewusst nur `verschiebe_fach_ordner` auf, ohne `run.py` drumherum.
    """
    alt = tmp_path / "downloads" / "Mathe"
    blatt = alt / "Folien" / "w1.pdf"
    blatt.parent.mkdir(parents=True)
    blatt.write_text("a")
    versions.registriere_bestand(blatt)
    neu = tmp_path / "Uni" / "Mathe"

    status, _, umzug = organize.verschiebe_fach_ordner(alt, neu)

    assert status == "verschoben"
    assert umzug.besitz_verschoben == 1
    assert versions.holen().hole(str(neu / "Folien" / "w1.pdf")), (
        "die verschobene Datei muss am neuen Ort als StudySync-Eigentum gelten"
    )
    assert not [k for k in versions.holen().schluessel() if "downloads" in k]


def test_umzug_meldet_auch_umgehaengte_links(tmp_path):
    """Die Zahl der nachgezogenen Links gehört in die Rückgabe.

    `run.py` gibt sie aus. Vorher war sie nur im Rücksprungwert von
    `haenge_symlinks_um` zu sehen, den `verschiebe_fach_ordner` verwarf – beim
    Wechsel des Speicherorts blieb das still: der Nutzer sah keine Meldung,
    obwohl die Altklausuren-Links umgehängt wurden.
    """
    alt = tmp_path / "downloads" / "Mathe"
    klausur = alt / "Altklausuren & Pruefungsmaterial" / "Altklausuren" / "SoSe 2024" / "k.pdf"
    klausur.parent.mkdir(parents=True)
    klausur.write_text("pdf")
    uebersicht = alt / "Altklausuren & Pruefungsmaterial" / "Uebersicht"
    uebersicht.mkdir(parents=True)
    (uebersicht / "k.pdf").symlink_to(klausur.resolve())
    neu = tmp_path / "Uni" / "Mathe"

    _, _, umzug = organize.verschiebe_fach_ordner(alt, neu)

    assert umzug.links_umgehaengt == 1


def test_fehlgeschlagener_umzug_aendert_den_besitzstand_nicht(tmp_path, monkeypatch):
    """Scheitert das Verschieben, bleibt der alte Ordner samt Eintrag stehen.

    Ein Besitzstand, der auf einen Pfad zeigt, den es nicht gibt, wäre die
    schlechtere Wahl: die Datei existiert ja noch, nur eben woanders.
    """
    alt = tmp_path / "downloads" / "Mathe"
    blatt = alt / "Folien" / "w1.pdf"
    blatt.parent.mkdir(parents=True)
    blatt.write_text("a")
    versions.registriere_bestand(blatt)

    def scheitern(src, dst, *a, **k):
        raise OSError("Read-only volume")

    monkeypatch.setattr(organize.shutil, "move", scheitern)
    status, _, umzug = organize.verschiebe_fach_ordner(alt, tmp_path / "Uni" / "Mathe")

    assert status == "fehler"
    assert umzug.besitz_verschoben == 0
    assert versions.holen().hole(str(blatt)), "der Eintrag zeigt weiter auf die alte Stelle"


# --- course_dir mit Unterordner ---------------------------------------------
#
# Der eigene Speicherort ist der übergeordnete Ordner, nicht der Fachordner.
# Sonst landet `Folien/` direkt auf dem Desktop – der Ordner, den man
# auswählt, ist dann praktisch nicht mehr benutzbar.


def test_eigener_pfad_bekommt_einen_unterordner(tmp_path):
    ziel = tmp_path / "Desktop"
    ziel.mkdir()
    fach = {"id": 1, "name": "Mathe II", "ziel": {"folie": "Folien", "uebung": "Uebungen"}}

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel / "Mathe II"


def test_nicht_existierender_pfad_bekommt_ebenfalls_einen_unterordner(tmp_path):
    ziel = tmp_path / "Volumes" / "Uni"      # existiert noch gar nicht
    fach = {"id": 1, "name": "Mathe II"}

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel / "Mathe II"


def test_leerer_pfad_gilt_als_uebergeordnet(tmp_path):
    """Ein selbst angelegter leerer Ordner ist kein Fachordner."""
    ziel = tmp_path / "Uni"
    ziel.mkdir()
    fach = {"id": 1, "name": "Mathe II"}

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel / "Mathe II"


def test_bestehender_fachordner_bleibt_selbst_der_zielordner(tmp_path):
    """Rückwärtskompatibilität: war der Pfad schon ein Fachordner, bleibt er es.

    In älteren Ständen war `fach['pfad']` selbst der Fachordner. Ohne diese
    Ausnahme rutschten solche Fächer nach einem Update eine Ebene tiefer und
    der nächste Sync legte `Folien/` neben ihre vorhandenen Dateien.
    """
    ziel = tmp_path / "Minte"
    (ziel / "Folien").mkdir(parents=True)
    (ziel / "Uebungen").mkdir()
    fach = {"id": 1, "name": "Mathe II", "ziel": {"folie": "Folien", "uebung": "Uebungen"}}

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel


def test_bestehender_fachordner_wird_auch_ueber_eigene_ordnernamen_erkannt(tmp_path):
    """Ein umbenanntes Fach hat nicht „Folien“ drin, sondern z.B. „Folien SS“."""
    ziel = tmp_path / "Minte"
    (ziel / "Folien SS").mkdir(parents=True)
    (ziel / "Uebungen SS").mkdir()
    fach = {
        "id": 1, "name": "Mathe II",
        "ziel": {"folie": "Folien SS", "uebung": "Uebungen SS"},
    }

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel


def test_fremde_unterordner_machen_keinen_fachordner_daraus(tmp_path):
    """Ein Ordner mit fremdem Inhalt ist kein Fachordner – sonst entstünde
    `Desktop/Uni/Uni`, sobald auf dem Desktop ein Ordner „Uebungen“ liegt."""
    ziel = tmp_path / "Desktop"
    (ziel / "Uebungen").mkdir(parents=True)
    fach = {"id": 1, "name": "Mathe II", "ziel": {"folie": "Folien", "uebung": "Uebungen"}}

    # "Uebungen" ist zwar ein Sortierordner, aber ohne "Folien" daneben ist das
    # ein Zufallstreffer, kein Fachordner.
    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel / "Mathe II"


def test_altklausurenordner_allein_gilt_nicht_als_fachordner(tmp_path):
    """Nur der Altklausuren-Ordner reicht nicht.

    Wer den eigenen Ordner einmal anfasst, hat praktisch immer eine
    Folien/Uebungen-Struktur daneben. Ohne beide Sortierordner ist
    „Altklausuren & Pruefungsmaterial“ allein zu schwach – sonst hieße
    `~/Dokumente/Altklausuren & Pruefungsmaterial` plötzlich der Fachordner.
    """
    ziel = tmp_path / "Minte"
    (ziel / "Altklausuren & Pruefungsmaterial").mkdir(parents=True)
    fach = {"id": 1, "name": "Mathe II"}

    assert organize.course_dir(tmp_path, {**fach, "pfad": str(ziel)}) == ziel / "Mathe II"


def test_ist_fachordner_ueberlebt_fehlende_zugriffsrechte(tmp_path):
    """Darf nicht werfen – der Aufrufer ist `course_dir` in einer Schleife."""
    fach = {"id": 1, "name": "Mathe II"}
    assert not organize.ist_fachordner(tmp_path / "gibtsnicht", fach)
    assert not organize.ist_fachordner(tmp_path / "auch nicht", fach)


def test_sorter_legt_die_ebene_unter_dem_pfad_an(tmp_path):
    """Der Sorter ist der Weg, über den echte Downloads laufen."""
    ziel = tmp_path / "Desktop"
    ziel.mkdir()
    fach = {"id": 1, "name": "Mathe II",
            "ziel": {"folie": "Folien", "uebung": "Uebungen"},
            "regeln": {"folie": ["blatt"], "uebung": ["aufgabe"]},
            "pfad": str(ziel)}

    sorter = organize.Sorter(fach, tmp_path)

    assert sorter.cdir == ziel / "Mathe II"
    assert sorter.final_dest("", "blatt_01.pdf") == ziel / "Mathe II" / "Folien" / "blatt_01.pdf"
    # Ohne Wochenkennung in der Datei – "aufgabe_02.pdf" wäre "Woche 02".
    assert sorter.final_dest("", "aufgaben_sammlung.pdf") == (
        ziel / "Mathe II" / "Uebungen" / "aufgaben_sammlung.pdf"
    )
    assert sorter.final_dest("", "notizen_03.pdf") == ziel / "Mathe II" / "Sonstiges" / "notizen_03.pdf"
