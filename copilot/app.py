"""Main entry point for the Procedure Generation Teams Bot service.

Runs an aiohttp web server that handles Bot Framework messages via the
/api/messages endpoint. All AI logic is delegated to the AI Foundry Agent
via agent_helper.py.
"""

import logging
import os
import sys
import traceback

from aiohttp import web
from botbuilder.core import TurnContext
from botbuilder.core.integration import aiohttp_error_middleware
from botbuilder.integration.aiohttp import (
    CloudAdapter,
    ConfigurationBotFrameworkAuthentication,
)

from config import Config
from bot import ProcedureBot
from storage_helper import StorageHelper
from agent_helper import AgentHelper
from storage_client import StorageClientFactory

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    stream=sys.stdout,
)
logger = logging.getLogger(__name__)

# ── CORS middleware ─────────────────────────────────────────────────────────

CORS_ALLOWED_ORIGIN = os.environ.get("CORS_ALLOWED_ORIGIN", "*")


@web.middleware
async def cors_middleware(request: web.Request, handler):
    """Add CORS headers (needed for Bot Framework channel service)."""
    if request.method == "OPTIONS":
        response = web.Response(status=204)
    else:
        try:
            response = await handler(request)
        except web.HTTPException as exc:
            response = exc

    response.headers["Access-Control-Allow-Origin"] = CORS_ALLOWED_ORIGIN
    response.headers["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS"
    response.headers["Access-Control-Allow-Headers"] = "Content-Type, Authorization"
    response.headers["Access-Control-Max-Age"] = "3600"
    return response


# ── Bot Framework Adapter ──────────────────────────────────────────────────

AUTH = ConfigurationBotFrameworkAuthentication(Config)
ADAPTER = CloudAdapter(AUTH)


async def on_error(context: TurnContext, error: Exception):
    """Global error handler for the bot adapter."""
    logger.error("Bot encountered an error:\n%s", traceback.format_exc())
    await context.send_activity("Sorry, something went wrong. Please try again.")


ADAPTER.on_turn_error = on_error

# ── Storage & Agent setup ──────────────────────────────────────────────────

STORAGE_FACTORY = StorageClientFactory()

_main_blob_client = None
if Config.STORAGE_ACCOUNT_NAME or Config.STORAGE_BLOB_ENDPOINT:
    _main_blob_client = STORAGE_FACTORY.get_client(
        account_name=Config.STORAGE_ACCOUNT_NAME,
        blob_endpoint=Config.STORAGE_BLOB_ENDPOINT,
    )

STORAGE_HELPER = StorageHelper(_main_blob_client) if _main_blob_client else None
AGENT_HELPER = AgentHelper(STORAGE_HELPER)
BOT = ProcedureBot(AGENT_HELPER)


# ── Routes ──────────────────────────────────────────────────────────────────

async def messages(req: web.Request) -> web.Response:
    """Bot Framework message endpoint."""
    try:
        body = await req.json()
        activity_type = body.get("type", "unknown")
        activity_name = body.get("name", "")
        attachments = body.get("attachments", [])
        text = body.get("text", "")
        logger.info(
            "Incoming activity: type=%s, name=%s, text=%s, attachments=%d",
            activity_type, activity_name, text[:100] if text else "", len(attachments),
        )
    except Exception:
        logger.info("Incoming request (non-JSON or parse error)")

    return await ADAPTER.process(req, BOT)


async def health(req: web.Request) -> web.Response:
    """Health check endpoint."""
    return web.json_response({"status": "healthy", "service": "procedure-generation-bot"})


# ── App lifecycle ───────────────────────────────────────────────────────────

async def on_startup(app: web.Application):
    """Initialize the AI Foundry Agent on startup."""
    if os.environ.get("SKIP_AGENT_INIT", "").strip().lower() in {"1", "true", "yes"}:
        logger.info("Skipping AI Foundry Agent initialization (SKIP_AGENT_INIT enabled)")
        return

    logger.info("Initializing AI Foundry Agent...")
    try:
        await AGENT_HELPER.initialize()
        logger.info("AI Foundry Agent initialized successfully")
    except Exception:
        logger.exception("Failed to initialize AI Foundry Agent — bot will not function correctly")


async def on_shutdown(app: web.Application):
    """Clean up resources on shutdown."""
    await AGENT_HELPER.close()
    await STORAGE_FACTORY.close()


def create_app() -> web.Application:
    app = web.Application(middlewares=[aiohttp_error_middleware, cors_middleware])
    app.router.add_post("/api/messages", messages)
    app.router.add_get("/api/health", health)
    app.on_startup.append(on_startup)
    app.on_shutdown.append(on_shutdown)
    return app


def resolve_runtime_port() -> int:
    """Choose a safe runtime port for local development."""
    configured_port = Config.PORT
    is_azure_app_service = bool(os.environ.get("WEBSITE_INSTANCE_ID"))

    if configured_port == 80 and not is_azure_app_service and os.name != "nt":
        logger.info("Using local-safe port 8000 instead of privileged port 80")
        return 8000

    return configured_port


if __name__ == "__main__":
    app = create_app()
    web.run_app(app, host=Config.HOST, port=resolve_runtime_port())
