"""Enrichment: sentiment + topic classification of mention titles via Gemini.

Design:
  * Classifies DISTINCT titles (news syndication repeats headlines a lot),
    keyed by MD5 hash; results join back to marts.mentions on the hash.
  * Fixed topic taxonomy (not open-ended topic modelling) so the dashboard
    stays stable and launches are comparable.
  * Checkpointed to a local JSONL after every batch -> safe to interrupt and
    re-run; already-classified titles are skipped.
  * On completion, loads the full result set into raw.enrichment_raw.

Run:  export GCP_PROJECT=your-project-id
      export GEMINI_API_KEY=your-aistudio-key     # aistudio.google.com
      python enrichment/classify.py

Free-tier rate limits are handled with backoff; a full run over ~20-30k
distinct titles takes an hour or two unattended. Interrupt any time.
"""

import hashlib
import json
import os
import sys
import time

import requests
from google.cloud import bigquery

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "collectors"))
from common import PROJECT_ID, save_and_load

# If this model name 404s, check https://ai.google.dev/gemini-api/docs/models
MODEL = "gemini-flash-lite-latest"
API = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent"
KEY = os.environ["GEMINI_API_KEY"]

BATCH = 50
CHECKPOINT = os.path.join(os.path.dirname(__file__), "checkpoint.jsonl")

TOPICS = [
    "capability",                 # model performance, benchmarks, what it can do
    "safety_and_government",      # reviews, export controls, regulation, policy
    "availability_and_access",    # launches, rollouts, suspensions, pricing tiers
    "business_and_partnerships",  # deals, integrations (e.g. Siri), enterprise
    "competition",                # head-to-head framing between labs
    "product_features",           # apps, UI, consumer features
    "other",
]

PROMPT = f"""You classify headlines about AI companies (OpenAI, Anthropic, Google DeepMind).
For each numbered headline, return sentiment toward the company featured
("positive", "neutral", or "negative") and exactly one topic from:
{", ".join(TOPICS)}.
Headlines may be in any language. Respond with ONLY a JSON array:
[{{"i": <number>, "sentiment": "...", "topic": "..."}}, ...]

Headlines:
"""


def title_hash(title: str) -> str:
    return hashlib.md5(title.encode("utf-8")).hexdigest()


def pending_titles() -> list[str]:
    done = set()
    if os.path.exists(CHECKPOINT):
        with open(CHECKPOINT, encoding="utf-8") as f:
            done = {json.loads(line)["title_hash"] for line in f if line.strip()}
    bq = bigquery.Client(project=PROJECT_ID)
    rows = bq.query(
        "SELECT DISTINCT title FROM `marts.mentions` WHERE title IS NOT NULL"
    ).result()
    titles = [r.title for r in rows if title_hash(r.title) not in done]
    print(f"{len(titles)} distinct titles to classify ({len(done)} already done)")
    return titles


def classify_batch(titles: list[str]) -> list[dict]:
    numbered = "\n".join(f"{i}. {t}" for i, t in enumerate(titles))
    body = {
        "contents": [{"parts": [{"text": PROMPT + numbered}]}],
        "generationConfig": {"response_mime_type": "application/json"},
    }
    for attempt in range(8):
        try:
            resp = requests.post(API, params={"key": KEY}, json=body, timeout=120)
        except (requests.Timeout, requests.ConnectionError) as e:
            wait = 20 * (attempt + 1)
            print(f"  network issue ({type(e).__name__}), waiting {wait}s")
            time.sleep(wait)
            continue
        if resp.status_code in (429, 500, 502, 503, 504):   # rate limit / overload: back off
            wait = 20 * (attempt + 1)
            print(f"  API busy ({resp.status_code}), waiting {wait}s")
            time.sleep(wait)
            continue
        resp.raise_for_status()
        text = resp.json()["candidates"][0]["content"]["parts"][0]["text"]
        results = json.loads(text)
        out = []
        for r in results:
            i = r.get("i")
            if i is None or not (0 <= i < len(titles)):
                continue
            topic = r.get("topic") if r.get("topic") in TOPICS else "other"
            sent = r.get("sentiment") if r.get("sentiment") in ("positive", "neutral", "negative") else "neutral"
            out.append(
                {
                    "title_hash": title_hash(titles[i]),
                    "title": titles[i],
                    "sentiment": sent,
                    "topic": topic,
                    "model": MODEL,
                }
            )
        return out
    raise RuntimeError("giving up after repeated rate limits")


def main() -> None:
    titles = pending_titles()
    with open(CHECKPOINT, "a", encoding="utf-8") as ckpt:
        for start in range(0, len(titles), BATCH):
            batch = titles[start : start + BATCH]
            try:
                results = classify_batch(batch)
            except (json.JSONDecodeError, KeyError) as e:
                print(f"  batch at {start} failed to parse ({e}) -- skipping")
                continue
            for r in results:
                ckpt.write(json.dumps(r, ensure_ascii=False) + "\n")
            ckpt.flush()
            done = min(start + BATCH, len(titles))
            if done % 500 < BATCH:
                print(f"  {done}/{len(titles)} classified")
            time.sleep(1)  # stay under free-tier requests/min

    with open(CHECKPOINT, encoding="utf-8") as f:
        records = [json.loads(line) for line in f if line.strip()]
    # dedupe (re-runs may append duplicates)
    records = list({r["title_hash"]: r for r in records}.values())
    save_and_load("enrichment", records)
    print("Enrichment complete.")


if __name__ == "__main__":
    main()