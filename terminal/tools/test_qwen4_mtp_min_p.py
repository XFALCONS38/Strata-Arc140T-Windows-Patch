"""qwen4_family.with_mtp_min_p: the run config's draft cutoff (qwen4_mtp_min_p) for the MTP start."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from strata_control import qwen4_family as F  # noqa: E402

ARGS = ["--pack", "/p", "--mtp", "/m/rt", "--spec", "3", "--spec-min-p", "0.5"]


class MinP(unittest.TestCase):
    def test_number_replaces(self):
        self.assertEqual(F.with_mtp_min_p(ARGS, 0.3), ["--pack", "/p", "--mtp", "/m/rt", "--spec", "3", "--spec-min-p", "0.3"])

    def test_off_drops(self):
        for v in ("off", "none", 0, 0.0):
            self.assertEqual(F.with_mtp_min_p(ARGS, v), ["--pack", "/p", "--mtp", "/m/rt", "--spec", "3"])

    def test_unset_or_bad_keeps(self):
        for v in (None, True, 1.5, -0.1, "x"):
            self.assertEqual(F.with_mtp_min_p(ARGS, v), ARGS)

    def test_no_mtp_no_cutoff(self):
        self.assertEqual(F.with_mtp_min_p(["--spec", "2"], 0.4), ["--spec", "2"])


if __name__ == "__main__":
    unittest.main()
