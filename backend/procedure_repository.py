"""Procedure API repository with storage-backed reads and mock fallback."""

from __future__ import annotations

import json
import logging
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from azure.storage.blob.aio import BlobServiceClient

from config import Config

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class ProcedureStep:
    step_number: int
    title: str
    description: str
    clip_path: str
    duration_seconds: int


@dataclass(frozen=True)
class ProductProcedure:
    product_id: str
    name: str
    description: str
    source_video_filename: str
    updated_at: str
    steps: tuple[ProcedureStep, ...]


def _default_updated_at() -> str:
    return datetime.utcnow().replace(microsecond=0).isoformat() + "Z"


MOCK_PROCEDURES: dict[str, ProductProcedure] = {
    "brake-caliper": ProductProcedure(
        product_id="brake-caliper",
        name="Brake Caliper Rebuild",
        description="Step-by-step brake caliper rebuild procedure with clips and text.",
        source_video_filename="How_to_rebuild_a_brake_caliper.mp4",
        updated_at=_default_updated_at(),
        steps=(
            ProcedureStep(
                step_number=1,
                title="Disassemble the caliper",
                description="Remove pins, pads, and hardware from the caliper body in sequence.",
                clip_path="brake-caliper/step-01.mp4",
                duration_seconds=42,
            ),
            ProcedureStep(
                step_number=2,
                title="Inspect and clean components",
                description="Clean debris and inspect seals, bores, and sliding surfaces for wear.",
                clip_path="brake-caliper/step-02.mp4",
                duration_seconds=55,
            ),
            ProcedureStep(
                step_number=3,
                title="Reassemble and verify movement",
                description="Install seals and hardware, then verify smooth piston and pin movement.",
                clip_path="brake-caliper/step-03.mp4",
                duration_seconds=61,
            ),
        ),
    )
}


def _clip_url(clip_path: str) -> str:
    # Always use the backend proxy path so the browser doesn't need
    # Azure AD credentials to fetch clips from blob storage.
    return f"/clips/{clip_path}"


def _mock_products() -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    for procedure in MOCK_PROCEDURES.values():
        items.append(
            {
                "id": procedure.product_id,
                "name": procedure.name,
                "description": procedure.description,
                "sourceVideoFilename": procedure.source_video_filename,
                "stepCount": len(procedure.steps),
                "updatedAt": procedure.updated_at,
                "processingStatus": "segmented",
            }
        )
    return items


def _mock_product_steps(product_id: str) -> list[dict[str, Any]] | None:
    procedure = MOCK_PROCEDURES.get(product_id)
    if not procedure:
        return None

    step_items: list[dict[str, Any]] = []
    for step in procedure.steps:
        step_items.append(
            {
                "stepNumber": step.step_number,
                "title": step.title,
                "description": step.description,
                "clipUrl": _clip_url(step.clip_path),
                "durationSeconds": step.duration_seconds,
            }
        )
    return step_items


class ProcedureRepository:
    """Read product procedures from blob metadata, with mock fallback.

    Accepts an optional BlobServiceClient from the shared StorageClientFactory.
    When not provided (e.g. storage not configured), falls back to mock data.
    See: storage_client.py / issue #48.
    """

    def __init__(self, blob_service_client: BlobServiceClient | None = None):
        self._blob_service_client = blob_service_client
        self._metadata_container = Config.METADATA_CONTAINER
        self._procedures_prefix = "procedures/"

    async def list_products(self) -> list[dict[str, Any]]:
        records = await self._load_all_metadata_records()
        if records is None:
            return _mock_products()

        items = [self._to_product_summary(record) for record in records]
        status_by_product = await self._load_indexing_status_by_product()

        by_id: dict[str, dict[str, Any]] = {item["id"]: item for item in items}
        for product_id, status in status_by_product.items():
            if product_id in by_id:
                existing_status = str(by_id[product_id].get("processingStatus") or "")
                if existing_status != "segmented":
                    by_id[product_id]["processingStatus"] = status
                continue

            by_id[product_id] = {
                "id": product_id,
                "name": self._humanize_product_name(product_id),
                "description": "",
                "sourceVideoFilename": "",
                "stepCount": 0,
                "updatedAt": _default_updated_at(),
                "processingStatus": status,
            }

        return sorted(by_id.values(), key=lambda item: item["name"].lower())

    async def get_product_steps(self, product_id: str) -> list[dict[str, Any]] | None:
        record = await self._load_product_record(product_id)
        if record is None:
            if self._blob_service_client is None:
                return _mock_product_steps(product_id)
            return None

        raw_steps = record.get("steps") or []
        step_items: list[dict[str, Any]] = []
        for index, step in enumerate(raw_steps, start=1):
            step_items.append(
                {
                    "stepNumber": int(step.get("stepNumber") or step.get("order") or index),
                    "title": step.get("title") or f"Step {index}",
                    "description": step.get("description") or step.get("text") or "",
                    "clipUrl": self._resolve_clip_url(step),
                    "durationSeconds": int(step.get("durationSeconds") or step.get("duration") or 0),
                }
            )

        return sorted(step_items, key=lambda item: item["stepNumber"])

    async def close(self):
        """No-op — lifecycle managed by StorageClientFactory."""
        pass

    async def _get_blob_service_client(self) -> BlobServiceClient | None:
        return self._blob_service_client

    async def _load_all_metadata_records(self) -> list[dict[str, Any]] | None:
        client = await self._get_blob_service_client()
        if client is None:
            return None

        try:
            container = client.get_container_client(self._metadata_container)
            records: list[dict[str, Any]] = []
            async for blob in container.list_blobs(name_starts_with=self._procedures_prefix):
                blob_name = blob.name or ""
                if not blob_name.lower().endswith(".json"):
                    continue
                record = await self._read_metadata_blob(container, blob_name)
                if record:
                    records.append(record)

            return records
        except Exception:
            logger.exception("Falling back to mock products due to metadata read failure")
            return None

    async def _load_product_record(self, product_id: str) -> dict[str, Any] | None:
        client = await self._get_blob_service_client()
        if client is None:
            return None

        try:
            container = client.get_container_client(self._metadata_container)
            direct_name = f"{self._procedures_prefix}{product_id}.json"
            record = await self._read_metadata_blob(container, direct_name)
            if record:
                return record

            records = await self._load_all_metadata_records()
            if records is None:
                return None
            for item in records:
                if (item.get("id") or item.get("productId")) == product_id:
                    return item
            return None
        except Exception:
            logger.exception("Falling back to mock steps due to metadata read failure")
            return None

    async def _read_metadata_blob(self, container, blob_name: str) -> dict[str, Any] | None:
        blob = container.get_blob_client(blob_name)
        try:
            data = await blob.download_blob()
            raw = await data.readall()
            decoded = json.loads(raw)
            if isinstance(decoded, dict):
                return decoded
            return None
        except Exception:
            return None

    async def _load_indexing_status_by_product(self) -> dict[str, str]:
        client = await self._get_blob_service_client()
        if client is None:
            return {}

        try:
            container = client.get_container_client(self._metadata_container)
            latest_by_product: dict[str, tuple[str, str]] = {}

            async for blob in container.list_blobs(name_starts_with="indexing-jobs/"):
                blob_name = blob.name or ""
                if not blob_name.lower().endswith(".json"):
                    continue

                manifest = await self._read_metadata_blob(container, blob_name)
                if not manifest:
                    continue

                product_id = self._extract_manifest_product_id(manifest)
                if not product_id:
                    continue

                status = self._normalize_processing_status(manifest)
                updated_at = str(manifest.get("updatedAt") or "")

                current = latest_by_product.get(product_id)
                if current is None or updated_at > current[0]:
                    latest_by_product[product_id] = (updated_at, status)

            return {pid: data[1] for pid, data in latest_by_product.items()}
        except Exception:
            logger.exception("Failed to load indexing status manifests")
            return {}

    def _extract_manifest_product_id(self, manifest: dict[str, Any]) -> str:
        raw = str(manifest.get("productId") or "").strip()
        if raw:
            return raw

        source_blob = str(((manifest.get("source") or {}).get("blobName") or "")).strip()
        if "/" in source_blob:
            return source_blob.split("/", 1)[0]
        return ""

    def _normalize_processing_status(self, manifest: dict[str, Any]) -> str:
        segmentation_status = str(((manifest.get("segmentation") or {}).get("status") or "")).lower()
        if segmentation_status == "completed":
            return "segmented"
        if segmentation_status == "error":
            return "error"

        job_status = str(manifest.get("status") or "").lower()
        if job_status == "completed":
            return "indexed"
        if job_status == "failed":
            return "error"
        if job_status in {"submitted", "processing", "pending"}:
            return "indexing"
        return "indexing"

    def _humanize_product_name(self, product_id: str) -> str:
        normalized = product_id.replace("-", " ").replace("_", " ").strip()
        return normalized.title() if normalized else "Unknown"

    def _to_product_summary(self, record: dict[str, Any]) -> dict[str, Any]:
        product_id = record.get("id") or record.get("productId") or "unknown"
        steps = record.get("steps") or []
        return {
            "id": product_id,
            "name": record.get("name") or record.get("productName") or product_id,
            "description": record.get("description") or "",
            "sourceVideoFilename": record.get("sourceVideoFilename") or record.get("sourceVideo") or "",
            "stepCount": len(steps),
            "updatedAt": record.get("updatedAt") or _default_updated_at(),
            "processingStatus": "segmented",
        }

    def _resolve_clip_url(self, step: dict[str, Any]) -> str:
        clip_url = step.get("clipUrl")
        if clip_url:
            return clip_url

        clip_path = step.get("clipPath") or step.get("clip") or ""
        return _clip_url(clip_path)
