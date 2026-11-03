"""Zentrale Drosselung pro Host (H3/H4/H6)."""
import threading
import time

from iliascore import hostlimiter as hl


def test_ab_schalter_ist_wirklich_aus(tmp_path):
    l = hl.HostLimiter(min_abstand=0.0, sperrverzeichnis=tmp_path)
    start = time.monotonic()
    assert l.wartez("https://ilias.example.org/a") == 0.0
    assert l.wartez("https://ilias.example.org/b") == 0.0
    assert time.monotonic() - start < 0.2


def test_zweiter_aufruf_auf_dasselbe_host_wartet(tmp_path):
    l = hl.HostLimiter(min_abstand=0.3, sperrverzeichnis=tmp_path)
    start = time.monotonic()
    l.wartez("https://ilias.example.org/a")
    l.wartez("https://ilias.example.org/b")
    assert time.monotonic() - start >= 0.3


def test_andere_hosts_sind_unabhaengig(tmp_path):
    """Drosselung je Host, nicht global: Daphne darf nicht auf ILIAS warten."""
    l = hl.HostLimiter(min_abstand=0.5, sperrverzeichnis=tmp_path)
    l.wartez("https://ilias.example.org/a")
    start = time.monotonic()
    dauer = l.wartez("https://daphne.example.org/b")
    assert time.monotonic() - start < 0.5
    assert dauer < 0.5


def test_url_und_hostname_gleich_behandelt(tmp_path):
    l = hl.HostLimiter(min_abstand=0.4, sperrverzeichnis=tmp_path)
    l.wartez("https://ilias.example.org/a")
    start = time.monotonic()
    l.wartez("ilias.example.org")
    assert time.monotonic() - start >= 0.3


def test_ohne_host_wird_nicht_gewartet(tmp_path):
    l = hl.HostLimiter(min_abstand=5.0, sperrverzeichnis=tmp_path)
    assert l.wartez("") == 0.0
    assert l.wartez(None) == 0.0


def test_dateisperre_sperrt_zweite_instanz(tmp_path):
    """App und LaunchAgent dürfen nicht gleichzeitig fragen (H6)."""
    l1 = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=tmp_path)
    l2 = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=tmp_path)
    gehalten = threading.Event()

    def halter():
        with l1._host_datei_sperre("ilias.example.org"):
            gehalten.set()
            time.sleep(0.4)

    t = threading.Thread(target=halter)
    t.start()
    assert gehalten.wait(2.0), "die Sperre kam nie zustande"
    start = time.monotonic()
    l2.wartez("https://ilias.example.org/x")
    dauer = time.monotonic() - start
    t.join()
    assert dauer >= 0.2, f"zweite Instanz lief durch ({dauer:.2f}s)"


def test_sperrdatei_liegt_im_zielordner(tmp_path):
    l = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=tmp_path)
    l.wartez("https://ilias.example.org:443/a")
    dateien = list(tmp_path.glob("*.lock"))
    assert dateien, "pro Host sollte eine Sperrdatei entstehen"


def test_unbeschreibbares_sperrverzeichnis_faellt_zurueck(tmp_path):
    """Kein Schreibrecht darf den Sync stoppen – nur auf den Prozess-Schutz."""
    datei = tmp_path / "ist-eine-datei"
    datei.write_text("x")
    l = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=datei)
    assert l.wartez("https://ilias.example.org/a") >= 0.0


def test_konfiguration_ueber_setter(tmp_path):
    l = hl.HostLimiter(sperrverzeichnis=tmp_path)
    assert l.min_abstand == hl.DEFAULT_MIN_ABSTAND_S
    l.setze_min_abstand(0.0)
    assert l.min_abstand == 0.0
    l.setze_min_abstand(None)
    assert l.min_abstand == hl.DEFAULT_MIN_ABSTAND_S


def test_modul_singleton_ist_verfuegbar():
    assert isinstance(hl.LIMITER, hl.HostLimiter)
    assert hl.wartez("") == 0.0


def test_abstand_aus_umgebung(monkeypatch):
    """Der Server-Schonung-Regler kommt als Env-Variable an."""
    monkeypatch.setenv("STUDYSYNC_LIMITER_ABSTAND_S", "1.5")
    assert hl._abstand_aus_umgebung() == 1.5
    monkeypatch.setenv("STUDYSYNC_LIMITER_ABSTAND_S", "quatsch")
    assert hl._abstand_aus_umgebung() == 0.5
    monkeypatch.setenv("STUDYSYNC_LIMITER_ABSTAND_S", "-3")
    assert hl._abstand_aus_umgebung() == 0.0
    monkeypatch.delenv("STUDYSYNC_LIMITER_ABSTAND_S")
    assert hl._abstand_aus_umgebung() == 0.5


def test_zeitstempel_ist_wanduhr(tmp_path):
    """Die Sperrdatei speichert Wanduhrzeit, nicht `time.monotonic`.

    Nur so ist der Wert nach einem Neustart noch mit der aktuellen Zeit
    vergleichbar (siehe `test_zeitstempel_aus_anderer_zeitbasis_blockiert_nicht`).
    """
    l = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=tmp_path)
    l.wartez("https://ilias.example.org/a")
    wert = float((tmp_path / "ilias.example.org.lock").read_text().strip())
    assert abs(wert - time.time()) < 5, f"kein Wanduhr-Zeitstempel: {wert}"


def test_zeitstempel_aus_anderer_zeitbasis_blockiert_nicht(tmp_path):
    """Ein Zeitstempel in der Zukunft darf keine tagelange Pause erzeugen.

    Nach einem Neustart beginnt `time.monotonic` wieder bei null. Der in der
    Sperrdatei gespeicherte Wert der vorigen Sitzung liegt dann in der
    Zukunft; `abstand - verstrichen` ergab daraus zuvor mehrere Tage
    Schlaf – der Sync kehrte nie zurück und lief in den App-Timeout.
    """
    l = hl.HostLimiter(min_abstand=0.2, sperrverzeichnis=tmp_path)
    l.wartez("https://ilias.example.org/a")
    (tmp_path / "ilias.example.org.lock").write_text(
        f"{time.time() + 4 * 86400}\n", encoding="utf-8")

    l2 = hl.HostLimiter(min_abstand=0.2, sperrverzeichnis=tmp_path)
    start = time.monotonic()
    dauer = l2.wartez("https://ilias.example.org/b")
    assert time.monotonic() - start < 2.0, "Wartezeit nicht auf den Abstand begrenzt"
    assert dauer < 2.0


def test_alte_monotonic_sperrdatei_verursacht_keine_pause(tmp_path):
    """Bestehende Sperrdateien mit `monotonic`-Werten heilen sich selbst.

    Ein solcher Wert ist gegenüber der Wanduhr winzig; er muss als „längst
    verstrichen" gelten, nicht als Wartezeit.
    """
    (tmp_path / "ilias.example.org.lock").write_text("435274.245\n", encoding="utf-8")
    l = hl.HostLimiter(min_abstand=0.2, sperrverzeichnis=tmp_path)
    start = time.monotonic()
    l.wartez("https://ilias.example.org/a")
    assert time.monotonic() - start < 1.0


def test_haengende_fremdsperre_blockiert_nicht(tmp_path, monkeypatch):
    """Ein fremder Prozess, der die Dateisperre hält, darf nicht ewig aufhalten.

    Verwaiste Sync-Prozesse können eine Sperre stundenlang halten. Ohne Deckel
    würde der nächste Lauf ohne Ausgabe und ohne Rückkehr warten – dasselbe
    Symptom wie der Zeitstempel-Fehler, nur über `flock` statt `sleep`.
    """
    monkeypatch.setattr(hl, "_SPERRE_MAX_WARTE_S", 0.2)
    l = hl.HostLimiter(min_abstand=0.01, sperrverzeichnis=tmp_path)
    gehalten = threading.Event()
    freigeben = threading.Event()

    def halter():
        with l._host_datei_sperre("ilias.example.org"):
            gehalten.set()
            freigeben.wait(5)

    t = threading.Thread(target=halter)
    t.start()
    assert gehalten.wait(2.0), "die Sperre kam nie zustande"
    start = time.monotonic()
    with l._host_datei_sperre("ilias.example.org"):
        dauer = time.monotonic() - start
    freigeben.set()
    t.join()
    assert dauer < 2.0, f"Dateisperre blockierte {dauer:.2f}s statt abzubrechen"
