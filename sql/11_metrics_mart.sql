-- Step 11: metrics mart. Three tables:
--   marts.events            the 7 critical moments, as data (dashboard annotations)
--   marts.daily_metrics     day x entity x source KPIs: volume, SOV, engagement,
--                           sentiment, weekday-aware velocity index
--   marts.event_benchmarks  per event x entity: baseline, peak, uplift, half-life
--
-- Run after 08 (mentions rebuild). Sentiment columns fill in once enrichment
-- has loaded -- re-run this file after classify.py completes.
-- Baseline period: 2026-05-25..2026-06-07 (pre-Opus-4.8 spillover is minor;
-- it is the quietest full fortnight available and includes two weekends).

-- ── Events dimension ─────────────────────────────────────────────────────
CREATE OR REPLACE TABLE `marts.events` (
  event_date     DATE,
  label          STRING,
  primary_entity STRING
);
INSERT INTO `marts.events` VALUES
('2026-05-28', 'Claude Opus 4.8 launch',      'anthropic'),
('2026-06-08', 'WWDC: Siri on Gemini',        'google_deepmind'),
('2026-06-09', 'Claude Fable 5 launch',       'anthropic'),
('2026-06-12', 'Fable 5 export suspension',   'anthropic'),
('2026-06-26', 'GPT-5.6 gated preview',       'openai'),
('2026-07-01', 'Fable 5 redeployment',        'anthropic'),
('2026-07-09', 'GPT-5.6 public release',      'openai');

-- ── Daily metrics ────────────────────────────────────────────────────────
CREATE OR REPLACE TABLE `marts.daily_metrics`
PARTITION BY day AS
WITH wiki_latest AS (
  -- wikipedia re-collects the whole window each run; keep newest snapshot
  SELECT entity_id, CAST(day AS DATE) AS day, views
  FROM `raw.wikipedia_raw`
  QUALIFY ROW_NUMBER() OVER (PARTITION BY article, day ORDER BY collect_day DESC) = 1
),
base AS (
  SELECT day, entity_id, source,
         COUNT(*)                          AS volume,      -- mentions
         SUM(engagement)                   AS engagement,
         COUNTIF(sentiment = 'positive')   AS positive,
         COUNTIF(sentiment = 'negative')   AS negative,
         COUNTIF(sentiment = 'neutral')    AS neutral
  FROM `staging.stg_enriched_mentions`
  GROUP BY day, entity_id, source

  UNION ALL

  SELECT day, entity_id, 'wikipedia' AS source,
         SUM(views) AS volume,                              -- volume = pageviews here
         NULL, NULL, NULL, NULL
  FROM wiki_latest
  GROUP BY day, entity_id
),
flagged AS (
  SELECT *, EXTRACT(DAYOFWEEK FROM day) IN (1, 7) AS is_weekend
  FROM base
),
baseline AS (
  SELECT entity_id, source, is_weekend, AVG(volume) AS baseline_volume
  FROM flagged
  WHERE day BETWEEN '2026-05-25' AND '2026-06-07'
  GROUP BY entity_id, source, is_weekend
)
SELECT
  f.day, f.entity_id, f.source,
  f.volume, f.engagement, f.positive, f.negative, f.neutral,
  f.is_weekend,
  ROUND(SAFE_DIVIDE(f.volume, SUM(f.volume) OVER (PARTITION BY f.day, f.source)) * 100, 1)
    AS sov_pct,                                   -- share of voice within source
  ROUND(SAFE_DIVIDE(f.volume, b.baseline_volume) * 100, 1)
    AS velocity_index,                            -- 100 = own weekday-matched baseline
  ROUND(SAFE_DIVIDE(f.positive - f.negative, NULLIF(f.positive + f.negative + f.neutral, 0)) * 100, 1)
    AS net_sentiment                              -- -100..+100
FROM flagged f
LEFT JOIN baseline b USING (entity_id, source, is_weekend);

-- ── Event benchmarks (news source: the cleanest comparable series) ───────
CREATE OR REPLACE TABLE `marts.event_benchmarks` AS
WITH news AS (
  SELECT day, entity_id, volume
  FROM `marts.daily_metrics`
  WHERE source = 'news'
),
pre AS (   -- 7 days before each event
  SELECT e.event_date, e.label, n.entity_id, AVG(n.volume) AS pre_baseline
  FROM `marts.events` e
  JOIN news n ON n.day BETWEEN DATE_SUB(e.event_date, INTERVAL 7 DAY)
                          AND DATE_SUB(e.event_date, INTERVAL 1 DAY)
  GROUP BY 1, 2, 3
),
peak AS (  -- highest coverage day within event day +3
  SELECT e.event_date, n.entity_id, n.day AS peak_day, n.volume AS peak_volume
  FROM `marts.events` e
  JOIN news n ON n.day BETWEEN e.event_date AND DATE_ADD(e.event_date, INTERVAL 3 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY e.event_date, n.entity_id ORDER BY n.volume DESC) = 1
),
half AS (  -- first day after the peak at <= 50% of peak (within 10 days)
  SELECT p.event_date, p.entity_id,
         MIN(DATE_DIFF(n.day, p.peak_day, DAY)) AS half_life_days
  FROM peak p
  JOIN news n ON n.entity_id = p.entity_id
             AND n.day > p.peak_day
             AND n.day <= DATE_ADD(p.peak_day, INTERVAL 10 DAY)
             AND n.volume <= p.peak_volume / 2
  GROUP BY 1, 2
)
SELECT
  pre.event_date, pre.label, pre.entity_id,
  ROUND(pre.pre_baseline, 0)                              AS pre_baseline,
  peak.peak_day, peak.peak_volume,
  ROUND(SAFE_DIVIDE(peak.peak_volume, pre.pre_baseline), 1) AS uplift_x,
  half.half_life_days
FROM pre
JOIN peak USING (event_date, entity_id)
LEFT JOIN half USING (event_date, entity_id)
ORDER BY event_date, entity_id;

-- ── Validation ───────────────────────────────────────────────────────────
-- The benchmark table IS the deliverable: uplift and decay per moment
SELECT * FROM `marts.event_benchmarks` ORDER BY event_date, entity_id;