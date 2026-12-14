import json
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import autosync
from autosync import (
    BACKOFF_STUFEN,
    _alle_slots,
    _erledigt_key,
    _lese_backoff,
    _setze_backoff,
    offener_slot,
    setze_erledigt,
)


def plan(**tage):
    return {"id": 1, "plan": tage}


class OffenerSlotTest(unittest.TestCase):
    """Slot-basierte Fälligkeit: verpasste Termine verfallen nicht."""

    def test_ohne_plan_nie(self):
        sonntag = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(), {}, sonntag))

    def test_kaputte_zeit_kein_slot(self):
        sonntag = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(sonntag="08"), {}, sonntag))
        self.assertIsNone(offener_slot(plan(sonntag="99:99"), {}, sonntag))

    def test_slot_erreicht_ist_offen(self):
        now = datetime(2026, 9, 6, 12, 30)  # Sonntag
        occ = offener_slot(plan(sonntag="09:00"), {}, now)
        self.assertEqual(occ, datetime(2026, 9, 6, 9, 0))

    def test_vor_zeit_mit_erledigtem_vorherigen_slot(self):
        # Sonntag 08:00, Slot ist 09:00 → Vorwochen-Slot; erledigt → nichts offen
        state = {"1": _erledigt_key(datetime(2026, 8, 30, 9, 0))}
        now = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))

    def test_verschlafter_slot_wird_nachgeholt(self):
        # Montag 09:00, Plan war Sonntag 09:00, nicht erledigt → offen
        now = datetime(2026, 9, 7, 9, 0)  # Montag
        occ = offener_slot(plan(sonntag="09:00"), {}, now)
        self.assertEqual(occ, datetime(2026, 9, 6, 9, 0))

    def test_erledigter_slot_kein_nachholen(self):
        now = datetime(2026, 9, 7, 9, 0)  # Montag
        state = {"1": _erledigt_key(datetime(2026, 9, 6, 9, 0))}
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))

    def test_mehrere_tage_neuester_erledigt_ist_ruhe(self):
        # Do 2026-09-10: Mi-Slot (09.09.) ist der jüngste erreichte und erledigt.
        # Der ältere Mo-Slot (07.09.) gilt als mit abgedeckt – sonst würde die
        # App nach jedem Erfolg den anderen Slot erneut syncen (Endlosschleife).
        state = {"1": _erledigt_key(datetime(2026, 9, 9, 8, 0))}
        now = datetime(2026, 9, 10, 9, 0)
        self.assertIsNone(offener_slot(plan(montag="08:00", mittwoch="08:00"), state, now))

    def test_mehrere_tage_aelterer_erledigt_neuerer_offen(self):
        # Nur der Mo-Slot ist erledigt → der jüngere Mi-Slot ist offen.
        state = {"1": _erledigt_key(datetime(2026, 9, 7, 8, 0))}
        now = datetime(2026, 9, 10, 9, 0)
        occ = offener_slot(plan(montag="08:00", mittwoch="08:00"), state, now)
        self.assertEqual(occ, datetime(2026, 9, 9, 8, 0))

    def test_mehrere_zeiten_pro_tag_neueste_erledigt_ist_ruhe(self):
        # Freitag 07:00 + 18:00: Ist der spätere Slot erledigt, ist der frühere
        # mit abgedeckt. Vorher hätten sich beide endlos abwechselnd gemeldet.
        state = {"1": _erledigt_key(datetime(2026, 10, 23, 18, 0))}
        now = datetime(2026, 10, 24, 9, 0)
        self.assertIsNone(offener_slot(plan(freitag=["07:00", "18:00"]), state, now))

    def test_mehrere_zeiten_pro_tag_neueste_offen(self):
        state = {"1": _erledigt_key(datetime(2026, 10, 23, 7, 0))}
        now = datetime(2026, 10, 24, 9, 0)
        occ = offener_slot(plan(freitag=["07:00", "18:00"]), state, now)
        self.assertEqual(occ, datetime(2026, 10, 23, 18, 0))

    def test_lange_auszeit_ein_nachhol_sync(self):
        # Drei Wochen aus: nur der jüngste Slot ist offen, nicht jeder verpasste.
        state = {"1": _erledigt_key(datetime(2026, 9, 18, 7, 0))}
        now = datetime(2026, 10, 9, 9, 0)
        occ = offener_slot(plan(freitag="07:00"), state, now)
        self.assertEqual(occ, datetime(2026, 10, 9, 7, 0))

    def test_setze_erledigt_wieder_zerstoert(self):
        now = datetime(2026, 9, 7, 9, 0)
        state = {}
        occ = offener_slot(plan(sonntag="09:00"), state, now)
        setze_erledigt(state, 1, occ)
        self.assertEqual(state["1"], _erledigt_key(datetime(2026, 9, 6, 9, 0)))
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))

    def test_mehrere_zeiten_pro_tag(self):
        # Donnerstag 09:00: beide Freitags-Slots der Vorwoche (04.09.) erreicht.
        now = datetime(2026, 9, 10, 9, 0)  # Donnerstag
        occs = _alle_slots(plan(freitag=["08:00", "18:00"]), now)
        self.assertEqual(
            occs,
            [datetime(2026, 9, 4, 8, 0), datetime(2026, 9, 4, 18, 0)],
        )
        # Ohne Erledigungs-Marker ist der jüngste Slot fällig (ein Sync deckt
        # den älteren mit ab).
        self.assertEqual(offener_slot(plan(freitag=["08:00", "18:00"]), {}, now),
                         occs[-1])

    def test_listen_zeiten_pro_tag(self):
        # Listenformat wie von config.set_plan erzeugt
        now = datetime(2026, 9, 10, 9, 0)
        occs = _alle_slots(plan(freitag=["08:00", "18:00"]), now)
        self.assertEqual([o.strftime("%H:%M") for o in occs], ["08:00", "18:00"])


class BackoffTest(unittest.TestCase):
    def test_erste_stufe(self):
        now = datetime(2026, 9, 10, 12, 0)
        state = {}
        _setze_backoff(state, 1, now, erfolg=False)
        bis, versuche = _lese_backoff(state, 1, now)
        self.assertEqual(versuche, 1)
        self.assertEqual(bis, now + timedelta(seconds=BACKOFF_STUFEN[0]))
        # Innerhalb des Fensters noch gesperrt
        self.assertTrue(now < bis)

    def test_staffel_steigt_bis_deckel(self):
        state = {}
        now = datetime(2026, 9, 10, 12, 0)
        for i in range(len(BACKOFF_STUFEN) + 2):
            _setze_backoff(state, 1, now, erfolg=False)
        bis, versuche = _lese_backoff(state, 1, now)
        self.assertEqual(versuche, len(BACKOFF_STUFEN) + 2)
        self.assertEqual(bis, now + timedelta(seconds=BACKOFF_STUFEN[-1]))

    def test_erfolg_setzt_backoff_zurueck(self):
        state = {}
        now = datetime(2026, 9, 10, 12, 0)
        _setze_backoff(state, 1, now, erfolg=False)
        _setze_backoff(state, 1, now, erfolg=True)
        bis, versuche = _lese_backoff(state, 1, now)
        self.assertIsNone(bis)
        self.assertEqual(versuche, 0)

    def test_staling_nach_24h(self):
        alt = datetime(2026, 9, 9, 12, 0)
        jetzt = datetime(2026, 9, 10, 20, 0)  # > 24 h später
        state = {}
        _setze_backoff(state, 1, alt, erfolg=False)
        # >24h später: Zähler verwirfen, "bis" ist abgelaufen
        bis, versuche = _lese_backoff(state, 1, jetzt)
        self.assertEqual(versuche, 0)
        self.assertIsNotNone(bis)


class AutosyncAusgabeTest(unittest.TestCase):
    def test_subprozessausgabe_fuehrt_stdout_und_stderr_zusammen(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            config = root / "config.json"
            config.write_text(json.dumps({
                "fach": [{
                    "id": 1,
                    "name": "Testfach",
                    "plan": {tag: "00:00" for tag in autosync.WOCHENTAGE},
                }]
            }))
            log_dir = root / "logs"
            log = log_dir / "autosync.log"
            zusammengefuehrt = (
                "stdout: Sync startet\nstderr: Traceback und Netzwerkfehler\n"
                + "Details " * 400
            )

            with (
                patch.object(autosync, "CONFIG", config),
                patch.object(autosync, "STATE", root / "state.json"),
                patch.object(autosync, "MARKER_DIR", log_dir),
                patch.object(autosync, "LOG", log),
                patch.object(autosync, "_holeAutoLoginDaten", return_value={}),
                patch(
                    "autosync.subprocess.run",
                    return_value=SimpleNamespace(returncode=1, stdout=zusammengefuehrt),
                ) as run,
            ):
                self.assertEqual(autosync.main(), 1)

            self.assertEqual(run.call_args.kwargs["stderr"], subprocess.STDOUT)
            self.assertEqual(run.call_args.kwargs["stdout"], subprocess.PIPE)
            self.assertIn(zusammengefuehrt, log.read_text())


if __name__ == "__main__":
    unittest.main()