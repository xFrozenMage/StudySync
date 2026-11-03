"""Zentrale Drosselung pro Host – die einzige Stelle, die Warten anordnet.

Vorher standen `time.sleep`-Aufrufe verstreut in den Quellen: 0,4 s in der
Website-Quelle, 0,3 s in Daphne, 2,5 s im Nextcloud-Session-Objekt – und in
der ILIAS-Ordner-Navigation gar keiner, obwohl dort die meisten Aufrufe
anfallen (bis zu 400 Seiten hintereinander). Zwei Folgen:

* Ein Sync gegen ILIAS rattert ohne Pause durch den Kursbaum, das klassische
  Crawler-Muster.
* App und LaunchAgent laufen gleichzeitig und treffen denselben Host doppelt,
  weil jeder Prozess nur seine eigene Zeit im Kopf hat.

Hier ist beides beantwortet: ein Mindestabstand je Host (mit Jitter, damit
nicht alle Aufrufe im gleichmäßigen Takt landen) und eine `flock`-Dateisperre
damit Prozesse sich gegenseitig ausgesperrt bleiben statt gleichzeitig zu
fragen.

Der Abstand ist bewusst *pro Host* und nicht global: Wer Daphne anfährt, soll
dadurch nicht auf die Antwort der Lehrstuhlseite warten müssen. Und er ist
abschaltbar (`min_abstand = 0`), damit Tests nicht für jede Seitennavigation
eine halbe Sekunde brauchen.
"""
from __future__ import annotations

import os
import random
import threading
import time
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlparse

try:  # Windows hat kein fcntl; dort greift nur der Prozess-Schutz.
    import fcntl
except Exception:  # pragma: no cover - nur auf Plattformen ohne fcntl
    fcntl = None

#: Vorgabe-Abstand zwischen zwei Anfragen desselben Hosts (Sekunden).
#: Die Jitter-Obergrenze kommt obendrauf, also 0,5–0,7 s real.
#: Übersteuerbar per ``STUDYSYNC_LIMITER_ABSTAND_S`` (Einstellungen →
#: Server-Schonung, vom App-Prozess an run.py und Chromium vererbt).
def _abstand_aus_umgebung() -> float:
    roh = os.environ.get("STUDYSYNC_LIMITER_ABSTAND_S")
    if roh is None:
        return 0.5
    try:
        wert = float(roh)
    except (TypeError, ValueError):
        return 0.5
    return max(0.0, wert)


DEFAULT_MIN_ABSTAND_S = _abstand_aus_umgebung()
_JITTER_S = 0.2

#: Höchstens so lange auf die Dateisperre eines Hosts warten (Sekunden).
#: Sie wird nur für den kurzen Abstand plus den Zeitstempel gehalten, nicht
#: während der Anfrage. Ein fremder Prozess, der sie länger hält, ist hängen
#: geblieben (verwaister Sync, eingefrorener LaunchAgent) – dann läuft dieser
#: Lauf ohne Dateisperre weiter, statt ohne jede Ausgabe zu blockieren.
_SPERRE_MAX_WARTE_S = 60.0


def _host_aus(ziel) -> str:
    """Host aus einer URL oder direkt aus einem Hostnamen; "" wenn keiner.

    Strings ohne Schema gehen durch urlparse, indem ein Schema ergänzt wird:
    sonst blieben Port ("…:8443") oder Pfade ("…/pfad") im Host-Schlüssel
    hängen, und derselbe Server liefe je nach Schreibweise in zwei
    verschiedenen Sperren (Bug 46).
    """
    text = str(ziel or "").strip().lower()
    if not text:
        return ""
    if "://" not in text:
        text = "https://" + text
    try:
        return (urlparse(text).hostname or "").lower()
    except Exception:
        return ""


class HostLimiter:
    """Mindestabstand je Host, prozess- und thread-übergreifend.

    Drei Ebenen, jede für einen konkreten Fall:

    ``_schloesser[host]``
        Ein `threading.Lock` je Host: Zwei Downloads desselben Hosts laufen
        nacheinander, nicht nebeneinander. Der Lock bleibt während des
        Wartens gehalten – sonst würden beide dieselbe Restzeit ausrechnen.
    ``flock`` auf eine Datei je Host
        Derselbe Zweck über Prozesse hinweg (App + LaunchAgent). Die Sperre
        wird vom Betriebsserver beim Prozessende ohnehin freigegeben, es gibt
        also keinen Sperr-Pfadd, wenn eine App abstürzt.
    ``_letzte[host]``
        Der Zeitpunkt des letzten Durchlaufs; daraus kommt die Restzeit.
        Wanduhr (`time.time`), weil derselbe Wert in der Sperrdatei steht und
        damit einen Neustart überleben muss. `time.monotonic` beginnt bei
        jedem Boot wieder bei null (und zählt den Ruhezustand nicht mit) –
        ein gespeicherter Wert aus der vorigen Sitzung läge dann in der
        Zukunft und ergäbe eine Wartezeit von Tagen.
    """

    def __init__(self, min_abstand: float | None = None,
                 sperrverzeichnis: Path | str | None = None):
        self.min_abstand = DEFAULT_MIN_ABSTAND_S if min_abstand is None else float(min_abstand)
        self._schloss = threading.Lock()
        self._schloesser: dict[str, threading.Lock] = {}
        self._letzte: dict[str, float] = {}
        self._sperrverz = Path(sperrverzeichnis) if sperrverzeichnis else None

    # -- Einstellungen ------------------------------------------------------

    def sperrverzeichnis(self) -> Path:
        """Ordner für die pro-Host-Sperrdateien.

        Neben der Konfiguration wie die anderen Zustandsdateien auch; über
        `STUDYSYNC_LIMITER_DIR` liegt er woanders (Tests, portable Installation).
        """
        if self._sperrverz is not None:
            return self._sperrverz
        aus_umgebung = os.environ.get("STUDYSYNC_LIMITER_DIR")
        if aus_umgebung:
            return Path(aus_umgebung).expanduser()
        return Path(__file__).resolve().parent.parent / ".limiter"

    def setze_min_abstand(self, sekunden: float | None) -> None:
        """Abstand setzen (None = Vorgabe). Für Konfiguration und Tests."""
        self.min_abstand = DEFAULT_MIN_ABSTAND_S if sekunden is None else float(sekunden)

    # -- Warten -------------------------------------------------------------

    def wartez(self, ziel, min_abstand: float | None = None) -> float:
        """Wartet, bis `ziel` (URL oder Host) wieder angefragt werden darf.

        Rückgabe ist die tatsächlich gewartete Dauer in Sekunden – so lässt
        sich in Tests prüfen, dass die Drosselung überhaupt greift, ohne sie
        mit echten Wartezeiten bezahlen zu müssen.

        `min_abstand = 0` ist der Aus-Schalter; er wird von den Tests genutzt,
        damit ein vollständiger Lauf nicht pro Navigation eine halbe Sekunde
        kostet.
        """
        host = _host_aus(ziel)
        if not host:
            return 0.0
        abstand = self.min_abstand if min_abstand is None else float(min_abstand)
        if abstand <= 0:
            return 0.0

        with self._schloss:
            schloss = self._schloesser.get(host)
            if schloss is None:
                schloss = self._schloesser[host] = threading.Lock()

        gesamt_start = time.monotonic()
        with schloss:                      # 1) Threads dieses Prozesses
            with self._host_datei_sperre(host) as sperrdatei:   # 2) Prozesse
                # Zeitpunkt UND Restzeit werden HIER, innerhalb der
                # Dateisperre, bestimmt. Früher rechnete jeder Prozess aus
                # seiner eigenen `_letzte`-Zeit (nur Prozess-Speicher) und
                # hielt die Sperre erst NACH der Berechnung an – zwei
                # parallele Prozesse (App + LaunchAgent) überlasteten den
                # Host also gemeinsam. Der Zeitstempel liegt dafür in der
                # Sperrdatei und wird beim Durchlauf aktualisiert, damit
                # der Nachfolger die Wartezeit des Vorgängers sieht.
                # Wanduhr statt `time.monotonic`: Der Zeitstempel steht in
                # einer Datei und überlebt damit einen Neustart. `monotonic`
                # beginnt bei jedem Boot wieder bei null (und zählt den
                # Ruhezustand nicht mit), ein Wert aus der vorigen Sitzung
                # läge also in der Zukunft – `abstand - verstrichen` würde
                # nicht Sekunden, sondern Tage ergeben. Genau das ließ einen
                # Sync nach einem Neustart stundenlang in `time.sleep` hängen.
                jetzt = time.time()
                letzte = max(self._letzte.get(host, 0.0),
                             self._zeitstempel_aus_datei(sperrdatei))
                verstrichen = jetzt - letzte
                if verstrichen < 0:
                    # Zeitstempel aus einer anderen Zeitbasis (Neustart, Uhr
                    # zurückgestellt) ist unbrauchbar. Lieber den vollen
                    # Abstand warten als eine Phantasiezeit.
                    verstrichen = 0.0
                warte = max(0.0, abstand - verstrichen) + random.uniform(0.0, _JITTER_S)
                # Obergrenze: Mehr als ein Abstand (+ Jitter) darf diese
                # Klasse nie anordnen – ein kaputter Zeitstempel soll den
                # Sync bremsen, nicht blockieren.
                warte = min(warte, abstand + _JITTER_S)
                if warte > 0:
                    time.sleep(warte)
                self._letzte[host] = time.time()
                self._zeitstempel_schreiben(sperrdatei, self._letzte[host])
        return max(0.0, time.monotonic() - gesamt_start)

    @staticmethod
    def _zeitstempel_aus_datei(sperrdatei: Path | None) -> float:
        """Persistierter Zeitstempel des letzten Durchlaufs dieses Hosts.

        None (kein fcntl / kein Schreibrecht) heißt: keine Dateisperre, dann
        gilt nur die Prozess-Zeit.
        """
        if sperrdatei is None:
            return 0.0
        try:
            roh = sperrdatei.read_text(encoding="utf-8").strip()
            return float(roh) if roh else 0.0
        except Exception:
            return 0.0

    @staticmethod
    def _zeitstempel_schreiben(sperrdatei: Path | None, wert: float) -> None:
        """Schreibt den Zeitstempel in die Sperrdatei (best effort)."""
        if sperrdatei is None:
            return
        try:
            sperrdatei.write_text(f"{wert}\n", encoding="utf-8")
        except Exception:
            pass

    @contextmanager
    def _host_datei_sperre(self, host: str):
        """Exklusive `flock`-Sperre für diesen Host, oder ein No-Op.

        Die Sperre liegt während des Wartens an – erst wenn der Vorgänger
        losgeschickt hat, darf der nächste Prozess seine Restzeit rechnen.

        Yield: Pfad der Lock-Datei (darin liegt der Zeitstempel des letzten
        Durchlaufs als Referenz für den Nachfolger) oder None, wenn keine
        Dateisperre möglich war (kein `fcntl`, kein Schreibrecht, volle
        Platte) – dann greift nur der Prozess-Schutz: langsamer sein ist
        immer besser als gar nicht laufen.
        """
        if fcntl is None:
            yield None
            return
        try:
            verzeichnis = self.sperrverzeichnis()
            verzeichnis.mkdir(parents=True, exist_ok=True)
            pfad = verzeichnis / (host.replace(":", "_").replace("/", "_") + ".lock")
            fd = os.open(pfad, os.O_RDWR | os.O_CREAT, 0o644)
        except Exception:
            yield None
            return

        # WICHTIG: darf nur VOR dem yield liegen. Ein except um den yield
        # herum würde bei jeder Exception aus dem with-Block ein zweites Mal
        # yielden – und damit "generator didn't stop" statt des eigentlichen
        # Fehlers produzieren.
        # Begrenzt warten statt unbegrenzt: Ein fremder, hängender Prozess
        # (verwaister Sync, eingefrorener LaunchAgent) darf diesen Lauf nicht
        # ohne Ausgabe blockieren. Nach `_SPERRE_MAX_WARTE_S` geht es ohne
        # Dateisperre weiter – der Prozess-Schutz oben gilt trotzdem, und
        # langsamer sein ist besser als gar nicht laufen.
        erworben = False
        ende = time.monotonic() + _SPERRE_MAX_WARTE_S
        try:
            while True:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    erworben = True
                    break
                except BlockingIOError:
                    if time.monotonic() >= ende:
                        break
                    time.sleep(0.05)
                except Exception:
                    break
        except Exception:
            pass
        try:
            yield pfad
        finally:
            if erworben:
                try:
                    fcntl.flock(fd, fcntl.LOCK_UN)
                except Exception:
                    pass
            try:
                os.close(fd)
            except Exception:
                pass


#: Prozessweiter Singleton – alle Quellen drosseln damit dieselben Hosts.
LIMITER = HostLimiter()


def wartez(ziel, min_abstand: float | None = None) -> float:
    """Kurzform für Aufrufer ohne eigene Instanz (`LIMITER.wartez`)."""
    return LIMITER.wartez(ziel, min_abstand)
