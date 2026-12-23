"""Tests for persistent volume model verification and safetensors checks."""

from __future__ import annotations

import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from model_manager import ModelStorageError, verify_required_models


def _write_fake_safetensors(path: Path, total_bytes: int = 256) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    header = json.dumps({"weight": {"dtype": "I8", "shape": [1, 1], "data_offsets": [0, 1]}}).encode("utf-8")
    prefix = struct.pack("<Q", len(header)) + header
    padding = max(0, total_bytes - len(prefix))
    path.write_bytes(prefix + (b"\x00" * padding))


class TestModelManager(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.manifest = self.root / "manifest.json"
        self.manifest.write_text(
            json.dumps(
                {
                    "huggingface_repo": "Lightricks/LTX-2.5",
                    "required_models": [
                        {
                            "id": "transformer",
                            "role": "diffusion_model",
                            "comfy_folder": "diffusion_models",
                            "filename": "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
                            "hf_path": "diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
                            "expected_size_bytes": 256,
                            "min_size_bytes": 128,
                        },
                        {
                            "id": "text_encoder",
                            "role": "text_encoder",
                            "comfy_folder": "text_encoders",
                            "filename": "gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors",
                            "hf_path": "text_encoders/gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors",
                            "expected_size_bytes": 256,
                            "min_size_bytes": 128,
                        },
                    ],
                }
            ),
            encoding="utf-8",
        )

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_missing_volume_raises(self) -> None:
        with self.assertRaises(ModelStorageError) as ctx:
            verify_required_models(
                volume_mount_path=self.root / "nonexistent-volume",
                manifest_path=self.manifest,
            )
        self.assertEqual(ctx.exception.code, "VOLUME_NOT_MOUNTED")

    def test_missing_model_file_raises_with_details(self) -> None:
        vol = self.root / "vol"
        (vol / "models").mkdir(parents=True)
        _write_fake_safetensors(
            vol / "models" / "diffusion_models" / "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors"
        )
        with self.assertRaises(ModelStorageError) as ctx:
            verify_required_models(
                volume_mount_path=vol,
                manifest_path=self.manifest,
            )
        self.assertEqual(ctx.exception.code, "MODELS_MISSING_OR_INCOMPLETE")
        self.assertEqual(len(ctx.exception.details["missing"]), 1)
        self.assertEqual(ctx.exception.details["missing"][0]["id"], "text_encoder")

    def test_truncated_model_file_raises_incomplete(self) -> None:
        vol = self.root / "vol"
        _write_fake_safetensors(
            vol / "models" / "diffusion_models" / "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
            total_bytes=256,
        )
        _write_fake_safetensors(
            vol / "models" / "text_encoders" / "gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors",
            total_bytes=64,
        )
        with self.assertRaises(ModelStorageError) as ctx:
            verify_required_models(
                volume_mount_path=vol,
                manifest_path=self.manifest,
            )
        self.assertEqual(ctx.exception.code, "MODELS_MISSING_OR_INCOMPLETE")
        self.assertEqual(len(ctx.exception.details["incomplete"]), 1)

    def test_valid_models_on_volume_succeed(self) -> None:
        vol = self.root / "vol"
        _write_fake_safetensors(
            vol / "models" / "diffusion_models" / "ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors",
            total_bytes=256,
        )
        _write_fake_safetensors(
            vol / "models" / "text_encoders" / "gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors",
            total_bytes=256,
        )
        resolved = verify_required_models(
            volume_mount_path=vol,
            manifest_path=self.manifest,
        )
        self.assertEqual(set(resolved.keys()), {"transformer", "text_encoder"})


if __name__ == "__main__":
    unittest.main()
