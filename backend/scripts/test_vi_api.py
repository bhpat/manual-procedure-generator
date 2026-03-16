"""Test different Video Indexer API call patterns for individual video access."""

import asyncio
import json
import os
import sys

import aiohttp

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from video_indexer_pipeline import VideoIndexerClient


async def main():
    rg = os.environ.get("RESOURCE_GROUP", "")
    sub = os.environ.get("AZURE_SUBSCRIPTION_ID", "")

    client = VideoIndexerClient.from_azure(
        subscription_id=sub,
        resource_group=rg,
        verbose=False,
    )

    video_id = "t9pjtoqok2"
    base = client.base_url
    token = client.access_token

    tests = [
        ("GET /Videos/{id} (query token)", "GET",
         f"{base}/Videos/{video_id}", {"accessToken": token}, None),
        ("GET /Videos/{id} (header token)", "GET",
         f"{base}/Videos/{video_id}", {}, {"Authorization": f"Bearer {token}"}),
        ("GET /Videos/{id}/Index (query token)", "GET",
         f"{base}/Videos/{video_id}/Index", {"accessToken": token}, None),
        ("GET /Videos/{id}/Index (header token)", "GET",
         f"{base}/Videos/{video_id}/Index", {}, {"Authorization": f"Bearer {token}"}),
        ("GET /Videos/{id}?accessToken (no extra params)", "GET",
         f"{base}/Videos/{video_id}?accessToken={token}", {}, None),
        ("GET /Videos (list, filter id)", "GET",
         f"{base}/Videos", {"accessToken": token, "pageSize": "5"}, None),
    ]

    async with aiohttp.ClientSession() as session:
        for label, method, url, params, headers in tests:
            try:
                async with session.request(method, url, params=params or None, headers=headers or None) as resp:
                    text = await resp.text()
                    status = resp.status
                    if status < 300:
                        data = json.loads(text)
                        # Truncate for readability
                        if isinstance(data, dict):
                            keys = list(data.keys())[:10]
                            print(f"  OK ({status}): keys={keys}")
                        elif isinstance(data, list):
                            print(f"  OK ({status}): list[{len(data)}]")
                        else:
                            print(f"  OK ({status}): {str(data)[:200]}")
                    else:
                        print(f"  FAIL ({status}): {text[:200]}")
            except Exception as e:
                print(f"  ERROR: {e}")
            print(f"  [{label}]")
            print()


if __name__ == "__main__":
    asyncio.run(main())
