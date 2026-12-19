"""Media intake: uploads and guarded remote downloads.

Two hard rules live here because they are the renderer's security boundary:

1. **Uploads** are size-capped, content-sniffed and stored under the uploading
   owner's directory, so a job may only use assets it owns.
2. **Remote downloads** are https-only, redirect-checked, size-capped and may
   not resolve to a loopback, private, link-local or otherwise internal
   address. That blocks the obvious server-side request forgery attempts
   (``http://169.254.169.254/...``, ``http://127.0.0.1:...``, ``file://``).
"""

from __future__ import annotations

import ipaddress
import json
import mimetypes
import re
import secrets
import socket
import time
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

import httpx

from .config import Settings

_SAFE_OWNER = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
_ASSET_ID = re.compile(r"^[a-f0-9]{32}$")

#: Extension -> accepted magic bytes. Sniffing the header is what stops a
#: renamed executable or HTML page from being treated as media.
_MAGIC: dict[str, tuple[tuple[int, bytes], ...]] = {
    ".wav": ((0, b"RIFF"),),
    ".mp3": ((0, b"ID3"), (0, b"\xff\xfb"), (0, b"\xff\xf3"), (0, b"\xff\xf2")),
    ".m4a": ((4, b"ftyp"),),
    ".mp4": ((4, b"ftyp"),),
    ".aac": ((0, b"\xff\xf1"), (0, b"\xff\xf9")),
    ".png": ((0, b"\x89PNG\r\n\x1a\n"),),
    ".jpg": ((0, b"\xff\xd8\xff"),),
    ".jpeg": ((0, b"\xff\xd8\xff"),),
    ".webp": ((0, b"RIFF"),),
}

_ALLOWED_EXTENSIONS = set(_MAGIC)


class AssetError(ValueError):
    """An asset could not be accepted, found, or fetched."""


def _safe_owner(owner: str) -> str:
    if not _SAFE_OWNER.match(owner or ""):
        raise AssetError("invalid owner identifier")
    return owner


def is_public_address(host: str, port: int) -> bool:
    """True only when *every* address [host] resolves to is public.

    Checking every answer (not just the first) closes the DNS-rebinding gap
    where a name resolves to one public and one internal address.
    """
    if port not in (443, 8443):
        return False

    try:
        infos = socket.getaddrinfo(host, port, proto=socket.IPPROTO_TCP)
    except socket.gaierror:
        return False

    if not infos:
        return False

    for info in infos:
        raw = info[4][0]
        try:
            address = ipaddress.ip_address(raw.split("%", 1)[0])
        except ValueError:
            return False
        if (
            address.is_private
            or address.is_loopback
            or address.is_link_local
            or address.is_multicast
            or address.is_reserved
            or address.is_unspecified
            or not address.is_global
        ):
            return False

    return True


@dataclass
class AssetStore:
    """Uploaded media, one directory per owner."""

    settings: Settings

    # -- uploads ------------------------------------------------------------

    def save_upload(
        self,
        owner: str,
        filename: str,
        content_type: str,
        data: bytes,
    ) -> tuple[str, str, int]:
        """Stores an upload and returns ``(asset_id, extension, size)``."""
        owner = _safe_owner(owner)
        limit = self.settings.max_upload_mb * 1024 * 1024
        if not data:
            raise AssetError("the uploaded file is empty")
        if len(data) > limit:
            raise AssetError(
                f"the uploaded file is larger than {self.settings.max_upload_mb} MB"
            )

        extension = self._extension(filename, content_type, data)
        asset_id = secrets.token_hex(16)

        directory = self.settings.assets_dir / owner
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / f"{asset_id}{extension}"
        path.write_bytes(data)

        (directory / f"{asset_id}.json").write_text(
            json.dumps(
                {
                    "assetId": asset_id,
                    "owner": owner,
                    "originalName": Path(filename or "asset").name[:200],
                    "contentType": content_type or "",
                    "extension": extension,
                    "bytes": len(data),
                    "createdAt": time.time(),
                }
            ),
            encoding="utf-8",
        )

        return asset_id, extension, len(data)

    def _extension(self, filename: str, content_type: str, data: bytes) -> str:
        candidates: list[str] = []

        suffix = Path(filename or "").suffix.lower()
        if suffix:
            candidates.append(suffix)

        guessed = mimetypes.guess_extension(content_type.split(";")[0].strip())
        if guessed:
            candidates.append(guessed.lower())

        for candidate in candidates:
            if candidate == ".jpeg":
                candidate = ".jpg"
            if candidate in _ALLOWED_EXTENSIONS and self._sniffs(candidate, data):
                return candidate

        # The declared name and type were unhelpful; trust only the bytes.
        for extension in _ALLOWED_EXTENSIONS:
            if self._sniffs(extension, data):
                return extension

        raise AssetError(
            "unsupported file type: upload WAV, MP3, M4A, PNG, JPEG or WebP"
        )

    @staticmethod
    def _sniffs(extension: str, data: bytes) -> bool:
        checks = _MAGIC.get(extension, ())
        if not checks:
            return False
        for offset, magic in checks:
            if data[offset : offset + len(magic)] != magic:
                return False
        return True

    # -- lookup -------------------------------------------------------------

    def find(self, owner: str, asset_id: str) -> Path:
        owner = _safe_owner(owner)
        if not _ASSET_ID.match(asset_id or ""):
            raise AssetError("invalid asset id")

        directory = self.settings.assets_dir / owner
        if directory.is_dir():
            for path in directory.glob(f"{asset_id}.*"):
                if path.suffix != ".json":
                    return path

        raise AssetError("asset not found for this owner")

    def metadata(self, owner: str, asset_id: str) -> dict:
        path = self.find(owner, asset_id).with_suffix(".json")
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    def delete_owner_assets_older_than(self, seconds: float) -> int:
        cutoff = time.time() - seconds
        removed = 0
        for owner_directory in self.settings.assets_dir.iterdir():
            if not owner_directory.is_dir():
                continue
            for path in owner_directory.iterdir():
                try:
                    if path.stat().st_mtime < cutoff:
                        path.unlink()
                        removed += 1
                except OSError:
                    continue
        return removed


class Downloader:
    """Fetches remote assets with an SSRF-safe policy."""

    def __init__(self, settings: Settings):
        self.settings = settings
        self.limit = settings.max_download_mb * 1024 * 1024
        self.allowed_hosts = settings.allowed_asset_hosts

    def fetch(self, url: str, destination: Path) -> Path:
        current = self._check_url(url)

        timeout = httpx.Timeout(connect=10.0, read=60.0, write=30.0, pool=10.0)
        headers = {
            "User-Agent": "YokedIn-Renderer/1.0",
            "Accept": "image/*,audio/*,video/mp4,application/octet-stream",
        }

        with httpx.Client(timeout=timeout, follow_redirects=False) as client:
            for _hop in range(4):
                with client.stream("GET", current, headers=headers) as response:
                    if response.status_code in (301, 302, 303, 307, 308):
                        location = response.headers.get("location", "")
                        if not location:
                            raise AssetError("the asset server redirected nowhere")
                        current = self._check_url(str(response.url.join(location)))
                        continue

                    if response.status_code != 200:
                        raise AssetError(
                            f"the asset server answered {response.status_code}"
                        )

                    declared = response.headers.get("content-length")
                    if declared and declared.isdigit() and int(declared) > self.limit:
                        raise AssetError(
                            "the remote file is larger than "
                            f"{self.settings.max_download_mb} MB"
                        )

                    destination.parent.mkdir(parents=True, exist_ok=True)
                    written = 0
                    with destination.open("wb") as handle:
                        for chunk in response.iter_bytes(64 * 1024):
                            written += len(chunk)
                            if written > self.limit:
                                handle.close()
                                destination.unlink(missing_ok=True)
                                raise AssetError(
                                    "the remote file is larger than "
                                    f"{self.settings.max_download_mb} MB"
                                )
                            handle.write(chunk)

                    if written == 0:
                        destination.unlink(missing_ok=True)
                        raise AssetError("the remote file was empty")

                    return destination

        raise AssetError("too many redirects while fetching the asset")

    def _check_url(self, url: str) -> str:
        parsed = urlparse(url)
        if parsed.scheme != "https":
            raise AssetError("only https asset URLs are allowed")
        if not parsed.hostname:
            raise AssetError("the asset URL has no host")

        host = parsed.hostname
        port = parsed.port or 443

        if self.allowed_hosts and host not in self.allowed_hosts:
            raise AssetError(f"{host} is not in RENDER_ALLOWED_ASSET_HOSTS")

        if not is_public_address(host, port):
            raise AssetError(
                "the asset URL points at a private or unreachable address"
            )

        return url
