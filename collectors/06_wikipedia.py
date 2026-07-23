"""Wikipedia pageviews collector (Wikimedia REST API -- no auth).

Daily pageviews for each brand/model article since WINDOW_START: a clean
public-attention proxy that complements news volume (media supply) with
reader interest (demand). One request per article covers the whole window.

Run:  export GCP_PROJECT=your-project-id
      python collectors/wikipedia.py
"""

import os
import sys
from datetime import date, timedelta

import requests

sys.path.append(os.path.dirname(__file__))
from common import save_and_load

API = "https://wikimedia.org/api/rest_v1/metrics/pageviews/per-article"
WINDOW_START = "20260525"
# Wikimedia requires a descriptive User-Agent; put your contact in it.
HEADERS = {"User-Agent": "launch-monitor-portfolio-project (contact: your-email@example.com)"}

# entity_id -> Wikipedia article titles (underscores, exact casing).
# Missing articles are skipped with a warning, so guesses are safe.
ARTICLES = {
    "openai": ["OpenAI", "ChatGPT", "GPT-5"],
    "anthropic": ["Anthropic", "Claude_(language_model)"],
    "google_deepmind": ["Google_DeepMind", "Gemini_(chatbot)", "Gemini_(language_model)"],
}


def fetch_article(article: str) -> list[dict]:
    end = (date.today() - timedelta(days=1)).strftime("%Y%m%d")
    url = f"{API}/en.wikipedia/all-access/user/{article}/daily/{WINDOW_START}/{end}"
    resp = requests.get(url, headers=HEADERS, timeout=30)
    if resp.status_code == 404:
        print(f"  WARNING: no pageview data for '{article}' (article may not exist) -- skipped")
        return []
    resp.raise_for_status()
    items = resp.json().get("items", [])
    return [
        {
            "article": article,
            "day": f"{i['timestamp'][0:4]}-{i['timestamp'][4:6]}-{i['timestamp'][6:8]}",
            "views": i["views"],
        }
        for i in items
    ]


def main() -> None:
    records = []
    for entity_id, articles in ARTICLES.items():
        for article in articles:
            rows = fetch_article(article)
            for r in rows:
                r["entity_id"] = entity_id
            print(f"  {entity_id} / {article}: {len(rows)} days")
            records += rows
    save_and_load("wikipedia", records)


if __name__ == "__main__":
    main()