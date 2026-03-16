"""Validate uploaded video files for Azure Video Indexer compatibility.

Checks file extension and, for MP4/MOV containers, parses ISOBMFF atoms
to detect unsupported video codecs (e.g. AV1). Pure Python — no ffmpeg
or external binaries required.

Reference: https://learn.microsoft.com/en-us/azure/azure-video-indexer/upload-index-videos
"""

import io
import struct
import logging
from dataclasses import dataclass

logger = logging.getLogger(__name__)

# --------------------------------------------------------------------------- #
# Supported file extensions (container formats VI accepts)
# --------------------------------------------------------------------------- #
SUPPORTED_EXTENSIONS: set[str] = {
    "mp4", "mov", "mkv", "avi", "wmv", "flv", "webm",
    "m4v", "mpg", "mpeg", "ts", "3gp", "3g2", "mts", "m2ts",
}

# --------------------------------------------------------------------------- #
# Video codec FourCCs that Azure Video Indexer supports
# --------------------------------------------------------------------------- #
SUPPORTED_VIDEO_CODECS: set[str] = {
    # H.264 / AVC
    "avc1", "avc3",
    # H.265 / HEVC
    "hev1", "hvc1",
    # MPEG-4 Part 2
    "mp4v",
    # VP8 / VP9 (in MP4 container — rare but valid)
    "vp08", "vp09",
    # MPEG-1/2
    "mp1v", "mp2v",
    # JPEG (motion-JPEG)
    "mjpa", "mjpb", "jpeg",
    # DivX / Xvid (MPEG-4 ASP variants)
    "divx", "xvid", "dx50",
}

# Codecs we explicitly reject with a friendly message
KNOWN_UNSUPPORTED_CODECS: dict[str, str] = {
    "av01": "AV1",
    "vvc1": "VVC/H.266",
    "vvi1": "VVC/H.266",
}


@dataclass
class ValidationResult:
    """Result of video file validation."""
    valid: bool
    message: str
    codec: str | None = None  # Detected codec FourCC (if parsed)


def validate_video(filename: str, data: bytes) -> ValidationResult:
    """Validate a video file for Video Indexer compatibility.

    Checks:
    1. File extension is a supported video container format.
    2. For MP4/MOV files, the video codec is not AV1 or other unsupported codec.

    Args:
        filename: Original filename (used for extension check).
        data: Raw file bytes.

    Returns:
        ValidationResult with valid=True if the file should be accepted.
    """
    # --- Step 1: Extension check ---
    ext = _get_extension(filename)
    if ext not in SUPPORTED_EXTENSIONS:
        supported_list = ", ".join(sorted(SUPPORTED_EXTENSIONS))
        return ValidationResult(
            valid=False,
            message=(
                f"**Unsupported file type:** `.{ext}`\n\n"
                f"Please upload a video in one of these formats: {supported_list}"
            ),
        )

    # --- Step 2: Codec check for ISOBMFF containers (MP4, MOV, M4V, 3GP) ---
    isobmff_extensions = {"mp4", "mov", "m4v", "3gp", "3g2"}
    if ext in isobmff_extensions:
        codec = _detect_isobmff_video_codec(data)
        if codec:
            codec_lower = codec.lower()
            logger.info("Detected video codec FourCC: %s", codec_lower)

            # Check known-bad codecs first (friendly message)
            if codec_lower in KNOWN_UNSUPPORTED_CODECS:
                friendly_name = KNOWN_UNSUPPORTED_CODECS[codec_lower]
                return ValidationResult(
                    valid=False,
                    codec=codec_lower,
                    message=(
                        f"**Unsupported video codec:** {friendly_name} (`{codec_lower}`)\n\n"
                        f"Azure Video Indexer cannot process {friendly_name}-encoded videos. "
                        f"Please re-encode the video using **H.264** before uploading.\n\n"
                        f"You can convert it with ffmpeg:\n"
                        f"```\nffmpeg -i input.{ext} -c:v libx264 -preset veryfast -crf 23 -c:a copy output.mp4\n```"
                    ),
                )

            # Check against supported whitelist
            if codec_lower not in SUPPORTED_VIDEO_CODECS:
                return ValidationResult(
                    valid=False,
                    codec=codec_lower,
                    message=(
                        f"**Unsupported video codec:** `{codec_lower}`\n\n"
                        f"Azure Video Indexer may not support this codec. "
                        f"Please re-encode the video using **H.264** before uploading.\n\n"
                        f"You can convert it with ffmpeg:\n"
                        f"```\nffmpeg -i input.{ext} -c:v libx264 -preset veryfast -crf 23 -c:a copy output.mp4\n```"
                    ),
                )

            return ValidationResult(valid=True, codec=codec_lower, message="OK")
        else:
            # Couldn't parse codec — allow through; VI will reject if bad
            logger.warning(
                "Could not detect video codec from %s — allowing upload", filename
            )

    return ValidationResult(valid=True, message="OK")


# --------------------------------------------------------------------------- #
# ISOBMFF (MP4 / MOV) atom parser
# --------------------------------------------------------------------------- #

def _detect_isobmff_video_codec(data: bytes) -> str | None:
    """Parse an ISOBMFF (MP4/MOV) file to find the video codec FourCC.

    Walks the box tree: moov → trak → mdia → minf → stbl → stsd → <codec>.
    Returns the codec FourCC string (e.g. 'avc1', 'av01') or None.
    """
    try:
        stream = io.BytesIO(data)
        # Search for 'moov' at the top level
        moov = _find_box(stream, b"moov", 0, len(data))
        if not moov:
            return None

        moov_start, moov_end = moov
        # Search for 'trak' inside moov
        trak = _find_box(stream, b"trak", moov_start, moov_end)
        while trak:
            trak_start, trak_end = trak
            codec = _extract_codec_from_trak(stream, trak_start, trak_end)
            if codec:
                return codec
            # Try next trak (audio trak won't have video codec)
            trak = _find_box(stream, b"trak", trak_end, moov_end)

    except Exception:
        logger.debug("Failed to parse ISOBMFF atoms", exc_info=True)

    return None


def _extract_codec_from_trak(
    stream: io.BytesIO, trak_start: int, trak_end: int
) -> str | None:
    """Extract video codec from a single trak box."""
    # trak → mdia
    mdia = _find_box(stream, b"mdia", trak_start, trak_end)
    if not mdia:
        return None

    mdia_start, mdia_end = mdia

    # Check hdlr to confirm this is a video track
    hdlr = _find_box(stream, b"hdlr", mdia_start, mdia_end)
    if hdlr:
        hdlr_start, hdlr_end = hdlr
        # hdlr content: version+flags(4) + pre_defined(4) + handler_type(4) + ...
        stream.seek(hdlr_start + 8)  # skip version+flags(4) + pre_defined(4)
        handler_data = stream.read(min(4, hdlr_end - hdlr_start - 8))
        if len(handler_data) >= 4:
            handler_type = handler_data[0:4]
            if handler_type != b"vide":
                return None  # Not a video track

    # mdia → minf → stbl → stsd
    minf = _find_box(stream, b"minf", mdia_start, mdia_end)
    if not minf:
        return None
    stbl = _find_box(stream, b"stbl", minf[0], minf[1])
    if not stbl:
        return None
    stsd = _find_box(stream, b"stsd", stbl[0], stbl[1])
    if not stsd:
        return None

    stsd_start, stsd_end = stsd
    # stsd box: version(1) + flags(3) + entry_count(4) = 8 bytes header
    # Then each entry starts with: size(4) + fourcc(4)
    if stsd_end - stsd_start < 16:
        return None
    stream.seek(stsd_start + 8)
    entry_header = stream.read(8)
    if len(entry_header) < 8:
        return None
    codec_fourcc = entry_header[4:8].decode("ascii", errors="replace")
    return codec_fourcc


def _find_box(
    stream: io.BytesIO, box_type: bytes, start: int, end: int
) -> tuple[int, int] | None:
    """Find the first box of the given type within [start, end).

    Returns (content_start, content_end) — i.e. the payload range after
    the 8-byte box header.  Returns None if not found.
    """
    pos = start
    while pos + 8 <= end:
        stream.seek(pos)
        header = stream.read(8)
        if len(header) < 8:
            break
        box_size = struct.unpack(">I", header[:4])[0]
        box_name = header[4:8]

        if box_size == 0:
            # box extends to end of file
            box_size = end - pos
        elif box_size == 1:
            # 64-bit extended size
            ext = stream.read(8)
            if len(ext) < 8:
                break
            box_size = struct.unpack(">Q", ext)[0]

        if box_size < 8:
            break  # Malformed

        if box_name == box_type:
            content_start = pos + 8
            content_end = pos + box_size
            return (content_start, min(content_end, end))

        pos += box_size

    return None


def _get_extension(filename: str) -> str:
    """Extract lowercase file extension without the dot."""
    if "." in filename:
        return filename.rsplit(".", 1)[-1].lower()
    return ""
