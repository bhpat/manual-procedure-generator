"""Helper for uploading videos to Azure Blob Storage using Managed Identity."""

import logging
from azure.storage.blob.aio import BlobServiceClient
from azure.storage.blob import ContentSettings

from config import Config

logger = logging.getLogger(__name__)


class StorageHelper:
    """Handles uploading video files to Azure Blob Storage.

    Accepts an injected BlobServiceClient from the shared StorageClientFactory
    so credential management is centralized (see storage_client.py / issue #48).
    """

    def __init__(self, blob_service_client: BlobServiceClient):
        self._blob_service_client = blob_service_client

    async def upload_video(
        self, video_bytes: bytes, product_name: str, filename: str
    ) -> str:
        """Upload a video to the raw-videos container.

        Args:
            video_bytes: The raw video file bytes.
            product_name: Product name used to organize blobs.
            filename: Original filename of the video.

        Returns:
            The blob URL of the uploaded video.
        """
        # Sanitize product name for use as a blob path
        safe_product_name = (
            product_name.strip().lower().replace(" ", "-").replace("/", "-")
        )
        blob_name = f"{safe_product_name}/{filename}"

        container_client = self._blob_service_client.get_container_client(
            Config.RAW_VIDEOS_CONTAINER
        )
        blob_client = container_client.get_blob_client(blob_name)

        logger.info("Uploading video '%s' to blob '%s'", filename, blob_name)

        await blob_client.upload_blob(
            video_bytes,
            overwrite=True,
            content_settings=ContentSettings(
                content_type=_get_content_type(filename),
            ),
        )

        blob_url = blob_client.url
        logger.info("Upload complete: %s", blob_url)
        return blob_url

    async def close(self):
        """No-op — lifecycle managed by StorageClientFactory."""
        pass


def _get_content_type(filename: str) -> str:
    """Infer video content type from extension."""
    ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    content_types = {
        "mp4": "video/mp4",
        "avi": "video/x-msvideo",
        "mov": "video/quicktime",
        "wmv": "video/x-ms-wmv",
        "mkv": "video/x-matroska",
        "webm": "video/webm",
    }
    return content_types.get(ext, "application/octet-stream")
