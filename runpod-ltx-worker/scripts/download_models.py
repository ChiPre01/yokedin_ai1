#!/usr/bin/env python3
"""Download and verify gated Lightricks/LTX-2.5 weights onto persistent storage.

Run this script manually inside a Runpod setup Pod (with your Network Volume
mounted at /runpod-volume) AFTER accepting the Lightricks/LTX-2.5 license on
Hugging Face and exporting HF_TOKEN in your shell environment.

The token is read only from the environment. It is never written to source,
logs, the Docker image or Git.
"""

from __future__ import annotations

import argparse
import os
import shutil
import sys
from pathlib import Path

WORKER_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKER_ROOT))

from model_manager import (
    ModelSpec,
    load_models_manifest,
    validate_safetensors_header,
    verify_model_file,
    verify_required_models,
)


def _is_complete(spec: ModelSpec, path: Path) -> bool:
    """Return True only when the file has exactly the expected size and a valid header."""
    if not path.is_file():
        return False
    size = path.stat().st_size
    if spec.expected_size_bytes and size != spec.expected_size_bytes:
        return False
    if size < spec.min_size_bytes:
        return False
    try:
        verify_model_file(spec, path, verify_header=True, verify_checksum=False)
    except Exception:
        return False
    return True


def _download(spec: ModelSpec, repo: str, token: str, dest_file: Path) -> Path:
    """Download one file with the Hugging Face cache, keeping partial data resumable.

    `local_dir_use_symlinks` was removed in huggingface_hub 1.0 and is
    deprecated from 0.23. If this version rejects the argument, retry without
    it, then resolve any symlink that points into the cache.
    """
    from huggingface_hub import hf_hub_download  # imported here so --dry-run works

    kwargs = {
        "repo_id": repo,
        "filename": spec.hf_path,
        "token": token,
        "local_dir": str(dest_file.parent.parent),
    }
    for extra in ({"local_dir_use_symlinks": False}, {}):
        try:
            return Path(hf_hub_download(**kwargs, **extra))
        except TypeError:
            continue
    raise RuntimeError("hf_hub_download rejected all supported argument sets.")


def main() -> int:
    parser = argparse.ArgumentParser(description="Download LTX-2.5 weights to persistent volume.")
    parser.add_argument(
        "--volume-path",
        default=os.environ.get("RUNPOD_VOLUME_PATH", "/runpod-volume"),
        help="Mount path of persistent Runpod Network Volume (default: /runpod-volume).",
    )
    parser.add_argument(
        "--manifest",
        default=str(WORKER_ROOT / "config" / "models_manifest.json"),
        help="Path to models_manifest.json.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned download destinations without contacting Hugging Face.",
    )
    args = parser.parse_args()

    volume_path = Path(args.volume_path)
    manifest_path = Path(args.manifest)
    repo, specs = load_models_manifest(manifest_path)

    models_root = volume_path / "models"
    print(f"Target repository : {repo}")
    print(f"Target models root: {models_root}")

    if args.dry_run:
        for spec in specs:
            dest = models_root / spec.comfy_folder / spec.filename
            print(f"  [DRY-RUN] {spec.hf_path} -> {dest}")
        return 0

    token = os.environ.get("HF_TOKEN", "").strip()
    if not token:
        print(
            "ERROR: HF_TOKEN environment variable is not set. "
            "Accept the Lightricks/LTX-2.5 terms on Hugging Face and export HF_TOKEN first.",
            file=sys.stderr,
        )
        return 2

    if not volume_path.exists():
        print(f"ERROR: Volume path does not exist: {volume_path}", file=sys.stderr)
        return 2

    hf_cache = Path(os.environ.get("HF_HOME", str(Path.home() / ".cache" / "huggingface")))
    print(f"Hugging Face cache: {hf_cache} (partial downloads resume from here)")

    for spec in specs:
        dest_dir = models_root / spec.comfy_folder
        dest_dir.mkdir(parents=True, exist_ok=True)
        dest_file = dest_dir / spec.filename

        if _is_complete(spec, dest_file):
            print(f"Skipping complete file {dest_file} ({dest_file.stat().st_size} bytes)")
            continue
        if dest_file.exists():
            print(f"Existing {dest_file} is incomplete; downloading again.")

        print(f"Downloading {spec.hf_path} ...")
        try:
            downloaded = _download(spec, repo, token, dest_file)
        except Exception as exc:  # network, auth or gated-repo errors
            print(f"ERROR: download failed for {spec.hf_path}: {exc.__class__.__name__}", file=sys.stderr)
            return 3

        # hub >= 0.23 already copies into local_dir; older versions symlink into the cache.
        resolved = downloaded.resolve()
        if resolved != dest_file.resolve():
            tmp_target = dest_file.with_suffix(dest_file.suffix + ".partial")
            shutil.copyfile(resolved, tmp_target)
            tmp_target.replace(dest_file)
        elif dest_file.is_symlink() or not dest_file.is_file():
            tmp_target = dest_file.with_suffix(dest_file.suffix + ".partial")
            shutil.copyfile(resolved, tmp_target)
            tmp_target.replace(dest_file)

        try:
            verify_model_file(spec, dest_file, verify_header=True, verify_checksum=True)
        except Exception as exc:
            print(f"ERROR: {dest_file} failed verification: {exc}", file=sys.stderr)
            return 4
        if dest_file.suffix == ".safetensors":
            validate_safetensors_header(dest_file)
        print(f"Saved and verified {dest_file} ({dest_file.stat().st_size} bytes)")

    verified = verify_required_models(
        volume_mount_path=volume_path,
        manifest_path=manifest_path,
        verify_header=True,
    )
    print(f"Verified {len(verified)} required LTX-2.5 model files.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
