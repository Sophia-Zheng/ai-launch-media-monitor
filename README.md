# Frontier launch monitor

A media-monitoring and insight-delivery pipeline that measures how the summer-2026 frontier AI model launches — Anthropic's Claude Fable 5 and OpenAI's GPT-5.6 — landed across the global news, developer, and public-attention landscapes, and what a communications team could learn from them.

Built on BigQuery and Data Studio (formerly Looker Studio) with Python and SQL. The project takes the perspective of a communications insights analyst at an AI lab: tracking share of voice across OpenAI, Anthropic and Google DeepMind, identifying critical moments, benchmarking launches against baselines, classifying coverage by theme and sentiment, and turning it all into decision-support recommendations.

![Share of voice dashboard](images/dashboard_landscape.png)
<!-- Add screenshot + live report link once the dashboard is published -->

## Why this window

Between late May and early July 2026, the AI news cycle held an unusual density of comparable events, which makes it a natural experiment for communications measurement:

| Date | Event |
|------|-------|
| May 28 | Claude Opus 4.8 launch (a "clean" launch, no complications) |
| Jun 8 | Apple WWDC: Siri rebuilt on Gemini |
| Jun 9 | Claude Fable 5 launch — and, the same day, OpenAI's confidential IPO filing |
| Jun 12 | Fable 5 suspended under US export controls |
| Jun 26 | GPT-5.6 gated preview, under government review |
| Jul 1 | Fable 5 redeployment |
| Jul 9 | GPT-5.6 public release |

Two rival launches entangled with the same government-review storyline, a crisis-and-recovery arc, and a competitor IPO landing on a launch day — inside seven weeks.

## What it does

Four public data sources flow into a layered BigQuery warehouse, get classified for sentiment and topic, are rolled into daily KPIs and event benchmarks, and surface in a self-serve dashboard.

```
GDELT (public BigQuery dataset) ──scheduled SQL extract──►┐
                                                          ├─► raw ─► staging ─► marts ─► Data Studio
YouTube / Hacker News / Wikipedia APIs ─► Python ─► GCS ──┘
```

- **News** — GDELT Global Knowledge Graph, a public dataset already inside BigQuery, refreshed every 15 minutes. A daily scheduled query filters it in place and materializes matching articles, so dashboard queries never touch the multi-terabyte source.
- **Video** — YouTube Data API: the three labs' official channels plus keyword search for third-party coverage, snapshotted daily so engagement growth is measurable.
- **Developer community** — Hacker News via the Algolia API.
- **Public attention** — Wikipedia daily pageviews per brand/model article.

API sources land as immutable JSON in Cloud Storage and batch-load into BigQuery, so the warehouse can be rebuilt from the archive without re-calling APIs.

## Architecture

Three BigQuery datasets mirror a raw → staging → marts layering, all in the `US` multi-region (required: the GDELT public dataset is in `US`, and BigQuery cannot query across regions).

- **raw** — data as landed: GDELT extract, loaded API JSON, classification results.
- **staging** — SQL views that clean and normalize every source into one common `mentions` shape.
- **marts** — what analysis and the dashboard consume: the `entities` dictionary, the unified `mentions` fact table, `daily_metrics`, `events`, and `event_benchmarks`.

## Entity matching

The pipeline's single source of truth for "does this text mention a tracked brand?" is `marts.entities`: one row per alias, each with a regex pattern, an ambiguity flag, and a required-context regex. Unambiguous aliases (OpenAI, Anthropic, GPT-5.6) match alone; ambiguous ones only count when context also matches — "Gemini" (zodiac sign, crypto exchange, NASA program), "Claude" (a common French name), "Sol"/"Luna" (everyday words in Spanish-language coverage). Every extractor and staging view reads this table, so a rule change propagates on the next run.

Articles are matched on their **headline**, not body text — an empirical choice. A field comparison showed GDELT's organizations field undercounting by roughly 60× and its all-names field unpopulated in this window, while title matching produced plausible volumes with the expected launch spikes. Headline matching also measures *dedicated* coverage rather than passing mentions, the right bias for share-of-voice work.

### Validating the matcher

Two matching biases were caught and fixed by inspection rather than assumed away:

- **Gemini recall.** Initial results showed Google DeepMind at a fraction of rivals. Testing revealed the ambiguity rule was discarding genuine coverage: headlines reference Gemini through ecosystem words (Siri, Chrome, Android, Pixel) and non-English context (Chinese writes 谷歌 for Google) that the context regex didn't know. Adding unambiguous compound aliases and widening the context lifted launch-week Gemini volume 30–50% — material, though not enough to overturn the finding that DeepMind was heavily out-covered. The discarded-title sample also surfaced a critical moment the original timeline had missed: Apple's Siri-on-Gemini announcement.
- **Claude on terse titles.** Hacker News and YouTube titles ("Claude Code tips") rarely contain the context words the bare-Claude rule required, silently dropping real stories. Fixed with compound aliases (Claude + Code/Opus/Sonnet/Fable/a digit).

Both fixes live in the entity dictionary, so every source benefits at once.

## Enrichment

Distinct titles (news syndication repeats headlines heavily) are classified once each for sentiment and a **fixed topic taxonomy** — capability, safety & government, availability & access, business & corporate, competition, product features, other. A fixed taxonomy keeps the dashboard stable and launches comparable; the safety-vs-capability split is the analytically interesting contrast. Classification runs through the Gemini API, checkpointed and resumable, with backoff for rate limits, server overload, and network timeouts. 100% of ~30,600 distinct titles were classified; a spot check confirmed the largest bucket is coherent (IPO, funding, deals, enterprise adoption), not a catch-all.

## Metrics and benchmarks

`marts.daily_metrics` computes, per day × entity × source: volume, engagement, sentiment split, share of voice within source, and a **weekday-aware velocity index** (volume vs the entity's own baseline for the same day-type, so weekend seasonality doesn't distort comparisons and small brands stay visible).

`marts.event_benchmarks` computes, per event × entity: a 7-day pre-baseline, peak coverage, **uplift multiple**, and **spike half-life** (days from peak until coverage halves).

## Selected findings

- **The crisis out-covered the launch.** Fable 5's launch peaked at 734 articles/day; coverage of the export suspension reached 998 — and the redeployment reached 835. The arc ran launch < crisis < recovery.
- **Audiences have different leaders.** In news and public attention (Wikipedia pageviews ~43:1), OpenAI dominates; on Hacker News the order inverts — Anthropic leads by mentions and engagement. Different channels are different home turf.
- **The conversation wasn't about capability.** Business/corporate and safety/government together were ~52% of all coverage; capability was among the smallest topics. Launches were narrated through partnership and regulation frames.
- **A competitor's IPO buried a launch.** OpenAI's confidential IPO filing landed the same day as Fable 5's launch and generated more than double the coverage (1,061 vs 452 articles).
- **Attention is short.** Spike half-lives were 1–2 days almost everywhere; sustained presence required *sequenced* moments (OpenAI's preview→release; Anthropic's launch→crisis→recovery).
- **Clean vs confounded launches.** Opus 4.8's isolated launch hit a 4.1× uplift — the cleanest benchmark of a "good launch." Fable 5's 2.2× reflected a crowded news environment, not a weak launch.

## Cost

Pipeline queries totaled well under $1 through disciplined partition filtering and column selection; the 53-day news backfill billed under 10 GB, and the daily incremental scans a single partition (~12 MB, fractions of a cent). Enrichment of ~30,600 titles cost well under $1. A cautionary datapoint: a single exploratory `SELECT * ... LIMIT 10` against the raw GDELT source — where `LIMIT` does not limit bytes scanned — cost several hundred times more than the entire rest of the pipeline, after which a project-level bytes-billed quota was set. Cost discipline here is deliberate and documented.

## Known limitations

- Headline matching skips body-only mentions (by design — it measures dedicated coverage).
- Non-English titles are matched on brand names that carry across languages, but English context words mean non-English coverage of ambiguous aliases is still somewhat undercounted.
- Clustered June events give overlapping pre-event baselines, so uplift multiples for that period are slightly soft; the isolated events (Opus 4.8, GPT-5.6 release) are the cleanest benchmarks.
- GDELT covers online news only; social and community signal comes from the other sources.
- Collectors currently run manually; the production design is Cloud Run Jobs on a Cloud Scheduler trigger. The scheduling need is inverted from the prototype: GDELT is a replayable archive, while API engagement snapshots are perishable (a missed day is lost forever) — so in production the API collectors are the ones that most need robust scheduling.

## Repository

```
launch-monitor/
├── scripts/01_setup.sh              # APIs, datasets, GCS bucket
├── sql/
│   ├── 02_entity_dictionary.sql     # aliases + ambiguity rules
│   ├── 03a_gdelt_backfill.sql       # one-time news extract
│   ├── 03b_gdelt_daily.sql          # idempotent daily scheduled query
│   ├── 03c_fix_gemini_recall.sql    # audit record of the recall fix
│   ├── 08_staging_views.sql         # normalize sources to common shape
│   ├── 09_mentions.sql              # unified mentions fact table
│   ├── 10_enriched_view.sql         # join classification results
│   └── 11_metrics_mart.sql          # daily KPIs + event benchmarks
├── collectors/
│   ├── common.py                    # shared GCS → BigQuery helpers
│   ├── youtube.py
│   ├── hackernews.py
│   └── wikipedia.py
└── enrichment/
    └── classify.py                  # sentiment + topic via Gemini
```

## Stack

Python, SQL, BigQuery, Google Cloud Storage, Data Studio, GDELT, YouTube Data API, Hacker News (Algolia) API, Wikimedia pageviews API, Gemini API.