# AI launch media monitor

A media-monitoring and insight-delivery pipeline that measures how the summer-2026 frontier AI model launches — Anthropic's **Claude Fable 5** and OpenAI's **GPT-5.6** — landed across the global news, developer, and public-attention landscapes, and what a communications team could learn from them.

Built on **BigQuery**, **Data Studio** (formerly Looker Studio), **Python**, and **SQL**, with sentiment and topic classification via the **Gemini API**. Four public sources (incl. wikipedia, GDELT database, Hacker News and Youtube channels) flow into a layered warehouse, are classified and aggregated into KPIs and launch benchmarks, and surface in a five-page self-serve dashboard that ends in written findings and recommendations.

**Live dashboard:** https://datastudio.google.com/reporting/c7a4052a-7cb6-4a6e-8135-c13e3b31a80a

 Screenshots in [`dashboard screenshots/`](./dashboard%20screenshots)

 **Full page-by-page analysis:** [FINDINGS.md](./FINDINGS.md)

---

## 1. Why this project

Framed from the perspective of a communications insights analyst at an AI lab: track share of voice across OpenAI, Anthropic and Google DeepMind, identify critical moments, benchmark launches against baselines, classify coverage by theme and sentiment, and turn it into decision support.

The **analysis window (25 May – 19 July 2026)** was chosen because it holds an unusual density of comparable, entangled events — a natural experiment for communications measurement:

| Date | Event |
|------|-------|
| 28 May | Claude Opus 4.8 launch — a "clean" launch, no complications (the control case) |
| 8 Jun | Apple WWDC: Siri rebuilt on Gemini |
| 9 Jun | Claude Fable 5 launch — *and*, the same day, OpenAI's confidential IPO filing |
| 12 Jun | Fable 5 suspended under US export controls |
| 26 Jun | GPT-5.6 gated preview, under government review |
| 1 Jul | Fable 5 redeployment |
| 9 Jul | GPT-5.6 public release |

---

## 2. Architecture

```
GDELT (public BigQuery dataset) ──scheduled SQL extract──►┐
                                                          ├─► raw ─► staging ─► marts ─► Data Studio
YouTube / Hacker News / Wikipedia APIs ─► Python ─► GCS ──┘
```

Three BigQuery datasets mirror a **raw → staging → marts** layering, all in the **US multi-region** (required: the GDELT public dataset is in US, and BigQuery cannot query across regions).

- **raw** — data exactly as it landed (GDELT extract, loaded API JSON, classification output). Immutable, append-or-replace only.
- **staging** — SQL **views** that clean and normalise each source into one common `mentions` shape. Views, not tables: they read the tiny raw tables live, cost pennies, and pick up entity-dictionary changes with no rebuild.
- **marts** — what analysis and the dashboard consume: `entities`, `mentions`, `daily_metrics`, `events`, `event_benchmarks`.

News needs no collector — GDELT's Global Knowledge Graph is already a public dataset in BigQuery, refreshed every 15 minutes, so a scheduled query filters it in place and materialises matches. API sources land as immutable JSON in Cloud Storage and batch-load into BigQuery (free), so the warehouse can be rebuilt from the archive without re-calling APIs.

---

## 3. Data sources

| Source | Role | Access | Cadence |
|--------|------|--------|---------|
| **GDELT GKG** | Global news volume, outlets, tone | Public BigQuery dataset (`gdelt-bq.gdeltv2.gkg_partitioned`) | 15-min; queried daily |
| **YouTube Data API** | Video coverage & engagement — 3 official channels + keyword search | API key | Daily snapshot |
| **Hacker News** | Developer-community signal | Algolia API (no auth) | Daily snapshot |
| **Wikipedia** | Public-attention proxy (pageviews per article) | Wikimedia REST (no auth) | Daily |

---

## 4. Pipeline stages & data dictionary

### raw layer

**`raw.gdelt_mentions`** — news articles whose *headline* matches an entity alias (partitioned by `day`).

| Column | Type | Notes |
|--------|------|-------|
| gkg_id | STRING | GDELT record id |
| published_at | TIMESTAMP | article timestamp |
| day | DATE | partition key |
| outlet | STRING | source domain (e.g. `cnbc.com`) |
| url | STRING | article URL |
| title | STRING | page title (matched field) |
| gdelt_tone | FLOAT64 | GDELT's own doc tone, −10..+10 (rough) |
| entity_id | STRING | matched entity |
| alias | STRING | which alias matched |

**`raw.youtube_raw`** — one row per video per snapshot. Key fields: `video_id`, `title`, `channel_title`, `published_at`, `view_count`, `like_count`, `comment_count`, `entity_hint` (for official-channel videos), `origin` (`official_channel` or `search:<query>`), `collect_day`, `collected_at`.

**`raw.hackernews_raw`** — one row per story per snapshot: `story_id`, `title`, `url`, `points`, `num_comments`, `author`, `created_at`, `origin`, `collect_day`.

**`raw.wikipedia_raw`** — daily pageviews: `article`, `day`, `views`, `entity_id`, `collect_day`.

**`raw.enrichment_raw`** — classification output, one row per distinct title: `title_hash` (MD5), `title`, `sentiment` (positive/neutral/negative), `topic` (fixed taxonomy), `model`.

### staging layer (views)

Three views — `stg_gdelt_mentions`, `stg_youtube_mentions`, `stg_hackernews_mentions` — normalise every source to **one shared schema**:

| Column | Notes |
|--------|-------|
| mention_id | stable id, e.g. `gdelt:<hash>`, `yt:<vid>:<entity>`, `hn:<id>:<entity>` |
| source | `news` / `youtube` / `hackernews` |
| published_at, day | timestamps |
| entity_id | tracked brand |
| title, url | item text and link |
| channel | outlet / YouTube channel / `news.ycombinator.com` |
| engagement | views (YT) or points (HN); NULL for news |
| gdelt_tone | news only |

YouTube/HN take the **latest snapshot** per item (so engagement is current); the raw partitions preserve history for growth analysis. Official YouTube videos trust the channel identity; search results are entity-matched on title like the news headlines. **Wikipedia is not staged as mentions** (no per-item text) — it joins at the metrics layer as a daily attention series.

`stg_enriched_mentions` — the three views' union (`marts.mentions`) LEFT-JOINed to `raw.enrichment_raw` on title hash, adding `sentiment` and `topic`. LEFT JOIN so unclassified rows survive with NULLs rather than vanishing.

### marts layer

- **`marts.entities`** — the matching dictionary (see §5).
- **`marts.mentions`** — unified fact table, one row per (item, entity), partitioned by `day`. Union of the three staging views.
- **`marts.events`** — the 7 critical moments as data (`event_date`, `label`, `primary_entity`), so the dashboard can annotate from a table.
- **`marts.daily_metrics`** — day × entity × source KPIs (see §6).
- **`marts.event_benchmarks`** — per event × entity: baseline, peak, uplift, half-life (see §6).

---

## 5. Entity matching

`marts.entities` is the single source of truth for "does this text mention a tracked brand?" — one row per alias, each with a regex `match_pattern`, an `is_ambiguous` flag, and a `required_context` regex. Every extractor and staging view reads it, so a rule change propagates everywhere on the next run.

- **Unambiguous aliases** (OpenAI, Anthropic, GPT-5.6, compound names) match alone.
- **Ambiguous aliases** only count when context also matches — "Gemini" (zodiac sign, crypto exchange, NASA program), "Claude" (a common French name), "Sol"/"Luna" (everyday Spanish words).

Articles are matched on their **headline**, not body — an empirical choice. A field comparison showed GDELT's organisations field undercounting ~60× and its all-names field unpopulated in this window, while title matching gave plausible volumes with the expected launch spikes. Headline matching also measures *dedicated* coverage rather than passing mentions.

### Validating the matcher (two biases caught and fixed)

- **Gemini recall.** Initial results put DeepMind at a fraction of rivals. Testing found the ambiguity rule was discarding genuine coverage: headlines reference Gemini through ecosystem words (Siri, Chrome, Android, Pixel) and non-English context (Chinese writes 谷歌 for Google) the context regex didn't know. Adding unambiguous compound aliases (`Gemini 3.x`, `Google Gemini`, `Gemini Pro/Flash/…`) and widening the context lifted launch-week Gemini volume 30–50% — material, though not enough to overturn the finding that DeepMind was heavily out-covered. The discarded-title sample also surfaced a critical moment the original timeline had missed: Apple's Siri-on-Gemini announcement.
- **Claude on terse titles.** Hacker News / YouTube titles ("Claude Code tips") rarely contain the bare-Claude context words, silently dropping real stories. Fixed with a compound alias (`Claude` + Code/Opus/Sonnet/Fable/a digit).

Both fixes are folded into `02_entity_dictionary.sql`, so a clean rebuild is correct from the start.

---

## 6. Key metric definitions

Computed in `11_metrics_mart.sql`.

**Share of voice (`sov_pct`)** — an entity's share of total volume *within a single source* on a given day:
```
volume(entity, day, source) / SUM(volume over all entities that day & source) × 100
```
Never blended across sources (800 articles ≠ 800 pageviews); cross-source comparison is done by placing per-source SOVs side by side.

**Velocity index (`velocity_index`)** — a day's volume vs the entity's *own* baseline for the *same day-type*:
```
volume / baseline_volume(entity, source, is_weekend) × 100      (100 = a normal day)
```
Baseline = average daily volume over the quiet fortnight **25 May – 7 Jun**, split weekday/weekend. The weekday split removes weekend seasonality; the self-referencing baseline makes small and large brands comparable (a 3× jump reads the same for DeepMind and OpenAI). Anchored to a **fixed** window so spikes aren't masked by a moving baseline.

**Net sentiment (`net_sentiment`)** — `(positive − negative) / total × 100`, range −100..+100.

**Event benchmarks** (news only, the cleanest comparable series), per event × entity:
- **`pre_baseline`** — average daily volume over the **7 days before** the event (rolling, per-event).
- **`peak_volume`** — highest single-day volume within **event day … +3 days**.
- **`uplift_x`** — `peak_volume / pre_baseline`. The multiple.
- **`half_life_days`** — days from peak until volume first falls to **≤ 50 %** of peak.

> **Two baselines, deliberately.** The benchmark table uses a *rolling 7-day* pre-baseline (local: "did this break through the surrounding cycle?"), while the velocity index uses a *fixed quiet-period* baseline (global: "how abnormal was this day overall?"). The same event can read 2.4× (table) and 8.6× (index) — e.g. the suspension, which followed an already-hot week. Both are correct answers to different questions.

---

## 7. Key findings

1. **The crisis out-covered the launch, and recovery nearly matched it.** Fable 5's launch peaked at 734 articles/day; the export-control suspension hit 998 (8.6× Anthropic's normal daily baseline), and the redeployment reached 835. Arc: **launch < crisis < recovery**.
2. **Different audiences have different leaders.** OpenAI dominates news and public attention (Wikipedia pageviews ≈ 43:1 over DeepMind); on Hacker News the order **inverts** — Anthropic leads share of voice and engagement. Channel choice determines who looks dominant.
3. **Coverage was dominated by business and regulation — even during launches.** Across the full window, business/corporate and safety/government together made up ~52% of coverage, with capability among the smallest topics. Filtering to the launch windows (Faber 5 and GPT 5.6 launch) themselves shows the same pattern: business/partnerships led (3,047 mentions) with capability fifth (603). Model performance is not what drives coverage volume; corporate and regulatory events are.
4. **A competitor's IPO buried a launch.** OpenAI's confidential IPO filing landed the same day as Fable 5's launch and generated more than double the coverage (1,061 vs 452 articles). Launch-day SOV is hostage to rivals' unrelated news.
5. **Attention is short — sequencing beats single moments.** Half-lives were 1–2 days almost everywhere. Sustained presence came from *sequenced* beats: OpenAI's preview→release, Anthropic's accidental launch→crisis→recovery.
6. **Clean vs confounded launches.** Opus 4.8's isolated launch hit a **4.1× uplift** — the cleanest benchmark of a "good launch". Fable 5's 2.2× reflected a crowded news environment, not a weak launch.
7. **Much of the volume is non-English.** Chinese-language outlets (163.com, sina, itbear, ifeng) rank among the highest-volume sources — coverage tracked only in Western media misses a large share of the conversation.

*Full page-by-page analysis, with the supporting charts and the detail behind each finding, is in [FINDINGS.md](./FINDINGS.md).*

### Recommendations (as briefed to a comms lead)
- **Pre-brief the regulation narrative** before launches — safety/government framing dominates and can eclipse product messaging; proactively-managed narratives fared better than reactive ones.
- **Invest in the developer community as contested ground** — the one channel where the SOV leader differs from mass media; winnable and differentiating.
- **Sequence launch moments and pre-produce video** — given 1–2 day half-lives and video's multi-day lag, plan tease → launch → follow-up with assets ready at launch.

---

## 8. Cost & controls

Pipeline queries totalled well under $1 through disciplined partition filtering and column selection (53-day news backfill: <10 GB; daily incremental: ~12 MB). Enrichment of ~30,600 distinct titles cost under $1 on the Gemini API.

> **A documented lesson:** a single exploratory `SELECT * … LIMIT 10` on the raw GDELT source cost ~$30 — because `LIMIT` does **not** cap bytes scanned. A project-level **"Query usage per day" quota (1 TiB)** was then set as a hard ceiling. Use the table Preview tab or column-scoped + partition-filtered queries to explore safely.

---

## 9. Known limitations

- Headline matching skips body-only mentions (by design — measures dedicated coverage).
- Non-English titles match on brand names that carry across languages, but English context words mean non-English coverage of ambiguous aliases is still somewhat undercounted (despite the 谷歌 addition).
- Clustered June events give overlapping 7-day pre-baselines, so those uplift multiples are slightly soft; the isolated events (Opus 4.8, GPT-5.6 release) are the cleanest benchmarks.
- The velocity baseline fortnight (25 May – 7 Jun) contains the 28 May Opus 4.8 launch, slightly inflating Anthropic's baseline.
- GDELT covers online news only; social/community signal comes from the other sources.
- `stg_enriched_mentions` is a **view** queried live by the dashboard. For production it would be materialised as a mart table (dbt `materialized='table'`) for consistency with the other serving-layer tables and to decouple dashboard reads from raw.
- `business_and_corporate` is the largest topic and spans IPO/funding/deals/enterprise — broad by design; validated by sampling as coherent, not a catch-all.

---

## 10. Reproducing / running continuously

**One-time build** (run in numeric order):
```
scripts/01_setup.sh              # enable APIs, create datasets + GCS bucket (US)
sql/02_entity_dictionary.sql     # entity aliases + ambiguity/compound rules
sql/03_gdelt_extract.sql         # MODE A backfill; MODE B is the scheduled version
collectors/04_hackernews.py            # + 05_youtube.py, 06_wikipedia.py  (write GCS → raw)
sql/07_staging_views.sql         # normalise sources
sql/08_mentions.sql              # unified mentions fact table
enrichment/09_classify.py        # sentiment + topic → raw.enrichment_raw
sql/10_enriched_view.sql         # join classification
sql/11_metrics_mart.sql          # daily KPIs + event benchmarks
```
Then point Data Studio at `marts.daily_metrics`, `marts.event_benchmarks`, `marts.events`, and `staging.stg_enriched_mentions`.

**Continuous monitoring.** News self-updates via the MODE B scheduled query (daily, US). To keep the dashboard fully live, the marts must be rebuilt after new data lands — chain `09 → classify.py → 11` on a schedule. The collectors currently run manually; the production design is **Cloud Run Jobs on a Cloud Scheduler trigger**. Note the scheduling need is *inverted* from the prototype: GDELT is a replayable archive (a missed day backfills), while the API engagement snapshots are **perishable** (a missed day is lost forever) — so in production the API collectors are what most need robust scheduling.

**Future work:** refactor staging + marts as a dbt project; materialise the enriched view; add GA4 + Search Console (own-site) to demonstrate more of the reporting stack; expand non-English context rules.

---

## 11. Repository

```
launch-monitor/
├── scripts/01_setup.sh
├── sql/
│   ├── 02_entity_dictionary.sql
│   ├── 03_gdelt_extract.sql
│   ├── 07_staging_views.sql
│   ├── 08_mentions.sql
│   ├── 10_enriched_view.sql
│   └── 11_metrics_mart.sql
├── collectors/
│   ├── common.py          # shared GCS → BigQuery load helpers
│   ├── 04_hackernews.py
│   ├── 05_youtube.py
│   └── 06_wikipedia.py
├── enrichment/
│   └── 09_classify.py        # sentiment + topic via Gemini
├── dashboard screenshots/
├── requirements.txt
└── README.md
```

**Stack:** Python · SQL · BigQuery · Cloud Storage · Data Studio · GDELT · YouTube Data API · Hacker News (Algolia) API · Wikimedia API · Gemini API.