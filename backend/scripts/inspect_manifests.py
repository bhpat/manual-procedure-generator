"""Quick script to inspect indexing-job manifests in blob storage."""

import asyncio
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from azure.identity.aio import DefaultAzureCredential
from azure.storage.blob.aio import BlobServiceClient

from config import Config


async def main():
    endpoint = (Config.STORAGE_BLOB_ENDPOINT or "").strip().rstrip("/")
    if not endpoint:
        name = Config.STORAGE_ACCOUNT_NAME
        endpoint = f"https://{name}.blob.core.windows.net"

    print(f"Storage endpoint: {endpoint}")
    cred = DefaultAzureCredential()
    svc = BlobServiceClient(account_url=endpoint, credential=cred)

    try:
        container = svc.get_container_client(Config.METADATA_CONTAINER)

        print("\n=== Indexing Job Manifests ===")
        async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
            bc = container.get_blob_client(blob.name)
            data = await (await bc.download_blob()).readall()
            m = json.loads(data)
            vi = m.get("videoIndexer", {})
            print(f"\n{blob.name}:")
            print(f"  status:      {m.get('status', '')}")
            print(f"  productId:   {m.get('productId', '')}")
            print(f"  videoId:     {vi.get('videoId', '')}")
            print(f"  accountName: {vi.get('accountName', '')}")
            print(f"  submittedAt: {vi.get('submittedAt', '')}")

        print("\n=== Procedure Documents ===")
        async for blob in container.list_blobs(name_starts_with="procedures/"):
            print(f"  {blob.name}")

    finally:
        await svc.close()
        await cred.close()


if __name__ == "__main__":
    asyncio.run(main())
