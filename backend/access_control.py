"""Access control repository — Entra group-based product access control.

Uses Cosmos DB (NoSQL API) to store product-to-group mappings.  Products are
assigned to one or more Entra ID security groups; users who belong to those
groups can view the products.  Admins bypass all filtering.

Replaces the former blob-based, per-user location-tag system.
See issues #40 (Cosmos DB migration), #47 (persistence fix), #49 (Entra groups).
"""

from __future__ import annotations

import logging
import os
from typing import Any

from azure.cosmos.aio import CosmosClient
from azure.identity.aio import DefaultAzureCredential, ManagedIdentityCredential

from config import Config

logger = logging.getLogger(__name__)

_PRODUCT_GROUPS_CONTAINER = "product-groups"


class AccessControlRepository:
    """Read/write product-to-group mappings from Cosmos DB."""

    def __init__(self):
        self._cosmos_endpoint = Config.COSMOS_DB_ENDPOINT
        self._database_name = Config.COSMOS_DB_DATABASE
        self._credential = None
        self._cosmos_client: CosmosClient | None = None

        # In-memory cache (populated on first access, invalidated by writes)
        self._product_groups: dict[str, Any] | None = None

        if not self._cosmos_endpoint:
            logger.error("COSMOS_DB_ENDPOINT not configured — access control will fail")

    # ── Public API — Product Groups ─────────────────────────────────────────

    async def get_product_groups(self, product_id: str) -> list[str]:
        """Return the Entra group IDs assigned to a product."""
        data = await self._load_all_product_groups()
        entry = data.get(product_id, {})
        return entry.get("groupIds", [])

    async def get_all_product_groups(self, force_reload: bool = False) -> dict[str, Any]:
        """Return full product-groups mapping (admin use).

        Returns: {"products": {"product-id": {"groupIds": [...], "groupNames": [...]}, ...}}

        Args:
            force_reload: If True, bypass in-memory cache and re-read from Cosmos DB.
        """
        if force_reload:
            self._product_groups = None
        data = await self._load_all_product_groups()
        return {"products": data}

    async def set_product_groups(
        self, product_id: str, group_ids: list[str], group_names: list[str] | None = None
    ) -> None:
        """Set the Entra groups for a product. Creates or updates the document."""
        entry = {
            "groupIds": group_ids,
            "groupNames": group_names or [],
        }

        container = await self._get_container()
        if container is None:
            raise RuntimeError("Cosmos DB is not available — cannot save product groups")

        doc = {"id": product_id, **entry}
        try:
            await container.upsert_item(doc)
            logger.info("Upserted product-groups for '%s': %d groups", product_id, len(group_ids))
            self._product_groups = None
        except Exception as exc:
            logger.exception("Failed to upsert product-groups for '%s'", product_id)
            raise RuntimeError(f"Failed to save product groups: {exc}") from exc

    async def delete_product_groups(self, product_id: str) -> bool:
        """Remove a product's group assignments. Returns True if it existed."""
        container = await self._get_container()
        if container is None:
            raise RuntimeError("Cosmos DB is not available — cannot delete product groups")

        try:
            await container.delete_item(item=product_id, partition_key=product_id)
            logger.info("Deleted product-groups for '%s'", product_id)
            self._product_groups = None
            return True
        except Exception as exc:
            if "NotFound" in str(exc) or "404" in str(exc):
                return False
            logger.exception("Failed to delete product-groups for '%s'", product_id)
            raise RuntimeError(f"Failed to delete product groups: {exc}") from exc

    # ── Access Control Logic ────────────────────────────────────────────────

    def filter_products_for_user(
        self,
        products: list[dict[str, Any]],
        user_groups: list[str],
        product_groups_data: dict[str, Any],
        is_admin: bool,
    ) -> list[dict[str, Any]]:
        """Filter a product list based on the user's Entra group memberships.

        - Admin users see everything.
        - Users with no groups see nothing (fail-closed).
        - Products with no group assignments are only visible to admins.
        """
        if is_admin:
            return products

        if not user_groups:
            return []

        user_group_set = set(g.lower() for g in user_groups)
        filtered = []
        products_map = product_groups_data.get("products", {})

        for product in products:
            product_id = product.get("id", "")
            product_group_ids = products_map.get(product_id, {}).get("groupIds", [])

            if not product_group_ids:
                # No groups assigned → only visible to admins (handled above)
                continue

            product_group_set = set(g.lower() for g in product_group_ids)
            if user_group_set & product_group_set:
                filtered.append(product)

        return filtered

    def user_can_access_product(
        self,
        product_id: str,
        user_groups: list[str],
        product_groups_data: dict[str, Any],
        is_admin: bool,
    ) -> bool:
        """Check if a user can access a specific product by group membership."""
        if is_admin:
            return True
        if not user_groups:
            return False

        product_group_ids = (
            product_groups_data.get("products", {})
            .get(product_id, {})
            .get("groupIds", [])
        )
        if not product_group_ids:
            return False  # Unassigned products are admin-only

        user_group_set = set(g.lower() for g in user_groups)
        product_group_set = set(g.lower() for g in product_group_ids)
        return bool(user_group_set & product_group_set)

    # ── Cleanup ─────────────────────────────────────────────────────────────

    async def close(self):
        if self._cosmos_client is not None:
            await self._cosmos_client.close()
            self._cosmos_client = None
        if self._credential is not None:
            await self._credential.close()
            self._credential = None

    # ── Internal: Cosmos DB I/O ─────────────────────────────────────────────

    async def _load_all_product_groups(self) -> dict[str, Any]:
        """Load all product-group documents into an in-memory dict keyed by product ID."""
        if self._product_groups is not None:
            logger.debug("Returning cached product-groups (%d entries)", len(self._product_groups))
            return self._product_groups

        logger.info(
            "Loading product-groups from Cosmos DB (endpoint=%s, db=%s)",
            self._cosmos_endpoint[:40] if self._cosmos_endpoint else "<empty>",
            self._database_name,
        )

        container = await self._get_container()
        if container is None:
            raise RuntimeError(
                f"_get_container() returned None (endpoint={self._cosmos_endpoint[:40]}, db={self._database_name})"
            )

        result: dict[str, Any] = {}
        raw_count = 0
        try:
            async for item in container.read_all_items():
                raw_count += 1
                product_id = item.get("id", "")
                logger.info("Cosmos item %d: id=%r, keys=%s", raw_count, product_id, list(item.keys()))
                if product_id:
                    result[product_id] = {
                        "groupIds": item.get("groupIds", []),
                        "groupNames": item.get("groupNames", []),
                    }
            logger.info("Loaded %d product-group mappings from Cosmos DB (raw_count=%d)", len(result), raw_count)
        except Exception as exc:
            logger.exception("Failed to load product-groups from Cosmos DB")
            raise RuntimeError(f"Cosmos DB query failed: {exc}") from exc

        self._product_groups = result
        return result

    async def _get_container(self):
        """Get (or lazily create) the Cosmos DB container client."""
        if not self._cosmos_endpoint:
            logger.warning("COSMOS_DB_ENDPOINT not configured — access control disabled")
            return None

        if self._cosmos_client is None:
            try:
                self._credential = self._build_credential()
                self._cosmos_client = CosmosClient(
                    url=self._cosmos_endpoint,
                    credential=self._credential,
                )
            except Exception:
                logger.exception("Failed to initialize Cosmos DB client")
                if self._credential is not None:
                    await self._credential.close()
                    self._credential = None
                return None

        try:
            database = self._cosmos_client.get_database_client(self._database_name)
            return database.get_container_client(_PRODUCT_GROUPS_CONTAINER)
        except Exception:
            logger.exception("Failed to get Cosmos DB container client")
            return None

    @staticmethod
    def _build_credential():
        """Build credential for Cosmos DB access.

        In Azure, uses ManagedIdentityCredential with NO client_id, which
        authenticates as the App Service's system-assigned managed identity
        (the one that has the Cosmos DB Data Contributor role).

        Locally, falls back to DefaultAzureCredential (az login).

        NOTE: We intentionally do NOT pass MICROSOFT_APP_ID here — that is
        the bot's User Assigned Managed Identity which has blob/bot
        permissions, not Cosmos DB RBAC.
        """
        if os.environ.get("WEBSITE_INSTANCE_ID"):
            # Running on App Service — use system-assigned MSI
            return ManagedIdentityCredential()
        return DefaultAzureCredential()

    def invalidate_cache(self):
        """Force reload from Cosmos DB on next access."""
        self._product_groups = None
