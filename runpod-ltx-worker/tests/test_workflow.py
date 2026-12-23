"""Workflow JSON and parameter-injection validation tests."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

WORKER_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKER_DIR))

from workflow_builder import (
    build_ltx25_workflow,
    load_workflow_template,
    validate_generation_input,
)


class TestWorkflowTemplate(unittest.TestCase):
    def test_workflow_template_nodes_and_injection(self) -> None:
        template_path = WORKER_DIR / "workflows" / "ltx25_i2v_distilled_api.json"
        template = load_workflow_template(template_path)

        # Verify expected model filenames in template match config/models_manifest.json
        manifest = json.loads((WORKER_DIR / "config" / "models_manifest.json").read_text(encoding="utf-8"))
        manifest_files = {m["id"]: m["filename"] for m in manifest["required_models"]}

        self.assertEqual(template["2"]["class_type"], "UNETLoader")
        self.assertEqual(template["2"]["inputs"]["unet_name"], manifest_files["transformer"])
        self.assertEqual(template["3"]["class_type"], "CLIPLoader")
        self.assertEqual(template["3"]["inputs"]["clip_name"], manifest_files["text_encoder"])
        self.assertEqual(template["3"]["inputs"]["type"], "ltxv")
        self.assertEqual(template["4"]["inputs"]["vae_name"], manifest_files["video_vae"])
        self.assertEqual(template["5"]["inputs"]["vae_name"], manifest_files["audio_vae"])

        req = validate_generation_input(
            {
                "job_id": "wf-test-1",
                "prompt": "Character turns head and laughs warmly",
                "negative_prompt": "static, blurry",
                "input_image_base64": "AQID",
                "width": 1280,
                "height": 704,
                "fps": 24,
                "frame_count": 121,
                "seed": 777,
            },
            "fallback",
        )
        built = build_ltx25_workflow(
            template,
            req,
            comfy_image_filename="char_input.png",
            filename_prefix="video/ltx25_wf-test-1",
        )

        serialized = json.dumps(built)
        self.assertNotIn("__INPUT_IMAGE__", serialized)
        self.assertNotIn("__POSITIVE_PROMPT__", serialized)
        self.assertNotIn("__NEGATIVE_PROMPT__", serialized)

        self.assertEqual(built["1"]["inputs"]["image"], "char_input.png")
        self.assertEqual(built["6"]["inputs"]["text"], "Character turns head and laughs warmly")
        self.assertEqual(built["7"]["inputs"]["text"], "static, blurry")
        self.assertEqual(built["10"]["inputs"]["width"], 1280)
        self.assertEqual(built["10"]["inputs"]["height"], 704)
        self.assertEqual(built["10"]["inputs"]["length"], 121)
        self.assertEqual(built["11"]["inputs"]["frames_number"], 121)
        self.assertEqual(built["14"]["inputs"]["noise_seed"], 777)
        self.assertEqual(built["22"]["inputs"]["fps"], 24.0)
        self.assertEqual(built["23"]["class_type"], "SaveVideo")
        self.assertEqual(built["23"]["inputs"]["format"], "mp4")
        self.assertEqual(built["23"]["inputs"]["filename_prefix"], "video/ltx25_wf-test-1")

        # Validate every node-to-node link points to an existing node ID
        for node_id, node in built.items():
            for input_val in node.get("inputs", {}).values():
                if isinstance(input_val, list) and len(input_val) == 2 and isinstance(input_val[0], str):
                    self.assertIn(input_val[0], built, f"Broken link in node {node_id}")


if __name__ == "__main__":
    unittest.main()
