"""ComfyUI WebSocket reconnection and /history recovery tests (mocked, no GPU)."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest.mock import patch

WORKER_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKER_DIR))

import handler
from worker_config import WorkerConfig

SECRET = "unit-test-secret-0123456789abcdefghij"

COMPLETED_ENTRY = {
    "status": {"status_str": "success", "completed": True, "messages": []},
    "outputs": {
        "23": {
            "images": [{"filename": "ltx25_00001_.mp4", "subfolder": "video", "type": "output"}],
            "animated": [True],
        }
    },
}

ERROR_ENTRY = {
    "status": {
        "status_str": "error",
        "completed": False,
        "messages": [
            [
                "execution_error",
                {
                    "exception_message": "CUDA out of memory. Tried to allocate 2.00 GiB",
                    "node_id": "18",
                    "node_type": "SamplerCustomAdvanced",
                },
            ]
        ],
    },
    "outputs": {},
}


def _config(**overrides) -> WorkerConfig:
    base = {
        "comfy_host": "127.0.0.1:8188",
        "comfy_output_dir": Path("/tmp/out"),
        "comfy_input_dir": Path("/tmp/in"),
        "volume_mount_path": Path("/tmp/vol"),
        "models_manifest_path": Path("/tmp/manifest.json"),
        "workflow_template_path": Path("/tmp/wf.json"),
        "comfy_startup_timeout_s": 1,
        "comfy_execution_timeout_s": 2,
        "websocket_reconnect_attempts": 2,
        "websocket_reconnect_delay_s": 0,
        "r2_account_id": "acct",
        "r2_endpoint_url": "",
        "r2_bucket_name": "bucket",
        "r2_access_key_id": "key",
        "r2_secret_access_key": "secret-value",
        "r2_key_prefix": "ai-movies",
        "r2_output_expiry_hours": 1,
        "enforce_faststart_remux": False,
        "verify_safetensors_header": False,
        "comfy_poll_interval_s": 0.02,
        "websocket_recv_timeout_s": 0.02,
        "history_missing_grace_checks": 3,
        "job_signing_secret": SECRET,
    }
    base.update(overrides)
    return WorkerConfig(**base)


class _FakeWS:
    """Minimal websocket stand-in: yields scripted items or raises TimeoutError."""

    def __init__(self, script=None) -> None:
        self.script = list(script or [])
        self.closed = False

    def settimeout(self, _timeout) -> None:
        return None

    def recv(self):
        if not self.script:
            raise TimeoutError("no websocket message")
        item = self.script.pop(0)
        if isinstance(item, BaseException):
            raise item
        return item

    def close(self) -> None:
        self.closed = True


class TestComfyMonitor(unittest.TestCase):
    def _run(self, *, sockets, history, queue=True):
        created: list[_FakeWS] = []

        def fake_connect(_cfg, _client_id):
            if sockets:
                sock = sockets.pop(0)
                if isinstance(sock, BaseException):
                    return None
                created.append(sock)
                return sock
            return None

        with patch.object(handler, "_WS_TIMEOUT_EXC", (TimeoutError,)), patch.object(
            handler, "_connect_comfy_ws", side_effect=fake_connect
        ), patch.object(handler, "fetch_comfy_history_entry", side_effect=history), patch.object(
            handler, "prompt_in_comfy_queue", return_value=queue
        ), patch.object(handler, "requests") as fake_requests:
            result = handler.wait_for_prompt_completion(
                _config(), "prompt-1", "client-1"
            )
        return result, created, fake_requests

    def test_ws_disconnect_then_history_recovery(self) -> None:
        sequence = [(None, True), (None, True), (COMPLETED_ENTRY, True)]
        result, created, fake_requests = self._run(
            sockets=[_FakeWS([ConnectionError("socket closed")]), _FakeWS()],
            history=sequence,
        )
        self.assertEqual(result, COMPLETED_ENTRY)
        self.assertEqual(len(created), 2)
        fake_requests.post.assert_not_called()

    def test_job_already_completed_before_reconnect(self) -> None:
        result, created, _ = self._run(
            sockets=[_FakeWS([ConnectionError("socket closed")])],
            history=[(COMPLETED_ENTRY, True)],
        )
        self.assertEqual(result, COMPLETED_ENTRY)
        self.assertEqual(len(created), 1)

    def test_genuine_execution_failure_returns_real_error(self) -> None:
        with self.assertRaises(handler.ComfyExecutionError) as ctx:
            self._run(sockets=[_FakeWS()], history=[(ERROR_ENTRY, True)])
        self.assertEqual(ctx.exception.code, "CUDA_OUT_OF_MEMORY")
        self.assertIn("out of memory", ctx.exception.message)
        self.assertEqual(ctx.exception.details["node_id"], "18")

    def test_job_still_running_during_recovery(self) -> None:
        calls = {"count": 0}

        def history(_cfg, _prompt_id):
            calls["count"] += 1
            if calls["count"] < 6:
                return None, True
            return COMPLETED_ENTRY, True

        result, _created, _ = self._run(
            sockets=[_FakeWS([ConnectionError("socket closed")]) for _ in range(3)],
            history=history,
        )
        self.assertEqual(result, COMPLETED_ENTRY)
        self.assertGreaterEqual(calls["count"], 6)

    def test_timeout_when_history_never_reports_completion(self) -> None:
        with self.assertRaises(handler.ComfyExecutionError) as ctx:
            self._run(
                sockets=[_FakeWS()],
                history=lambda _cfg, _pid: (None, True),
                queue=True,
            )
        self.assertEqual(ctx.exception.code, "COMFY_EXECUTION_TIMEOUT")

    def test_prompt_lost_when_absent_from_history_and_queue(self) -> None:
        with self.assertRaises(handler.ComfyExecutionError) as ctx:
            self._run(
                sockets=[_FakeWS()],
                history=lambda _cfg, _pid: (None, True),
                queue=False,
            )
        self.assertEqual(ctx.exception.code, "COMFY_PROMPT_LOST")

    def test_transient_history_http_error_is_not_a_failure(self) -> None:
        calls = {"count": 0}

        def history(_cfg, _prompt_id):
            calls["count"] += 1
            if calls["count"] < 3:
                return None, False  # /history request failed transiently
            return COMPLETED_ENTRY, True

        result, _created, _ = self._run(sockets=[_FakeWS()], history=history)
        self.assertEqual(result, COMPLETED_ENTRY)

    def test_ws_completion_message_then_history_entry_returned(self) -> None:
        completion_message = '{"type": "executing", "data": {"prompt_id": "prompt-1", "node": null}}'
        calls = {"count": 0}

        def history(_cfg, _prompt_id):
            calls["count"] += 1
            if calls["count"] < 2:
                return None, True
            return COMPLETED_ENTRY, True

        result, _created, _ = self._run(
            sockets=[_FakeWS([completion_message])],
            history=history,
        )
        self.assertEqual(result, COMPLETED_ENTRY)

    def test_no_duplicate_prompt_submission(self) -> None:
        """Monitoring never posts to /prompt, even after a disconnect."""
        with patch.object(handler, "_WS_TIMEOUT_EXC", (TimeoutError,)), patch.object(
            handler, "_connect_comfy_ws", side_effect=[_FakeWS([ConnectionError("drop")]), _FakeWS()]
        ), patch.object(
            handler,
            "fetch_comfy_history_entry",
            side_effect=[(None, True), (COMPLETED_ENTRY, True)],
        ), patch.object(handler, "prompt_in_comfy_queue", return_value=True), patch.object(
            handler, "requests"
        ) as fake_requests:
            handler.wait_for_prompt_completion(_config(), "prompt-1", "client-1")

        fake_requests.post.assert_not_called()


if __name__ == "__main__":
    unittest.main()
