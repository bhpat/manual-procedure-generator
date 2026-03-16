#!/usr/bin/env python3
"""Build a Microsoft Teams app package.

Creates a zip in artifacts/teams-packages/ with the bot ID and domain
substituted into the manifest. The app name comes from manifest.json
as-is — edit it there to change the display name in Teams.
"""

from __future__ import annotations

import argparse
import json
import shutil
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


REQUIRED_FILES = ("manifest.json", "color.png", "outline.png")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Build Teams app package zip")
    parser.add_argument(
        "--output-dir",
        default="../../artifacts/teams-packages",
        help="Output directory for zip artifacts (absolute or relative to this script).",
    )
    parser.add_argument(
        "--filename",
        default="manual-procedure-generator.zip",
        help="Output zip filename.",
    )
    parser.add_argument(
        "--bot-domain",
        required=True,
        help="Bot App Service domain (e.g. app-copilot-procgen-dev-<suffix>.azurewebsites.net).",
    )
    parser.add_argument(
        "--bot-id",
        required=True,
        help="Microsoft App ID (managed identity client ID) for the bot.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()

    script_dir = Path(__file__).resolve().parent

    for filename in REQUIRED_FILES:
        if not (script_dir / filename).exists():
            raise FileNotFoundError(f"Required file missing: {filename}")

    output_dir = Path(args.output_dir)
    if not output_dir.is_absolute():
        output_dir = (script_dir / output_dir).resolve()
    output_dir.mkdir(parents=True, exist_ok=True)

    zip_path = output_dir / args.filename

    manifest_path = script_dir / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    # Substitute bot-specific values (name stays as-is from manifest.json)
    bot_domain = args.bot_domain
    bot_id = args.bot_id
    bot_url = f"https://{bot_domain}"

    manifest["id"] = bot_id
    manifest["developer"]["websiteUrl"] = bot_url
    manifest["developer"]["privacyUrl"] = f"{bot_url}/privacy"
    manifest["developer"]["termsOfUseUrl"] = f"{bot_url}/terms"
    manifest["bots"][0]["botId"] = bot_id
    manifest["validDomains"] = [bot_domain, "token.botframework.com"]

    with tempfile.TemporaryDirectory(prefix="teams-package-") as temp_dir:
        staging_dir = Path(temp_dir)
        (staging_dir / "manifest.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )
        shutil.copy2(script_dir / "color.png", staging_dir / "color.png")
        shutil.copy2(script_dir / "outline.png", staging_dir / "outline.png")

        with ZipFile(zip_path, "w", compression=ZIP_DEFLATED) as zf:
            for filename in REQUIRED_FILES:
                zf.write(staging_dir / filename, arcname=filename)

    print("Created Teams package:")
    print(zip_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
