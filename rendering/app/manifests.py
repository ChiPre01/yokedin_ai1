"""One entry point for every manifest the service accepts.

Two kinds exist and they share the queue, the store, the asset ownership
checks and the download route:

* ``schemaVersion: 1``       - a Movie Studio scene manifest;
* ``kind: "studio"``         - a Yoked In Studio (timeline editor) project.

Keeping the dispatch in one place means neither ``main`` nor ``jobs`` has to
know which renderer a job needs.
"""

from __future__ import annotations

from .renderer import MovieRenderer
from .schemas import Manifest, ManifestError, parse_manifest
from .studio import StudioManifest, StudioRenderer

ManifestLike = Manifest | StudioManifest


def load_manifest(payload: object) -> ManifestLike:
    if isinstance(payload, dict) and str(payload.get("kind") or "") == "studio":
        return StudioManifest.from_dict(payload)
    return parse_manifest(payload)


def is_studio(manifest: ManifestLike) -> bool:
    return isinstance(manifest, StudioManifest)


class RenderRouter:
    """Sends a job to the renderer that understands its manifest."""

    def __init__(self, movie: MovieRenderer, studio: StudioRenderer):
        self.movie = movie
        self.studio = studio

    @property
    def assets(self):
        # Cleanup uses the shared store; both renderers use the same one.
        return self.movie.assets

    def render(self, *, manifest: ManifestLike, **kwargs):
        if is_studio(manifest):
            return self.studio.render(manifest=manifest, **kwargs)
        return self.movie.render(manifest=manifest, **kwargs)


__all__ = [
    "ManifestLike",
    "RenderRouter",
    "is_studio",
    "load_manifest",
    "ManifestError",
]
