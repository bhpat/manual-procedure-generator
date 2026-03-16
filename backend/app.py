"""Main entry point for the Procedure Generation backend API.

Runs an aiohttp web server that serves the REST API, clip proxy,
admin panel endpoints, and pipeline triggers.
"""

import logging
import os
import sys
from aiohttp import web


# ── CORS middleware ─────────────────────────────────────────────────────────

CORS_ALLOWED_ORIGIN = os.environ.get("CORS_ALLOWED_ORIGIN", "*")


@web.middleware
async def cors_middleware(request: web.Request, handler):
    """Add CORS headers so the separate frontend App Service can call the API.

    Also handles preflight OPTIONS requests for cross-origin video streaming.
    """
    if request.method == "OPTIONS":
        response = web.Response(status=204)
    else:
        try:
            response = await handler(request)
        except web.HTTPException as exc:
            response = exc

    response.headers["Access-Control-Allow-Origin"] = CORS_ALLOWED_ORIGIN
    response.headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE, OPTIONS"
    response.headers["Access-Control-Allow-Headers"] = "Content-Type, Authorization, Range"
    response.headers["Access-Control-Expose-Headers"] = "Content-Length, Content-Range, Accept-Ranges"
    response.headers["Access-Control-Max-Age"] = "3600"
    return response

from config import Config
from procedure_repository import ProcedureRepository
from auth_middleware import auth_middleware, is_admin, get_user_groups
from access_control import AccessControlRepository
from storage_client import StorageClientFactory

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    stream=sys.stdout,
)
logger = logging.getLogger(__name__)

# Shared storage client factory (single credential, single lifecycle — issue #48)
STORAGE_FACTORY = StorageClientFactory()

# Build BlobServiceClient for the main storage account
_main_blob_client = None
if Config.STORAGE_ACCOUNT_NAME or Config.STORAGE_BLOB_ENDPOINT:
    _main_blob_client = STORAGE_FACTORY.get_client(
        account_name=Config.STORAGE_ACCOUNT_NAME,
        blob_endpoint=Config.STORAGE_BLOB_ENDPOINT,
    )

# Storage helper and service instances
if _main_blob_client:
    logger.info("Main storage account configured")
else:
    logger.warning("Main storage account not configured — uploads and clip serving will be unavailable")

PROCEDURE_REPOSITORY = ProcedureRepository(blob_service_client=_main_blob_client)
ACCESS_CONTROL = AccessControlRepository()


# ── Routes ──────────────────────────────────────────────────────────────────

async def health(req: web.Request) -> web.Response:
    """Health check endpoint."""
    return web.json_response({"status": "healthy", "service": "procedure-generation"})


async def me(req: web.Request) -> web.Response:
    """Return the current authenticated user's info."""
    user = req.get("user", {})
    return web.json_response({
        "oid": user.get("oid", ""),
        "name": user.get("name", ""),
        "email": user.get("preferred_username", ""),
        "roles": user.get("roles", []),
        "isAdmin": "Admin" in user.get("roles", []),
    })


async def products(req: web.Request) -> web.Response:
    """List products that have generated procedures, filtered by user's Entra groups."""
    all_products = await PROCEDURE_REPOSITORY.list_products()

    admin = is_admin(req)
    user_groups = get_user_groups(req)
    product_groups_data = await ACCESS_CONTROL.get_all_product_groups()

    filtered = ACCESS_CONTROL.filter_products_for_user(
        all_products, user_groups, product_groups_data, admin
    )

    # Non-admin users only see products that are fully processed ("segmented")
    if not admin:
        filtered = [
            p for p in filtered
            if p.get("processingStatus") == "segmented"
        ]

    return web.json_response({"products": filtered})


async def product_steps(req: web.Request) -> web.Response:
    """Return ordered steps for a given product (if user has access)."""
    product_id = req.match_info.get("product_id", "")

    admin = is_admin(req)
    user_groups = get_user_groups(req)
    product_groups_data = await ACCESS_CONTROL.get_all_product_groups()

    if not ACCESS_CONTROL.user_can_access_product(
        product_id, user_groups, product_groups_data, admin
    ):
        return web.json_response(
            {"error": "forbidden", "message": "You do not have access to this product"},
            status=403,
        )

    steps = await PROCEDURE_REPOSITORY.get_product_steps(product_id)
    if steps is None:
        return web.json_response(
            {"error": "not_found", "message": f"Unknown product: {product_id}"},
            status=404,
        )
    return web.json_response({"productId": product_id, "steps": steps})


async def serve_clip(req: web.Request) -> web.StreamResponse:
    """Proxy video clips from Azure Blob Storage (processed-clips container)."""
    clip_path = req.match_info.get("clip_path", "")
    if not clip_path or ".." in clip_path:
        return web.Response(status=400, text="Invalid clip path")

    if _main_blob_client is None:
        return web.Response(status=503, text="Storage not configured")

    logger.info("Proxying clip: %s/%s", Config.PROCESSED_CLIPS_CONTAINER, clip_path)

    try:
        blob_client = _main_blob_client.get_blob_client(Config.PROCESSED_CLIPS_CONTAINER, clip_path)
        download = await blob_client.download_blob()
        properties = download.properties

        response = web.StreamResponse(
            status=200,
            headers={
                "Content-Type": properties.content_settings.content_type or "video/mp4",
                "Content-Length": str(properties.size),
                "Accept-Ranges": "bytes",
                "Cache-Control": "public, max-age=3600",
            },
        )
        await response.prepare(req)

        async for chunk in download.chunks():
            await response.write(chunk)

        await response.write_eof()
        return response

    except Exception:
        logger.exception("Failed to proxy clip: %s", clip_path)
        return web.Response(status=404, text="Clip not found")


# ── Admin API routes ────────────────────────────────────────────────────────

def _require_admin(req: web.Request) -> web.Response | None:
    """Return a 403 response if the user is not an admin, or None if OK."""
    if not is_admin(req):
        return web.json_response(
            {"error": "forbidden", "message": "Admin access required"},
            status=403,
        )
    return None


async def admin_get_product_groups(req: web.Request) -> web.Response:
    """Get all product-to-group assignments (always reads fresh from Cosmos)."""
    denied = _require_admin(req)
    if denied:
        return denied
    try:
        data = await ACCESS_CONTROL.get_all_product_groups(force_reload=True)
    except Exception as exc:
        logger.exception("Failed to load product-groups")
        return web.json_response(
            {"error": "cosmos_error", "message": str(exc)}, status=503
        )
    logger.info("admin_get_product_groups response: %d products", len(data.get("products", {})))
    # Include diagnostic info for debugging
    data["_debug"] = {
        "cosmos_endpoint": bool(Config.COSMOS_DB_ENDPOINT),
        "cosmos_database": Config.COSMOS_DB_DATABASE,
        "product_count": len(data.get("products", {})),
    }
    return web.json_response(data)


async def admin_set_product_groups(req: web.Request) -> web.Response:
    """Set Entra groups for a product."""
    denied = _require_admin(req)
    if denied:
        return denied
    product_id = req.match_info.get("product_id", "")
    try:
        body = await req.json()
    except Exception:
        return web.json_response({"error": "bad_request", "message": "Invalid JSON"}, status=400)

    group_ids = body.get("groupIds", [])
    group_names = body.get("groupNames", [])
    if not isinstance(group_ids, list):
        return web.json_response({"error": "bad_request", "message": "groupIds must be an array"}, status=400)

    try:
        await ACCESS_CONTROL.set_product_groups(product_id, group_ids, group_names)
    except RuntimeError as exc:
        return web.json_response({"error": "storage_error", "message": str(exc)}, status=503)
    return web.json_response({"status": "ok", "productId": product_id, "groupIds": group_ids})


async def admin_delete_product_groups(req: web.Request) -> web.Response:
    """Remove a product's group assignments."""
    denied = _require_admin(req)
    if denied:
        return denied
    product_id = req.match_info.get("product_id", "")
    try:
        found = await ACCESS_CONTROL.delete_product_groups(product_id)
    except RuntimeError as exc:
        return web.json_response({"error": "storage_error", "message": str(exc)}, status=503)
    if not found:
        return web.json_response({"error": "not_found", "message": "Product not found"}, status=404)
    return web.json_response({"status": "ok", "productId": product_id})


async def admin_search_groups(req: web.Request) -> web.Response:
    """Search Entra ID security groups by display name.

    Accepts a ?q= query parameter and searches via Graph API $filter.
    Returns up to 10 matching groups. Scalable for tenants with many groups.
    """
    denied = _require_admin(req)
    if denied:
        return denied

    query = req.query.get("q", "").strip()
    if len(query) < 2:
        return web.json_response({"groups": []})

    try:
        from azure.identity.aio import DefaultAzureCredential as _Cred, ManagedIdentityCredential as _MICred
        import aiohttp as _aiohttp

        credential = _MICred() if os.environ.get("WEBSITE_INSTANCE_ID") else _Cred()
        try:
            token = await credential.get_token("https://graph.microsoft.com/.default")
            # Use startsWith filter for efficient server-side search
            safe_q = query.replace("'", "''")
            graph_url = (
                f"https://graph.microsoft.com/v1.0/groups"
                f"?$filter=securityEnabled eq true and startsWith(displayName,'{safe_q}')"
                f"&$select=id,displayName,description&$top=10"
                f"&$count=true&$orderby=displayName"
            )

            async with _aiohttp.ClientSession() as session:
                async with session.get(
                    graph_url,
                    headers={
                        "Authorization": f"Bearer {token.token}",
                        "ConsistencyLevel": "eventual",
                    },
                ) as resp:
                    if resp.status != 200:
                        error_text = await resp.text()
                        logger.error("Graph API group search error: %s %s", resp.status, error_text)
                        return web.json_response(
                            {"error": "graph_error", "message": f"Graph API returned {resp.status}"},
                            status=502,
                        )
                    data = await resp.json()
                    # Exclude admin group from results
                    admin_gid = Config.ADMIN_GROUP_ID
                    groups = [
                        {"id": g["id"], "displayName": g.get("displayName", ""), "description": g.get("description", "")}
                        for g in data.get("value", [])
                        if g.get("id") != admin_gid
                    ]
                    return web.json_response({"groups": groups})
        finally:
            await credential.close()
    except Exception:
        logger.exception("Failed to search Entra groups from Graph API")
        return web.json_response(
            {"error": "internal", "message": "Failed to search groups"},
            status=500,
        )


async def admin_get_users_access(req: web.Request) -> web.Response:
    """List all users who have product access via Entra group membership.

    Resolves group memberships for all groups assigned to products and returns
    a flat user list with their groups and accessible products.
    Also includes members of the admin group (from ADMIN_GROUP_ID config).
    """
    denied = _require_admin(req)
    if denied:
        return denied

    # 1) Get all product-group assignments
    product_groups = await ACCESS_CONTROL.get_all_product_groups()
    products_map = product_groups.get("products", {})

    # Build group_id → {groupName, productIds, isAdmin} mapping
    group_info: dict[str, dict] = {}
    for product_id, entry in products_map.items():
        group_ids = entry.get("groupIds", [])
        group_names = entry.get("groupNames", [])
        for i, gid in enumerate(group_ids):
            if gid not in group_info:
                group_info[gid] = {
                    "groupName": group_names[i] if i < len(group_names) else gid,
                    "productIds": set(),
                    "isAdmin": False,
                }
            group_info[gid]["productIds"].add(product_id)

    # 2) Add admin group from config (not by scanning all groups)
    admin_group_id = Config.ADMIN_GROUP_ID
    if admin_group_id and admin_group_id not in group_info:
        all_product_ids = set(products_map.keys())
        group_info[admin_group_id] = {
            "groupName": Config.ADMIN_GROUP_NAME,
            "productIds": all_product_ids,
            "isAdmin": True,
        }

    if not group_info:
        return web.json_response({"users": []})

    # 3) For each unique group, fetch user members from Graph API
    try:
        from azure.identity.aio import DefaultAzureCredential as _Cred, ManagedIdentityCredential as _MICred
        import aiohttp as _aiohttp

        credential = _MICred() if os.environ.get("WEBSITE_INSTANCE_ID") else _Cred()
        try:
            token = await credential.get_token("https://graph.microsoft.com/.default")

            logger.info(
                "Users-access: %d groups to resolve (admin group: %s)",
                len(group_info), Config.ADMIN_GROUP_NAME if admin_group_id else "none",
            )

            users_by_id: dict[str, dict] = {}

            async with _aiohttp.ClientSession() as session:
                auth_headers = {"Authorization": f"Bearer {token.token}"}

                for group_id, info in group_info.items():
                    members_url = (
                        f"https://graph.microsoft.com/v1.0/groups/{group_id}/members"
                        f"?$top=100"
                    )
                    async with session.get(members_url, headers=auth_headers) as resp:
                        if resp.status != 200:
                            body = await resp.text()
                            logger.warning(
                                "Graph API: failed to get members for group %s (%s): %s — %s",
                                info["groupName"], group_id, resp.status, body[:200],
                            )
                            continue
                        data = await resp.json()
                        for member in data.get("value", []):
                            # Skip non-user objects (service principals, groups, etc.)
                            odata_type = member.get("@odata.type", "")
                            if odata_type and "user" not in odata_type.lower():
                                continue
                            uid = member.get("id", "")
                            display_name = member.get("displayName")
                            if not display_name:
                                raise RuntimeError(
                                    f"Graph API returned empty displayName for user {uid} "
                                    f"in group {info['groupName']}. "
                                    f"Ensure the system MSI has Directory.Read.All or "
                                    f"GroupMember.Read.All permission."
                                )
                            if uid not in users_by_id:
                                users_by_id[uid] = {
                                    "id": uid,
                                    "displayName": display_name,
                                    "groups": [],
                                    "products": set(),
                                    "isAdmin": False,
                                }
                            users_by_id[uid]["groups"].append({
                                "id": group_id,
                                "displayName": info["groupName"],
                            })
                            users_by_id[uid]["products"].update(info["productIds"])
                            if info.get("isAdmin"):
                                users_by_id[uid]["isAdmin"] = True

            # Convert sets to sorted lists for JSON serialization
            users_list = []
            for user in users_by_id.values():
                user["products"] = sorted(user["products"])
                users_list.append(user)
            users_list.sort(key=lambda u: (u.get("displayName") or "").lower())

            return web.json_response({"users": users_list})
        finally:
            await credential.close()
    except Exception as exc:
        logger.exception("Failed to resolve users access from Graph API")
        return web.json_response(
            {"error": "internal", "message": f"Failed to resolve users: {type(exc).__name__}: {exc}"},
            status=500,
        )


# ── App lifecycle ───────────────────────────────────────────────────────────

async def on_startup(app: web.Application):
    """Initialize backend resources on startup."""
    logger.info("Backend API starting up")


async def on_shutdown(app: web.Application):
    """Clean up resources on shutdown."""
    await ACCESS_CONTROL.close()
    await STORAGE_FACTORY.close()  # closes all BlobServiceClients + credential


# ── Pipeline triggers ───────────────────────────────────────────────────────

async def _start_aca_job(job_name: str, resource_group: str, label: str) -> tuple[bool, str]:
    """Start a Container Apps Job execution via ARM API.

    Returns (success, detail_message).
    """
    from azure.identity.aio import DefaultAzureCredential as _Cred, ManagedIdentityCredential as _MICred
    import aiohttp as _aiohttp

    credential = _MICred(client_id=Config.APP_ID) if Config.APP_ID else _Cred()
    try:
        token = await credential.get_token("https://management.azure.com/.default")
        subscription_id = os.environ.get("AZURE_SUBSCRIPTION_ID", "")
        start_url = (
            f"https://management.azure.com/subscriptions/{subscription_id}"
            f"/resourceGroups/{resource_group}"
            f"/providers/Microsoft.App/jobs/{job_name}"
            f"/start?api-version=2024-03-01"
        )
        async with _aiohttp.ClientSession() as session:
            async with session.post(
                start_url, json={},
                headers={"Authorization": f"Bearer {token.token}"},
            ) as resp:
                resp_text = await resp.text()
                if resp.status >= 300:
                    logger.error("Failed to start %s job: %s %s", label, resp.status, resp_text)
                    return False, f"ACA start failed: {resp.status}"
                logger.info("%s job started: %s", label, job_name)
                return True, "triggered"
    finally:
        await credential.close()


async def blob_created(req: web.Request) -> web.Response:
    """Receive Event Grid BlobCreated events for raw-videos container.

    Event Grid sends a validation handshake first, then delivers events.
    On each BlobCreated event, starts the submit pipeline job.
    """
    try:
        body = await req.json()
    except Exception:
        return web.json_response({"error": "invalid JSON"}, status=400)

    # Event Grid sends events as an array
    events = body if isinstance(body, list) else [body]

    # Handle Event Grid validation handshake
    for event in events:
        if event.get("eventType") == "Microsoft.EventGrid.SubscriptionValidationEvent":
            code = event.get("data", {}).get("validationCode", "")
            logger.info("Event Grid validation handshake: code=%s", code)
            return web.json_response({"validationResponse": code})

    # Process BlobCreated events
    job_name = os.environ.get("SUBMIT_JOB_NAME", "")
    resource_group = os.environ.get("PIPELINE_RESOURCE_GROUP", "")

    if not job_name or not resource_group:
        logger.warning(
            "blob-created: SUBMIT_JOB_NAME or PIPELINE_RESOURCE_GROUP not set — "
            "cannot start submit job"
        )
        return web.json_response(
            {"status": "error", "message": "Submit job not configured"}, status=503
        )

    for event in events:
        event_type = event.get("eventType", "")
        subject = event.get("subject", "")
        logger.info("Event Grid event: type=%s, subject=%s", event_type, subject)

        if event_type != "Microsoft.Storage.BlobCreated":
            continue

        # Only trigger for video files in raw-videos
        if not any(subject.lower().endswith(ext) for ext in (".mp4", ".mov", ".avi", ".wmv", ".mkv", ".webm")):
            logger.info("Ignoring non-video blob: %s", subject)
            continue

        try:
            ok, detail = await _start_aca_job(job_name, resource_group, "submit")
            if not ok:
                return web.json_response({"status": "error", "message": detail}, status=502)
        except Exception:
            logger.exception("blob-created: failed to start submit job")
            return web.json_response(
                {"status": "error", "message": "Failed to start submit job"}, status=500
            )

    return web.json_response({"status": "accepted"})


async def vi_callback(req: web.Request) -> web.Response:
    """Receive Video Indexer callback when indexing completes.

    VI POSTs to this URL with query params: id={videoId}&state={state}.
    When state is "Processed", we start a segment-only ACA Job run.
    """
    video_id = req.query.get("id", "")
    state = req.query.get("state", "")
    logger.info("VI callback received: videoId=%s, state=%s", video_id, state)

    if state != "Processed":
        logger.info("VI callback: state=%s (not Processed) — ignoring", state)
        return web.json_response({"status": "ignored", "state": state})

    # Start the segment job
    job_name = os.environ.get("SEGMENT_JOB_NAME", "")
    resource_group = os.environ.get("PIPELINE_RESOURCE_GROUP", "")

    if not job_name or not resource_group:
        logger.warning(
            "VI callback: SEGMENT_JOB_NAME or PIPELINE_RESOURCE_GROUP not set — "
            "cannot trigger segment job"
        )
        return web.json_response(
            {"status": "error", "message": "Pipeline job not configured"}, status=503
        )

    try:
        ok, detail = await _start_aca_job(job_name, resource_group, "segment")
        if not ok:
            return web.json_response({"status": "error", "message": detail}, status=502)
    except Exception:
        logger.exception("VI callback: failed to start segment job")
        return web.json_response(
            {"status": "error", "message": "Failed to start segment job"}, status=500
        )

    return web.json_response({"status": "triggered", "videoId": video_id})


def create_app() -> web.Application:
    app = web.Application(middlewares=[cors_middleware, auth_middleware])
    app.router.add_get("/api/health", health)
    app.router.add_get("/api/me", me)
    app.router.add_get("/api/products", products)
    app.router.add_get("/api/products/{product_id}/steps", product_steps)
    app.router.add_get("/clips/{clip_path:.+}", serve_clip)
    # Pipeline triggers (Event Grid blob-created → submit, VI callback → segment)
    app.router.add_post("/api/pipeline/blob-created", blob_created)
    app.router.add_post("/api/pipeline/vi-callback", vi_callback)
    # Admin routes (group-based access control)
    app.router.add_get("/api/admin/product-groups", admin_get_product_groups)
    app.router.add_put("/api/admin/product-groups/{product_id}", admin_set_product_groups)
    app.router.add_delete("/api/admin/product-groups/{product_id}", admin_delete_product_groups)
    app.router.add_get("/api/admin/search-groups", admin_search_groups)
    app.router.add_get("/api/admin/users-access", admin_get_users_access)
    app.on_startup.append(on_startup)
    app.on_shutdown.append(on_shutdown)
    return app


def resolve_runtime_port() -> int:
    """Choose a safe runtime port for local development.

    Azure App Service sets `PORT` appropriately. For local WSL/Linux runs,
    defaulting to privileged port 80 can fail for non-root users.
    """
    configured_port = Config.PORT
    is_azure_app_service = bool(os.environ.get("WEBSITE_INSTANCE_ID"))

    if configured_port == 80 and not is_azure_app_service and os.name != "nt":
        logger.info("Using local-safe port 8000 instead of privileged port 80")
        return 8000

    return configured_port


if __name__ == "__main__":
    app = create_app()
    web.run_app(app, host=Config.HOST, port=resolve_runtime_port())
