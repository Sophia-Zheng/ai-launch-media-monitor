-- Step 8: staging views -- normalize every source to one common shape:
--   mention_id, source, published_at, day, entity_id, title, url, channel,
--   engagement, gdelt_tone
--
-- Views (not tables): they read the tiny raw tables live, cost pennies,
-- and pick up entity-dictionary changes with no re-run.
-- Wikipedia is NOT staged as mentions -- it has no per-item text; it joins
-- the pipeline at the metrics layer as a daily attention series.

-- Dictionary addition first: compound Claude aliases that match alone.
-- Needed because HN/YouTube titles are terse ("Claude Code tips",
-- "Claude 5 benchmarks") and rarely contain the bare-Claude context words.
-- Same fix pattern as the Gemini recall bias (03c).
INSERT INTO `marts.entities` VALUES
('anthropic', 'Anthropic', 'Claude products', 'product',
  r'(?i)claude\s+(code|opus|sonnet|haiku|fable|mythos|pro|max|\d)',
  FALSE, NULL, CURRENT_DATE());

-- ── News (GDELT) ─ already entity-matched at extract time ────────────────
CREATE OR REPLACE VIEW `staging.stg_gdelt_mentions` AS
SELECT
  CONCAT('gdelt:', TO_HEX(MD5(CONCAT(url, entity_id)))) AS mention_id,
  'news'       AS source,
  published_at,
  day,
  entity_id,
  title,
  url,
  outlet       AS channel,
  CAST(NULL AS INT64) AS engagement,     -- GDELT carries no engagement signal
  gdelt_tone
FROM `raw.gdelt_mentions`;

-- ── YouTube ─ latest snapshot per video; official videos trust the channel,
--              search results are entity-matched on title ─────────────────
CREATE OR REPLACE VIEW `staging.stg_youtube_mentions` AS
WITH latest AS (
  SELECT *
  FROM `raw.youtube_raw`
  QUALIFY ROW_NUMBER() OVER (PARTITION BY video_id ORDER BY collect_day DESC) = 1
),
official AS (
  SELECT video_id, title, TIMESTAMP(published_at) AS published_at,
         channel_title, view_count, entity_hint AS entity_id
  FROM latest
  WHERE origin = 'official_channel'
),
searched AS (
  SELECT l.video_id, l.title, TIMESTAMP(l.published_at) AS published_at,
         l.channel_title, l.view_count, e.entity_id
  FROM latest l
  JOIN `marts.entities` e
    ON  REGEXP_CONTAINS(l.title, e.match_pattern)
    AND (NOT e.is_ambiguous OR REGEXP_CONTAINS(l.title, e.required_context))
  WHERE l.origin != 'official_channel'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY l.video_id, e.entity_id ORDER BY e.alias) = 1
)
SELECT
  CONCAT('yt:', video_id, ':', entity_id) AS mention_id,
  'youtube'    AS source,
  published_at,
  DATE(published_at) AS day,
  entity_id,
  title,
  CONCAT('https://www.youtube.com/watch?v=', video_id) AS url,
  channel_title AS channel,
  view_count   AS engagement,
  CAST(NULL AS FLOAT64) AS gdelt_tone
FROM (SELECT * FROM official UNION ALL SELECT * FROM searched);

-- ── Hacker News ─ latest snapshot per story, entity-matched on title ─────
CREATE OR REPLACE VIEW `staging.stg_hackernews_mentions` AS
WITH latest AS (
  SELECT *
  FROM `raw.hackernews_raw`
  QUALIFY ROW_NUMBER() OVER (PARTITION BY story_id ORDER BY collect_day DESC) = 1
)
SELECT
  CONCAT('hn:', l.story_id, ':', e.entity_id) AS mention_id,
  'hackernews' AS source,
  TIMESTAMP(l.created_at) AS published_at,
  DATE(TIMESTAMP(l.created_at)) AS day,
  e.entity_id,
  l.title,
  COALESCE(l.url, CONCAT('https://news.ycombinator.com/item?id=', l.story_id)) AS url,
  'news.ycombinator.com' AS channel,
  l.points     AS engagement,
  CAST(NULL AS FLOAT64) AS gdelt_tone
FROM latest l
JOIN `marts.entities` e
  ON  l.title IS NOT NULL
  AND REGEXP_CONTAINS(l.title, e.match_pattern)
  AND (NOT e.is_ambiguous OR REGEXP_CONTAINS(l.title, e.required_context))
QUALIFY ROW_NUMBER() OVER (PARTITION BY l.story_id, e.entity_id ORDER BY e.alias) = 1;