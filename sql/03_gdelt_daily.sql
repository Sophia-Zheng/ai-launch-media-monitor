-- Step 3b: daily scheduled extract (set up as a BigQuery scheduled query)
-- Runs every morning, processes YESTERDAY (a complete day), and is idempotent:
-- it deletes yesterday's partition first, so re-runs never create duplicates.
--
-- Console setup: paste this in the editor -> Schedule -> daily, 07:00 UK time,
-- location US. @run_date is injected automatically by the scheduler; when you
-- test-run it manually in the editor, temporarily replace @run_date with
-- CURRENT_DATE().

DECLARE target_day DATE DEFAULT DATE_SUB(@run_date, INTERVAL 1 DAY);

DELETE FROM `raw.gdelt_mentions` WHERE day = target_day;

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
  WHERE DATE(_PARTITIONTIME) = target_day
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
QUALIFY ROW_NUMBER() OVER (PARTITION BY url, entity_id ORDER BY published_at) = 1;