"""Persistent storage and LTX-2.5 model weight verification."""

from __future__ import annotations

import hashlib
import json
import struct
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable


class ModelStorageError(RuntimeError):
    """Raised when persistent storage or required LTX-2.5 weights are missing/invalid."""

    def __init__(self, code: str, message: str, details: dict | None = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details or {}


@dataclass(frozen=True)
class ModelSpec:
    """Single model weight definition from config/models_manifest.json."""

    model_id: str
    role: str
    comfy_folder: str
    filename: str
    hf_path: str
    expected_size_bytes: int
    min_size_bytes: int
    sha256: str | None = None


def load_models_manifest(manifest_path: Path) -> tuple[str, list[ModelSpec]]:
    """Parse models_manifest.json and return (huggingface_repo, required_models)."""
    with manifest_path.open("r", encoding="utf-8") as handle:
        data = json.load(handle)

    repo = str(data.get("huggingface_repo", "Lightricks/LTX-2.5"))
    specs: list[ModelSpec] = []
    for entry in data.get("required_models", []):
        specs.append(
            ModelSpec(
                model_id=entry["id"],
                role=entry["role"],
                comfy_folder=entry["comfy_folder"],
                filename=entry["filename"],
                hf_path=entry["hf_path"],
                expected_size_bytes=int(entry["expected_size_bytes"]),
                min_size_bytes=int(entry["min_size_bytes"]),
                sha256=(str(entry["sha256"]).strip().lower() or None) if entry.get("sha256") else None,
            )
        )
    if not specs:
        raise ModelStorageError(
            "INVALID_MANIFEST",
            f"No required models listed in {manifest_path}.",
        )
    return repo, specs


def candidate_model_roots(volume_mount_path: Path, extra_roots: Iterable[Path] = ()) -> list[Path]:
    """Return ordered candidate `models` directories on persistent/local storage."""
    candidates = [
        volume_mount_path / "models",
        volume_mount_path / "ComfyUI" / "models",
        Path("/comfyui/models"),
    ]
    candidates.extend(extra_roots)

    deduped: list[Path] = []
    seen: set[str] = set()
    for path in candidates:
        key = str(path)
        if key not in seen:
            seen.add(key)
            deduped.append(path)
    return deduped


def validate_safetensors_header(file_path: Path) -> None:
    """Validate that a `.safetensors` file starts with a plausible JSON header."""
    size = file_path.stat().st_size
    if size < 16:
        raise ModelStorageError(
            "CORRUPT_MODEL_FILE",
            f"Model file is too small to be a valid safetensors archive: {file_path.name}",
            {"filename": file_path.name, "size_bytes": size},
        )
    with file_path.open("rb") as handle:
        header_len_bytes = handle.read(8)
        header_len = struct.unpack("<Q", header_len_bytes)[0]
        if header_len == 0 or header_len > min(64 * 1024 * 1024, size - 8):
            raise ModelStorageError(
                "CORRUPT_MODEL_FILE",
                f"Invalid safetensors header length ({header_len}) in {file_path.name}.",
                {"filename": file_path.name, "header_len": header_len},
            )
        header_raw = handle.read(header_len)
    try:
        header_obj = json.loads(header_raw.decode("utf-8"))
    except Exception as exc:
        raise ModelStorageError(
            "CORRUPT_MODEL_FILE",
            f"Unparseable safetensors JSON header in {file_path.name}: {exc}",
            {"filename": file_path.name},
        ) from exc

    if not isinstance(header_obj, dict) or not header_obj:
        raise ModelStorageError(
            "CORRUPT_MODEL_FILE",
            f"Empty or malformed safetensors metadata in {file_path.name}.",
            {"filename": file_path.name},
        )


def file_sha256(file_path: Path, chunk_size: int = 1024 * 1024) -> str:
    """Return the lowercase hex SHA-256 digest of a file."""
    digest = hashlib.sha256()
    with file_path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(chunk_size), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_model_file(
    spec: ModelSpec,
    file_path: Path,
    *,
    verify_header: bool = True,
    verify_checksum: bool = True,
) -> None:
    """Raise ModelStorageError if a model file is the wrong size, header or checksum."""
    actual_size = file_path.stat().st_size
    if actual_size < spec.min_size_bytes:
        raise ModelStorageError(
            "CORRUPT_MODEL_FILE",
            f"Model file {file_path.name} is incomplete "
            f"({actual_size} bytes, expected about {spec.expected_size_bytes}).",
            {
                "filename": file_path.name,
                "actual_size_bytes": actual_size,
                "expected_size_bytes": spec.expected_size_bytes,
            },
        )
    if spec.expected_size_bytes and actual_size != spec.expected_size_bytes:
        raise ModelStorageError(
            "CORRUPT_MODEL_FILE",
            f"Model file {file_path.name} is {actual_size} bytes, but the manifest expects "
            f"{spec.expected_size_bytes} bytes. Download it again.",
            {
                "filename": file_path.name,
                "actual_size_bytes": actual_size,
                "expected_size_bytes": spec.expected_size_bytes,
            },
        )
    if verify_header and file_path.suffix == ".safetensors":
        validate_safetensors_header(file_path)
    if verify_checksum and spec.sha256:
        actual = file_sha256(file_path)
        if actual != spec.sha256:
            raise ModelStorageError(
                "CORRUPT_MODEL_FILE",
                f"SHA-256 mismatch for {file_path.name}. Download it again.",
                {"filename": file_path.name, "expected_sha256": spec.sha256, "actual_sha256": actual},
            )


def verify_required_models(
    *,
    volume_mount_path: Path,
    manifest_path: Path,
    extra_roots: Iterable[Path] = (),
    verify_header: bool = True,
    require_volume_mount: bool = True,
) -> dict[str, str]:
    """Verify persistent volume presence and integrity of every required model weight.

    Returns a mapping of `{model_id: resolved_path_str}` on success, or raises
    `ModelStorageError` with actionable diagnostics on any missing or truncated file.
    """
    if require_volume_mount and not volume_mount_path.exists():
        raise ModelStorageError(
            "VOLUME_NOT_MOUNTED",
            f"Persistent storage volume is not mounted at {volume_mount_path}. "
            "Attach a Runpod Network Volume containing the LTX-2.5 weights.",
            {"volume_mount_path": str(volume_mount_path)},
        )

    repo, specs = load_models_manifest(manifest_path)
    roots = candidate_model_roots(volume_mount_path, extra_roots=extra_roots)
    existing_roots = [root for root in roots if root.is_dir()]
    if not existing_roots:
        raise ModelStorageError(
            "MODELS_DIR_MISSING",
            "No ComfyUI models directory found on persistent storage.",
            {
                "volume_mount_path": str(volume_mount_path),
                "searched_roots": [str(r) for r in roots],
                "huggingface_repo": repo,
            },
        )

    resolved: dict[str, str] = {}
    missing: list[dict] = []
    incomplete: list[dict] = []

    for spec in specs:
        found_path: Path | None = None
        for root in existing_roots:
            candidate = root / spec.comfy_folder / spec.filename
            if candidate.is_file():
                found_path = candidate
                break

        if found_path is None:
            missing.append(
                {
                    "id": spec.model_id,
                    "expected_relative_path": f"models/{spec.comfy_folder}/{spec.filename}",
                    "hf_path": spec.hf_path,
                }
            )
            continue

        actual_size = found_path.stat().st_size
        if actual_size < spec.min_size_bytes or (
            spec.expected_size_bytes and actual_size != spec.expected_size_bytes
        ):
            incomplete.append(
                {
                    "id": spec.model_id,
                    "path": str(found_path),
                    "actual_size_bytes": actual_size,
                    "min_size_bytes": spec.min_size_bytes,
                    "expected_size_bytes": spec.expected_size_bytes,
                }
            )
            continue

        verify_model_file(spec, found_path, verify_header=verify_header)

        resolved[spec.model_id] = str(found_path)

    if missing or incomplete:
        raise ModelStorageError(
            "MODELS_MISSING_OR_INCOMPLETE",
            f"Required LTX-2.5 models missing ({len(missing)}) or incomplete ({len(incomplete)}).",
            {
                "huggingface_repo": repo,
                "missing": missing,
                "incomplete": incomplete,
                "searched_roots": [str(r) for r in existing_roots],
            },
        )

    return resolved
