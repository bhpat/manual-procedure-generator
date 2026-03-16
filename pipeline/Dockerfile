FROM python:3.12-slim

# Install ffmpeg (required for video segmentation)
RUN apt-get update && \
    apt-get install -y --no-install-recommends ffmpeg && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Install Python dependencies (only pipeline-relevant subset)
COPY requirements.txt /app/
RUN pip install --no-cache-dir -r requirements.txt

# Copy pipeline code
COPY config.py video_indexer_pipeline.py pipeline_entrypoint.py /app/

ENV PYTHONUNBUFFERED=1

ENTRYPOINT ["python", "pipeline_entrypoint.py"]
