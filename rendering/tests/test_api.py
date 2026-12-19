"""HTTP API behaviour: submission, polling, download, ownership, cancel."""

from __future__ import annotations

import dataclasses
import time
from io import BytesIO

import pytest
from PIL import Image

from app.config import settings as app_settings

OWNER = "api-owner"
OTHER = "api-other"
pytestmark = pytest.mark.slow


def _png(colour=(120, 60, 200)) -> bytes:
    buffer = BytesIO()
    Image.new("RGB", (96, 96), colour).save(buffer, format="PNG")
    return buffer.getvalue()


def _headers(owner: str = OWNER) -> dict:
    return {"X-Render-Owner": owner}


def _upload(client, colour=(120, 60, 200)) -> str:
    response = client.post(
        "/v1/assets",
        headers=_headers(),
        files={"file": ("scene.png", _png(colour), "image/png")},
    )
    assert response.status_code == 201, response.text
    return response.json()["assetId"]


def _manifest(image_ids: list[str], *, scenes: int | None = None, duration: int = 2500) -> dict:
    count = scenes or len(image_ids)
    return {
        "schemaVersion": 1,
        "movieId": "api-test",
        "title": "API Test",
        "output": {"width": 240, "height": 240, "fps": 12},
        "scenes": [
            {
                "index": index,
                "durationMs": duration,
                "imageAssetId": image_ids[index % len(image_ids)],
                "transition": "fade" if index % 2 == 0 else "cut",
                "camera": "zoom_in" if index % 2 == 0 else "pan_left",
                "characters": [],
                "dialogue": [],
            }
            for index in range(count)
        ],
        "subtitles": {"enabled": True},
    }


def _wait(client, job_id: str, *, timeout: float = 180.0, owner: str = OWNER) -> dict:
    deadline = time.time() + timeout
    last = {}
    while time.time() < deadline:
        response = client.get(f"/v1/renders/{job_id}", headers=_headers(owner))
        assert response.status_code == 200, response.text
        last = response.json()
        if last["status"] in ("completed", "failed", "cancelled"):
            return last
        time.sleep(0.25)
    raise AssertionError(f"job did not finish: {last}")


def test_health_reports_capacity(client):
    response = client.get("/health")
    assert response.status_code == 200
    body = response.json()
    assert body["status"] == "ok"
    assert body["version"]
    assert body["concurrency"] >= 1


def test_invalid_manifest_is_rejected_with_a_reason(client):
    response = client.post(
        "/v1/renders", headers=_headers(), json={"schemaVersion": 1}
    )
    assert response.status_code == 422
    assert "invalid manifest" in response.json()["detail"]


def test_owner_header_is_validated(client):
    response = client.post(
        "/v1/renders", headers={"X-Render-Owner": "../etc"}, json={}
    )
    assert response.status_code == 400


def test_upload_and_render_round_trip(client):
    image_id = _upload(client)
    response = client.post(
        "/v1/renders", headers=_headers(), json=_manifest([image_id], scenes=2)
    )
    assert response.status_code == 202, response.text
    job = response.json()
    assert job["status"] in ("queued", "downloading", "rendering")
    assert job["fileUrl"] is None

    finished = _wait(client, job["id"])
    assert finished["status"] == "completed", finished
    assert finished["progress"] == 100
    assert finished["width"] == 240
    assert finished["fps"] == 12
    assert finished["durationMs"] == 5000
    assert finished["sizeBytes"] > 1000
    assert finished["fileUrl"] == f"/v1/renders/{job['id']}/file"

    download = client.get(finished["fileUrl"], headers=_headers())
    assert download.status_code == 200
    assert download.headers["content-type"].startswith("video/mp4")
    assert download.content[4:8] == b"ftyp"
    assert "no-store" in download.headers.get("cache-control", "")


def test_jobs_and_files_are_owner_scoped(client):
    image_id = _upload(client)
    job = client.post(
        "/v1/renders", headers=_headers(), json=_manifest([image_id], scenes=1)
    ).json()

    assert (
        client.get(f"/v1/renders/{job['id']}", headers=_headers(OTHER)).status_code
        == 404
    )
    assert (
        client.get(f"/v1/renders/{job['id']}/file", headers=_headers(OTHER)).status_code
        == 404
    )
    assert (
        client.delete(f"/v1/renders/{job['id']}", headers=_headers(OTHER)).status_code
        == 404
    )

    assert client.get(f"/v1/assets/{image_id}", headers=_headers(OTHER)).status_code == 404

    finished = _wait(client, job["id"])
    assert finished["status"] == "completed"


def test_another_owners_asset_cannot_be_rendered(client):
    image_id = _upload(client)
    response = client.post(
        "/v1/renders",
        headers=_headers(OTHER),
        json=_manifest([image_id], scenes=1),
    )
    assert response.status_code == 422
    assert "does not own" in response.json()["detail"]


def test_file_is_unavailable_before_completion(client):
    image_id = _upload(client)
    job = client.post(
        "/v1/renders",
        headers=_headers(),
        json=_manifest([image_id], scenes=1, duration=6000),
    ).json()

    response = client.get(f"/v1/renders/{job['id']}/file", headers=_headers())
    assert response.status_code == 409
    _wait(client, job["id"])


def test_cancellation(client):
    image_id = _upload(client)
    job = client.post(
        "/v1/renders",
        headers=_headers(),
        json=_manifest([image_id], scenes=1, duration=60000),
    ).json()

    deadline = time.time() + 30
    while time.time() < deadline:
        state = client.get(f"/v1/renders/{job['id']}", headers=_headers()).json()
        if state["status"] in ("rendering", "downloading", "finalizing"):
            break
        time.sleep(0.1)

    cancel = client.delete(f"/v1/renders/{job['id']}", headers=_headers())
    assert cancel.status_code == 200

    finished = _wait(client, job["id"], timeout=60)
    assert finished["status"] == "cancelled"
    assert (
        client.get(f"/v1/renders/{job['id']}/file", headers=_headers()).status_code
        == 409
    )


def test_several_jobs_queue_and_complete(client):
    image_id = _upload(client)
    ids = []
    for _ in range(3):
        response = client.post(
            "/v1/renders", headers=_headers(), json=_manifest([image_id], scenes=1)
        )
        assert response.status_code == 202
        ids.append(response.json()["id"])

    for job_id in ids:
        assert _wait(client, job_id, timeout=240)["status"] == "completed"


def test_cleanup_removes_expired_jobs(client, monkeypatch):
    from app.main import manager, store

    image_id = _upload(client)
    job = client.post(
        "/v1/renders", headers=_headers(), json=_manifest([image_id], scenes=1)
    ).json()
    finished = _wait(client, job["id"])
    assert finished["status"] == "completed"

    expired = dataclasses.replace(app_settings, job_retention_hours=0.0)
    monkeypatch.setattr(manager, "settings", expired)
    manager.cleanup()

    assert store.get(job["id"]) is None
