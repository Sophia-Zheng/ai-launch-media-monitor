"""YouTube collector.

Two jobs:
  1. Official channels (OpenAI, Anthropic, Google DeepMind): every video
     uploaded since WINDOW_START, with a daily snapshot of view/like/comment
     counts -- snapshots over days let us compute engagement growth later.
  2. Keyword search: third-party videos about the launches (reviews, reactions).

Run:  export GCP_PROJECT=your-project-id
      export YT_API_KEY=your-api-key
      python collectors/youtube.py

Quota: ~1 unit per channel/playlist/videos call, 100 per search. This script
uses roughly 400-600 units of the 10,000/day default quota.
"""

import os
import sys

import requests

sys.path.append(os.path.dirname(__file__))
from common import save_and_load

API = "https://www.googleapis.com/youtube/v3"
KEY = os.environ["YT_API_KEY"]
WINDOW_START = "2026-05-25T00:00:00Z"

# Verify these against the channel URLs (youtube.com/@handle) before first run.
CHANNEL_HANDLES = {
    "openai": "OpenAI",
    "anthropic": "anthropic-ai",
    "google_deepmind": "googledeepmind",
}

SEARCH_QUERIES = [
    "GPT-5.6",
    "Claude Fable 5",
    "Gemini AI Google",
    "GPT-5.6 vs Claude",
]


def get(endpoint: str, **params) -> dict:
    params["key"] = KEY
    resp = requests.get(f"{API}/{endpoint}", params=params, timeout=30)
    resp.raise_for_status()
    return resp.json()


def resolve_channel(handle: str) -> dict:
    data = get("channels", part="snippet,contentDetails", forHandle=handle)
    items = data.get("items", [])
    if not items:
        raise SystemExit(f"No channel found for handle @{handle} -- check CHANNEL_HANDLES")
    ch = items[0]
    print(f"  resolved @{handle} -> {ch['snippet']['title']} ({ch['id']})")
    return ch


def channel_video_ids(uploads_playlist: str) -> list[str]:
    """All video ids in the uploads playlist published since WINDOW_START."""
    ids, page = [], None
    while True:
        data = get(
            "playlistItems",
            part="contentDetails",
            playlistId=uploads_playlist,
            maxResults=50,
            pageToken=page,
        )
        stop = False
        for item in data.get("items", []):
            cd = item["contentDetails"]
            if cd.get("videoPublishedAt", "") >= WINDOW_START:
                ids.append(cd["videoId"])
            else:
                stop = True  # uploads playlist is newest-first; we're past the window
        page = data.get("nextPageToken")
        if stop or not page:
            return ids


def video_records(video_ids: list[str], entity_hint: str | None, origin: str) -> list[dict]:
    records = []
    for i in range(0, len(video_ids), 50):  # API allows 50 ids per call
        data = get(
            "videos",
            part="snippet,statistics",
            id=",".join(video_ids[i : i + 50]),
            maxResults=50,
        )
        for v in data.get("items", []):
            sn, st = v["snippet"], v.get("statistics", {})
            records.append(
                {
                    "video_id": v["id"],
                    "title": sn["title"],
                    "channel_id": sn["channelId"],
                    "channel_title": sn["channelTitle"],
                    "published_at": sn["publishedAt"],
                    "view_count": int(st.get("viewCount", 0)),
                    "like_count": int(st.get("likeCount", 0)),
                    "comment_count": int(st.get("commentCount", 0)),
                    "entity_hint": entity_hint,
                    "origin": origin,
                }
            )
    return records


def search_video_ids(query: str) -> list[str]:
    data = get(
        "search",
        part="id",
        q=query,
        type="video",
        order="date",
        publishedAfter=WINDOW_START,
        maxResults=50,
    )
    return [item["id"]["videoId"] for item in data.get("items", [])]


def main() -> None:
    records: list[dict] = []

    print("Official channels:")
    for entity_id, handle in CHANNEL_HANDLES.items():
        ch = resolve_channel(handle)
        uploads = ch["contentDetails"]["relatedPlaylists"]["uploads"]
        ids = channel_video_ids(uploads)
        print(f"  {entity_id}: {len(ids)} videos since {WINDOW_START[:10]}")
        records += video_records(ids, entity_hint=entity_id, origin="official_channel")

    print("Keyword search:")
    seen = {r["video_id"] for r in records}
    for q in SEARCH_QUERIES:
        ids = [i for i in search_video_ids(q) if i not in seen]
        seen.update(ids)
        print(f"  '{q}': {len(ids)} new videos")
        records += video_records(ids, entity_hint=None, origin=f"search:{q}")

    save_and_load("youtube", records)


if __name__ == "__main__":
    main()