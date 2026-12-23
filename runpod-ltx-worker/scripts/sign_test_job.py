#!/usr/bin/env python3
"""Print a signed Runpod job payload for local testing.

The signing secret is read from the environment (JOB_SIGNING_SECRET) or from a
file named by JOB_SIGNING_SECRET_FILE. It is never written here or printed.

Example:

    export JOB_SIGNING_SECRET="<same value as on the Runpod worker>"
    python scripts/sign_test_job.py --user-id test-uid --job-id test-job-1 \\
        --input-image-r2-key characters/test/portrait.png | python -m json.tool
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

WORKER_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKER_ROOT))

from job_auth import JobAuthError, sign_job
from worker_config import load_config


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate a signed Yoked In LTX-2.5 job payload.")
    parser.add_argument("--user-id", required=True, help="Firebase UID that owns the job.")
    parser.add_argument("--job-id", required=True, help="Job ID, also signed.")
    parser.add_argument("--prompt", default="The character smiles warmly at the camera.")
    parser.add_argument("--negative-prompt", default="blurry, distorted")
    parser.add_argument(
        "--input-image-r2-key",
        default=None,
        help="R2 key of the character portrait (leave empty to use base64 with --image-base64).",
    )
    parser.add_argument("--image-base64", default=None, help="Test-only inline character image.")
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=704)
    parser.add_argument("--fps", type=float, default=24)
    parser.add_argument("--frame-count", type=int, default=121)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--ttl", type=int, default=300, help="Signature lifetime in seconds.")
    parser.add_argument(
        "--skip-auth",
        action="store_true",
        help="Print the same payload without an auth block, to test that it is rejected.",
    )
    args = parser.parse_args()

    if not args.input_image_r2_key and not args.image_base64:
        args.image_base64 = "AQIDBA=="
        print("NOTE: no image source given; using a tiny placeholder base64 image for tests.", file=sys.stderr)

    job_input: dict = {
        "job_id": args.job_id,
        "prompt": args.prompt,
        "negative_prompt": args.negative_prompt,
        "width": args.width,
        "height": args.height,
        "fps": args.fps,
        "frame_count": args.frame_count,
        "seed": args.seed,
        "output_format": "mp4",
    }
    if args.input_image_r2_key:
        job_input["input_image_r2_key"] = args.input_image_r2_key
    if args.image_base64:
        job_input["input_image_base64"] = args.image_base64

    if not args.skip_auth:
        secret = load_config().job_signing_secret
        try:
            job_input["auth"] = sign_job(
                secret,
                user_id=args.user_id,
                job_id=args.job_id,
                issued_at=int(time.time()),
                ttl_s=args.ttl,
            )
        except JobAuthError as exc:
            print(f"ERROR: {exc.message}", file=sys.stderr)
            print("Set JOB_SIGNING_SECRET (or JOB_SIGNING_SECRET_FILE) first.", file=sys.stderr)
            return 2

    payload = {"id": f"local-{args.job_id}", "input": job_input}
    print(json.dumps(payload, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
