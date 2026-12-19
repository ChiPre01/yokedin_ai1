"""Shared fixtures.

The environment is configured *before* `app.config` is imported, so every test
runs against a throwaway data directory instead of the container's /data.
"""

from __future__ import annotations

import os
import shutil
import tempfile
from pathlib import Path

import pytest

DATA_DIR = Path(tempfile.mkdtemp(prefix="render-tests-"))
os.environ.setdefault("RENDER_DATA_DIR", str(DATA_DIR))
os.environ.setdefault("RENDER_AUTH_MODE", "none")
os.environ.setdefault("RENDER_MAX_CONCURRENCY", "1")
os.environ.setdefault("RENDER_MAX_QUEUE", "20")
os.environ.setdefault("RENDER_JOB_RETENTION_HOURS", "24")

from app.config import settings  # noqa: E402
from app.assets import AssetStore  # noqa: E402
from tools.make_test_movie import build_test_movie  # noqa: E402


@pytest.fixture(scope="session")
def assets() -> AssetStore:
    return AssetStore(settings)


@pytest.fixture(scope="session")
def movie(assets: AssetStore):
    """One five-scene movie shared by the slow tests."""
    output = settings.data_dir / "fixtures" / "five-scene"
    return build_test_movie(
        assets,
        "test-owner",
        width=480,
        height=270,
        fps=24,
        output_dir=output,
    )


@pytest.fixture(scope="session")
def client():
    from fastapi.testclient import TestClient

    from app.main import app

    with TestClient(app) as test_client:
        yield test_client


@pytest.fixture(scope="session", autouse=True)
def cleanup_data():
    yield
    shutil.rmtree(DATA_DIR, ignore_errors=True)
