"""Entrypoint for the pipeline Container Apps Job.

This script is invoked by the ACA Job when a new blob is created in the
raw-videos container, or when Video Indexer calls back after completing
indexing.

Modes (set via PIPELINE_MODE env var):
    "full"         — Submit + poll + segment (default, legacy behavior)
    "submit"       — Submit videos to VI then exit (VI callback triggers segment)
    "segment-only" — Poll + segment only (triggered by VI callback)

Environment variables (set by ACA Job / Event Grid trigger):
    AZURE_SUBSCRIPTION_ID       — Azure subscription ID
    RESOURCE_GROUP              — Resource group containing all resources
    AZURE_STORAGE_ACCOUNT_NAME  — Storage account name (or auto-discovered)
    AZURE_STORAGE_BLOB_ENDPOINT — Storage blob endpoint (or auto-discovered)
    VIDEO_INDEXER_ACCOUNT_NAME  — VI account name (optional, auto-discovered)
    VIDEO_INGEST_MODE           — "direct-upload" (default) or "blob-url"
    AZURE_OPENAI_ENDPOINT       — Azure OpenAI endpoint for LLM step analysis
    LLM_STEP_ANALYSIS_ENABLED   — "true" (default) or "false"
    LLM_STEP_ANALYSIS_MODEL     — Model deployment name (default: "gpt-4o")
    PIPELINE_VERBOSE            — "true" for detailed output (default: "false")
    PIPELINE_MODE               — "full", "submit", or "segment-only"
    VI_CALLBACK_URL             — URL that VI will POST to when indexing completes
"""

import asyncio
import logging
import os
import sys

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    stream=sys.stdout,
)
logger = logging.getLogger("pipeline_entrypoint")


async def main() -> int:
    from video_indexer_pipeline import IndexingPipeline

    subscription_id = os.environ.get("AZURE_SUBSCRIPTION_ID", "")
    resource_group = os.environ.get("RESOURCE_GROUP", "")

    if not subscription_id:
        logger.error("AZURE_SUBSCRIPTION_ID is required")
        return 1
    if not resource_group:
        logger.error("RESOURCE_GROUP is required")
        return 1

    verbose = os.environ.get("PIPELINE_VERBOSE", "false").lower() == "true"
    ingest_mode = os.environ.get("VIDEO_INGEST_MODE", "direct-upload")
    vi_account = os.environ.get("VIDEO_INDEXER_ACCOUNT_NAME", "") or None
    pipeline_mode = os.environ.get("PIPELINE_MODE", "full").lower()
    callback_url = os.environ.get("VI_CALLBACK_URL", "")

    segment_only = pipeline_mode == "segment-only"
    # In "submit" mode, don't wait — the callback handles segmentation.
    # In "full" mode (legacy), wait for VI to finish.
    wait = pipeline_mode == "full"

    logger.info(
        "Pipeline job starting: subscription=%s, rg=%s, mode=%s, ingest=%s, verbose=%s",
        subscription_id,
        resource_group,
        pipeline_mode,
        ingest_mode,
        verbose,
    )

    pipeline = IndexingPipeline(
        subscription_id=subscription_id,
        resource_group=resource_group,
        vi_account_name=vi_account,
        ingest_mode=ingest_mode,
        verbose=verbose,
        dry_run=False,
        wait=wait,
        force_resegment=False,
        callback_url=callback_url,
        segment_only=segment_only,
    )

    try:
        await pipeline.initialize()
        await pipeline.run()
        logger.info("Pipeline job completed successfully")
        return 0
    except Exception:
        logger.exception("Pipeline job failed")
        return 1
    finally:
        await pipeline.close()


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
