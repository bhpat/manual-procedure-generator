"""Configuration for the Procedure Generation bot."""

import os

# Load .env file for local development (optional dependency)
try:
    from dotenv import load_dotenv

    load_dotenv()
except ImportError:
    pass


class Config:
    """Application configuration loaded from environment variables.

    Property names match what ConfigurationBotFrameworkAuthentication expects.
    """

    # Bot Framework settings (UserAssignedMSI in Azure, anonymous locally)
    APP_ID = os.environ.get("MICROSOFT_APP_ID", "")
    APP_TYPE = os.environ.get("MICROSOFT_APP_TYPE", "") or ("UserAssignedMsi" if os.environ.get("MICROSOFT_APP_ID") else "")
    APP_TENANTID = os.environ.get("MICROSOFT_APP_TENANT_ID", "")
    APP_PASSWORD = ""  # Not used with MSI

    # Azure Storage
    STORAGE_ACCOUNT_NAME = os.environ.get("AZURE_STORAGE_ACCOUNT_NAME", "")
    STORAGE_BLOB_ENDPOINT = os.environ.get("AZURE_STORAGE_BLOB_ENDPOINT", "")
    RAW_VIDEOS_CONTAINER = "raw-videos"
    PROCESSED_CLIPS_CONTAINER = "processed-clips"
    METADATA_CONTAINER = "metadata"

    # Cosmos DB (access control metadata)
    COSMOS_DB_ENDPOINT = os.environ.get("COSMOS_DB_ENDPOINT", "")
    COSMOS_DB_DATABASE = os.environ.get("COSMOS_DB_DATABASE", "access-control")

    # Admin Entra group (members see all products; used by users-access endpoint)
    ADMIN_GROUP_ID = os.environ.get("ADMIN_GROUP_ID", "")
    ADMIN_GROUP_NAME = os.environ.get("ADMIN_GROUP_NAME", "ProcGen-Admins")

    # Azure AI Foundry / Agent SDK
    AI_PROJECT_ENDPOINT = os.environ.get("AZURE_AI_PROJECT_ENDPOINT", "")
    AI_PROJECT_CONNECTION_STRING = os.environ.get("AZURE_AI_PROJECT_CONNECTION_STRING", "")
    MODEL_DEPLOYMENT_NAME = os.environ.get("MODEL_DEPLOYMENT_NAME", "gpt-4o")
    AGENT_ID = os.environ.get("AZURE_AI_AGENT_ID", "")
    AGENT_NAME = os.environ.get("AZURE_AI_AGENT_NAME", "procedure-generation-bot")

    # Azure OpenAI (used by video pipeline for LLM step analysis)
    AZURE_OPENAI_ENDPOINT = os.environ.get("AZURE_OPENAI_ENDPOINT", "")
    LLM_STEP_ANALYSIS_ENABLED = os.environ.get("LLM_STEP_ANALYSIS_ENABLED", "true").lower() == "true"
    LLM_STEP_ANALYSIS_MODEL = os.environ.get("LLM_STEP_ANALYSIS_MODEL", "gpt-4o")
    LLM_STEP_ANALYSIS_MAX_TOKENS = int(os.environ.get("LLM_STEP_ANALYSIS_MAX_TOKENS", "4096"))
    VI_FALLBACK_MAX_STEPS = int(os.environ.get("VI_FALLBACK_MAX_STEPS", "20"))

    # Server
    HOST = os.environ.get("HOST", "0.0.0.0")
    PORT = int(os.environ.get("PORT", 8000))

    # Entra ID authentication for the web UI
    ENTRA_CLIENT_ID = os.environ.get("ENTRA_CLIENT_ID", "")
    ENTRA_TENANT_ID = os.environ.get("ENTRA_TENANT_ID", "")
