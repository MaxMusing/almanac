#!/usr/bin/env python3
"""Tests for Scripts/catalog_check.py's offline rules (run by `make test`):

    python3 -m unittest discover -s Scripts -p 'test_*.py'
"""

import copy
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import catalog_check  # noqa: E402

CATALOG = Path(__file__).resolve().parent.parent / "catalog" / "catalog.json"


def model(**fields) -> dict:
    files = [
        {"path": p, "bytes": 10, "sha256": "0" * 64}
        for p in catalog_check.MLX_REQUIRED + ["model.safetensors", "preprocessor_config.json"]
    ]
    base = {"id": "m", "name": "M", "engine": "mlx", "vision": True, "recommendedFor": [16], "files": files}
    base["bytes"] = sum(f["bytes"] for f in files)
    base.update(fields)
    return base


def vision_errors(m: dict) -> list[str]:
    return [e for e in catalog_check.check_model_files(m) if "image" in e or "vision" in e]


class VisionRuleTests(unittest.TestCase):
    def test_model_that_reads_images_passes(self):
        self.assertEqual(catalog_check.check_model_files(model()), [])

    def test_model_on_offer_without_the_field_fails(self):
        m = model()
        del m["vision"]
        self.assertEqual(len(vision_errors(m)), 1)
        self.assertIn('"vision": true', vision_errors(m)[0])

    def test_model_on_offer_marked_text_only_fails(self):
        self.assertEqual(len(vision_errors(model(vision=False))), 1)

    def test_field_must_be_a_boolean(self):
        self.assertIn("vision must be true or false", vision_errors(model(vision="yes"))[0])

    def test_retired_model_may_be_text_only(self):
        m = model(retired=True, recommendedFor=[], vision=False)
        self.assertEqual(vision_errors(m), [])
        del m["vision"]
        self.assertEqual(vision_errors(m), [])

    def test_vision_model_pins_a_processor_config(self):
        m = model()
        m["files"] = [f for f in m["files"] if f["path"] != "preprocessor_config.json"]
        m["bytes"] = sum(f["bytes"] for f in m["files"])
        self.assertIn("preprocessor_config.json or processor_config.json", vision_errors(m)[0])
        m["files"].append({"path": "processor_config.json", "bytes": 10, "sha256": "0" * 64})
        m["bytes"] += 10
        self.assertEqual(vision_errors(m), [])

    def test_shipped_catalog_follows_the_rule(self):
        data = json.loads(CATALOG.read_text())
        for m in data["models"]:
            self.assertEqual(catalog_check.check_vision(m), [], m["id"])
        offered = [m for m in data["models"] if not m.get("retired")]
        self.assertTrue(offered)
        self.assertTrue(all(m["vision"] is True for m in offered))

    def test_shipped_catalog_fails_without_the_field(self):
        data = json.loads(CATALOG.read_text())
        broken = copy.deepcopy(next(m for m in data["models"] if not m.get("retired")))
        del broken["vision"]
        self.assertTrue(vision_errors(broken))


if __name__ == "__main__":
    unittest.main()
