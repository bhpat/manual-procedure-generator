# Video Processing Pipeline — Step-by-Step Walkthrough

This document explains exactly what happens to a video after it lands in Azure Blob Storage, tracing the full journey from raw upload through to viewable procedure on the web app.

---

## High-Level Flow

```
raw-videos/             Video Indexer           ffmpeg              processed-clips/
(Blob Storage)     ──►  (Azure AI)         ──►  (local/container)  ──►  (Blob Storage)
                                                                    ──►  metadata/procedures/
```

The pipeline is executed by running `video_indexer_pipeline.py`. It performs three stages in a single invocation:

1. **Submission** — find new videos, upload them to Azure Video Indexer
2. **Polling** — check Video Indexer for processing completion
3. **Segmentation** — extract step ranges from VI insights, splice clips with ffmpeg, write procedure metadata

---

## Prerequisites

Before the pipeline can run:

- `az login` — the script uses Azure CLI under the hood for ARM API calls (Video Indexer access token, resource discovery)
- `DefaultAzureCredential` — used for all Blob Storage reads/writes (RBAC, no keys or SAS tokens)
- `ffmpeg` installed and on `PATH` — required for the segmentation stage
- Environment variables set (or auto-discovered from `--resource-group`):
  - `AZURE_SUBSCRIPTION_ID`
  - `RESOURCE_GROUP`
  - `AZURE_STORAGE_ACCOUNT_NAME` or `AZURE_STORAGE_BLOB_ENDPOINT`
  - (Optional) `VIDEO_INDEXER_ACCOUNT_NAME` — auto-discovered if omitted

```bash
cd copilot
python video_indexer_pipeline.py --resource-group rg-procgen-dev-xxx --verbose
```

Add `--wait` to block until all videos finish processing (polls with live progress). Add `--dry-run` to preview without making API calls.

---

## Stage 1: Submission

### 1.1 — Discover raw videos

The pipeline lists all blobs in the `raw-videos` container. Any blob ending in a video extension (`.mp4`, `.mov`, `.avi`, `.wmv`, `.mkv`, `.webm`) is collected as a candidate.

```
raw-videos/
  brake-caliper/How_to_rebuild_a_brake_caliper.mp4
  frame-rail-pump-assembly/Frame_rail_pump_assembly.mp4
```

Each blob is represented internally as a `RawVideo(blob_name, size_bytes, etag)`.

### 1.2 — Check for existing manifest

For each raw video, the pipeline derives a manifest name by converting the blob path to a flat filename:

```
raw-videos/brake-caliper/How_to_rebuild_a_brake_caliper.mp4
  → metadata/indexing-jobs/brake-caliper__How_to_rebuild_a_brake_caliper.mp4.json
```

If a manifest already exists with status `submitted`, `processing`, or `completed`, the video is **skipped** (idempotent). This means re-running the pipeline is safe and won't double-submit.

### 1.3 — Resolve Video Indexer credentials

The `VideoIndexerClient.from_azure()` factory method:

1. Queries the Azure Resource Provider for the latest stable API version for `Microsoft.VideoIndexer/accounts`
2. Resolves the Video Indexer account in the resource group (auto-discovered or specified by name)
3. Calls the ARM API `generateAccessToken` endpoint to get a contributor-scoped access token
4. Constructs the base URL: `https://api.videoindexer.ai/{location}/Accounts/{accountId}`

### 1.4 — Upload video to Video Indexer

The pipeline supports two ingest modes (controlled by `--ingest-mode`, default: `direct-upload`):

#### Direct Upload (default, SAS-free)

1. Download the raw video bytes from Blob Storage via RBAC (`DefaultAzureCredential`)
2. POST the bytes as a `multipart/form-data` upload to `POST {base}/Videos` with params: `accessToken`, `name`, `privacy=Private`, `language=English`, `externalId={blob_name}`
3. Video Indexer returns a `videoId`

#### Blob URL (legacy, requires SAS)

1. Generate a user-delegation SAS token for the blob (read-only, 2-hour expiry)
2. POST to `POST {base}/Videos` with `videoUrl={blob_url_with_sas}`
3. Video Indexer fetches the video from the SAS URL

### 1.5 — Write the job manifest

After successful submission, the manifest is written to blob storage:

```json
// metadata/indexing-jobs/brake-caliper__How_to_rebuild_a_brake_caliper.mp4.json
{
  "jobType": "video-indexing",
  "status": "submitted",
  "createdAt": "2026-02-22T10:00:00+00:00",
  "updatedAt": "2026-02-22T10:00:01+00:00",
  "productId": "brake-caliper",
  "source": {
    "container": "raw-videos",
    "blobName": "brake-caliper/How_to_rebuild_a_brake_caliper.mp4",
    "sizeBytes": 52428800,
    "etag": "\"0x8D...\""
  },
  "videoIndexer": {
    "submitted": true,
    "accountName": "vi-procgen-dev-xxx",
    "accountLocation": "westus2",
    "videoId": "abc123def456",
    "submittedAt": "2026-02-22T10:00:01+00:00",
    "insightsUrl": ""
  }
}
```

The `productId` is derived from the first path segment of the blob name (e.g., `brake-caliper/video.mp4` → `brake-caliper`).

---

## Stage 2: Polling

After submission, the pipeline polls all manifests with status `submitted` or `processing`.

### 2.1 — List indexing-job manifests

All blobs under `metadata/indexing-jobs/` are scanned. Only manifests in `submitted` or `processing` state are checked.

### 2.2 — Query Video Indexer state

For each in-progress job, the pipeline calls:

```
GET https://api.videoindexer.ai/{location}/Accounts/{accountId}/Videos/{videoId}/Index
    ?accessToken={token}
```

> **Note:** The `/Videos/{id}/Index` endpoint is used instead of the bare `/Videos/{id}` because some VI account configurations return 404 on the bare endpoint. This is a known quirk.

The response includes:
- `state` — e.g., `"Processing"`, `"Processed"`, `"Failed"`
- `videos[0].processingProgress` — e.g., `"42%"`

### 2.3 — Update manifest state

Based on the VI response:

| VI State | Manifest Status | Action |
|----------|----------------|--------|
| `Processed` / `Completed` | `completed` | Fetch full index, extract insights summary, record `completedAt` and `insightsUrl` |
| `Failed` / `Error` | `failed` | Record failure |
| Anything else | `processing` | Continue polling on next run |

The insights summary recorded includes: duration, topic count, keyword count, sentiment count, and speaker count.

### 2.4 — Wait mode (optional)

With `--wait`, the pipeline enters a blocking loop:
- Every 15 seconds, it prints live progress for each in-progress video (state + percentage)
- Re-polls all manifests each iteration
- Exits when no videos are in `processing` state (or after 30-minute timeout)

```
[wait] 01:30 elapsed — 1 still processing, 0 completed
  [Brake Caliper Rebuild] state=Processing  progress=67%
[wait] 01:45 elapsed — 1 still processing, 0 completed
  [Brake Caliper Rebuild] state=Processing  progress=89%
[wait] All done! completed=1, failed=0 (112s elapsed)
```

---

## Stage 3: Segmentation

This is where completed videos are turned into step-by-step procedures with individual video clips.

### 3.1 — Find completed, unsegmented jobs

The pipeline scans `metadata/indexing-jobs/` for manifests where `status == "completed"`. For each, it checks whether a procedure document already exists at `metadata/procedures/{product-id}.json`. If it does, the job is skipped (idempotent).

### 3.2 — Fetch the full Video Indexer index

For each unsegmented job, the pipeline fetches the complete index from Video Indexer:

```
GET {base}/Videos/{videoId}/Index?accessToken={token}
```

This returns the full insights payload including:
- **Scenes** — semantic groupings of visually/thematically related shots
- **Shots** — individual camera cuts with start/end times
- **Transcript** — speech-to-text segments with timestamps
- **Topics, keywords, sentiments, speakers** — summarized metadata

### 3.3 — Derive step boundaries

The `_build_step_ranges()` method determines where to split the video into steps:

1. **Prefer scenes** — If Video Indexer identified scenes (semantic shot groups), use them as step boundaries. Scenes produce more meaningful steps because they group related shots together.

2. **Fall back to shots** — If no scenes are available, use raw shot boundaries. Adjacent/overlapping shots are merged using gap-based splitting (shots separated by < 0.5 seconds are merged; distinct pauses are preserved as step boundaries).

3. **Limit to max steps** — If there are more ranges than `max_steps` (default: 12), ranges are consolidated by grouping adjacent ones proportionally.

4. **Ensure minimum steps** — If fewer than 3 steps exist, the longest segments are split into equal parts targeting ~75 seconds per step. This prevents a single giant step for short videos with few scene changes.

#### Time format parsing

Video Indexer may return times in multiple formats. The pipeline handles all of them:
- ISO 8601 duration: `PT1H2M3.5S`
- Colon-separated: `1:02:03.500` or `02:03.500`
- Raw seconds: `123.5`

### 3.4 — Generate step titles and descriptions

For each step range:

- **Title**: The first few words (up to 8) from the transcript segments overlapping the time range, title-cased. Falls back to `"Procedure step"` if no transcript is available (silent videos).

- **Description**: The concatenated text from up to 2 transcript segments overlapping the time range. Falls back to `"Complete the actions shown in this segment."` if no transcript exists.

### 3.5 — Download the raw video

The full raw video is downloaded from `raw-videos/` to a temporary directory on disk. This is needed because ffmpeg operates on local files.

### 3.6 — Splice clips with ffmpeg

For each step, ffmpeg extracts a clip from the source video:

```bash
ffmpeg -y \
  -ss {start_seconds} \
  -i {source_video_path} \
  -t {duration_seconds} \
  -c:v libx264 -preset veryfast -crf 23 \
  -c:a aac \
  {output_clip_path}
```

Parameters:
- `-ss` — seek to start time (placed before `-i` for fast seeking)
- `-t` — clip duration
- `-c:v libx264 -preset veryfast -crf 23` — H.264 encoding, fast with good quality balance
- `-c:a aac` — AAC audio encoding

Output filename pattern: `{base_video_name}-step-{nn}.mp4`

### 3.7 — Upload clips to Blob Storage

Each clip is uploaded to the `processed-clips` container:

```
processed-clips/
  brake-caliper/How_to_rebuild_a_brake_caliper-step-01.mp4
  brake-caliper/How_to_rebuild_a_brake_caliper-step-02.mp4
  brake-caliper/How_to_rebuild_a_brake_caliper-step-03.mp4
```

Uploads use `DefaultAzureCredential` with `content_type=video/mp4`.

### 3.8 — Write procedure metadata

A procedure document is written to `metadata/procedures/{product-id}.json`:

```json
{
  "id": "brake-caliper",
  "name": "Brake Caliper",
  "description": "Auto-generated procedure for Brake Caliper.",
  "sourceVideoFilename": "How_to_rebuild_a_brake_caliper.mp4",
  "updatedAt": "2026-02-22T10:05:00+00:00",
  "videoIndexerVideoId": "abc123def456",
  "steps": [
    {
      "stepNumber": 1,
      "title": "Remove the caliper from the bracket",
      "description": "First remove the two slide pins holding the caliper to the bracket.",
      "clipPath": "brake-caliper/How_to_rebuild_a_brake_caliper-step-01.mp4",
      "durationSeconds": 42
    },
    {
      "stepNumber": 2,
      "title": "Inspect and clean the bore",
      "description": "Clean out the piston bore and inspect the seal groove for damage.",
      "clipPath": "brake-caliper/How_to_rebuild_a_brake_caliper-step-02.mp4",
      "durationSeconds": 55
    }
  ]
}
```

### 3.9 — Update the indexing-job manifest

The original manifest is updated with segmentation status:

```json
{
  "segmentation": {
    "status": "completed",
    "procedureBlob": "procedures/brake-caliper.json",
    "generatedAt": "2026-02-22T10:05:00+00:00"
  }
}
```

If segmentation fails, the status is set to `"error"` with a `lastError` field.

---

## Stage 4: Serving (Web App)

After the pipeline completes, the procedure is immediately available on the web app.

### 4.1 — Product listing

`GET /api/products` — The `ProcedureRepository` lists all JSON files in `metadata/procedures/` and all indexing manifests in `metadata/indexing-jobs/`. It merges these to build a product list with processing status:

| Status | Meaning |
|--------|---------|
| `segmented` | Procedure JSON exists with steps — fully ready |
| `indexed` | Video Indexer completed, but segmentation not yet done |
| `indexing` | Video submitted or still processing in Video Indexer |
| `error` | Indexing or segmentation failed |

### 4.2 — Step retrieval

`GET /api/products/{id}/steps` — Reads `metadata/procedures/{id}.json` from blob storage. Returns ordered steps with clip URLs pointing to the backend proxy.

### 4.3 — Clip proxy

`GET /clips/{path}` — The backend streams the clip from the `processed-clips` blob container using `DefaultAzureCredential`. This keeps blob storage completely private (no public access, no SAS tokens to the browser). The response includes proper content type, content length, and cache headers.

### 4.4 — React frontend

The React app fetches the product list and step data from the API, then renders each step as a card with a `<video>` player on the left and description text on the right. The video `src` attribute points to `/clips/{clipPath}`, which Vite proxies to the Python backend in local dev.

---

## Blob Storage Layout (Post-Pipeline)

```
stprocgendevxxx/
├── raw-videos/
│   └── brake-caliper/
│       └── How_to_rebuild_a_brake_caliper.mp4          ← original upload
├── processed-clips/
│   └── brake-caliper/
│       ├── How_to_rebuild_a_brake_caliper-step-01.mp4  ← spliced clips
│       ├── How_to_rebuild_a_brake_caliper-step-02.mp4
│       └── How_to_rebuild_a_brake_caliper-step-03.mp4
└── metadata/
    ├── indexing-jobs/
    │   └── brake-caliper__How_to_rebuild_a_brake_caliper.mp4.json  ← job tracking
    └── procedures/
        └── brake-caliper.json                          ← procedure document
```

---

## Authentication Summary

Every interaction in the pipeline uses Managed Identity / Entra ID — no service keys or SAS tokens (except the legacy `blob-url` ingest mode, which generates a short-lived user-delegation SAS):

| Interaction | Auth Method |
|-------------|------------|
| Pipeline → Blob Storage | `DefaultAzureCredential` (RBAC: Storage Blob Data Contributor) |
| Pipeline → Video Indexer ARM API | `az rest` (Azure CLI session, ARM bearer token) |
| Pipeline → Video Indexer Data API | VI access token (generated via ARM `generateAccessToken`) |
| Backend → Blob Storage (clip proxy) | `DefaultAzureCredential` or `ManagedIdentityCredential` |
| Video Indexer → Blob Storage | VI System-Assigned MSI (RBAC: Storage Blob Data Contributor) |

---

## Error Handling & Idempotency

- **Duplicate submission prevention**: Manifests with status `submitted`/`processing`/`completed` are skipped on re-run.
- **Duplicate segmentation prevention**: If `procedures/{product-id}.json` exists, segmentation is skipped.
- **Partial failure tolerance**: If one video fails submission, polling, or segmentation, others continue. Errors are collected and reported in the summary.
- **Manifest error tracking**: Failed operations write error details into the manifest (`lastError` fields) for diagnostics.
- **ffmpeg not found**: If ffmpeg is not on PATH, the segmentation stage is skipped entirely (submission and polling still run).

---

## Pipeline Summary Output

At the end of each run, the pipeline prints a summary:

```
raw videos scanned: 2
submitted: 1
skipped existing submitted/processing/completed: 1
polling: checked=1, updated=1, completed=1, processing=0, failed=0, errors=0
segmentation: checked=1, generated=1, skipped_existing=0, errors=0
```
