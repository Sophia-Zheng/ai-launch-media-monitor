-- Step 8: the unified mentions fact table.
-- Grain: one row per (item, entity). Full rebuild each run -- the raw tables
-- are tiny, so CREATE OR REPLACE costs pennies and is trivially idempotent.
-- Re-run this after any collector run or dictionary change.

CREATE OR REPLACE TABLE `marts.mentions`
PARTITION BY day
OPTIONS (description = 'Unified mentions across news, YouTube, Hacker News. One row per item-entity pair.')
AS
SELECT * FROM `staging.stg_gdelt_mentions`
UNION ALL
SELECT * FROM `staging.stg_youtube_mentions`
UNION ALL
SELECT * FROM `staging.stg_hackernews_mentions`;

-- ── Validation ───────────────────────────────────────────────────────────

-- 1. Shape: rows per source x entity
SELECT source, entity_id, COUNT(*) AS mentions,
       COUNT(DISTINCT url) AS items,
       SUM(engagement) AS engagement
FROM `marts.mentions`
GROUP BY source, entity_id
ORDER BY source, entity_id;

-- 2. Cross-source sanity: do all sources spike on launch days?
SELECT day, source, COUNT(*) AS mentions
FROM `marts.mentions`
WHERE day IN ('2026-06-09','2026-06-13','2026-07-01','2026-07-09')
GROUP BY day, source
ORDER BY day, source;