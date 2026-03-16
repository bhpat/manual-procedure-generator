"""Download YouTube videos for testing the Procedure Generation pipeline.

Usage:
    python download_video.py <youtube_url> [options]

Examples:
    python download_video.py "https://www.youtube.com/watch?v=VIDEO_ID"
    python download_video.py "https://www.youtube.com/watch?v=VIDEO_ID" --name "widget-assembly"
    python download_video.py "https://www.youtube.com/watch?v=VIDEO_ID" --start 30 --end 120
    python download_video.py "https://www.youtube.com/watch?v=VIDEO_ID" --format mp4 --quality 720
"""

import argparse
import os
import sys
import subprocess


VIDEOS_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "videos")


def ensure_yt_dlp():
    """Check that yt-dlp is installed."""
    try:
        subprocess.run(["yt-dlp", "--version"], capture_output=True, check=True)
    except FileNotFoundError:
        print("yt-dlp is not installed. Install it with:")
        print("  pip install yt-dlp")
        sys.exit(1)


def download_video(url, name=None, start=None, end=None, fmt="mp4", quality="720"):
    """Download a YouTube video to the samples/videos/ directory."""
    os.makedirs(VIDEOS_DIR, exist_ok=True)

    # Build output template
    if name:
        safe_name = name.strip().replace(" ", "-").lower()
        output_template = os.path.join(VIDEOS_DIR, f"{safe_name}.%(ext)s")
    else:
        output_template = os.path.join(VIDEOS_DIR, "%(title)s.%(ext)s")

    # Prefer H.264 (avc1) over AV1 — Azure Video Indexer doesn't support AV1.
    # The format string tries H.264 first, then falls back to any codec.
    cmd = [
        "yt-dlp",
        "--format", (
            f"bestvideo[height<={quality}][vcodec~='^avc'][ext={fmt}]+bestaudio[ext=m4a]/"
            f"bestvideo[height<={quality}][vcodec~='^avc']+bestaudio/"
            f"bestvideo[height<={quality}][ext={fmt}]+bestaudio[ext=m4a]/"
            f"best[height<={quality}][ext={fmt}]/best"
        ),
        "--merge-output-format", fmt,
        "--output", output_template,
        "--no-playlist",
        "--restrict-filenames",
    ]

    # Time range (download section)
    if start is not None or end is not None:
        sections = []
        s = f"{start}" if start is not None else "0"
        e = f"{end}" if end is not None else "inf"
        sections.append(f"*{s}-{e}")
        cmd.extend(["--download-sections", sections[0]])
        # Force keyframes for accurate cuts
        cmd.append("--force-keyframes-at-cuts")

    cmd.append(url)

    print(f"Downloading to: {VIDEOS_DIR}")
    print(f"Command: {' '.join(cmd)}\n")

    result = subprocess.run(cmd)

    if result.returncode == 0:
        # List downloaded files
        print(f"\nDone! Videos in {VIDEOS_DIR}:")
        for f in sorted(os.listdir(VIDEOS_DIR)):
            if not f.startswith(".") and f != "README.md":
                size_mb = os.path.getsize(os.path.join(VIDEOS_DIR, f)) / (1024 * 1024)
                print(f"  {f} ({size_mb:.1f} MB)")
    else:
        print(f"\nDownload failed with exit code {result.returncode}")
        sys.exit(result.returncode)


def main():
    parser = argparse.ArgumentParser(
        description="Download YouTube videos for testing Procedure Generation"
    )
    parser.add_argument("url", help="YouTube video URL")
    parser.add_argument("--name", help="Custom filename (without extension)")
    parser.add_argument("--start", type=int, help="Start time in seconds")
    parser.add_argument("--end", type=int, help="End time in seconds")
    parser.add_argument("--format", dest="fmt", default="mp4", help="Video format (default: mp4)")
    parser.add_argument("--quality", default="720", help="Max video height (default: 720)")

    args = parser.parse_args()

    ensure_yt_dlp()
    download_video(args.url, args.name, args.start, args.end, args.fmt, args.quality)


if __name__ == "__main__":
    main()
