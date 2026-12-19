"""ASS subtitle generation.

Subtitles are burned in by FFmpeg's libass, which gives proper text shaping,
wrapping and a resolution-independent style. The timings come from the
manifest - the same line timings the Flutter timeline uses - so the text can
never drift away from the rendered speech.

The style mirrors `MovieScenePainter._paintSubtitles`: white bold text on a
rounded dark band, centred near the bottom, with the speaker's name above it.
"""

from __future__ import annotations

from .schemas import Manifest

#: Fallback line length, matching `SpeechEnergyTracker.perWord`.
_PER_WORD_MS = 330


def _timestamp(milliseconds: int) -> str:
    total_centiseconds = max(0, int(round(milliseconds / 10)))
    hours, rest = divmod(total_centiseconds, 360_000)
    minutes, rest = divmod(rest, 6_000)
    seconds, centiseconds = divmod(rest, 100)
    return f"{hours}:{minutes:02d}:{seconds:02d}.{centiseconds:02d}"


def _escape(text: str) -> str:
    """Escapes ASS override-block characters and turns newlines into breaks."""
    cleaned = (
        text.replace("\\", "\\\\")
        .replace("{", "\\{")
        .replace("}", "\\}")
        .replace("\r\n", "\n")
        .replace("\r", "\n")
    )
    return cleaned.replace("\n", "\\N")


def _estimate_ms(text: str) -> int:
    words = max(1, len(text.split()))
    return min(40_000, max(700, words * _PER_WORD_MS))


def build_ass(manifest: Manifest) -> str:
    width = manifest.output.width
    height = manifest.output.height
    subtitle = manifest.subtitles

    font_size = max(10.0, height * 0.042 * subtitle.fontScale)
    margin_v = max(4.0, height * subtitle.safeArea)
    outline = max(3.0, round(height * 0.011))  # box padding in px
    margin_lr = round(width * 0.09)

    lines: list[str] = [
        "[Script Info]",
        "ScriptType: v4.00+",
        f"PlayResX: {width}",
        f"PlayResY: {height}",
        "WrapStyle: 0",
        "ScaledBorderAndShadow: yes",
        "YCbCr Matrix: TV.709",
        "",
        "[V4+ Styles]",
        "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, "
        "OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, "
        "ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, "
        "MarginL, MarginR, MarginV, Encoding",
        # BorderStyle 3 draws the box in OutlineColour. ASS alpha is inverted
        # against Flutter's: &H66 is 60% *opaque*, which matches the app's
        # 0x99000000 band. Using &H99 here would be only 40% opaque and the
        # band would look washed out next to the on-device render.
        f"Style: Dialogue,DejaVu Sans,{font_size:.1f},&H00FFFFFF,&H000000FF,"
        f"&H66000000,&H66000000,-1,0,0,0,100,100,0.2,0,3,{outline:.0f},0,2,"
        f"{margin_lr},{margin_lr},{margin_v:.0f},1",
        "",
        "[Events]",
        "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, "
        "Effect, Text",
    ]

    if not subtitle.enabled:
        return "\n".join(lines) + "\n"

    cursor = 0
    for scene in manifest.ordered_scenes():
        scene_duration = manifest.scene_duration_ms(scene)
        for line in scene.dialogue:
            duration = line.durationMs or _estimate_ms(line.text)
            start = cursor + line.startMs
            end = start + max(300, duration)

            text = _escape(line.text)
            if subtitle.speakerNames and line.characterName.strip():
                name = _escape(line.characterName.strip().upper())
                size = font_size * 0.58
                text = (
                    f"{{\\fs{size:.1f}\\b1\\fsp1.4\\alpha&H40&}}{name}"
                    f"{{\\r}}\\N{text}"
                )

            lines.append(
                "Dialogue: 0,"
                f"{_timestamp(start)},{_timestamp(end)},Dialogue,,0,0,0,,{text}"
            )
        cursor += scene_duration

    return "\n".join(lines) + "\n"
