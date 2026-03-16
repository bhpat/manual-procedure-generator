"""Migrate containers between storage accounts using Entra ID auth.

One-off utility to reorganize containers created by Video Indexer and
Azure diagnostics into their dedicated storage accounts.

Usage:
    1. Set SOURCE_ACCOUNT, VI_ACCOUNT, and DIAG_ACCOUNT below.
    2. Populate the MIGRATIONS dict with your container names (list them
       with `az storage container list --account-name <name> --auth-mode login`).
    3. Run:  python migrate_containers.py

Requires: az login, azure-storage-blob, azure-identity
"""

import asyncio
import sys

from azure.identity.aio import DefaultAzureCredential
from azure.storage.blob.aio import BlobServiceClient

# TODO: set these to your actual storage account names
SOURCE_ACCOUNT = ""  # e.g. "stprocgendev<suffix>"
VI_ACCOUNT = ""      # e.g. "stviprocgendev<suffix>"
DIAG_ACCOUNT = ""    # e.g. "stdiagprocgendev<suffix>"

# Container -> destination account mapping
# Populate with your VI-created containers (pattern: *-encoded-*, *-input-*)
# and diagnostic containers (pattern: insights-*)
MIGRATIONS: dict[str, str] = {
    # Example VI encoded/input containers -> VI storage account
    # "<vi-prefix>-encoded-<hash>": VI_ACCOUNT,
    # "<vi-prefix>-input-<hash>":   VI_ACCOUNT,
    # Diagnostic containers -> diag storage account
    # "insights-logs-auditevent": DIAG_ACCOUNT,
    # "insights-metrics-pt1m":    DIAG_ACCOUNT,
}


async def copy_container(
    source_client: BlobServiceClient,
    dest_client: BlobServiceClient,
    container_name: str,
) -> int:
    """Copy all blobs from source container to destination. Returns blob count."""
    source_container = source_client.get_container_client(container_name)
    dest_container = dest_client.get_container_client(container_name)

    # Create destination container if it doesn't exist
    try:
        await dest_container.create_container()
        print(f"  Created container '{container_name}' in destination")
    except Exception as e:
        if "ContainerAlreadyExists" in str(e):
            pass
        else:
            raise

    count = 0
    async for blob in source_container.list_blobs():
        blob_name = blob.name
        source_blob = source_container.get_blob_client(blob_name)
        dest_blob = dest_container.get_blob_client(blob_name)

        # Download from source and upload to destination
        download = await source_blob.download_blob()
        data = await download.readall()

        content_settings = None
        if blob.content_settings:
            from azure.storage.blob import ContentSettings
            content_settings = ContentSettings(
                content_type=blob.content_settings.content_type,
                content_encoding=blob.content_settings.content_encoding,
            )

        await dest_blob.upload_blob(data, overwrite=True, content_settings=content_settings)
        count += 1

        if count % 10 == 0:
            print(f"    ... copied {count} blobs")

    return count


async def main():
    credential = DefaultAzureCredential()

    # Build BlobServiceClients for source + each unique destination
    source_client = BlobServiceClient(
        account_url=f"https://{SOURCE_ACCOUNT}.blob.core.windows.net",
        credential=credential,
    )

    dest_accounts = set(MIGRATIONS.values())
    dest_clients = {}
    for acct in dest_accounts:
        dest_clients[acct] = BlobServiceClient(
            account_url=f"https://{acct}.blob.core.windows.net",
            credential=credential,
        )

    try:
        total_blobs = 0
        total_containers = 0

        for container_name, dest_account in MIGRATIONS.items():
            print(f"\n[{container_name}] -> {dest_account}")
            try:
                count = await copy_container(
                    source_client, dest_clients[dest_account], container_name
                )
                total_blobs += count
                total_containers += 1
                print(f"  Done: {count} blobs copied")
            except Exception as e:
                print(f"  ERROR: {e}", file=sys.stderr)

        print(f"\n=== Migration complete: {total_containers} containers, {total_blobs} blobs ===")

        # Ask about deletion
        answer = input(f"\nDelete source containers from {SOURCE_ACCOUNT}? (yes/no): ").strip().lower()
        if answer == "yes":
            for container_name in MIGRATIONS:
                try:
                    await source_client.delete_container(container_name)
                    print(f"  Deleted {container_name} from {SOURCE_ACCOUNT}")
                except Exception as e:
                    print(f"  Failed to delete {container_name}: {e}", file=sys.stderr)
            print("Source containers deleted.")
        else:
            print(f"Skipped deletion. Source containers remain in {SOURCE_ACCOUNT}.")

    finally:
        await source_client.close()
        for c in dest_clients.values():
            await c.close()
        await credential.close()


if __name__ == "__main__":
    asyncio.run(main())
