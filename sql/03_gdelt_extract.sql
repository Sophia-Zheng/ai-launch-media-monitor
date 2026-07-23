-- Step 3: GDELT news extract
-- Filters the GDELT GKG public dataset (already in BigQuery) down to articles
-- whose HEADLINE matches an entity alias, and materializes them into
-- raw.gdelt_mentions. Two modes below: (A) one-time backfill, (B) daily scheduled.
--
-- Match field: the page title inside the Extras XML blob. Chosen empirically --
-- V2Organizations undercounts ~60x and AllNames is unpopulated in this window;
-- title matching gives plausible volumes and measures dedicated (headline)
-- coverage rather than passing mentions. See README, "Entity matching".
--
-- Grain: one row per (article url, entity). An article naming several entities
-- in its headline produces one row per entity -- by design, so comparison
-- coverage counts toward every brand's share of voice.
--
-- Cost: mandatory _PARTITIONTIME filter caps the scan. The 53-day backfill
-- billed <10 GB; the daily version scans one partition (~12 MB).

-- ══════════════════════════════════════════════════════════════════════════
-- MODE A: one-time backfill. Run once to populate history.
-- ══════════════════════════════════════════════════════════════════════════
DECLARE start_date DATE DEFAULT '2026-05-25';
DECLARE end_date   DATE DEFAULT CURRENT_DATE();

CREATE TABLE IF NOT EXISTS `raw.gdelt_mentions` (
  gkg_id       STRING,
  published_at TIMESTAMP,
  day          DATE,
  outlet       STRING,     -- SourceCommonName, e.g. cnbc.com
  url          STRING,
  title        STRING,
  gdelt_tone   FLOAT64,    -- GDELT's own doc tone, avg. -10..+10 (rough signal)
  entity_id    STRING,
  alias        STRING      -- which alias matched (first, if several)
)
PARTITION BY day
OPTIONS (description = 'News articles whose headline matches marts.entities');

INSERT INTO `raw.gdelt_mentions`
WITH articles AS (
  SELECT
    GKGRECORDID AS gkg_id,
    PARSE_TIMESTAMP('%Y%m%d%H%M%S', CAST(`DATE` AS STRING)) AS published_at,
    SourceCommonName AS outlet,
    DocumentIdentifier AS url,
    REGEXP_EXTRACT(Extras, r'<PAGE_TITLE>([^<]*)</PAGE_TITLE>') AS title,
    SAFE_CAST(SPLIT(V2Tone, ',')[SAFE_OFFSET(0)] AS FLOAT64) AS gdelt_tone
  FROM `gdelt-bq.gdeltv2.gkg_partitioned`
  WHERE DATE(_PARTITIONTIME) BETWEEN start_date AND end_date
),
matched AS (
  SELECT a.*, e.entity_id, e.alias
  FROM articles a
  JOIN `marts.entities` e
    ON  REGEXP_CONTAINS(a.title, e.match_pattern)
    AND (NOT e.is_ambiguous OR REGEXP_CONTAINS(a.title, e.required_context))
  WHERE a.title IS NOT NULL
)
SELECT
  gkg_id, published_at, DATE(published_at) AS day,
  outlet, url, title, gdelt_tone, entity_id, alias
FROM matched
-- GDELT re-observes some URLs across its 15-min batches; keep first sighting.
QUALIFY ROW_NUMBER() OVER (PARTITION BY url, entity_id ORDER BY published_at) = 1;


-- ══════════════════════════════════════════════════════════════════════════
-- MODE B: daily incremental. Set up as a BigQuery scheduled query (Days, ~07:00,
-- location US). Idempotent: deletes yesterday's partition, then re-inserts, so
-- re-runs never duplicate. @run_date is injected by the scheduler.
--
-- To schedule: paste ONLY the statements below into the editor, then Schedule.
-- (Do not include MODE A above in the scheduled query.)
-- ══════════════════════════════════════════════════════════════════════════
--
-- DECLARE target_day DATE DEFAULT DATE_SUB(@run_date, INTERVAL 1 DAY);
--
-- DELETE FROM `raw.gdelt_mentions` WHERE day = target_day;
--
-- INSERT INTO `raw.gdelt_mentions`
-- WITH articles AS (
--   SELECT
--     GKGRECORDID AS gkg_id,
--     PARSE_TIMESTAMP('%Y%m%d%H%M%S', CAST(`DATE` AS STRING)) AS published_at,
--     SourceCommonName AS outlet,
--     DocumentIdentifier AS url,
--     REGEXP_EXTRACT(Extras, r'<PAGE_TITLE>([^<]*)</PAGE_TITLE>') AS title,
--     SAFE_CAST(SPLIT(V2Tone, ',')[SAFE_OFFSET(0)] AS FLOAT64) AS gdelt_tone
--   FROM `gdelt-bq.gdeltv2.gkg_partitioned`
--   WHERE DATE(_PARTITIONTIME) = target_day
-- ),
-- matched AS (
--   SELECT a.*, e.entity_id, e.alias
--   FROM articles a
--   JOIN `marts.entities` e
--     ON  REGEXP_CONTAINS(a.title, e.match_pattern)
--     AND (NOT e.is_ambiguous OR REGEXP_CONTAINS(a.title, e.required_context))
--   WHERE a.title IS NOT NULL
-- )
-- SELECT
--   gkg_id, published_at, DATE(published_at) AS day,
--   outlet, url, title, gdelt_tone, entity_id, alias
-- FROM matched
-- QUALIFY ROW_NUMBER() OVER (PARTITION BY url, entity_id ORDER BY published_at) = 1;