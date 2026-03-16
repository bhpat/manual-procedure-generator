"""Check the indexing status of videos in the pipeline.

Reads job metadata from Azure Blob Storage and optionally queries Video Indexer
directly for the real-time processing state.

Usage:
    # Show all indexing jobs
    python check_indexing_status.py --resource-group <your-resource-group>

    # Show a specific product
    python check_indexing_status.py --resource-group <your-resource-group> --product battery-terminal

    # Include live Video Indexer state (requires VI access)
    python check_indexing_status.py --resource-group <your-resource-group> --live

    # Verbose output
    python check_indexing_status.py --resource-group <your-resource-group> --live --verbose

Prerequisites:
    - az login (DefaultAzureCredential)
    - pip install azure-storage-blob azure-identity aiohttp
"""

import argparse
import asyncio
import json
import sys
from datetime import datetime, timezone

try:
    from azure.identity.aio import DefaultAzureCredential
    from azure.storage.blob.aio import BlobServiceClient
except ImportError as exc:
    raise SystemExit(
        f"Missing dependency: {getattr(exc, 'name', 'azure')}.\n"
        "Install with: pip install azure-storage-blob azure-identity aiohttp"
    ) from exc


# ── Colors ──────────────────────────────────────────────────────────────────

GREEN = "\033[92m"
YELLOW = "\033[93m"
RED = "\033[91m"
BLUE = "\033[94m"
CYAN = "\033[96m"
BOLD = "\033[1m"
RESET = "\033[0m"

STATUS_COLORS = {
    "completed": GREEN,
    "processing": YELLOW,
    "submitted": BLUE,
    "error": RED,
    "failed": RED,
}

VI_STATE_COLORS = {
    "Processed": GREEN,
    "Processing": YELLOW,
    "Uploaded": BLUE,
    "Failed": RED,
}


def color_status(status: str) -> str:
    c = STATUS_COLORS.get(status, RESET)
    return f"{c}{status}{RESET}"


def color_vi_state(state: str) -> str:
    c = VI_STATE_COLORS.get(state, RESET)
    return f"{c}{state}{RESET}"


def time_ago(iso_str: str) -> str:
    """Return a human-readable 'time ago' string from an ISO timestamp."""
    try:
        dt = datetime.fromisoformat(iso_str)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        delta = datetime.now(timezone.utc) - dt
        total_seconds = int(delta.total_seconds())
        if total_seconds < 60:
            return f"{total_seconds}s ago"
        elif total_seconds < 3600:
            return f"{total_seconds // 60}m ago"
        elif total_seconds < 86400:
            return f"{total_seconds // 3600}h ago"
        else:
            return f"{total_seconds // 86400}d ago"
    except (ValueError, TypeError):
        return iso_str or "N/A"


# ── Blob metadata ──────────────────────────────────────────────────────────

async def list_indexing_jobs(
    blob_service: BlobServiceClient,
    product_filter: str | None = None,
) -> list[dict]:
    """Download and parse all indexing job metadata blobs."""
    container = blob_service.get_container_client("metadata")
    jobs = []

    async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
        if product_filter:
            if product_filter not in blob.name:
                continue

        downloader = await container.download_blob(blob.name)
        content = await downloader.readall()
        try:
            job = json.loads(content)
            job["_blob_name"] = blob.name
            jobs.append(job)
        except json.JSONDecodeError:
            print(f"  {RED}Warning: Could not parse {blob.name}{RESET}")

    return jobs


# ── Video Indexer live status ───────────────────────────────────────────────

async def get_vi_live_state(
    credential: DefaultAzureCredential,
    subscription_id: str,
    resource_group: str,
    vi_account_name: str,
    video_id: str,
    verbose: bool = False,
) -> dict | None:
    """Query Video Indexer API directly for the real-time video state."""
    import aiohttp

    ARM_BASE = "https://management.azure.com"

    # Get ARM token
    token = await credential.get_token("https://management.azure.com/.default")
    arm_token = token.token
    arm_headers = {"Authorization": f"Bearer {arm_token}"}

    api_version = "2024-01-01"

    async with aiohttp.ClientSession() as session:
        # Resolve VI account
        url = (
            f"{ARM_BASE}/subscriptions/{subscription_id}"
            f"/resourceGroups/{resource_group}"
            f"/providers/Microsoft.VideoIndexer/accounts/{vi_account_name}"
            f"?api-version={api_version}"
        )
        async with session.get(url, headers=arm_headers) as resp:
            if resp.status >= 300:
                if verbose:
                    print(f"  {RED}Failed to resolve VI account: {resp.status}{RESET}")
                return None
            account_data = await resp.json()

        account_id = account_data["properties"]["accountId"]
        location = account_data["location"].lower().replace(" ", "")

        # Generate VI access token
        token_url = (
            f"{ARM_BASE}/subscriptions/{subscription_id}"
            f"/resourceGroups/{resource_group}"
            f"/providers/Microsoft.VideoIndexer/accounts/{vi_account_name}"
            f"/generateAccessToken?api-version={api_version}"
        )
        body = {"permissionType": "Reader", "scope": "Account"}
        async with session.post(
            token_url,
            headers={**arm_headers, "Content-Type": "application/json"},
            json=body,
        ) as resp:
            if resp.status >= 300:
                if verbose:
                    print(f"  {RED}Failed to get VI token: {resp.status}{RESET}")
                return None
            vi_token = (await resp.json()).get("accessToken")

        # Query video state
        vi_url = (
            f"https://api.videoindexer.ai/{location}/Accounts/{account_id}"
            f"/Videos/{video_id}/Index"
        )
        async with session.get(vi_url, params={"accessToken": vi_token}) as resp:
            if resp.status >= 300:
                if verbose:
                    text = await resp.text()
                    print(f"  {RED}VI API error ({resp.status}): {text[:200]}{RESET}")
                return None
            return await resp.json()


# ── Display ─────────────────────────────────────────────────────────────────

def print_job(job: dict, vi_data: dict | None = None, verbose: bool = False):
    """Print a formatted summary of an indexing job."""
    product_id = job.get("productId", "unknown")
    status = job.get("status", "unknown")
    created = job.get("createdAt", "")
    updated = job.get("updatedAt", "")
    source = job.get("source", {})
    vi = job.get("videoIndexer", {})
    blob_name = source.get("blobName", "N/A")
    size_mb = source.get("sizeBytes", 0) / (1024 * 1024)

    print(f"\n  {BOLD}{CYAN}{product_id}{RESET}")
    print(f"  {'─' * 50}")
    print(f"  Status:      {color_status(status)}")
    print(f"  Source:      {blob_name} ({size_mb:.1f} MB)")
    print(f"  Created:     {time_ago(created)} ({created})")
    print(f"  Updated:     {time_ago(updated)} ({updated})")

    if vi.get("submitted"):
        print(f"  VI Video ID: {vi.get('videoId', 'N/A')}")
        print(f"  VI Account:  {vi.get('accountName', 'N/A')}")
        print(f"  VI State:    {color_vi_state(vi.get('processingState', 'N/A'))}")
        print(f"  Submitted:   {time_ago(vi.get('submittedAt', ''))}")
        print(f"  Last Check:  {time_ago(vi.get('lastCheckedAt', ''))}")

    if vi_data:
        vi_state = vi_data.get("state", "N/A")
        progress = vi_data.get("processingProgress", "N/A")
        duration = vi_data.get("durationInSeconds", "N/A")
        name = vi_data.get("name", "N/A")

        print(f"\n  {BOLD}Live Video Indexer Status:{RESET}")
        print(f"  VI Name:     {name}")
        print(f"  VI State:    {color_vi_state(vi_state)}")

        if progress and progress != "N/A":
            print(f"  Progress:    {progress}")
        if duration and duration != "N/A":
            print(f"  Duration:    {duration}s")

        if "videos" in vi_data and vi_data["videos"]:
            insights = vi_data["videos"][0].get("insights")
            if insights and isinstance(insights, dict):
                transcript = len(insights.get("transcript") or [])
                shots = len(insights.get("shots") or [])
                scenes = len(insights.get("scenes") or [])
                print(f"  Transcript:  {transcript} lines")
                print(f"  Shots:       {shots}")
                print(f"  Scenes:      {scenes}")
            elif vi_state != "Failed":
                print(f"  {YELLOW}(no insights available yet){RESET}")

        if vi_state == "Failed":
            failure = vi_data.get("failureCode", "")
            failure_msg = vi_data.get("failureMessage", "")
            # Also check at the video level for failure details
            if "videos" in vi_data and vi_data["videos"]:
                vid = vi_data["videos"][0]
                failure = failure or vid.get("failureCode", "")
                failure_msg = failure_msg or vid.get("failureMessage", "")
            if failure or failure_msg:
                print(f"  {RED}Failure:    {failure} — {failure_msg}{RESET}")
            else:
                print(f"  {RED}Failure:    (no failure details available){RESET}")

        if vi_state == "Processed" and status == "processing":
            print(f"\n  {YELLOW}⚠ VI finished but job metadata still shows 'processing'.")
            print(f"    The segment job may not have been triggered.{RESET}")
            print(f"    Run: az containerapp job start --name job-segment-<base_name> --resource-group <rg>")

    if verbose:
        print(f"\n  {BOLD}Raw metadata:{RESET}")
        print(f"  {json.dumps(job, indent=2)}")


# ── Main ────────────────────────────────────────────────────────────────────

async def run(args: argparse.Namespace):
    credential = DefaultAzureCredential()

    try:
        # Discover storage account
        import aiohttp

        token = await credential.get_token("https://management.azure.com/.default")
        arm_token = token.token

        # List storage accounts in the RG to find the main one
        sub_id = args.subscription_id
        if not sub_id:
            # Try to get from az CLI
            import subprocess
            result = subprocess.run(
                ["az", "account", "show", "--query", "id", "-o", "tsv"],
                capture_output=True, text=True,
            )
            sub_id = result.stdout.strip()
            if not sub_id:
                print(f"{RED}Could not determine subscription ID. Pass --subscription-id.{RESET}")
                return 1

        # Find the main storage account (st* not stdiag* not sttfstate* not stvi*)
        url = (
            f"https://management.azure.com/subscriptions/{sub_id}"
            f"/resourceGroups/{args.resource_group}"
            f"/providers/Microsoft.Storage/storageAccounts?api-version=2023-05-01"
        )
        async with aiohttp.ClientSession() as session:
            async with session.get(url, headers={"Authorization": f"Bearer {arm_token}"}) as resp:
                if resp.status >= 300:
                    print(f"{RED}Failed to list storage accounts: {resp.status}{RESET}")
                    return 1
                sa_list = (await resp.json()).get("value", [])

        # Pick the main storage account (not diag, not tfstate, not vi)
        storage_account = None
        for sa in sa_list:
            name = sa["name"]
            if not any(prefix in name for prefix in ["diag", "tfstate", "stvi"]):
                storage_account = name
                break

        if not storage_account:
            print(f"{RED}Could not find main storage account in {args.resource_group}{RESET}")
            return 1

        print(f"{BOLD}=== Indexing Job Status ==={RESET}")
        print(f"Resource Group:  {args.resource_group}")
        print(f"Storage Account: {storage_account}")
        if args.product:
            print(f"Filter:          {args.product}")

        blob_url = f"https://{storage_account}.blob.core.windows.net"
        blob_service = BlobServiceClient(blob_url, credential=credential)

        try:
            jobs = await list_indexing_jobs(blob_service, args.product)

            if not jobs:
                print(f"\n{YELLOW}No indexing jobs found.{RESET}")
                return 0

            # Sort: processing first, then by updated time
            status_order = {"processing": 0, "submitted": 1, "error": 2, "completed": 3}
            jobs.sort(key=lambda j: (status_order.get(j.get("status", ""), 99), j.get("updatedAt", "")))

            # Summary
            by_status = {}
            for j in jobs:
                s = j.get("status", "unknown")
                by_status[s] = by_status.get(s, 0) + 1

            summary_parts = [f"{color_status(s)}: {count}" for s, count in by_status.items()]
            print(f"Jobs:            {len(jobs)} ({', '.join(summary_parts)})")

            # Query live VI state if requested
            vi_results = {}
            if args.live:
                print(f"\n{BOLD}Querying Video Indexer for live status...{RESET}")
                for job in jobs:
                    vi = job.get("videoIndexer", {})
                    video_id = vi.get("videoId")
                    vi_account = vi.get("accountName")
                    if video_id and vi_account:
                        vi_data = await get_vi_live_state(
                            credential, sub_id, args.resource_group,
                            vi_account, video_id, args.verbose,
                        )
                        if vi_data:
                            vi_results[video_id] = vi_data

            for job in jobs:
                vi_id = job.get("videoIndexer", {}).get("videoId")
                print_job(job, vi_results.get(vi_id), args.verbose)

            print()
            return 0

        finally:
            await blob_service.close()

    finally:
        await credential.close()


def main():
    parser = argparse.ArgumentParser(
        description="Check the status of video indexing jobs in the pipeline"
    )
    parser.add_argument(
        "--resource-group", "-g", required=True,
        help="Azure resource group name (e.g. rg-procgen-dev-<suffix>)",
    )
    parser.add_argument(
        "--product", "-p",
        help="Filter by product ID (partial match)",
    )
    parser.add_argument(
        "--subscription-id", "-s",
        help="Azure subscription ID (auto-detected from az login if omitted)",
    )
    parser.add_argument(
        "--live", "-l", action="store_true",
        help="Query Video Indexer API for real-time processing state",
    )
    parser.add_argument(
        "--verbose", "-v", action="store_true",
        help="Show raw metadata JSON",
    )

    args = parser.parse_args()
    sys.exit(asyncio.run(run(args)))


if __name__ == "__main__":
    main()
