"""Hacker News collector (Algolia search API -- no auth, no key).

Collects every HN story since WINDOW_START matching the keyword queries,
with points and comment counts as of collection time. Re-running daily
re-snapshots the full window (cheap: it's a few thousand small records),
so engagement growth is visible across collect_days.

Run:  export GCP_PROJECT=your-project-id
      python collectors/hackernews.py
"""

import os
import sys
import time
from datetime import datetime, timezone

import requests

sys.path.append(os.path.dirname(__file__))
from common import save_and_load

API = "https://hn.algolia.com/api/v1/search_by_date"
WINDOW_START = datetime(2026, 5, 25, tzinfo=timezone.utc)

QUERIES = [
    "openai", "chatgpt", "gpt-5.6",
    "anthropic", "claude",
    "gemini", "deepmind",
]


def fetch_query(query: str) -> list[dict]:
    records, page = [], 0
    since = int(WINDOW_START.timestamp())
    while True:
        resp = requests.get(
            API,
            params={
                "query": query,
                "tags": "story",
                "numericFilters": f"created_at_i>={since}",
                "hitsPerPage": 100,
                "page": page,
            },
            timeout=30,
        )
        resp.raise_for_status()
        data = resp.json()
        for hit in data.get("hits", []):
            records.append(
                {
                    "story_id": hit["objectID"],
                    "title": hit.get("title"),
                    "url": hit.get("url"),
                    "points": hit.get("points") or 0,
                    "num_comments": hit.get("num_comments") or 0,
                    "author": hit.get("author"),
                    "created_at": hit.get("created_at"),
                    "origin": f"search:{query}",
                }
            )
        page += 1
        if page >= data.get("nbPages", 0):
            return records
        time.sleep(0.3)  # be polite; Algolia allows ~10k req/hr anyway


def main() -> None:
    records, seen = [], set()
    for q in QUERIES:
        hits = fetch_query(q)
        new = [r for r in hits if r["story_id"] not in seen]
        seen.update(r["story_id"] for r in new)
        print(f"  '{q}': {len(hits)} hits, {len(new)} new")
        records += new
    save_and_load("hackernews", records)


if __name__ == "__main__":
    main()