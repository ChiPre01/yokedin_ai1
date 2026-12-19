"""Upload intake and the SSRF guard."""

from __future__ import annotations

import struct

import pytest

from app.assets import AssetError, AssetStore, Downloader, is_public_address
from app.config import settings


def _wav_bytes() -> bytes:
    # RiFF header with one silent sample.
    return b"RIFF" + struct.pack("<I", 36) + b"WAVEfmt " + b"\x00" * 32


def test_upload_is_sniffed_and_stored(assets: AssetStore):
    asset_id, extension, size = assets.save_upload(
        "owner-one", "voice.wav", "audio/wav", _wav_bytes()
    )
    assert extension == ".wav"
    assert size == len(_wav_bytes())

    path = assets.find("owner-one", asset_id)
    assert path.is_file()
    assert path.read_bytes() == _wav_bytes()


def test_upload_with_a_wrong_extension_is_still_sniffed():
    store = AssetStore(settings)
    asset_id, extension, _size = store.save_upload(
        "owner-one", "picture.txt", "text/plain", _png_bytes()
    )
    assert extension == ".png"
    assert store.find("owner-one", asset_id).suffix == ".png"


def test_non_media_upload_is_refused(assets: AssetStore):
    with pytest.raises(AssetError):
        assets.save_upload("owner-one", "evil.html", "text/html", b"<html></html>")


def test_assets_are_owner_scoped(assets: AssetStore):
    asset_id, _extension, _size = assets.save_upload(
        "owner-one", "voice.wav", "audio/wav", _wav_bytes()
    )
    with pytest.raises(AssetError):
        assets.find("owner-two", asset_id)


def test_owner_ids_are_validated(assets: AssetStore):
    with pytest.raises(AssetError):
        assets.save_upload("../escape", "voice.wav", "audio/wav", _wav_bytes())


@pytest.mark.parametrize(
    "host",
    ["127.0.0.1", "10.1.2.3", "192.168.1.10", "169.254.169.254", "::1", "0.0.0.0"],
)
def test_private_addresses_are_refused(host: str):
    assert is_public_address(host, 443) is False


def test_non_https_ports_are_refused():
    # Even a public host is refused on an unexpected port.
    assert is_public_address("8.8.8.8", 80) is False


def test_downloader_rejects_unsafe_urls(assets: AssetStore):
    downloader = Downloader(settings)

    for url in (
        "http://example.com/a.png",
        "ftp://example.com/a.png",
        "file:///etc/passwd",
        "https://127.0.0.1/a.png",
        "https://169.254.169.254/latest/meta-data",
        "https://localhost/a.png",
    ):
        with pytest.raises(AssetError):
            downloader._check_url(url)


def _png_bytes() -> bytes:
    from io import BytesIO

    from PIL import Image

    buffer = BytesIO()
    Image.new("RGB", (4, 4), (200, 100, 50)).save(buffer, format="PNG")
    return buffer.getvalue()
