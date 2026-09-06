import json
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

import autosync_daemon as daemon


def schreibe_config(inhalt):
    d = tempfile.TemporaryDirectory()
    cfg = Path(d.name) / "config.json"
    cfg.write_text(json.dumps(inhalt))
    return d, cfg


class DaemonTest(unittest.TestCase):
    def test_termin_aus_config(self):
        d, cfg = schreibe_config({
            "fach": [{"id": 1, "plan": {"dienstag": "08:00"}}],
        })
        try:
            with mock.patch.object(daemon, "CONFIG", cfg):
                now = datetime(2026, 9, 6, 12, 0)  # Sonntag
                nxt = daemon.naechster_termin(now)
                self.assertIsNotNone(nxt)
                self.assertGreater(nxt, now)
                self.assertEqual(nxt.weekday(), 1)  # Dienstag
                self.assertEqual(nxt.strftime("%H:%M"), "08:00")
        finally:
            d.cleanup()

    def test_kein_plan_kein_termin(self):
        d, cfg = schreibe_config({"fach": [{"id": 1, "plan": {}}]})
        try:
            with mock.patch.object(daemon, "CONFIG", cfg):
                self.assertIsNone(daemon.naechster_termin(datetime(2026, 9, 6, 12, 0)))
        finally:
            d.cleanup()

    def test_run_einmal_ohne_faellig_kein_sync(self):
        d, cfg = schreibe_config({
            "fach": [{"id": 1, "plan": {"dienstag": "08:00"}}],
        })
        try:
            with mock.patch.object(daemon, "CONFIG", cfg), \
                 mock.patch.object(daemon, "STATE", Path(d.name) / "state.json"), \
                 mock.patch.object(daemon, "MARKER_DIR", Path(d.name)), \
                 mock.patch.object(daemon.subprocess, "run") as run:
                daemon._run_einmal(datetime(2026, 9, 6, 12, 0))  # Sonntag, Plan=Di
                run.assert_not_called()
        finally:
            d.cleanup()


if __name__ == "__main__":
    unittest.main()