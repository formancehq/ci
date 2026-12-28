import copy
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "actions/deploy-staging"))
import cloudprem


def source(chart, names):
    return {"chart": chart, "helm": {"parameters": [
        {"name": name, "value": "old"} for name in names
    ]}}


def apply_patch(app, ops):
    for op in ops:
        parts = op["path"].strip("/").split("/")
        obj = app
        for key in parts[:-1]:
            obj = obj[int(key)] if isinstance(obj, list) else obj[key]
        key = int(parts[-1]) if isinstance(obj, list) else parts[-1]
        if op["op"] == "test":
            if obj[key] != op["value"]:
                raise ValueError("Stale target")
        elif op["op"] == "replace":
            obj[key] = op["value"]
        else:
            raise ValueError(op["op"])


class CloudpremTest(unittest.TestCase):
    def setUp(self):
        self.sources = [
            {"ref": "values"},
            source("cloudprem", ["portal.image.tag", "console.image.tag",
                   "console-v3.image.tag", "ledger-ui.image.tag",
                   "membership.image.tag", "membership.dex.image.tag", "identity.image.tag"]),
            source("stargate", ["image.tag"]),
        ]
        self.app = {"spec": {"sources": self.sources}}

    def test_concurrent_writers_preserve_each_other(self):
        membership = cloudprem.image_patch(self.sources, "membership", "api")
        ui = cloudprem.image_patch(self.sources, "platform-ui", "ui")
        for order in [(membership, ui), (ui, membership)]:
            app = copy.deepcopy(self.app)
            for ops in order:
                apply_patch(app, ops)
            sources = app["spec"]["sources"]
            self.assertEqual([p["value"] for p in sources[1]["helm"]["parameters"]],
                             ["ui"] * 4 + ["api", "api", "ui"])
            self.assertEqual(sources[2]["helm"]["parameters"][0]["value"], "api")

    def test_stale_synced_identity_fails(self):
        apply_patch(self.app, cloudprem.image_patch(self.sources, "platform-ui", "ui"))
        synced = copy.deepcopy(self.sources)
        self.app["status"] = {"operationState": {
            "phase": "Succeeded", "syncResult": {"sources": synced},
        }}
        cloudprem.verify(self.app, "platform-ui", "ui")
        identity = next(p for p in synced[1]["helm"]["parameters"] if p["name"] == "identity.image.tag")
        identity["value"] = "old"
        with self.assertRaisesRegex(RuntimeError, "synced"):
            cloudprem.verify(self.app, "platform-ui", "ui")

    def test_changed_target_fails(self):
        ops = cloudprem.image_patch(self.sources, "membership", "api")
        self.sources[2]["helm"]["parameters"][0]["value"] = "newer"
        with self.assertRaisesRegex(ValueError, "Stale target"):
            apply_patch(self.app, ops)

    def test_missing_and_duplicate_targets_fail(self):
        for names in [[], ["image.tag", "image.tag"]]:
            self.sources[2] = source("stargate", names)
            with self.assertRaises(ValueError):
                cloudprem.image_patch(self.sources, "membership", "api")

    @patch("cloudprem.subprocess.check_output")
    def test_green_sync_with_stale_stargate_fails(self, cli):
        before = json.dumps(self.app)
        apply_patch(self.app, cloudprem.image_patch(self.sources, "membership", "api"))
        synced = copy.deepcopy(self.sources)
        self.app["status"] = {"operationState": {
            "phase": "Succeeded", "syncResult": {"sources": synced},
        }}
        cloudprem.verify(self.app, "membership", "api")
        synced[2]["helm"]["parameters"][0]["value"] = "old"
        cli.side_effect = ["", before, "", "", "", json.dumps(self.app)]
        with self.assertRaisesRegex(RuntimeError, "synced"):
            cloudprem.deploy("membership", "api")
        self.assertEqual([call.args[0][4] for call in cli.call_args_list],
                         ["wait", "get", "patch", "wait", "sync", "get"])
