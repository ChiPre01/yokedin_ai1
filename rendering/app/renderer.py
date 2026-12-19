"""FFmpeg orchestration: assets in, one MP4 out.

The frame pipeline is:

     PIL frame (RGB)  ->  rawvideo on stdin  ->  libx264 + AAC

One encode, no intermediate files. Audio comes in as real files (the mixed
dialogue track, music, narration), is delayed/ducked/mixed by FFmpeg's filter
graph, and subtitles are burned from the generated ASS file. Every timing in
the graph comes from the manifest, so the server never invents a cue.
"""

from __future__ import annotations

import json
import math
import shutil
import subprocess
import time
from dataclasses import dataclass, field
from pathlib import Path
from threading import Event
from typing import Callable

from PIL import Image, ImageOps

from .assets import AssetError, AssetStore, Downloader
from .compositor import MovieCompositor, media_key
from .config import Settings
from .schemas import Manifest, SceneSpec
from .subtitles import build_ass

ProgressCallback = Callable[[float, str], None]


class RenderCancelled(Exception):
    """The job was cancelled by its owner."""


class RenderFailed(Exception):
    """The render could not produce a usable MP4."""


@dataclass
class RenderResult:
    output_path: Path
    width: int
    height: int
    fps: int
    duration_ms: int
    size_bytes: int
    has_audio: bool
    frames: int
    elapsed_seconds: float
    video_codec: str = ""
    audio_codec: str = ""
    warnings: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "outputPath": str(self.output_path),
            "width": self.width,
            "height": self.height,
            "fps": self.fps,
            "durationMs": self.duration_ms,
            "sizeBytes": self.size_bytes,
            "hasAudio": self.has_audio,
            "frames": self.frames,
            "elapsedSeconds": round(self.elapsed_seconds, 2),
            "videoCodec": self.video_codec,
            "audioCodec": self.audio_codec,
            "warnings": self.warnings,
        }


class MovieRenderer:
    def __init__(self, settings: Settings, assets: AssetStore):
        self.settings = settings
        self.assets = assets
        self.downloader = Downloader(settings)

    # ------------------------------------------------------------------

    def render(
        self,
        *,
        job_id: str,
        manifest: Manifest,
        owner: str,
        work_dir: Path,
        output_path: Path,
        cancel: Event,
        on_progress: ProgressCallback | None = None,
    ) -> RenderResult:
        started = time.monotonic()
        work_dir.mkdir(parents=True, exist_ok=True)
        # FFmpeg will not create the output directory, and a caller (or a test)
        # may hand us a path whose parent does not exist yet.
        output_path.parent.mkdir(parents=True, exist_ok=True)
        warnings: list[str] = []

        def report(fraction: float, phase: str) -> None:
            if on_progress:
                on_progress(max(0.0, min(1.0, fraction)), phase)

        if cancel.is_set():
            raise RenderCancelled()

        report(0.02, "downloading")

        # ---- 1. assets ---------------------------------------------------
        backgrounds = self._load_backgrounds(
            manifest, owner, work_dir, warnings, cancel
        )
        # Scene pictures already contain the characters, so no portrait is
        # composited over them. This keeps the saved file clean.
        portraits: dict[str, Image.Image] = {}
        audio = self._load_audio(manifest, owner, work_dir, warnings, cancel)

        if cancel.is_set():
            raise RenderCancelled()

        # ---- 2. frames ---------------------------------------------------
        compositor = MovieCompositor(
            manifest, backgrounds=backgrounds, portraits=portraits
        )
        total_frames = compositor.frame_count
        duration_ms = compositor.total_duration_ms

        ass_path = work_dir / "subtitles.ass"
        ass_path.write_text(build_ass(manifest), encoding="utf-8")

        report(0.12, "rendering")
        self._encode(
            job_id=job_id,
            manifest=manifest,
            compositor=compositor,
            audio=audio,
            ass_path=ass_path,
            work_dir=work_dir,
            output_path=output_path,
            total_frames=total_frames,
            duration_ms=duration_ms,
            cancel=cancel,
            report=report,
        )

        # ---- 3. verify ---------------------------------------------------
        report(0.97, "finalizing")
        if cancel.is_set():
            raise RenderCancelled()

        if not output_path.exists() or output_path.stat().st_size < 1024:
            raise RenderFailed("the encoder did not produce a video file")

        info = probe(output_path)
        video = _first_stream(info, "video")
        audio_stream = _first_stream(info, "audio")

        if video is None:
            output_path.unlink(missing_ok=True)
            raise RenderFailed("the finished file has no video stream")

        if int(video.get("width", 0)) != manifest.output.width or int(
            video.get("height", 0)
        ) != manifest.output.height:
            raise RenderFailed(
                "the finished file is "
                f"{video.get('width')}x{video.get('height')}, expected "
                f"{manifest.output.width}x{manifest.output.height}"
            )

        expected_audio = bool(audio.mix_labels)
        if expected_audio and audio_stream is None:
            warnings.append("the finished file has no audio stream")

        return RenderResult(
            output_path=output_path,
            width=manifest.output.width,
            height=manifest.output.height,
            fps=manifest.output.fps,
            duration_ms=duration_ms,
            size_bytes=output_path.stat().st_size,
            has_audio=audio_stream is not None,
            frames=total_frames,
            elapsed_seconds=time.monotonic() - started,
            video_codec=str(video.get("codec_name", "")),
            audio_codec=str((audio_stream or {}).get("codec_name", "")),
            warnings=warnings,
        )

    # ------------------------------------------------------------------
    # Assets
    # ------------------------------------------------------------------

    def _resolve(
        self,
        *,
        owner: str,
        url: str,
        asset_id: str,
        destination: Path,
        cancel: Event,
    ) -> Path | None:
        """Returns a local file for a manifest media reference."""
        if asset_id:
            try:
                return self.assets.find(owner, asset_id)
            except AssetError as error:
                raise AssetError(str(error)) from error

        if not url:
            return None

        # The cloud container has no public Internet egress: its inputs must be
        # uploaded to the render bucket and referenced by asset id. Local Docker
        # keeps the SSRF-guarded remote downloader.
        if getattr(self.assets, "allow_remote", True) is False:
            raise AssetError(
                "remote asset URLs are not fetched in cloud mode; upload the file first"
            )

        # Two attempts: a transient CDN blip should not fail a movie.
        last_error: Exception | None = None
        for attempt in range(2):
            if cancel.is_set():
                raise RenderCancelled()
            try:
                return self.downloader.fetch(url, destination)
            except AssetError as error:
                last_error = error
                if attempt == 0:
                    time.sleep(0.8)
                    continue

        raise AssetError(str(last_error) if last_error else "asset download failed")

    def _load_backgrounds(
        self,
        manifest: Manifest,
        owner: str,
        work_dir: Path,
        warnings: list[str],
        cancel: Event,
    ) -> dict[int, Image.Image]:
        backgrounds: dict[int, Image.Image] = {}
        for scene in manifest.ordered_scenes():
            if cancel.is_set():
                raise RenderCancelled()
            if not (scene.imageUrl or scene.imageAssetId):
                continue
            try:
                path = self._resolve(
                    owner=owner,
                    url=scene.imageUrl,
                    asset_id=scene.imageAssetId,
                    destination=work_dir / f"scene_{scene.index}_image",
                    cancel=cancel,
                )
                if path is None:
                    continue
                image = Image.open(path)
                image = ImageOps.exif_transpose(image).convert("RGB")
                image = _cap(image, 4096)
                backgrounds[scene.index] = image
            except (AssetError, OSError, ValueError) as error:
                warnings.append(
                    f"scene {scene.index + 1} picture could not be used: {error}"
                )
        return backgrounds

    def _load_portraits(
        self,
        manifest: Manifest,
        owner: str,
        work_dir: Path,
        warnings: list[str],
        cancel: Event,
    ) -> dict[str, Image.Image]:
        portraits: dict[str, Image.Image] = {}
        for scene in manifest.ordered_scenes():
            for placement in scene.characters:
                key = media_key(placement.portraitUrl, placement.portraitAssetId)
                if not key or key in portraits:
                    continue
                try:
                    path = self._resolve(
                        owner=owner,
                        url=placement.portraitUrl,
                        asset_id=placement.portraitAssetId,
                        destination=work_dir / f"portrait_{_slug(key)}",
                        cancel=cancel,
                    )
                    if path is None:
                        continue
                    image = Image.open(path)
                    image = ImageOps.exif_transpose(image).convert("RGBA")
                    image = _cap(image, 1600)
                    portraits[key] = image
                except (AssetError, OSError, ValueError) as error:
                    warnings.append(
                        f"{placement.name or placement.characterId}'s portrait "
                        f"could not be used: {error}"
                    )
        return portraits

    def _load_audio(
        self,
        manifest: Manifest,
        owner: str,
        work_dir: Path,
        warnings: list[str],
        cancel: Event,
    ) -> "AudioPlan":
        plan = AudioPlan()

        def fetch(url: str, asset_id: str, name: str) -> Path | None:
            if not (url or asset_id):
                return None
            try:
                return self._resolve(
                    owner=owner,
                    url=url,
                    asset_id=asset_id,
                    destination=work_dir / f"audio_{name}",
                    cancel=cancel,
                )
            except AssetError as error:
                warnings.append(f"{name} audio could not be used: {error}")
                return None

        spec = manifest.audio
        plan.dialogue = fetch(spec.dialogueUrl, spec.dialogueAssetId, "dialogue_mix")
        plan.music = fetch(spec.musicUrl, spec.musicAssetId, "music")

        # Per-line audio, used only when there is no pre-mixed dialogue track.
        cursor = 0
        for scene in manifest.ordered_scenes():
            scene_duration = manifest.scene_duration_ms(scene)
            if plan.dialogue is None:
                for index, line in enumerate(scene.dialogue):
                    path = fetch(
                        line.audioUrl,
                        line.audioAssetId,
                        f"line_{scene.index}_{index}",
                    )
                    if path is not None:
                        plan.lines.append(
                            AudioCue(
                                path=path,
                                start_ms=cursor + line.startMs,
                                volume=spec.dialogueVolume,
                            )
                        )
            cursor += scene_duration

        for index, cue in enumerate(spec.narration):
            path = fetch(cue.audioUrl, cue.audioAssetId, f"narration_{index}")
            if path is not None:
                plan.narration.append(
                    AudioCue(path=path, start_ms=cue.startMs, volume=cue.volume)
                )

        return plan

    # ------------------------------------------------------------------
    # Encoding
    # ------------------------------------------------------------------

    def _encode(
        self,
        *,
        job_id: str,
        manifest: Manifest,
        compositor: MovieCompositor,
        audio: "AudioPlan",
        ass_path: Path,
        work_dir: Path,
        output_path: Path,
        total_frames: int,
        duration_ms: int,
        cancel: Event,
        report: ProgressCallback,
    ) -> None:
        output = manifest.output
        duration_seconds = duration_ms / 1000.0

        command: list[str] = [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "warning",
            "-nostdin",
            "-y",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            f"{output.width}x{output.height}",
            "-r",
            str(output.fps),
            "-i",
            "pipe:0",
        ]

        filter_parts: list[str] = []
        inputs: list[str] = []
        audio_labels: list[str] = []
        input_index = 1

        if audio.dialogue is not None:
            inputs += ["-i", str(audio.dialogue)]
            filter_parts.append(
                f"[{input_index}:a]aresample=44100,"
                "aformat=sample_fmts=fltp:channel_layouts=stereo,"
                f"volume={manifest.audio.dialogueVolume},apad[dlgmain]"
            )
            audio_labels.append("[dlgmain]")
            dialogue_label = "[dlgmain]"
            input_index += 1
        else:
            dialogue_label = None
            for cue in audio.lines:
                inputs += ["-i", str(cue.path)]
                filter_parts.append(
                    f"[{input_index}:a]aresample=44100,"
                    "aformat=sample_fmts=fltp:channel_layouts=stereo,"
                    f"adelay={cue.start_ms}|{cue.start_ms},"
                    f"volume={cue.volume}[line{input_index}]"
                )
                audio_labels.append(f"[line{input_index}]")
                input_index += 1

        for cue in audio.narration:
            inputs += ["-i", str(cue.path)]
            filter_parts.append(
                f"[{input_index}:a]aresample=44100,"
                "aformat=sample_fmts=fltp:channel_layouts=stereo,"
                f"adelay={cue.start_ms}|{cue.start_ms},"
                f"volume={cue.volume}[narr{input_index}]"
            )
            audio_labels.append(f"[narr{input_index}]")
            input_index += 1

        music_index: int | None = None
        if audio.music is not None:
            # Loop the music so any movie length is covered, then trim.
            inputs += ["-stream_loop", "-1", "-i", str(audio.music)]
            music_index = input_index
            filter_parts.append(
                f"[{music_index}:a]aresample=44100,"
                "aformat=sample_fmts=fltp:channel_layouts=stereo,"
                f"volume={manifest.audio.musicVolume}[music]"
            )
            input_index += 1

        if music_index is not None and dialogue_label is not None and manifest.audio.duckMusicUnderDialogue:
            filter_parts.append(f"{dialogue_label}asplit=2[dlgvoice][dlgkey]")
            filter_parts.append(
                "[music][dlgkey]sidechaincompress="
                "threshold=0.02:ratio=10:attack=15:release=400[musicducked]"
            )
            # Narration and per-line dialogue (when no mixed track was
            # uploaded) still have to reach the mix, otherwise FFmpeg fails
            # with "Filter 'volume:default' has output N unconnected".
            mix_labels = [
                "[dlgvoice]",
                "[musicducked]",
                *(label for label in audio_labels if label != dialogue_label),
            ]
        elif music_index is not None:
            mix_labels = audio_labels + ["[music]"]
        else:
            mix_labels = list(audio_labels)

        if mix_labels:
            joined = "".join(mix_labels)
            if len(mix_labels) > 1:
                filter_parts.append(
                    f"{joined}amix=inputs={len(mix_labels)}:normalize=0:"
                    "duration=longest[mixed]"
                )
            else:
                filter_parts.append(f"{joined}anull[mixed]")
            filter_parts.append(
                f"[mixed]alimiter=limit=0.95,atrim=0:{duration_seconds:.3f},"
                "asetpts=N/SR/TB[aout]"
            )

        subtitle_filter = (
            f"subtitles=filename='{ass_path.as_posix()}'"
            if manifest.subtitles.enabled
            else "null"
        )
        filter_parts.insert(0, f"[0:v]{subtitle_filter}[vout]")

        command += inputs
        command += ["-filter_complex", ";".join(filter_parts), "-map", "[vout]"]

        has_audio = bool(mix_labels)
        if has_audio:
            command += ["-map", "[aout]", "-c:a", "aac", "-b:a", "192k", "-ar", "44100"]

        bitrate = output.videoBitrateKbps
        command += [
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-b:v",
            f"{bitrate}k",
            "-maxrate",
            f"{int(bitrate * 1.2)}k",
            "-bufsize",
            f"{bitrate * 2}k",
            "-pix_fmt",
            "yuv420p",
            "-r",
            str(output.fps),
            "-t",
            f"{duration_seconds:.3f}",
            "-movflags",
            "+faststart",
        ]

        if not has_audio:
            command += ["-an"]

        command += [str(output_path)]

        log_path = work_dir / "ffmpeg.log"
        deadline = time.monotonic() + self.settings.max_render_seconds

        with log_path.open("wb") as log:
            process = subprocess.Popen(
                command,
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=log,
            )

            written = 0
            last_report = 0.0
            try:
                assert process.stdin is not None
                for index in range(total_frames):
                    if cancel.is_set():
                        raise RenderCancelled()
                    if time.monotonic() > deadline:
                        raise RenderFailed(
                            "the render exceeded RENDER_MAX_SECONDS "
                            f"({int(self.settings.max_render_seconds)}s)"
                        )

                    frame = compositor.frame_at(compositor.frame_time_ms(index))
                    process.stdin.write(frame.tobytes())
                    written += 1

                    now = time.monotonic()
                    if now - last_report > 0.25:
                        last_report = now
                        fraction = 0.12 + 0.83 * (written / max(1, total_frames))
                        report(fraction, "rendering")

                process.stdin.close()
                return_code = process.wait(timeout=120)

            except RenderCancelled:
                _terminate(process)
                # FFmpeg creates the file before it has any frames in it; a
                # cancelled render must not leave a truncated movie behind.
                output_path.unlink(missing_ok=True)
                raise
            except BrokenPipeError as error:
                _terminate(process)
                output_path.unlink(missing_ok=True)
                raise RenderFailed(
                    "the encoder stopped early: " + _tail(log_path)
                ) from error
            except Exception:
                _terminate(process)
                output_path.unlink(missing_ok=True)
                raise

        report(0.96, "finalizing")
        if return_code != 0:
            raise RenderFailed(f"FFmpeg failed: {_tail(log_path)}")


@dataclass
class AudioCue:
    path: Path
    start_ms: int
    volume: float


@dataclass
class AudioPlan:
    dialogue: Path | None = None
    music: Path | None = None
    lines: list[AudioCue] = field(default_factory=list)
    narration: list[AudioCue] = field(default_factory=list)

    @property
    def mix_labels(self) -> list[str]:
        labels: list[str] = []
        if self.dialogue is not None or self.lines:
            labels.append("dialogue")
        if self.music is not None:
            labels.append("music")
        if self.narration:
            labels.append("narration")
        return labels


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _cap(image: Image.Image, longest: int) -> Image.Image:
    if max(image.size) <= longest:
        return image
    copy = image.copy()
    copy.thumbnail((longest, longest), Image.LANCZOS)
    return copy


def _slug(value: str) -> str:
    cleaned = "".join(character if character.isalnum() else "_" for character in value)
    return cleaned[-64:] or "media"


def _terminate(process: subprocess.Popen) -> None:
    try:
        if process.stdin and not process.stdin.closed:
            process.stdin.close()
    except OSError:
        pass
    try:
        process.terminate()
        process.wait(timeout=10)
    except Exception:
        try:
            process.kill()
        except Exception:
            pass


def _tail(path: Path, lines: int = 12) -> str:
    try:
        content = path.read_text(encoding="utf-8", errors="replace").strip().splitlines()
    except OSError:
        return "no encoder output"
    if not content:
        return "no encoder output"
    return " | ".join(content[-lines:])[:1500]


def probe(path: Path) -> dict:
    try:
        result = subprocess.run(
            [
                "ffprobe",
                "-v",
                "error",
                "-print_format",
                "json",
                "-show_format",
                "-show_streams",
                str(path),
            ],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    if result.returncode != 0:
        return {}
    try:
        return json.loads(result.stdout or "{}")
    except ValueError:
        return {}


def _first_stream(info: dict, kind: str) -> dict | None:
    for stream in info.get("streams", []) or []:
        if stream.get("codec_type") == kind:
            return stream
    return None


def disk_free_bytes(path: Path) -> int:
    try:
        return shutil.disk_usage(path).free
    except OSError:
        return 0


def frames_for(duration_ms: int, fps: int) -> int:
    return max(1, math.ceil(duration_ms * fps / 1000))
