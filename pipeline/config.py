"""Configuration for the Video Processing Pipeline.

Contains only the settings relevant to the pipeline — no Bot Framework
or Agent SDK settings.  Loaded from environment variables.
"""

import os

# Load .env file for local development (optional dependency)
try:
    from dotenv import load_dotenv

    load_dotenv()
except ImportError:
    pass


class Config:
    """Pipeline configuration loaded from environment variables."""

    # Azure Storage
    STORAGE_ACCOUNT_NAME = os.environ.get("AZURE_STORAGE_ACCOUNT_NAME", "")
    STORAGE_BLOB_ENDPOINT = os.environ.get("AZURE_STORAGE_BLOB_ENDPOINT", "")
    RAW_VIDEOS_CONTAINER = "raw-videos"
    PROCESSED_CLIPS_CONTAINER = "processed-clips"
    METADATA_CONTAINER = "metadata"

    # Azure OpenAI (used for LLM step analysis)
    AZURE_OPENAI_ENDPOINT = os.environ.get("AZURE_OPENAI_ENDPOINT", "")
    LLM_STEP_ANALYSIS_ENABLED = os.environ.get("LLM_STEP_ANALYSIS_ENABLED", "true").lower() == "true"
    LLM_STEP_ANALYSIS_MODEL = os.environ.get("LLM_STEP_ANALYSIS_MODEL", "gpt-4o")
    LLM_STEP_ANALYSIS_MAX_TOKENS = int(os.environ.get("LLM_STEP_ANALYSIS_MAX_TOKENS", "4096"))
    VI_FALLBACK_MAX_STEPS = int(os.environ.get("VI_FALLBACK_MAX_STEPS", "20"))
