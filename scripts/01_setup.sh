#!/usr/bin/env bash
set -euo pipefail

# ── Edit this one line ───────────────────────────────────────────
PROJECT_ID="bdao-ecda"
# ─────────────────────────────────────────────────────────────────

# Everything lives in the US multi-region because the GDELT public
# dataset (gdelt-bq) is in US, and BigQuery cannot query across regions.
LOCATION="US"
BUCKET="gs://${PROJECT_ID}-launch-monitor"

gcloud config set project "${PROJECT_ID}"

# APIs: BigQuery, scheduled queries (Data Transfer), GCS, YouTube Data API v3
gcloud services enable \
  bigquery.googleapis.com \
  bigquerydatatransfer.googleapis.com \
  storage.googleapis.com \
  youtube.googleapis.com

# Three datasets, one per pipeline layer
bq --location="${LOCATION}" mk --dataset \
  --description "Raw layer: as-landed data, one table per source" \
  "${PROJECT_ID}:raw" || echo "dataset raw already exists"

bq --location="${LOCATION}" mk --dataset \
  --description "Staging layer: cleaned and normalized views" \
  "${PROJECT_ID}:staging" || echo "dataset staging already exists"

bq --location="${LOCATION}" mk --dataset \
  --description "Marts layer: entities, mentions, daily metrics" \
  "${PROJECT_ID}:marts" || echo "dataset marts already exists"

# One bucket for the immutable raw JSON archive.
# Collectors will write to: ${BUCKET}/raw/{source}/dt=YYYY-MM-DD/data.json
gcloud storage buckets create "${BUCKET}" \
  --location="${LOCATION}" \
  --uniform-bucket-level-access || echo "bucket already exists"

echo ""
echo "Done. Datasets: raw, staging, marts (location ${LOCATION})"
echo "Bucket:   ${BUCKET}"
echo "Next:     run 02_entity_dictionary.sql in the BigQuery console"