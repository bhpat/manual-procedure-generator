"""Diagnose Video Indexer connectivity and check submitted video IDs."""

import asyncio
import json
import sys
import os

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from video_indexer_pipeline import VideoIndexerClient, vprint


async def main():
    rg = os.environ.get("RESOURCE_GROUP", "")
    sub = os.environ.get("AZURE_SUBSCRIPTION_ID", "")

    if not rg or not sub:
        print("Set RESOURCE_GROUP and AZURE_SUBSCRIPTION_ID env vars first.")
        return

    print(f"Subscription: {sub}")
    print(f"Resource Group: {rg}")

    client = VideoIndexerClient.from_azure(
        subscription_id=sub,
        resource_group=rg,
        verbose=True,
    )

    print(f"\nResolved VI account: {client.account_name}")
    print(f"  account_id:       {client.account_id}")
    print(f"  location:         {client.account_location}")
    print(f"  base_url:         {client.base_url}")

    # Try listing videos in the account
    import aiohttp
    list_url = f"{client.base_url}/Videos"
    params = {"accessToken": client.access_token, "pageSize": "25"}

    async with aiohttp.ClientSession() as session:
        async with session.get(list_url, params=params) as resp:
            text = await resp.text()
            print(f"\nList Videos response ({resp.status}):")
            if resp.status < 300:
                data = json.loads(text)
                results = data.get("results", [])
                print(f"  Total videos in account: {len(results)}")
                for v in results:
                    print(f"  - id={v.get('id')}, name={v.get('name')}, state={v.get('state')}")
            else:
                print(f"  Error: {text[:500]}")

    # Check the specific video IDs from manifests
    video_ids = ["t9pjtoqok2", "2y9l2hv7ei"]
    for vid in video_ids:
        print(f"\nChecking videoId={vid}:")
        try:
            state = await client.get_video_state(vid)
            print(f"  state={state.get('state')}, name={state.get('name')}")
        except Exception as e:
            print(f"  ERROR: {e}")


if __name__ == "__main__":
    asyncio.run(main())
