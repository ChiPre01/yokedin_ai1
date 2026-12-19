"""Tests for the cloud container adapter, using mocked Worker gateways."""

from __future__ import annotations

import dataclasses
import json
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import httpx
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app import cloud
from app.assets import AssetError
from app.config import settings as base_settings
from app.renderer import MovieRenderer, RenderCancelled, RenderFailed, RenderResult

MP4 = bytearray(2048)
MP4[0:4] = b"\x00\x00\x00\x18"
MP4[4:8] = b"ftyp"
MP4[8:12] = b"isom"


def _settings(tmp_path: Path):
    return dataclasses.replace(
        base_settings,
        cloud_mode=True,
        cloud_slot_name="slot-x",
        cloud_slot_token="slot-secret-token",
        d1_gateway_url="http://render-d1.internal",
        r2_gateway_url="http://render-r2.internal",
        data_dir=tmp_path,
    )


class FakeGateway:
    instances: list["FakeGateway"] = []
    job: dict = {}
    cancel: bool = False
    fail_complete: bool = False

    def __init__(self, base_url: str, token: str, transport=None):
        self.base_url = base_url
        self.token = token
        self.calls: list[tuple[str, str, dict | None]] = []
        FakeGateway.instances.append(self)

    def json_request(self, method, path, *, payload=None, timeout=60.0, retries=2):
        self.calls.append((method, path, payload))
        if method == "GET" and "/v1/jobs/" in path:
            return 200, dict(self.job)
        if path.endswith("/progress"):
            return 200, {"ok": True, "cancelRequested": self.cancel}
        if path.endswith("/upload/start"):
            if self.fail_complete:
                return 409, {"ok": False, "cancelRequested": False, "detail": "no upload"}
            return 200, {
                "ok": True,
                "uploadId": "upload-1",
                "partSizeBytes": 5 * 1024 * 1024,
                "key": "render-outputs/user-a/job.mp4",
            }
        if path.endswith("/upload/complete"):
            return 200, {"ok": True, "sizeBytes": payload["sizeBytes"], "key": "k"}
        if path.endswith("/upload/abort"):
            return 200, {"ok": True}
        if path.endswith("/complete") or path.endswith("/fail") or path.endswith("/cancelled"):
            return 200, {"ok": True}
        return 200, {}

    def upload_part(self, path, data, *, timeout=120.0, retries=3):
        self.calls.append(("PUT", path, {"bytes": len(data)}))
        part_number = int(path.split("partNumber=")[-1])
        return 200, {"partNumber": part_number, "etag": f"etag-{part_number}"}


class FakeManifest:
    output = SimpleNamespace(width=640, height=360, fps=24)

    def total_duration_ms(self) -> int:
        return 3000


class FakeRenderer:
    calls: list[str] = []

    def __init__(self, settings_obj, assets):
        self.settings = settings_obj
        self.assets = assets

    def render(self, *, job_id, manifest, owner, work_dir, output_path, cancel, on_progress=None):
        FakeRenderer.calls.append(job_id)
        assert owner == "user-a"
        assert cancel.is_set() is False
        if on_progress:
            on_progress(0.12, "downloading")
            time.sleep(0.8)
            on_progress(0.5, "rendering")
            on_progress(0.97, "finalizing")
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_bytes(bytes(MP4))
        return RenderResult(
            output_path=output_path,
            width=640,
            height=360,
            fps=24,
            duration_ms=3000,
            size_bytes=len(MP4),
            has_audio=False,
            frames=72,
            elapsed_seconds=1.5,
            warnings=[],
        )


class FailingRenderer(FakeRenderer):
    def render(self, **kwargs):
        raise RenderFailed("encoder exploded")


class CancelledRenderer(FakeRenderer):
    def render(self, **kwargs):
        raise RenderCancelled()


@pytest.fixture(autouse=True)
def _reset_fakes():
    FakeGateway.instances = []
    FakeGateway.job = {
        "id": "a" * 32,
        "owner_uid": "user-a",
        "ownerUid": "user-a",
        "slot": "slot-x",
        "status": "rendering",
        "cancelRequested": False,
        "manifest": {"schemaVersion": 1},
    }
    FakeGateway.cancel = False
    FakeGateway.fail_complete = False
    FakeRenderer.calls = []


def _patch_runner(monkeypatch, renderer_cls=FakeRenderer):
    monkeypatch.setattr(cloud, "Gateway", FakeGateway)
    monkeypatch.setattr(
        cloud,
        "load_manifest",
        lambda payload: FakeManifest(),
    )
    monkeypatch.setattr(cloud, "MovieRenderer", renderer_cls)
    monkeypatch.setattr(cloud, "StudioRenderer", renderer_cls)


def test_cloud_runner_completes_a_job_through_gateways(tmp_path, monkeypatch):
    _patch_runner(monkeypatch)
    runner = cloud.CloudJobRunner(_settings(tmp_path))
    job_id = "a" * 32
    runner._run_job(job_id, threading.Event())

    assert FakeRenderer.calls == [job_id]
    d1 = next(g for g in FakeGateway.instances if "render-d1" in g.base_url)
    r2 = next(g for g in FakeGateway.instances if "render-r2" in g.base_url)
    assert ("GET", f"/v1/jobs/{job_id}", None) in d1.calls
    progress_calls = [c for c in d1.calls if c[1].endswith("/progress")]
    assert progress_calls
    assert progress_calls[0][2]["status"] == "downloading"
    assert progress_calls[0][2]["startedAt"] is True
    assert any(c[2]["status"] == "rendering" and c[2]["progress"] == 50.0 for c in progress_calls)

    assert any(c[1].endswith("/upload/start") for c in r2.calls)
    assert any(c[0] == "PUT" and "/upload/part" in c[1] for c in r2.calls)
    assert any(c[1].endswith("/upload/complete") for c in r2.calls)

    complete = [c for c in d1.calls if c[1].endswith("/complete")]
    assert len(complete) == 1
    payload = complete[0][2]
    assert payload["sizeBytes"] == len(MP4)
    assert payload["elapsedSeconds"] == 1.5
    assert payload["width"] == 640 and payload["height"] == 360
    assert payload["frames"] == 72
    assert payload["hasAudio"] is False

    # Temporary work files are cleaned up.
    assert not (tmp_path / "jobs" / f"{job_id}.mp4").exists()
    assert not (tmp_path / "tmp" / f"cloud-{job_id}").exists()


def test_cloud_runner_reports_failure_clearly(tmp_path, monkeypatch):
    _patch_runner(monkeypatch, FailingRenderer)
    runner = cloud.CloudJobRunner(_settings(tmp_path))
    job_id = "b" * 32
    runner._run_job(job_id, threading.Event())

    d1 = next(g for g in FakeGateway.instances if "render-d1" in g.base_url)
    r2 = next(g for g in FakeGateway.instances if "render-r2" in g.base_url)
    fails = [c for c in d1.calls if c[1].endswith("/fail")]
    assert len(fails) == 1
    assert "encoder exploded" in fails[0][2]["error"]
    assert not any(c[1].endswith("/complete") for c in d1.calls)
    assert not any(c[1].endswith("/upload/start") for c in r2.calls)
    assert not (tmp_path / "jobs" / f"{job_id}.mp4").exists()


def test_cloud_runner_reports_cancellation_instead_of_failure(tmp_path, monkeypatch):
    _patch_runner(monkeypatch, CancelledRenderer)
    runner = cloud.CloudJobRunner(_settings(tmp_path))
    job_id = "c" * 32
    runner._run_job(job_id, threading.Event())

    d1 = next(g for g in FakeGateway.instances if "render-d1" in g.base_url)
    assert any(c[1].endswith("/cancelled") for c in d1.calls)
    assert not any(c[1].endswith("/fail") for c in d1.calls)
    assert not any(c[1].endswith("/complete") for c in d1.calls)


def test_cloud_runner_stops_without_reporting_when_cancel_requested_before_start(tmp_path, monkeypatch):
    _patch_runner(monkeypatch)
    FakeGateway.job["cancelRequested"] = True
    runner = cloud.CloudJobRunner(_settings(tmp_path))
    job_id = "d" * 32
    runner._run_job(job_id, threading.Event())
    d1 = next(g for g in FakeGateway.instances if "render-d1" in g.base_url)
    assert [c[0] for c in d1.calls] == ["GET"]
    assert FakeRenderer.calls == []


def test_cloud_runner_returns_when_job_moved_to_another_slot(tmp_path, monkeypatch):
    _patch_runner(monkeypatch)
    FakeGateway.job["slot"] = "slot-other"
    runner = cloud.CloudJobRunner(_settings(tmp_path))
    runner._run_job("e" * 32, threading.Event())
    d1 = next(g for g in FakeGateway.instances if "render-d1" in g.base_url)
    assert [c[0] for c in d1.calls] == ["GET"]
    assert FakeRenderer.calls == []


def test_cloud_asset_store_enforces_owner_and_rejects_remote_urls(tmp_path, monkeypatch):
    settings_obj = _settings(tmp_path)
    fake = FakeGateway("http://render-r2.internal", "tok")

    def download_asset(path, destination, *, limit, timeout=120.0, retries=2):
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(b"RIFF" + b"\x00" * 100)
        return ".wav", 104

    fake.download_asset = download_asset
    store = cloud.CloudAssetStore(fake, "a" * 32, "user-a", tmp_path / "assets", settings_obj)
    with pytest.raises(AssetError):
        store.find("user-b", "f" * 32)
    path = store.find("user-a", "f" * 32)
    assert path.suffix == ".wav"
    assert path.stat().st_size == 104
    # Cached asset is reused without another gateway call.
    assert store.find("user-a", "f" * 32) == path

    renderer = MovieRenderer(settings_obj, store)
    with pytest.raises(AssetError, match="remote asset URLs are not fetched in cloud mode"):
        renderer._resolve(
            owner="user-a",
            url="https://example.com/scene.png",
            asset_id="",
            destination=tmp_path / "scene.png",
            cancel=threading.Event(),
        )


def test_gateway_retries_failed_multipart_part_and_json_requests():
    attempts = {"part": 0, "json": 0}

    def handler(request: httpx.Request) -> httpx.Response:
        if request.method == "PUT":
            attempts["part"] += 1
            if attempts["part"] == 1:
                return httpx.Response(503, json={"detail": "try again"})
            return httpx.Response(200, json={"partNumber": 1, "etag": "etag-1"})
        attempts["json"] += 1
        if attempts["json"] == 1:
            return httpx.Response(500, text="boom")
        return httpx.Response(200, json={"ok": True})

    transport = httpx.MockTransport(handler)
    gateway = cloud.Gateway("http://render-r2.internal", "slot-token", transport=transport)
    status, body = gateway.upload_part("/v1/jobs/x/upload/part?partNumber=1", b"data")
    assert status == 200 and body["etag"] == "etag-1"
    assert attempts["part"] == 2

    status, body = gateway.json_request("POST", "/v1/jobs/x/complete", payload={})
    assert status == 200 and body["ok"] is True
    assert attempts["json"] == 2


def test_upload_output_retries_are_inside_gateway_and_multipart_splits_large_file(tmp_path):
    big = tmp_path / "big.mp4"
    data = bytes(MP4) + b"\x00" * (11 * 1024 * 1024 - len(MP4))
    big.write_bytes(data)
    fake = FakeGateway("http://render-r2.internal", "tok")
    completed = cloud.upload_output(fake, "a" * 32, big, threading.Event(), lambda: None)
    assert completed["sizeBytes"] == len(data)
    part_calls = [c for c in fake.calls if c[0] == "PUT"]
    assert len(part_calls) == 3  # 5 MiB + 5 MiB + remainder
    assert part_calls[0][2]["bytes"] == 5 * 1024 * 1024
    assert part_calls[-1][2]["bytes"] < 5 * 1024 * 1024
    assert any(c[1].endswith("/upload/complete") for c in fake.calls)


def test_upload_output_aborts_on_failed_part(tmp_path):
    big = tmp_path / "video.mp4"
    big.write_bytes(bytes(MP4) + b"\x00" * (6 * 1024 * 1024 - len(MP4)))
    fake = FakeGateway("http://render-r2.internal", "tok")
    fake.upload_part = lambda path, data, **kw: (500, {"detail": "R2 unavailable"})
    with pytest.raises(RenderFailed, match="upload part 1 failed"):
        cloud.upload_output(fake, "a" * 32, big, threading.Event(), lambda: None)
    assert any(c[1].endswith("/upload/abort") for c in fake.calls)


def test_upload_output_stops_when_cancelled(tmp_path):
    big = tmp_path / "video.mp4"
    big.write_bytes(bytes(MP4) + b"\x00" * (6 * 1024 * 1024 - len(MP4)))
    fake = FakeGateway("http://render-r2.internal", "tok")
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(RenderCancelled):
        cloud.upload_output(fake, "a" * 32, big, cancel, lambda: None)
    assert any(c[1].endswith("/upload/abort") for c in fake.calls)


def test_upload_output_requires_upload_start(tmp_path):
    video = tmp_path / "video.mp4"
    video.write_bytes(bytes(MP4))
    fake = FakeGateway("http://render-r2.internal", "tok")
    fake.fail_complete = True
    with pytest.raises(RenderFailed, match="no upload"):
        cloud.upload_output(fake, "a" * 32, video, threading.Event(), lambda: None)


def test_internal_job_routes_require_slot_token(monkeypatch):
    test_settings = _settings(Path("/tmp/render-cloud-test"))
    monkeypatch.setattr(cloud, "settings", test_settings)
    started = []

    class FakeRunner:
        def start(self, job_id):
            started.append(job_id)
            return False

        def cancel(self, job_id):
            return False

    monkeypatch.setattr(cloud, "runner", FakeRunner())
    app = FastAPI()
    app.include_router(cloud.router)
    client = TestClient(app)

    job_id = "a" * 32
    assert client.post("/internal/jobs", json={"jobId": job_id}).status_code == 403
    assert client.post(
        "/internal/jobs",
        json={"jobId": "not-valid"},
        headers={"x-render-slot-token": "slot-secret-token"},
    ).status_code == 400
    response = client.post(
        "/internal/jobs",
        json={"jobId": job_id},
        headers={"x-render-slot-token": "slot-secret-token"},
    )
    assert response.status_code == 202
    assert response.json() == {"accepted": True, "alreadyRunning": False}
    assert started == [job_id]
    cancel = client.post(
        f"/internal/jobs/{job_id}/cancel",
        headers={"x-render-slot-token": "slot-secret-token"},
    )
    assert cancel.status_code == 200
    assert cancel.json() == {"cancelRequested": False}


def test_internal_routes_disabled_outside_cloud_mode(monkeypatch):
    monkeypatch.setattr(cloud, "settings", base_settings)
    app = FastAPI()
    app.include_router(cloud.router)
    client = TestClient(app)
    response = client.post("/internal/jobs", json={"jobId": "a" * 32})
    assert response.status_code == 404
