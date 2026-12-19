"""Render service package.

The package is split so the pieces can be replaced independently when this
service moves to Cloudflare Containers:

* ``schemas``    - the versioned manifest contract
* ``assets``     - fetching and validating remote/uploaded media
* ``character``  - the procedural portrait animation ported from Dart
* ``compositor`` - frame-by-frame scene painting
* ``subtitles``  - ASS subtitle generation
* ``renderer``   - FFmpeg orchestration, audio mixing, progress
* ``store``      - SQLite job persistence (replaced by D1 in the cloud)
* ``jobs``       - queue, worker pool, cancellation, cleanup
* ``auth``       - token verification (Firebase in the cloud)
* ``main``       - HTTP API
"""

__version__ = "1.0.0"
SCHEMA_VERSION = 1
