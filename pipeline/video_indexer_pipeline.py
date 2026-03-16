"""Video indexing pipeline using deployed Azure Video Indexer resource.

Behavior:
- Scan `raw-videos` container for uploaded videos
- Create or update indexing job manifests under `metadata/indexing-jobs/`
- Submit videos to Azure Video Indexer using the deployed account
- Persist `videoId`, status, and submission timestamps

Ingest modes:
- `blob-url` (existing): pass a blob URL + SAS to Video Indexer
- `direct-upload` (SAS-free): read blob bytes with RBAC and upload file directly

Prereqs:
- Azure identity available (Managed Identity in cloud, `az login` or
  `DefaultAzureCredential` locally)
- Subscription context available (or pass `--subscription-id`)
- Storage account RBAC access via Managed Identity / Entra ID
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import re
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import aiohttp
from azure.identity.aio import DefaultAzureCredential
from azure.storage.blob import BlobSasPermissions, generate_blob_sas
from azure.storage.blob.aio import BlobServiceClient
from openai import AsyncAzureOpenAI

from config import Config

logger = logging.getLogger(__name__)

VIDEO_EXTENSIONS = (".mp4", ".mov", ".avi", ".wmv", ".mkv", ".webm")


@dataclass(frozen=True)
class RawVideo:
    blob_name: str
    size_bytes: int
    etag: str | None


@dataclass(frozen=True)
class StepRange:
    start_seconds: float
    end_seconds: float
    title: str
    description: str


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


ARM_BASE_URL = "https://management.azure.com"
ARM_SCOPE = "https://management.azure.com/.default"


async def arm_request(
    credential: DefaultAzureCredential,
    method: str,
    url: str,
    body: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Make an authenticated ARM REST API request using DefaultAzureCredential.

    Replaces all `az rest` / `run_az_json` subprocess calls so the pipeline
    can run on any Azure compute target with managed identity (no az CLI).
    """
    token = await credential.get_token(ARM_SCOPE)
    headers = {
        "Authorization": f"Bearer {token.token}",
        "Content-Type": "application/json",
    }
    async with aiohttp.ClientSession() as session:
        kwargs: dict[str, Any] = {"headers": headers}
        if body is not None:
            kwargs["json"] = body
        async with session.request(method, url, **kwargs) as response:
            text = await response.text()
            if response.status >= 300:
                raise RuntimeError(
                    f"ARM request failed ({response.status} {method} {url}): {text[:500]}"
                )
            if not text.strip():
                return {}
            return json.loads(text)


def normalize_vi_location(location: str) -> str:
    return location.lower().replace(" ", "")


def vprint(enabled: bool, message: str) -> None:
    if enabled:
        print(f"[verbose] {message}")


class VideoIndexerClient:
    def __init__(
        self,
        account_name: str,
        account_id: str,
        account_location: str,
        access_token: str,
        verbose: bool = False,
    ):
        self.account_name = account_name
        self.account_id = account_id
        self.account_location = account_location
        self.access_token = access_token
        self.verbose = verbose
        self.base_url = (
            f"https://api.videoindexer.ai/{normalize_vi_location(account_location)}/Accounts/{account_id}"
        )

    @classmethod
    async def from_azure(
        cls,
        credential: DefaultAzureCredential,
        subscription_id: str,
        resource_group: str,
        account_name: str | None = None,
        verbose: bool = False,
    ) -> "VideoIndexerClient":
        """Resolve Video Indexer account details and generate an access token.

        Uses async ARM REST calls via DefaultAzureCredential — no az CLI required.
        """
        api_version = await cls._resolve_accounts_api_version(credential, subscription_id)
        vprint(verbose, f"Video Indexer API version: {api_version}")
        account = await cls._resolve_account(
            credential,
            subscription_id,
            resource_group,
            account_name,
            api_version,
        )
        resolved_name = account["name"]
        resolved_location = account["location"]
        resolved_account_id = account["properties"]["accountId"]

        token = await cls._generate_access_token(
            credential=credential,
            subscription_id=subscription_id,
            resource_group=resource_group,
            account_name=resolved_name,
            api_version=api_version,
        )
        vprint(verbose, f"Resolved Video Indexer account: {resolved_name} ({resolved_location})")

        return cls(
            account_name=resolved_name,
            account_id=resolved_account_id,
            account_location=resolved_location,
            access_token=token,
            verbose=verbose,
        )

    @staticmethod
    async def _resolve_accounts_api_version(
        credential: DefaultAzureCredential,
        subscription_id: str,
    ) -> str:
        """Query the ARM provider API for the latest stable VI API version."""
        url = (
            f"{ARM_BASE_URL}/subscriptions/{subscription_id}"
            f"/providers/Microsoft.VideoIndexer?api-version=2021-04-01"
        )
        try:
            provider = await arm_request(credential, "GET", url)
            resource_types = provider.get("resourceTypes") or []
            for rt in resource_types:
                if rt.get("resourceType", "").lower() == "accounts":
                    versions = rt.get("apiVersions") or []
                    stable = [v for v in versions if "preview" not in v.lower()]
                    candidates = stable or versions
                    if candidates:
                        return candidates[0]
        except Exception:
            pass
        return "2024-01-01"

    @staticmethod
    async def _resolve_account(
        credential: DefaultAzureCredential,
        subscription_id: str,
        resource_group: str,
        account_name: str | None,
        api_version: str,
    ) -> dict[str, Any]:
        """Resolve VI account by name (or auto-discover the first one in the RG)."""
        resolved_name = account_name
        if not resolved_name:
            # List all VI accounts in the resource group
            url = (
                f"{ARM_BASE_URL}/subscriptions/{subscription_id}"
                f"/resourceGroups/{resource_group}"
                f"/providers/Microsoft.VideoIndexer/accounts"
                f"?api-version={api_version}"
            )
            result = await arm_request(credential, "GET", url)
            accounts = result.get("value") or []
            if not accounts:
                raise RuntimeError(
                    f"No Video Indexer account found in resource group '{resource_group}'."
                )
            resolved_name = accounts[0]["name"]

        url = (
            f"{ARM_BASE_URL}/subscriptions/{subscription_id}"
            f"/resourceGroups/{resource_group}"
            f"/providers/Microsoft.VideoIndexer/accounts/{resolved_name}"
            f"?api-version={api_version}"
        )
        return await arm_request(credential, "GET", url)

    @staticmethod
    async def _generate_access_token(
        credential: DefaultAzureCredential,
        subscription_id: str,
        resource_group: str,
        account_name: str,
        api_version: str,
    ) -> str:
        """Generate a Video Indexer access token via the ARM API."""
        url = (
            f"{ARM_BASE_URL}/subscriptions/{subscription_id}"
            f"/resourceGroups/{resource_group}"
            f"/providers/Microsoft.VideoIndexer/accounts/{account_name}"
            f"/generateAccessToken?api-version={api_version}"
        )
        body = {"permissionType": "Contributor", "scope": "Account"}
        token_payload = await arm_request(credential, "POST", url, body=body)

        access_token = token_payload.get("accessToken")
        if not access_token:
            raise RuntimeError("Video Indexer access token was not returned by ARM API.")
        return access_token

    async def submit_video(
        self,
        video_name: str,
        video_url: str,
        external_id: str,
        language: str = "English",
        callback_url: str = "",
    ) -> str:
        params = {
            "accessToken": self.access_token,
            "name": video_name,
            "videoUrl": video_url,
            "privacy": "Private",
            "language": language,
            "externalId": external_id,
        }
        if callback_url:
            params["callbackUrl"] = callback_url
        submit_url = f"{self.base_url}/Videos"
        vprint(self.verbose, f"Submitting by URL: name={video_name}, externalId={external_id}")

        async with aiohttp.ClientSession() as session:
            async with session.post(submit_url, params=params) as response:
                payload_text = await response.text()
                if response.status >= 300:
                    raise RuntimeError(
                        f"Video Indexer submit failed ({response.status}): {payload_text}"
                    )

                try:
                    payload = json.loads(payload_text)
                except json.JSONDecodeError:
                    payload = {"id": payload_text.strip('"')}

                video_id = payload.get("id")
                if not video_id:
                    raise RuntimeError(
                        f"Video Indexer submit response missing id: {payload_text}"
                    )
                vprint(self.verbose, f"Video submitted by URL: videoId={video_id}")
                return video_id

    async def upload_video_file(
        self,
        video_name: str,
        filename: str,
        content: bytes,
        external_id: str,
        language: str = "English",
        callback_url: str = "",
    ) -> str:
        params = {
            "accessToken": self.access_token,
            "name": video_name,
            "privacy": "Private",
            "language": language,
            "externalId": external_id,
        }
        if callback_url:
            params["callbackUrl"] = callback_url
        submit_url = f"{self.base_url}/Videos"
        vprint(self.verbose, f"Submitting direct upload: name={video_name}, bytes={len(content)}")

        form = aiohttp.FormData()
        form.add_field(
            name="file",
            value=content,
            filename=filename,
            content_type="application/octet-stream",
        )

        async with aiohttp.ClientSession() as session:
            async with session.post(submit_url, params=params, data=form) as response:
                payload_text = await response.text()
                if response.status >= 300:
                    raise RuntimeError(
                        f"Video Indexer direct upload failed ({response.status}): {payload_text}"
                    )

                try:
                    payload = json.loads(payload_text)
                except json.JSONDecodeError:
                    payload = {"id": payload_text.strip('"')}

                video_id = payload.get("id")
                if not video_id:
                    raise RuntimeError(
                        f"Video Indexer direct upload response missing id: {payload_text}"
                    )
                vprint(self.verbose, f"Video submitted by direct upload: videoId={video_id}")
                return video_id

    async def get_video_state(self, video_id: str) -> dict[str, Any]:
        """Get video state via the Index endpoint (the bare /Videos/{id} route
        returns 404 on some VI account configurations)."""
        params = {
            "accessToken": self.access_token,
        }
        url = f"{self.base_url}/Videos/{video_id}/Index"
        vprint(self.verbose, f"Checking state for videoId={video_id}")
        async with aiohttp.ClientSession() as session:
            async with session.get(url, params=params) as response:
                payload_text = await response.text()
                if response.status >= 300:
                    raise RuntimeError(
                        f"Video state lookup failed ({response.status}): {payload_text}"
                    )
                return json.loads(payload_text)

    async def get_video_index(self, video_id: str) -> dict[str, Any]:
        params = {
            "accessToken": self.access_token,
        }
        url = f"{self.base_url}/Videos/{video_id}/Index"
        vprint(self.verbose, f"Fetching index for videoId={video_id}")
        async with aiohttp.ClientSession() as session:
            async with session.get(url, params=params) as response:
                payload_text = await response.text()
                if response.status >= 300:
                    raise RuntimeError(
                        f"Video index lookup failed ({response.status}): {payload_text}"
                    )
                return json.loads(payload_text)


class IndexingPipeline:
    def __init__(
        self,
        subscription_id: str,
        resource_group: str,
        vi_account_name: str | None,
        ingest_mode: str,
        verbose: bool,
        dry_run: bool = False,
        wait: bool = False,
        force_resegment: bool = False,
        callback_url: str = "",
        segment_only: bool = False,
    ):
        self._subscription_id = subscription_id
        self._resource_group = resource_group
        self._vi_account_name = vi_account_name
        self._ingest_mode = ingest_mode
        self._verbose = verbose
        self._dry_run = dry_run
        self._wait = wait
        self._force_resegment = force_resegment
        self._callback_url = callback_url
        self._segment_only = segment_only

        self._credential = DefaultAzureCredential()

        # Storage and VI client are initialized in initialize() (async)
        self._storage_account_name: str = ""
        self._storage_blob_endpoint: str = ""
        self._blob_service: BlobServiceClient | None = None
        self._vi_client: VideoIndexerClient | None = None

    async def initialize(self) -> None:
        """Async initialization — resolve storage details and VI client.

        Must be called before run(). Separated from __init__ because these
        operations are async (ARM API calls via DefaultAzureCredential).
        """
        (
            self._storage_account_name,
            self._storage_blob_endpoint,
        ) = await self._resolve_storage_details()
        vprint(
            self._verbose,
            f"Resolved storage account: {self._storage_account_name} ({self._storage_blob_endpoint})",
        )

        self._blob_service = BlobServiceClient(
            account_url=self._storage_blob_endpoint,
            credential=self._credential,
        )

        self._vi_client = await VideoIndexerClient.from_azure(
            credential=self._credential,
            subscription_id=self._subscription_id,
            resource_group=self._resource_group,
            account_name=self._vi_account_name,
            verbose=self._verbose,
        )

    async def run(self) -> None:
        print(
            f"Using Video Indexer account: {self._vi_client.account_name}"
            f" ({self._vi_client.account_location})"
        )
        print(
            f"Using Storage account: {self._storage_account_name}"
            f" ({self._storage_blob_endpoint})"
        )
        print(f"Ingest mode: {self._ingest_mode}")

        if self._segment_only:
            print("Mode: segment-only (skipping submission)")
            poll_stats, poll_errors = await self._poll_indexing_jobs()
            segment_stats, segment_errors = await self._segment_completed_jobs()
            print(
                "polling: "
                f"checked={poll_stats['checked']}, "
                f"completed={poll_stats['completed']}, "
                f"processing={poll_stats['processing']}"
            )
            print(
                "segmentation: "
                f"checked={segment_stats['checked']}, "
                f"generated={segment_stats['generated']}, "
                f"skipped_existing={segment_stats['skipped_existing']}, "
                f"errors={segment_stats['errors']}"
            )
            if segment_errors:
                print("segmentation errors:")
                for entry in segment_errors[:10]:
                    print(f"- {entry}")
            return

        raw_videos = await self._list_raw_videos()
        submitted = 0
        skipped = 0

        for video in raw_videos:
            manifest_name = self._job_manifest_name(video.blob_name)
            existing = await self._read_metadata_blob(manifest_name)
            if existing and existing.get("status") in {"submitted", "processing", "completed"}:
                skipped += 1
                continue

            manifest = self._build_job_manifest(video)
            vprint(self._verbose, f"Processing blob: {video.blob_name} ({video.size_bytes} bytes)")

            if self._dry_run:
                print(f"[dry-run] would submit: {video.blob_name}")
                continue

            video_name = self._video_name_from_blob(video.blob_name)
            if self._ingest_mode == "direct-upload":
                content = await self._download_raw_video_bytes(video.blob_name)
                vprint(self._verbose, f"Downloaded blob bytes for direct upload: {video.blob_name}")
                video_id = await self._vi_client.upload_video_file(
                    video_name=video_name,
                    filename=video.blob_name.split("/")[-1],
                    content=content,
                    external_id=video.blob_name,
                    callback_url=self._callback_url,
                )
            else:
                video_sas_url = await self._generate_blob_read_sas(video.blob_name)
                vprint(self._verbose, f"Generated blob URL for upload: {video.blob_name}")
                video_id = await self._vi_client.submit_video(
                    video_name=video_name,
                    video_url=video_sas_url,
                    external_id=video.blob_name,
                    callback_url=self._callback_url,
                )

            manifest["status"] = "submitted"
            manifest["updatedAt"] = utc_now_iso()
            manifest["videoIndexer"]["submitted"] = True
            manifest["videoIndexer"]["videoId"] = video_id
            manifest["videoIndexer"]["submittedAt"] = utc_now_iso()
            manifest["videoIndexer"]["accountName"] = self._vi_client.account_name
            manifest["videoIndexer"]["accountLocation"] = self._vi_client.account_location

            await self._write_metadata_json(manifest_name, manifest)
            submitted += 1
            print(f"submitted: {video.blob_name} -> videoId={video_id}")

        poll_stats, poll_errors = await self._poll_indexing_jobs()

        if self._callback_url:
            # When a callback URL is set, VI will notify us when done.
            # No need to block — the callback triggers a segment-only run.
            print(f"Callback URL configured — skipping wait. VI will POST to: {self._callback_url}")
        elif self._wait and poll_stats["processing"] > 0:
            poll_stats, poll_errors = await self._wait_for_indexing()

        segment_stats, segment_errors = await self._segment_completed_jobs()

        print(f"raw videos scanned: {len(raw_videos)}")
        print(f"submitted: {submitted}")
        print(f"skipped existing submitted/processing/completed: {skipped}")
        print(
            "polling: "
            f"checked={poll_stats['checked']}, "
            f"updated={poll_stats['updated']}, "
            f"completed={poll_stats['completed']}, "
            f"processing={poll_stats['processing']}, "
            f"failed={poll_stats['failed']}, "
            f"errors={poll_stats['errors']}"
        )
        if poll_errors:
            print("polling errors:")
            for entry in poll_errors[:10]:
                print(f"- {entry}")
        print(
            "segmentation: "
            f"checked={segment_stats['checked']}, "
            f"generated={segment_stats['generated']}, "
            f"skipped_existing={segment_stats['skipped_existing']}, "
            f"errors={segment_stats['errors']}"
        )
        if segment_errors:
            print("segmentation errors:")
            for entry in segment_errors[:10]:
                print(f"- {entry}")

    async def close(self) -> None:
        if self._blob_service is not None:
            await self._blob_service.close()
        await self._credential.close()

    async def _list_raw_videos(self) -> list[RawVideo]:
        container = self._blob_service.get_container_client(Config.RAW_VIDEOS_CONTAINER)
        videos: list[RawVideo] = []

        async for blob in container.list_blobs(name_starts_with=""):
            name = blob.name or ""
            if not name.lower().endswith(VIDEO_EXTENSIONS):
                continue
            videos.append(
                RawVideo(
                    blob_name=name,
                    size_bytes=int(blob.size or 0),
                    etag=blob.etag,
                )
            )
        vprint(self._verbose, f"Found {len(videos)} raw video blobs")
        return videos

    async def _generate_blob_read_sas(self, blob_name: str) -> str:
        now = datetime.now(timezone.utc)
        start = now - timedelta(minutes=5)
        expiry = now + timedelta(hours=2)

        user_delegation_key = await self._blob_service.get_user_delegation_key(
            key_start_time=start,
            key_expiry_time=expiry,
        )

        account_name = self._storage_account_name or self._account_name_from_endpoint(
            self._storage_blob_endpoint
        )
        if not account_name:
            raise RuntimeError("Unable to determine storage account name for SAS generation.")

        sas = generate_blob_sas(
            account_name=account_name,
            container_name=Config.RAW_VIDEOS_CONTAINER,
            blob_name=blob_name,
            user_delegation_key=user_delegation_key,
            permission=BlobSasPermissions(read=True),
            start=start,
            expiry=expiry,
        )

        blob_client = self._blob_service.get_blob_client(Config.RAW_VIDEOS_CONTAINER, blob_name)
        vprint(self._verbose, f"Generated SAS URL for blob: {blob_name}")
        return f"{blob_client.url}?{sas}"

    async def _download_raw_video_bytes(self, blob_name: str) -> bytes:
        blob = self._blob_service.get_blob_client(Config.RAW_VIDEOS_CONTAINER, blob_name)
        downloader = await blob.download_blob()
        content = await downloader.readall()
        return content

    def _account_name_from_endpoint(self, endpoint: str) -> str:
        endpoint = (endpoint or "").strip().rstrip("/")
        if not endpoint:
            return ""
        host = endpoint.replace("https://", "").split(".")[0]
        return host

    async def _resolve_storage_details(self) -> tuple[str, str]:
        configured_account = (Config.STORAGE_ACCOUNT_NAME or "").strip()
        configured_endpoint = (Config.STORAGE_BLOB_ENDPOINT or "").strip().rstrip("/")

        if self._is_valid_blob_endpoint(configured_endpoint):
            account_name = configured_account or self._account_name_from_endpoint(
                configured_endpoint
            )
            if account_name:
                vprint(self._verbose, "Using configured storage endpoint/account")
                return account_name, configured_endpoint

        if configured_account:
            vprint(self._verbose, "Configured storage account found; resolving blob endpoint from Azure")
            endpoint = await self._lookup_storage_blob_endpoint(configured_account)
            return configured_account, endpoint

        # Auto-discover storage account in the resource group via ARM API
        url = (
            f"{ARM_BASE_URL}/subscriptions/{self._subscription_id}"
            f"/resourceGroups/{self._resource_group}"
            f"/providers/Microsoft.Storage/storageAccounts"
            f"?api-version=2023-05-01"
        )
        result = await arm_request(self._credential, "GET", url)
        accounts = result.get("value") or []
        if not accounts:
            raise RuntimeError(
                "No storage account found. Set AZURE_STORAGE_ACCOUNT_NAME or "
                "AZURE_STORAGE_BLOB_ENDPOINT."
            )

        account_name = accounts[0]["name"]
        vprint(self._verbose, f"Auto-discovered storage account: {account_name}")
        endpoint = await self._lookup_storage_blob_endpoint(account_name)
        return account_name, endpoint

    async def _lookup_storage_blob_endpoint(self, account_name: str) -> str:
        url = (
            f"{ARM_BASE_URL}/subscriptions/{self._subscription_id}"
            f"/resourceGroups/{self._resource_group}"
            f"/providers/Microsoft.Storage/storageAccounts/{account_name}"
            f"?api-version=2023-05-01"
        )
        account = await arm_request(self._credential, "GET", url)
        endpoint = (
            (account.get("properties", {}).get("primaryEndpoints") or {}).get("blob") or ""
        ).strip().rstrip("/")
        if not self._is_valid_blob_endpoint(endpoint):
            raise RuntimeError(
                f"Unable to resolve a valid blob endpoint for storage account '{account_name}'."
            )
        return endpoint

    def _is_valid_blob_endpoint(self, endpoint: str) -> bool:
        value = (endpoint or "").strip().rstrip("/")
        return value.startswith("https://") and ".blob." in value and len(value) > 20

    def _video_name_from_blob(self, blob_name: str) -> str:
        filename = blob_name.split("/")[-1]
        return os.path.splitext(filename)[0]

    def _job_manifest_name(self, raw_blob_name: str) -> str:
        safe_name = raw_blob_name.replace("/", "__")
        return f"indexing-jobs/{safe_name}.json"

    def _build_job_manifest(self, video: RawVideo) -> dict[str, Any]:
        now = utc_now_iso()
        product = video.blob_name.split("/", 1)[0] if "/" in video.blob_name else "unknown"

        return {
            "jobType": "video-indexing",
            "status": "pending",
            "createdAt": now,
            "updatedAt": now,
            "productId": product,
            "source": {
                "container": Config.RAW_VIDEOS_CONTAINER,
                "blobName": video.blob_name,
                "sizeBytes": video.size_bytes,
                "etag": video.etag,
            },
            "videoIndexer": {
                "submitted": False,
                "accountName": "",
                "accountLocation": "",
                "videoId": "",
                "submittedAt": "",
                "insightsUrl": "",
            },
        }

    async def _read_metadata_blob(self, blob_name: str) -> dict[str, Any] | None:
        container = self._blob_service.get_container_client(Config.METADATA_CONTAINER)
        blob = container.get_blob_client(blob_name)
        if not await blob.exists():
            return None

        downloader = await blob.download_blob()
        data = await downloader.readall()
        try:
            parsed = json.loads(data)
        except json.JSONDecodeError:
            return None
        return parsed if isinstance(parsed, dict) else None

    async def _wait_for_indexing(
        self, poll_interval: float = 15.0, timeout: float = 3300.0
    ) -> tuple[dict[str, int], list[str]]:
        """Poll in a loop until no videos are in processing state.
        Shows real-time progress every *poll_interval* seconds.
        Times out after *timeout* seconds (default 55 min, within the
        ACA Job 1-hour replica timeout)."""
        import time as _time

        start = _time.monotonic()
        iteration = 0
        while True:
            iteration += 1
            elapsed = _time.monotonic() - start
            if elapsed > timeout:
                print(f"\n[wait] Timed out after {timeout:.0f}s — some videos may still be processing.")
                break

            # Show live progress from VI for each video
            await self._print_live_progress()

            stats, errors = await self._poll_indexing_jobs()
            still_processing = stats["processing"]

            if still_processing == 0:
                completed = stats["completed"]
                failed = stats["failed"]
                print(f"\n[wait] All done! completed={completed}, failed={failed} ({elapsed:.0f}s elapsed)")
                return stats, errors

            mins, secs = divmod(int(elapsed), 60)
            print(
                f"[wait] {mins:02d}:{secs:02d} elapsed — "
                f"{still_processing} still processing, {stats['completed']} completed",
                flush=True,
            )
            await asyncio.sleep(poll_interval)

        # Final poll
        return await self._poll_indexing_jobs()

    async def _print_live_progress(self) -> None:
        """Query VI directly for each in-progress video and print progress."""
        container = self._blob_service.get_container_client(Config.METADATA_CONTAINER)
        async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
            manifest = await self._read_metadata_blob(blob.name)
            if not manifest:
                continue
            status = str(manifest.get("status", "")).lower()
            if status not in {"submitted", "processing"}:
                continue
            video_id = ((manifest.get("videoIndexer") or {}).get("videoId") or "").strip()
            if not video_id:
                continue
            try:
                state_payload = await self._vi_client.get_video_state(video_id)
                state = state_payload.get("state", "?")
                progress = state_payload.get("videos", [{}])
                # The Index endpoint nests progress under videos[0]
                if isinstance(progress, list) and progress:
                    first = progress[0] if isinstance(progress[0], dict) else {}
                    pct = first.get("processingProgress", "?")
                else:
                    pct = state_payload.get("processingProgress", "?")
                video_name = state_payload.get("name", video_id)
                print(f"  [{video_name}] state={state}  progress={pct}", flush=True)
            except Exception as exc:
                print(f"  [videoId={video_id}] error checking progress: {exc}", flush=True)

    async def _poll_indexing_jobs(self) -> tuple[dict[str, int], list[str]]:
        stats = {
            "checked": 0,
            "updated": 0,
            "completed": 0,
            "processing": 0,
            "failed": 0,
            "errors": 0,
        }
        errors: list[str] = []

        container = self._blob_service.get_container_client(Config.METADATA_CONTAINER)
        async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
            manifest_name = blob.name
            manifest = await self._read_metadata_blob(manifest_name)
            if not manifest:
                continue

            status = str(manifest.get("status", "")).lower()
            if status not in {"submitted", "processing"}:
                continue

            stats["checked"] += 1
            video_id = ((manifest.get("videoIndexer") or {}).get("videoId") or "").strip()
            if not video_id:
                continue

            try:
                changed, state = await self._refresh_manifest_from_video_indexer(manifest, video_id)
                vprint(self._verbose, f"Polled videoId={video_id}, state={state}, changed={changed}")
            except Exception as exc:
                stats["errors"] += 1
                errors.append(f"{manifest_name}: {exc}")
                manifest["updatedAt"] = utc_now_iso()
                manifest.setdefault("videoIndexer", {})["lastError"] = str(exc)
                await self._write_metadata_json(manifest_name, manifest)
                continue

            if state == "completed":
                stats["completed"] += 1
            elif state == "failed":
                stats["failed"] += 1
            else:
                stats["processing"] += 1

            if changed:
                stats["updated"] += 1
                await self._write_metadata_json(manifest_name, manifest)

        return stats, errors

    async def _segment_completed_jobs(self) -> tuple[dict[str, int], list[str]]:
        stats = {
            "checked": 0,
            "generated": 0,
            "skipped_existing": 0,
            "errors": 0,
        }
        errors: list[str] = []

        ffmpeg_path = shutil.which("ffmpeg")
        if not ffmpeg_path:
            message = "ffmpeg not found on PATH; skipping segmentation stage."
            vprint(self._verbose, message)
            return stats, [message]

        container = self._blob_service.get_container_client(Config.METADATA_CONTAINER)
        async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
            manifest_name = blob.name
            manifest = await self._read_metadata_blob(manifest_name)
            if not manifest:
                continue

            if str(manifest.get("status", "")).lower() != "completed":
                continue

            stats["checked"] += 1

            product_id = self._sanitize_product_id(
                str(manifest.get("productId") or "unknown")
            )
            procedure_blob_name = f"procedures/{product_id}.json"
            existing_procedure = await self._read_metadata_blob(procedure_blob_name)
            if existing_procedure and not self._force_resegment:
                stats["skipped_existing"] += 1
                continue
            if existing_procedure and self._force_resegment:
                vprint(self._verbose, f"Force re-segmenting: {product_id}")

            try:
                procedure_doc = await self._build_procedure_document(
                    manifest=manifest,
                    product_id=product_id,
                    ffmpeg_path=ffmpeg_path,
                )
                await self._write_metadata_json(procedure_blob_name, procedure_doc)
                manifest.setdefault("segmentation", {})["status"] = "completed"
                manifest["segmentation"]["procedureBlob"] = procedure_blob_name
                manifest["segmentation"]["generatedAt"] = utc_now_iso()
                manifest["updatedAt"] = utc_now_iso()
                await self._write_metadata_json(manifest_name, manifest)
                stats["generated"] += 1
            except Exception as exc:
                stats["errors"] += 1
                errors.append(f"{manifest_name}: {exc}")
                manifest.setdefault("segmentation", {})["status"] = "error"
                manifest["segmentation"]["lastError"] = str(exc)
                manifest["updatedAt"] = utc_now_iso()
                await self._write_metadata_json(manifest_name, manifest)

        return stats, errors

    async def _build_procedure_document(
        self,
        manifest: dict[str, Any],
        product_id: str,
        ffmpeg_path: str,
    ) -> dict[str, Any]:
        source = manifest.get("source") or {}
        source_blob_name = str(source.get("blobName") or "")
        if not source_blob_name:
            raise RuntimeError("Manifest missing source.blobName")

        video_id = str((manifest.get("videoIndexer") or {}).get("videoId") or "").strip()
        if not video_id:
            raise RuntimeError("Manifest missing videoIndexer.videoId")

        index_payload = await self._vi_client.get_video_index(video_id)

        # Persist the full transcript for debugging and reprocessing
        await self._persist_transcript(product_id, index_payload)

        steps = await self._build_step_ranges(index_payload=index_payload, max_steps=Config.VI_FALLBACK_MAX_STEPS)
        if not steps:
            raise RuntimeError("No steps could be derived from Video Indexer insights")

        raw_video_bytes = await self._download_raw_video_bytes(source_blob_name)
        source_filename = source_blob_name.split("/")[-1]
        base_name = os.path.splitext(source_filename)[0]

        generated_steps: list[dict[str, Any]] = []
        with tempfile.TemporaryDirectory(prefix="procgen-segment-") as tmp_dir:
            source_path = Path(tmp_dir) / source_filename
            source_path.write_bytes(raw_video_bytes)

            for index, step in enumerate(steps, start=1):
                clip_name = f"{base_name}-step-{index:02d}.mp4"
                clip_rel_path = f"{product_id}/{clip_name}"
                output_path = Path(tmp_dir) / clip_name

                self._splice_clip_with_ffmpeg(
                    ffmpeg_path=ffmpeg_path,
                    source_path=source_path,
                    output_path=output_path,
                    start_seconds=step.start_seconds,
                    end_seconds=step.end_seconds,
                )

                await self._upload_processed_clip(
                    blob_name=clip_rel_path,
                    file_path=output_path,
                )

                generated_steps.append(
                    {
                        "stepNumber": index,
                        "title": step.title,
                        "description": step.description,
                        "clipPath": clip_rel_path,
                        "durationSeconds": int(round(step.end_seconds - step.start_seconds)),
                    }
                )

        # Detect whether steps came from LLM or fallback VI segmentation
        used_llm = (
            Config.LLM_STEP_ANALYSIS_ENABLED
            and steps
            and steps[0].description != "Complete the actions shown in this segment."
        )

        return {
            "id": product_id,
            "name": self._humanize_product_name(product_id),
            "description": f"Auto-generated procedure for {self._humanize_product_name(product_id)}.",
            "sourceVideoFilename": source_filename,
            "updatedAt": utc_now_iso(),
            "videoIndexerVideoId": video_id,
            "llmAnalyzed": used_llm,
            "steps": generated_steps,
        }

    async def _upload_processed_clip(self, blob_name: str, file_path: Path) -> None:
        blob = self._blob_service.get_blob_client(Config.PROCESSED_CLIPS_CONTAINER, blob_name)
        data = file_path.read_bytes()
        await blob.upload_blob(data, overwrite=True, content_type="video/mp4")

    def _splice_clip_with_ffmpeg(
        self,
        ffmpeg_path: str,
        source_path: Path,
        output_path: Path,
        start_seconds: float,
        end_seconds: float,
    ) -> None:
        duration = max(end_seconds - start_seconds, 1.0)
        cmd = [
            ffmpeg_path,
            "-y",
            "-ss",
            f"{start_seconds:.3f}",
            "-i",
            str(source_path),
            "-t",
            f"{duration:.3f}",
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-crf",
            "23",
            "-c:a",
            "aac",
            str(output_path),
        ]
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode != 0:
            stderr = (result.stderr or "").strip()
            raise RuntimeError(f"ffmpeg clip extraction failed: {stderr[:500]}")

    async def _build_step_ranges(self, index_payload: dict[str, Any], max_steps: int) -> list[StepRange]:
        videos = index_payload.get("videos") or []
        insights = {}
        if isinstance(videos, list) and videos:
            first_video = videos[0] if isinstance(videos[0], dict) else {}
            insights = first_video.get("insights") or {}

        transcript_segments = self._extract_transcript_segments(insights)

        # --- LLM path: analyse the transcript with GPT-4o ---
        if Config.LLM_STEP_ANALYSIS_ENABLED and transcript_segments:
            try:
                llm_steps = await self._analyze_transcript_with_llm(
                    transcript_segments=transcript_segments,
                    scene_ranges=self._extract_scene_ranges(insights),
                    total_duration=self._extract_duration_seconds(index_payload),
                )
                if llm_steps:
                    vprint(self._verbose, f"LLM produced {len(llm_steps)} steps")
                    return llm_steps
                vprint(self._verbose, "LLM returned no steps; falling back to VI insights")
            except Exception as exc:
                logger.warning("LLM step analysis failed, falling back to VI insights: %s", exc)
                vprint(self._verbose, f"LLM step analysis failed: {exc}")

        # --- Fallback: VI scene/shot-based segmentation ---
        # Prefer scenes (semantic groupings of shots) over raw shots.
        # Scenes produce more meaningful step boundaries because they group
        # visually/thematically related shots together.
        scene_ranges = self._extract_scene_ranges(insights)

        if scene_ranges:
            step_ranges = scene_ranges
            vprint(self._verbose, f"Using {len(step_ranges)} scene-based ranges")
        else:
            # Fall back to shots, but use gap-based splitting instead of
            # coalescing (which collapses adjacent shots into one giant range).
            shot_ranges = self._extract_shot_ranges(insights)
            if not shot_ranges:
                duration_seconds = self._extract_duration_seconds(index_payload)
                if duration_seconds > 0:
                    shot_ranges = [(0.0, duration_seconds)]
            step_ranges = self._split_by_time_gaps(shot_ranges)
            vprint(self._verbose, f"Using {len(step_ranges)} shot-based ranges (gap split)")

        step_ranges = self._limit_ranges(step_ranges, max_steps=max_steps)

        # Ensure minimum step count — if we still have too few steps,
        # split long segments by duration to aim for ~60-90s per step.
        step_ranges = self._ensure_minimum_steps(step_ranges, min_steps=3, target_duration=75.0)
        step_ranges = self._limit_ranges(step_ranges, max_steps=max_steps)

        transcript_segments = self._extract_transcript_segments(insights)

        steps: list[StepRange] = []
        for index, (start, end) in enumerate(step_ranges, start=1):
            description = self._summarize_transcript_for_range(
                transcript_segments=transcript_segments,
                start_seconds=start,
                end_seconds=end,
            )
            title = self._generate_step_title(
                transcript_segments=transcript_segments,
                start_seconds=start,
                end_seconds=end,
            )
            if not description:
                description = "Complete the actions shown in this segment."
            steps.append(
                StepRange(
                    start_seconds=start,
                    end_seconds=end,
                    title=title,
                    description=description,
                )
            )

        return steps

    def _extract_scene_ranges(self, insights: dict[str, Any]) -> list[tuple[float, float]]:
        """Extract time ranges from Video Indexer scenes (semantic shot groups)."""
        scenes = insights.get("scenes") or []
        ranges: list[tuple[float, float]] = []
        if not isinstance(scenes, list):
            return ranges

        for scene in scenes:
            if not isinstance(scene, dict):
                continue
            instances = scene.get("instances") or []
            if not isinstance(instances, list):
                continue
            for inst in instances:
                if not isinstance(inst, dict):
                    continue
                start = self._parse_time_value(inst.get("start"))
                end = self._parse_time_value(inst.get("end"))
                if end > start and (end - start) >= 1.0:
                    ranges.append((start, end))
        return sorted(ranges, key=lambda r: r[0])

    def _split_by_time_gaps(
        self, ranges: list[tuple[float, float]], min_gap: float = 0.5
    ) -> list[tuple[float, float]]:
        """Merge overlapping/touching shot ranges but keep distinct segments
        separated by at least *min_gap* seconds.  Unlike _coalesce_ranges this
        uses a larger gap threshold so adjacent shots stay separate when there
        is a genuine pause between them."""
        if not ranges:
            return []
        ordered = sorted(ranges, key=lambda r: r[0])
        merged: list[tuple[float, float]] = []
        cur_start, cur_end = ordered[0]
        for start, end in ordered[1:]:
            if start <= cur_end + min_gap:
                cur_end = max(cur_end, end)
            else:
                if cur_end - cur_start >= 1.0:
                    merged.append((cur_start, cur_end))
                cur_start, cur_end = start, end
        if cur_end - cur_start >= 1.0:
            merged.append((cur_start, cur_end))
        return merged

    def _ensure_minimum_steps(
        self,
        ranges: list[tuple[float, float]],
        min_steps: int = 3,
        target_duration: float = 75.0,
    ) -> list[tuple[float, float]]:
        """If the number of ranges is below *min_steps*, split the longest
        segments by *target_duration* until we reach at least *min_steps*
        (or can't split further)."""
        result = list(ranges)
        iterations = 0
        max_iterations = 50  # safety guard
        while len(result) < min_steps and iterations < max_iterations:
            iterations += 1
            # Find the longest range
            longest_idx = max(range(len(result)), key=lambda i: result[i][1] - result[i][0])
            s, e = result[longest_idx]
            duration = e - s
            if duration < target_duration * 1.5:
                # Not worth splitting further
                break
            # Split into N equal parts targeting target_duration each
            n_parts = max(2, int(round(duration / target_duration)))
            part_len = duration / n_parts
            new_ranges = []
            for i in range(n_parts):
                ps = s + i * part_len
                pe = s + (i + 1) * part_len if i < n_parts - 1 else e
                new_ranges.append((ps, pe))
            result = result[:longest_idx] + new_ranges + result[longest_idx + 1:]
        return result

    # ------------------------------------------------------------------
    # LLM-based step analysis
    # ------------------------------------------------------------------

    _LLM_SYSTEM_PROMPT = """You are an expert at analyzing manufacturing and assembly procedure videos.
Given a timestamped transcript from a product build video, identify the discrete
procedural steps. For each step, provide:
- title: A concise action-oriented title (e.g., "Remove caliper from bracket")
- description: A clear instruction description (1-3 sentences, imperative mood)
- start_seconds: Start timestamp in seconds
- end_seconds: End timestamp in seconds
- is_filler: true if this segment is non-procedural content (intro, outro, tangent, sponsor, greeting, general discussion)

Rules:
- Each step should represent ONE discrete physical action or task in the build/repair process.
- Target 30-120 seconds per step for a natural viewing experience.
- Mark introductions, greetings, channel plugs, sponsor segments, general overviews,
  and commentary that does not describe a specific hands-on action as filler (is_filler: true).
  Examples of filler: "Welcome to the channel", "Today we'll discuss...", "Let me introduce
  the engine", "In this video we'll cover...". These will be excluded from the final procedure.
- REWRITE the narrator's language into direct procedural instructions. Do NOT echo the
  narrator's conversational phrasing. For example, if the narrator says "now I'm going to
  remove the piston pin", the title should be "Remove the piston pin" and the description
  should be a clear work instruction like "Pull the piston pin out of the connecting rod."
- Use imperative mood for titles ("Install the seal" not "Installing the seal" or
  "We install the seal").
- Descriptions should be actionable work instructions that tell a technician what to do,
  not narration summaries of what the video shows. Avoid words like "discuss", "explain",
  "introduce", "show", "demonstrate", "cover", "talk about".
- Steps must cover the full procedural content of the video without gaps or overlaps
  (filler sections excepted).
- Timestamps must be within the video duration and must not overlap between non-filler steps.

Respond with a JSON object: { "steps": [ ... ] }
Do NOT include any text outside the JSON object."""

    async def _analyze_transcript_with_llm(
        self,
        transcript_segments: list[tuple[float, float, str]],
        scene_ranges: list[tuple[float, float]],
        total_duration: float,
    ) -> list[StepRange] | None:
        """Send the timestamped transcript to Azure OpenAI and return
        LLM-derived step ranges.  Returns *None* on failure so the caller
        can fall back to the VI-based segmentation."""

        endpoint = Config.AZURE_OPENAI_ENDPOINT
        if not endpoint:
            vprint(self._verbose, "AZURE_OPENAI_ENDPOINT not set; skipping LLM analysis")
            return None

        # Build the user message with timestamped transcript + optional scene hints
        lines: list[str] = []
        lines.append(f"Video duration: {total_duration:.1f} seconds")
        lines.append("")

        if scene_ranges:
            lines.append("Visual scene boundaries detected by video analysis (for reference):")
            for i, (s, e) in enumerate(scene_ranges, 1):
                lines.append(f"  Scene {i}: {s:.1f}s - {e:.1f}s")
            lines.append("")

        lines.append("Timestamped transcript:")
        for seg_start, seg_end, text in transcript_segments:
            lines.append(f"[{seg_start:.1f}s - {seg_end:.1f}s] {text}")

        user_message = "\n".join(lines)
        vprint(self._verbose, f"LLM prompt: {len(user_message)} chars, {len(transcript_segments)} transcript segments")

        # Call Azure OpenAI
        client = AsyncAzureOpenAI(
            azure_endpoint=endpoint,
            azure_ad_token_provider=self._get_openai_token_provider(),
            api_version="2024-12-01-preview",
        )

        try:
            response = await client.chat.completions.create(
                model=Config.LLM_STEP_ANALYSIS_MODEL,
                messages=[
                    {"role": "system", "content": self._LLM_SYSTEM_PROMPT},
                    {"role": "user", "content": user_message},
                ],
                max_tokens=Config.LLM_STEP_ANALYSIS_MAX_TOKENS,
                temperature=0.2,
                response_format={"type": "json_object"},
            )
        finally:
            await client.close()

        raw_text = (response.choices[0].message.content or "").strip()
        if not raw_text:
            return None

        vprint(self._verbose, f"LLM response: {len(raw_text)} chars")

        try:
            payload = json.loads(raw_text)
        except json.JSONDecodeError as exc:
            logger.warning("LLM returned invalid JSON: %s", exc)
            return None

        raw_steps = payload.get("steps") or []
        if not isinstance(raw_steps, list):
            return None

        # Parse and filter steps
        result: list[StepRange] = []
        for item in raw_steps:
            if not isinstance(item, dict):
                continue
            if item.get("is_filler", False):
                vprint(self._verbose, f"  Excluding filler: {item.get('title', '?')}")
                continue
            try:
                start = float(item["start_seconds"])
                end = float(item["end_seconds"])
            except (KeyError, TypeError, ValueError):
                continue
            if end <= start or (end - start) < 2.0:
                continue
            title = str(item.get("title") or "Procedure step").strip()
            description = str(item.get("description") or "Complete the actions shown in this segment.").strip()
            result.append(StepRange(
                start_seconds=start,
                end_seconds=end,
                title=title,
                description=description,
            ))

        return result if result else None

    def _get_openai_token_provider(self):
        """Return a callable that provides an Azure AD token for the OpenAI
        resource.  Uses the pipeline's existing DefaultAzureCredential."""
        credential = self._credential

        async def provider():
            token = await credential.get_token("https://cognitiveservices.azure.com/.default")
            return token.token

        return provider

    async def _persist_transcript(
        self,
        product_id: str,
        index_payload: dict[str, Any],
    ) -> None:
        """Save the full timestamped transcript to blob storage for debugging
        and potential reprocessing."""
        videos = index_payload.get("videos") or []
        insights = {}
        if isinstance(videos, list) and videos:
            first_video = videos[0] if isinstance(videos[0], dict) else {}
            insights = first_video.get("insights") or {}

        transcript_segments = self._extract_transcript_segments(insights)
        if not transcript_segments:
            return

        transcript_doc = {
            "productId": product_id,
            "extractedAt": utc_now_iso(),
            "segmentCount": len(transcript_segments),
            "segments": [
                {"start": s, "end": e, "text": t}
                for s, e, t in transcript_segments
            ],
        }

        blob_name = f"transcripts/{product_id}.json"
        try:
            await self._write_metadata_json(blob_name, transcript_doc)
            vprint(self._verbose, f"Persisted transcript to metadata/{blob_name}")
        except Exception as exc:
            logger.warning("Failed to persist transcript: %s", exc)

    # ------------------------------------------------------------------
    # VI insight extraction helpers
    # ------------------------------------------------------------------

    def _generate_step_title(
        self,
        transcript_segments: list[tuple[float, float, str]],
        start_seconds: float,
        end_seconds: float,
    ) -> str:
        """Generate a short descriptive title from transcript text overlapping
        the given time range.  Used only in the VI-based fallback path.
        Returns a title-cased phrase (max ~8 words).
        Falls back to a generic description if no transcript is available."""
        snippets: list[str] = []
        for seg_start, seg_end, text in transcript_segments:
            if seg_end <= start_seconds or seg_start >= end_seconds:
                continue
            snippets.append(text)
            if len(snippets) >= 3:
                break

        if not snippets:
            return "Procedure step"

        # Take the first snippet and truncate to a short title
        combined = " ".join(snippets)
        words = combined.split()
        title_words = words[:8]
        title = " ".join(title_words)
        # Capitalize first letter, remove trailing punctuation for a clean title
        title = title.strip(" .,;:!?")
        if title:
            title = title[0].upper() + title[1:]
        return title or "Procedure step"

    def _extract_shot_ranges(self, insights: dict[str, Any]) -> list[tuple[float, float]]:
        shots = insights.get("shots") or []
        ranges: list[tuple[float, float]] = []
        if not isinstance(shots, list):
            return ranges

        for shot in shots:
            if not isinstance(shot, dict):
                continue
            instances = shot.get("instances") or []
            if not isinstance(instances, list):
                continue
            for inst in instances:
                if not isinstance(inst, dict):
                    continue
                start = self._parse_time_value(inst.get("start"))
                end = self._parse_time_value(inst.get("end"))
                if end > start:
                    ranges.append((start, end))
        return ranges

    def _extract_duration_seconds(self, index_payload: dict[str, Any]) -> float:
        summarized = index_payload.get("summarizedInsights") or {}
        duration = summarized.get("duration") if isinstance(summarized, dict) else {}
        if isinstance(duration, dict):
            seconds = duration.get("seconds")
            if isinstance(seconds, (int, float)):
                return float(seconds)
        return 0.0

    def _extract_transcript_segments(self, insights: dict[str, Any]) -> list[tuple[float, float, str]]:
        transcript = insights.get("transcript") or []
        entries: list[tuple[float, float, str]] = []
        if not isinstance(transcript, list):
            return entries

        for item in transcript:
            if not isinstance(item, dict):
                continue
            text = str(item.get("text") or "").strip()
            if not text:
                continue
            instances = item.get("instances") or []
            if not isinstance(instances, list):
                continue
            for inst in instances:
                if not isinstance(inst, dict):
                    continue
                start = self._parse_time_value(inst.get("start"))
                end = self._parse_time_value(inst.get("end"))
                if end > start:
                    entries.append((start, end, text))
        return entries

    def _summarize_transcript_for_range(
        self,
        transcript_segments: list[tuple[float, float, str]],
        start_seconds: float,
        end_seconds: float,
    ) -> str:
        snippets: list[str] = []
        for seg_start, seg_end, text in transcript_segments:
            if seg_end <= start_seconds or seg_start >= end_seconds:
                continue
            snippets.append(text)
            if len(snippets) >= 2:
                break
        return " ".join(snippets).strip()

    def _coalesce_ranges(self, ranges: list[tuple[float, float]]) -> list[tuple[float, float]]:
        if not ranges:
            return []
        ordered = sorted(ranges, key=lambda item: item[0])
        merged: list[tuple[float, float]] = []
        cur_start, cur_end = ordered[0]
        for start, end in ordered[1:]:
            if start <= cur_end + 0.2:
                cur_end = max(cur_end, end)
                continue
            merged.append((cur_start, cur_end))
            cur_start, cur_end = start, end
        merged.append((cur_start, cur_end))

        return [(start, end) for (start, end) in merged if end - start >= 1.0]

    def _limit_ranges(self, ranges: list[tuple[float, float]], max_steps: int) -> list[tuple[float, float]]:
        if len(ranges) <= max_steps:
            return ranges

        chunk_size = len(ranges) / max_steps
        limited: list[tuple[float, float]] = []
        for chunk_index in range(max_steps):
            start_i = int(round(chunk_index * chunk_size))
            end_i = int(round((chunk_index + 1) * chunk_size))
            slice_ranges = ranges[start_i:end_i]
            if not slice_ranges:
                continue
            limited.append((slice_ranges[0][0], slice_ranges[-1][1]))
        return limited

    def _parse_time_value(self, value: Any) -> float:
        if isinstance(value, (int, float)):
            return float(value)
        if not isinstance(value, str):
            return 0.0

        text = value.strip()
        if not text:
            return 0.0

        if text.startswith("PT"):
            match = re.fullmatch(r"PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?", text)
            if not match:
                return 0.0
            hours = float(match.group(1) or 0)
            minutes = float(match.group(2) or 0)
            seconds = float(match.group(3) or 0)
            return (hours * 3600.0) + (minutes * 60.0) + seconds

        if ":" in text:
            pieces = text.split(":")
            try:
                if len(pieces) == 3:
                    hours = float(pieces[0])
                    minutes = float(pieces[1])
                    seconds = float(pieces[2])
                    return (hours * 3600.0) + (minutes * 60.0) + seconds
                if len(pieces) == 2:
                    minutes = float(pieces[0])
                    seconds = float(pieces[1])
                    return (minutes * 60.0) + seconds
            except ValueError:
                return 0.0

        try:
            return float(text)
        except ValueError:
            return 0.0

    def _sanitize_product_id(self, value: str) -> str:
        cleaned = re.sub(r"[^a-zA-Z0-9\-_]", "-", value.strip().lower())
        cleaned = re.sub(r"-+", "-", cleaned).strip("-")
        return cleaned or "unknown"

    def _humanize_product_name(self, product_id: str) -> str:
        text = product_id.replace("-", " ").replace("_", " ").strip()
        return text.title() if text else "Unknown"

    async def _refresh_manifest_from_video_indexer(
        self,
        manifest: dict[str, Any],
        video_id: str,
    ) -> tuple[bool, str]:
        changed = False
        vi = manifest.setdefault("videoIndexer", {})

        state_payload = await self._vi_client.get_video_state(video_id)
        raw_state = str(state_payload.get("state") or state_payload.get("processingState") or "").strip()
        normalized_state = self._normalize_video_indexer_state(raw_state)

        if vi.get("processingState") != raw_state:
            vi["processingState"] = raw_state
            changed = True

        if vi.get("lastCheckedAt") != "":
            pass
        vi["lastCheckedAt"] = utc_now_iso()
        changed = True

        if normalized_state == "completed":
            index_payload = await self._vi_client.get_video_index(video_id)
            insights_summary = self._extract_insights_summary(index_payload)

            if manifest.get("status") != "completed":
                manifest["status"] = "completed"
                changed = True

            if not vi.get("completedAt"):
                vi["completedAt"] = utc_now_iso()
                changed = True

            insights_url = f"{self._vi_client.base_url}/Videos/{video_id}/Index"
            if vi.get("insightsUrl") != insights_url:
                vi["insightsUrl"] = insights_url
                changed = True

            if vi.get("insightsSummary") != insights_summary:
                vi["insightsSummary"] = insights_summary
                changed = True

            if vi.get("lastError"):
                vi["lastError"] = ""
                changed = True

        elif normalized_state == "failed":
            if manifest.get("status") != "failed":
                manifest["status"] = "failed"
                changed = True
        else:
            if manifest.get("status") != "processing":
                manifest["status"] = "processing"
                changed = True

        manifest["updatedAt"] = utc_now_iso()
        changed = True

        return changed, normalized_state

    def _extract_insights_summary(self, index_payload: dict[str, Any]) -> dict[str, Any]:
        summarized = index_payload.get("summarizedInsights") or {}
        if not isinstance(summarized, dict):
            summarized = {}

        duration = summarized.get("duration") or {}
        topics = summarized.get("topics") or []
        keywords = summarized.get("keywords") or []
        sentiments = summarized.get("sentiments") or []
        speakers = summarized.get("speakers") or []

        return {
            "durationSeconds": duration.get("seconds"),
            "topicsCount": len(topics) if isinstance(topics, list) else 0,
            "keywordsCount": len(keywords) if isinstance(keywords, list) else 0,
            "sentimentsCount": len(sentiments) if isinstance(sentiments, list) else 0,
            "speakersCount": len(speakers) if isinstance(speakers, list) else 0,
        }

    def _normalize_video_indexer_state(self, state: str) -> str:
        value = (state or "").strip().lower()
        if value in {"processed", "completed"}:
            return "completed"
        if value in {"failed", "error"}:
            return "failed"
        return "processing"

    async def _write_metadata_json(self, blob_name: str, payload: dict[str, Any]) -> None:
        container = self._blob_service.get_container_client(Config.METADATA_CONTAINER)
        blob = container.get_blob_client(blob_name)
        body = json.dumps(payload, ensure_ascii=False, indent=2)
        await blob.upload_blob(body, overwrite=True, content_type="application/json")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Submit raw videos to Azure Video Indexer")
    parser.add_argument(
        "--subscription-id",
        default=os.environ.get("AZURE_SUBSCRIPTION_ID", ""),
        help="Azure subscription ID (or set AZURE_SUBSCRIPTION_ID).",
    )
    parser.add_argument(
        "--resource-group",
        default=os.environ.get("RESOURCE_GROUP", ""),
        help="Resource group containing the Video Indexer account.",
    )
    parser.add_argument(
        "--video-indexer-account",
        default=os.environ.get("VIDEO_INDEXER_ACCOUNT_NAME", ""),
        help="Video Indexer account name (optional; auto-discovered when omitted).",
    )
    parser.add_argument(
        "--ingest-mode",
        default=os.environ.get("VIDEO_INGEST_MODE", "direct-upload"),
        choices=["direct-upload", "blob-url"],
        help="How to ingest videos into Video Indexer.",
    )
    parser.add_argument("--verbose", action="store_true", help="Enable detailed progress output")
    parser.add_argument("--dry-run", action="store_true", help="Show what would be submitted without API writes")
    parser.add_argument(
        "--wait", action="store_true",
        help="Poll until all processing videos complete (shows real-time progress).",
    )
    parser.add_argument(
        "--force-resegment", action="store_true",
        help="Re-run segmentation even if a procedure already exists (useful for testing LLM changes).",
    )
    return parser.parse_args()


async def main_async() -> int:
    args = parse_args()

    if not args.subscription_id:
        raise SystemExit("Missing --subscription-id (or AZURE_SUBSCRIPTION_ID).")
    if not args.resource_group:
        raise SystemExit("Missing --resource-group (or RESOURCE_GROUP).")

    pipeline = IndexingPipeline(
        subscription_id=args.subscription_id,
        resource_group=args.resource_group,
        vi_account_name=args.video_indexer_account or None,
        ingest_mode=args.ingest_mode,
        verbose=args.verbose,
        dry_run=args.dry_run,
        wait=args.wait,
        force_resegment=args.force_resegment,
    )
    try:
        await pipeline.initialize()
        await pipeline.run()
    finally:
        await pipeline.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main_async()))
