"""Shared BlobServiceClient factory — single credential, single lifecycle.

Centralizes endpoint resolution, credential creation, and client instantiation
so every module (StorageHelper, ProcedureRepository, app.py clip proxy) shares
one credential and one BlobServiceClient per storage account.

See: GitHub issue #48
"""

from __future__ import annotations

import logging
import os

from azure.identity.aio import DefaultAzureCredential, ManagedIdentityCredential
from azure.storage.blob.aio import BlobServiceClient

logger = logging.getLogger(__name__)


def _build_credential() -> DefaultAzureCredential | ManagedIdentityCredential:
    """Build the appropriate Azure credential for storage access.

    In Azure (MICROSOFT_APP_ID set): ManagedIdentityCredential with the
    bot's User Assigned MSI client_id.
    Locally: DefaultAzureCredential (az login).
    """
    app_id = os.environ.get("MICROSOFT_APP_ID", "")
    if app_id:
        logger.info("StorageClientFactory: using ManagedIdentityCredential (client_id=%s)", app_id)
        return ManagedIdentityCredential(client_id=app_id)
    logger.info("StorageClientFactory: using DefaultAzureCredential (local dev)")
    return DefaultAzureCredential()


def _resolve_blob_endpoint(account_name: str, blob_endpoint: str = "") -> str:
    """Derive a valid blob endpoint from explicit endpoint or account name."""
    configured = (blob_endpoint or "").strip().rstrip("/")
    if configured.startswith("https://") and ".blob." in configured and len(configured) > 20:
        return configured

    name = (account_name or "").strip()
    if name:
        return f"https://{name}.blob.core.windows.net"

    return ""


class StorageClientFactory:
    """Owns a single credential and creates BlobServiceClients on demand.

    Usage::

        factory = StorageClientFactory()
        main_client = factory.get_client("<your-storage-account>")
        vi_client   = factory.get_client("<your-vi-storage-account>")
        ...
        await factory.close()   # closes credential + all clients
    """

    def __init__(self):
        self._credential = _build_credential()
        self._clients: dict[str, BlobServiceClient] = {}

    def get_client(
        self,
        account_name: str = "",
        blob_endpoint: str = "",
    ) -> BlobServiceClient:
        """Return a BlobServiceClient for the given storage account.

        Caches clients by resolved endpoint so repeated calls reuse the same
        instance.  At least one of *account_name* or *blob_endpoint* is required.
        """
        endpoint = _resolve_blob_endpoint(account_name, blob_endpoint)
        if not endpoint:
            raise ValueError(
                "Cannot create BlobServiceClient: provide account_name or blob_endpoint"
            )

        if endpoint not in self._clients:
            self._clients[endpoint] = BlobServiceClient(
                account_url=endpoint,
                credential=self._credential,
            )
            logger.info("Created BlobServiceClient for %s", endpoint)

        return self._clients[endpoint]

    @property
    def credential(self):
        """Expose the shared credential (e.g. for Graph API token calls)."""
        return self._credential

    async def close(self):
        """Close all cached clients and the shared credential."""
        for endpoint, client in self._clients.items():
            try:
                await client.close()
            except Exception:
                logger.warning("Error closing BlobServiceClient for %s", endpoint, exc_info=True)
        self._clients.clear()

        try:
            await self._credential.close()
        except Exception:
            logger.warning("Error closing credential", exc_info=True)
