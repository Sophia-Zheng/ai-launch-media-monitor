"""Shared helpers for all collectors.

Every collector follows the same path:
  fetch from API -> save_and_load(source, records)
which writes newline-delimited JSON to
  gs://{PROJECT}-launch-monitor/raw/{source}/dt=YYYY-MM-DD/data.json
and batch-loads it (free) into raw.{source}_raw, truncating only today's
partition so re-runs never duplicate data.

Auth: uses application-default credentials (gcloud auth application-default login).
Set your project via env var:  export GCP_PROJECT=your-project-id
"""

import json
import os
from datetime import date, datetime, timezone

from google.cloud import bigquery, storage

PROJECT_ID = os.environ["GCP_PROJECT"]          # fail loudly if unset
BUCKET_NAME = f"{PROJECT_ID}-launch-monitor"

_storage = storage.Client(project=PROJECT_ID)
_bq = bigquery.Client(project=PROJECT_ID)


def now_utc() -> str:
    return datetime.now(timezone.utc).isoformat()


def save_and_load(source: str, records: list[dict], day: str | None = None) -> None:
    """Write records to GCS, then batch-load into raw.{source}_raw.

    day: ISO date for the partition (defaults to today, UTC). Re-running for
    the same day overwrites both the GCS file and the BigQuery partition.
    """
    if not records:
        print(f"[{source}] no records, nothing to do")
        return

    day = day or date.today().isoformat()
    for r in records:                       # partition/lineage fields on every row
        r.setdefault("collect_day", day)
        r.setdefault("collected_at", now_utc())

    # 1. GCS: the immutable(ish) raw archive
    blob_path = f"raw/{source}/dt={day}/data.json"
    blob = _storage.bucket(BUCKET_NAME).blob(blob_path)
    ndjson = "\n".join(json.dumps(r, ensure_ascii=False) for r in records)
    blob.upload_from_string(ndjson, content_type="application/json")
    print(f"[{source}] wrote {len(records)} records to gs://{BUCKET_NAME}/{blob_path}")

    # 2. BigQuery: truncate-load today's partition only (idempotent re-runs)
    table = f"{PROJECT_ID}.raw.{source}_raw${day.replace('-', '')}"
    job_config = bigquery.LoadJobConfig(
        source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
        autodetect=True,
        write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
        time_partitioning=bigquery.TimePartitioning(
            type_=bigquery.TimePartitioningType.DAY
        ),
    )
    job = _bq.load_table_from_uri(
        f"gs://{BUCKET_NAME}/{blob_path}", table, job_config=job_config
    )
    job.result()  # wait; raises on error
    print(f"[{source}] loaded into {table}")