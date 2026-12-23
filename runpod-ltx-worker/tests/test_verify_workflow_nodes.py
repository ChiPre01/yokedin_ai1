"""Tests for scripts/verify_workflow_nodes.py.

The verifier runs inside the Docker build, on a machine with no NVIDIA driver.
These tests use a fake ComfyUI tree that copies the real ComfyUI 0.34.0 chain:

* ``comfy.options.args_parsing`` decides whether ``comfy.cli_args`` reads
  ``sys.argv`` at all (ComfyUI falls back to ``parse_args([])`` otherwise).
* ``comfy.model_management`` imports ``comfy.cli_args``, picks CPU or GPU state,
  and raises ``Found no NVIDIA driver on your system.`` at import time when it
  picks the GPU.
* ``nodes.py`` imports ``comfy.model_management``, so the failure happens while
  importing ``nodes``, exactly as in the broken build.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

WORKER_DIR = Path(__file__).resolve().parent.parent
SCRIPT_PATH = WORKER_DIR / "scripts" / "verify_workflow_nodes.py"
REAL_WORKFLOW_PATH = WORKER_DIR / "workflows" / "ltx25_i2v_distilled_api.json"

#: Node classes the fake ``nodes`` module always provides.
BASE_NODE_CLASSES = ("KSampler", "SaveVideo")

#: Extra built-in node class, added by the fake ``comfy_extras`` loader.
EXTRA_NODE_CLASSES = ("LTXVEmptyLatentAudio",)

FAKE_OPTIONS_PY = '''"""Fake comfy.options: ComfyUI only parses sys.argv when this flag is on."""

import os

args_parsing = False


def enable_args_parsing(enable=True):
    global args_parsing
    if os.environ.get("FAKE_OPTIONS_IGNORE_ENABLE") == "1":
        # Models a ComfyUI build that never turns argv parsing on.
        return
    args_parsing = enable
'''

FAKE_CLI_ARGS_PY = '''"""Fake comfy.cli_args: reads sys.argv only when argv parsing is enabled."""

import sys

from . import options

argv = sys.argv if options.args_parsing else []


class _Args:
    cpu = "--cpu" in argv


args = _Args()
'''

FAKE_MODEL_MANAGEMENT_PY = '''"""Fake comfy.model_management: picks the device at import, like the real module."""

from . import cli_args


class CPUState:
    CPU = "cpu"
    GPU = "gpu"


cpu_state = CPUState.CPU if cli_args.args.cpu else CPUState.GPU

if cpu_state != CPUState.CPU:
    # The real module logs the device name here, which calls
    # torch.cuda.current_device() and needs an NVIDIA driver.
    raise RuntimeError(
        "Found no NVIDIA driver on your system. Please check that you have an "
        "NVIDIA GPU and installed a driver from http://www.nvidia.com/Download/index.aspx"
    )
'''

FAKE_NODES_PY = '''"""Fake ComfyUI node registry that needs ComfyUI to be in CPU state."""

import os

import comfy.model_management  # noqa: F401 - real nodes.py imports this first

MODE = os.environ.get("FAKE_NODES_MODE", "normal")

NODE_CLASS_MAPPINGS = {
    "KSampler": object,
    "SaveVideo": object,
}

for _name in filter(None, os.environ.get("FAKE_NODES_EXTRA_CLASSES", "").split(",")):
    NODE_CLASS_MAPPINGS[_name.strip()] = object


def _add_extras():
    NODE_CLASS_MAPPINGS["LTXVEmptyLatentAudio"] = object


async def init_builtin_extra_nodes():
    if MODE == "noextras":
        return []
    if MODE == "async":
        _add_extras()
        return []
    _add_extras()
    return []
'''


OLD_STYLE_IMPORT_PY = '''"""Copy of the old verifier: --cpu in sys.argv, argv parsing never enabled."""

import sys

comfy_dir = sys.argv[1]
sys.argv = [sys.argv[0], "--cpu"]
sys.path.insert(0, comfy_dir)

import nodes  # noqa: E402,F401
'''


def _write_comfy_tree(root: Path) -> Path:
    comfy_dir = root / "comfyui"
    (comfy_dir / "comfy").mkdir(parents=True)
    (comfy_dir / "nodes.py").write_text(FAKE_NODES_PY, encoding="utf-8")
    (comfy_dir / "comfy" / "__init__.py").write_text("", encoding="utf-8")
    (comfy_dir / "comfy" / "options.py").write_text(FAKE_OPTIONS_PY, encoding="utf-8")
    (comfy_dir / "comfy" / "cli_args.py").write_text(FAKE_CLI_ARGS_PY, encoding="utf-8")
    (comfy_dir / "comfy" / "model_management.py").write_text(
        FAKE_MODEL_MANAGEMENT_PY, encoding="utf-8"
    )
    return comfy_dir


def _write_workflow(root: Path, class_types: list[str]) -> Path:
    workflow = {
        str(index + 1): {"class_type": name, "inputs": {}} for index, name in enumerate(class_types)
    }
    path = root / "workflow.json"
    path.write_text(json.dumps(workflow), encoding="utf-8")
    return path


class TestVerifyWorkflowNodes(unittest.TestCase):
    def _run(
        self,
        root: Path,
        comfy_dir: Path,
        workflow: Path,
        mode: str = "normal",
        extra_env: dict[str, str] | None = None,
    ):
        env = {key: value for key, value in os.environ.items() if not key.startswith("CUDA")}
        env["FAKE_NODES_MODE"] = mode
        env.update(extra_env or {})
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), str(workflow), str(comfy_dir)],
            cwd=str(root),
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
        )

    def test_passes_without_cuda_driver(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler", "SaveVideo", "LTXVEmptyLatentAudio"])

            result = self._run(root, comfy_dir, workflow)

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("All required node classes are built into this ComfyUI version.", result.stdout)
            self.assertIn("LTXVEmptyLatentAudio", result.stdout)
            self.assertNotIn("no NVIDIA driver", result.stderr)

    def test_reproduces_original_cuda_failure_without_args_parsing(self) -> None:
        """--cpu in sys.argv is not enough: importing nodes then selects CUDA.

        The helper copies what the old verifier did, so this is the exact chain
        that broke the Docker build. The same import passes when the verifier's
        enable_args_parsing() call runs, which pins down the fix.
        """
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler"])

            helper = root / "old_style_import.py"
            helper.write_text(OLD_STYLE_IMPORT_PY, encoding="utf-8")
            broken = subprocess.run(
                [sys.executable, str(helper), str(comfy_dir)],
                cwd=str(root),
                env={key: value for key, value in os.environ.items() if not key.startswith("CUDA")},
                capture_output=True,
                text=True,
                timeout=60,
            )
            fixed = self._run(root, comfy_dir, workflow)

            self.assertEqual(broken.returncode, 1)
            self.assertIn("Found no NVIDIA driver on your system.", broken.stderr)
            self.assertEqual(fixed.returncode, 0, fixed.stderr)

    def test_fails_loudly_when_argv_parsing_stays_off(self) -> None:
        """A ComfyUI build that ignores enable_args_parsing() must fail the build."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler"])

            result = self._run(
                root, comfy_dir, workflow, extra_env={"FAKE_OPTIONS_IGNORE_ENABLE": "1"}
            )

            self.assertEqual(result.returncode, 1)
            self.assertIn("parsed its command line without --cpu", result.stderr)

    def test_loads_builtin_extra_nodes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler", "LTXVEmptyLatentAudio"])

            result = self._run(root, comfy_dir, workflow, mode="noextras")

            self.assertEqual(result.returncode, 1)
            self.assertIn("MISSING NODE CLASSES", result.stderr)
            self.assertIn("LTXVEmptyLatentAudio", result.stderr)

    def test_supports_async_extra_node_loader(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler", "LTXVEmptyLatentAudio"])

            result = self._run(root, comfy_dir, workflow, mode="async")

            self.assertEqual(result.returncode, 0, result.stderr)

    def test_still_fails_on_missing_node_class(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)
            workflow = _write_workflow(root, ["KSampler", "NodeThatDoesNotExist"])

            result = self._run(root, comfy_dir, workflow)

            self.assertEqual(result.returncode, 1)
            self.assertIn("MISSING NODE CLASSES (1): NodeThatDoesNotExist", result.stderr)

    def test_all_real_workflow_classes_are_found(self) -> None:
        """Every class in the shipped workflow passes when the registry has it."""
        needed = self._real_workflow_classes()
        extras = sorted(set(needed) - set(BASE_NODE_CLASSES) - set(EXTRA_NODE_CLASSES))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)

            result = self._run(
                root,
                comfy_dir,
                REAL_WORKFLOW_PATH,
                extra_env={"FAKE_NODES_EXTRA_CLASSES": ",".join(extras)},
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("All required node classes are built into this ComfyUI version.", result.stdout)
            self.assertIn(f"({len(needed)})", result.stdout)
            for name in sorted(needed):
                self.assertIn(name, result.stdout)

    def test_real_workflow_classes_are_compared(self) -> None:
        """The shipped workflow fails against a registry that lacks its classes."""
        needed = self._real_workflow_classes()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            comfy_dir = _write_comfy_tree(root)

            result = self._run(root, comfy_dir, REAL_WORKFLOW_PATH)

            self.assertEqual(result.returncode, 1)
            self.assertIn("MISSING NODE CLASSES", result.stderr)
            self.assertIn("Workflow:", result.stdout)
            self.assertIn(f"({len(needed)})", result.stdout)
            for name in sorted(needed - set(BASE_NODE_CLASSES) - set(EXTRA_NODE_CLASSES)):
                self.assertIn(name, result.stderr)

    @staticmethod
    def _real_workflow_classes() -> set[str]:
        workflow = json.loads(REAL_WORKFLOW_PATH.read_text(encoding="utf-8"))
        return {str(node["class_type"]) for node in workflow.values() if isinstance(node, dict)}


if __name__ == "__main__":
    unittest.main()
