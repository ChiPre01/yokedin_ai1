#!/usr/bin/env python3
"""Fail when the workflow needs a node class that the installed ComfyUI lacks.

Run inside the image, where ComfyUI is at /comfyui:

    cd /comfyui && python /app/scripts/verify_workflow_nodes.py \
        /app/workflows/ltx25_i2v_distilled_api.json /comfyui

This proves that the LTX-2.5 workflow only uses built-in ComfyUI nodes, so the
external ComfyUI-LTXVideo custom-node package is not required.

The check runs in explicit CPU mode and needs no GPU. ComfyUI needs two things
before its node registry can be imported on a machine without an NVIDIA driver:

1. ``sys.argv`` must contain ``--cpu``.
2. ``comfy.options.enable_args_parsing()`` must be called first. ComfyUI only
   reads ``sys.argv`` when that flag is on; otherwise ``comfy.cli_args`` uses
   ``parser.parse_args([])``, so ``--cpu`` is silently ignored and
   ``comfy.model_management`` selects a CUDA device at import time. That raised
   ``RuntimeError: Found no NVIDIA driver on your system.`` in the build.
   ``main.py`` enables the flag in its first two lines; this script does the
   same, before any other ``comfy`` import.

After the import the script asserts that ComfyUI really is in CPU state, so an
ignored ``--cpu`` fails the build instead of passing for the wrong reason.

``nodes.NODE_CLASS_MAPPINGS`` only holds core nodes. The script also loads the
built-in ``comfy_extras`` nodes, which is what ``main.py`` does at startup, so
classes such as ``LTXVEmptyLatentAudio`` and ``SaveVideo`` are really checked.

The production worker is not affected: it starts ComfyUI through
``scripts/start.sh`` with the GPU defaults, and this script is never imported by
the worker.
"""

from __future__ import annotations

import asyncio
import inspect
import json
import sys
import traceback
from pathlib import Path

CPU_ONLY_ARGV = ("--cpu",)


def configure_cpu_mode(argv: list[str] | None = None) -> list[str]:
    """Replace ``sys.argv`` with a CPU-only ComfyUI command line.

    This alone is not enough: ComfyUI also needs argument parsing enabled, see
    :func:`enable_comfy_args_parsing`. Returns the new argument list.
    """
    target = sys.argv if argv is None else argv
    program = target[0] if target else "verify_workflow_nodes.py"
    target[:] = [program, *CPU_ONLY_ARGV]
    return list(target)


def enable_comfy_args_parsing() -> None:
    """Let ComfyUI parse ``sys.argv``, as ``main.py`` does before anything else.

    ``comfy.options`` only holds the flag, so importing it starts no CUDA work.
    Raises when ``--cpu`` did not reach ``comfy.cli_args``.
    """
    import comfy.options  # type: ignore  # ComfyUI option flags

    comfy.options.enable_args_parsing()

    import comfy.cli_args as cli_args  # type: ignore

    if not getattr(cli_args.args, "cpu", False):
        raise RuntimeError(
            "ComfyUI parsed its command line without --cpu; "
            f"sys.argv was {sys.argv!r}."
        )


def assert_cpu_mode() -> None:
    """Raise when ComfyUI is not in CPU state, instead of using a GPU."""
    import comfy.cli_args as cli_args  # type: ignore
    import comfy.model_management as model_management  # type: ignore

    parsed = getattr(cli_args, "args", None)
    if parsed is not None and not getattr(parsed, "cpu", False):
        raise RuntimeError(
            "ComfyUI parsed its command line without --cpu; "
            f"sys.argv was {sys.argv!r}."
        )

    cpu_state = getattr(model_management, "cpu_state", None)
    cpu_enum = getattr(model_management, "CPUState", None)
    if cpu_state is not None and cpu_enum is not None and cpu_state != cpu_enum.CPU:
        raise RuntimeError(
            f"ComfyUI is not in CPU state (cpu_state={cpu_state!r}); "
            "refusing to continue with GPU initialisation."
        )


def load_builtin_extra_nodes(nodes_module) -> None:
    """Load ComfyUI's built-in ``comfy_extras`` nodes into the registry.

    Custom-node and API-node loading is skipped: this image installs no custom
    nodes and the check only needs the classes that ship with ComfyUI.
    """
    loader = getattr(nodes_module, "init_builtin_extra_nodes", None)
    if loader is None:
        # Older ComfyUI versions only expose the combined loader.
        loader = getattr(nodes_module, "init_extra_nodes", None)
        if loader is None:
            return
        parameters = inspect.signature(loader).parameters
        kwargs = {
            name: False
            for name in ("init_custom_nodes", "init_api_nodes")
            if name in parameters
        }
        result = loader(**kwargs)
    else:
        result = loader()

    if inspect.isawaitable(result):
        asyncio.run(result)


def load_node_registry(comfy_dir: str):
    """Import ComfyUI in CPU mode and return the populated ``nodes`` module."""
    comfy_path = str(Path(comfy_dir).resolve())
    if comfy_path not in sys.path:
        sys.path.insert(0, comfy_path)

    configure_cpu_mode()
    assert "--cpu" in sys.argv
    enable_comfy_args_parsing()

    import nodes  # type: ignore  # ComfyUI built-in node registry

    assert_cpu_mode()
    load_builtin_extra_nodes(nodes)
    return nodes


def verify_workflow(workflow_path: Path, mapping) -> int:
    """Check that every ``class_type`` in the workflow exists in ``mapping``."""
    workflow = json.loads(workflow_path.read_text(encoding="utf-8"))
    needed = sorted(
        {str(node.get("class_type")) for node in workflow.values() if isinstance(node, dict)}
    )
    missing = [name for name in needed if name not in mapping]

    print(f"Workflow: {workflow_path}")
    print(f"ComfyUI node classes required ({len(needed)}): {', '.join(needed)}")
    if not mapping:
        print("ERROR: the ComfyUI node registry is empty; nothing was verified.", file=sys.stderr)
        return 1
    if missing:
        print(f"MISSING NODE CLASSES ({len(missing)}): {', '.join(missing)}", file=sys.stderr)
        return 1
    print("All required node classes are built into this ComfyUI version.")
    return 0


def main() -> int:
    workflow_path = Path(
        sys.argv[1] if len(sys.argv) > 1 else "/app/workflows/ltx25_i2v_distilled_api.json"
    )
    comfy_dir = sys.argv[2] if len(sys.argv) > 2 else "/comfyui"

    try:
        nodes = load_node_registry(comfy_dir)
    except Exception:  # noqa: BLE001 - report the real cause and fail the build
        traceback.print_exc()
        print(
            "ERROR: ComfyUI node registry did not load in CPU mode. "
            "The build host does not need a GPU, so this is a real import failure.",
            file=sys.stderr,
        )
        return 1

    return verify_workflow(workflow_path, nodes.NODE_CLASS_MAPPINGS)


if __name__ == "__main__":
    raise SystemExit(main())
