-- Step 10: enriched mentions view -- classification results joined back by title hash.
--
-- Depends on raw.enrichment_raw, which is produced by enrichment/classify.py
-- (run that BEFORE this step). LEFT JOIN so any unclassified rows survive with
-- NULL sentiment/topic rather than dropping out of counts -- this lets the
-- dashboard work even mid-enrichment, and degrades gracefully if a few titles
-- were never classified.
--
-- Join key: MD5 hash of the title. classify.py deduplicates on the same hash,
-- so one classification serves every mention sharing that headline (news
-- syndication repeats headlines heavily).

CREATE OR REPLACE VIEW `staging.stg_enriched_mentions` AS
SELECT
  m.*,
  e.sentiment,       -- positive | neutral | negative
  e.topic            -- fixed taxonomy (see classify.py)
FROM `marts.mentions` m
LEFT JOIN `raw.enrichment_raw` e
  ON TO_HEX(MD5(m.title)) = e.title_hash;

-- ── Validation (run after classify.py has loaded) ────────────────────────
-- pct_classified should be ~100; topic_mix is the first read of the taxonomy.
SELECT
  ROUND(COUNTIF(topic IS NOT NULL) / COUNT(*) * 100, 1) AS pct_classified,
  APPROX_TOP_COUNT(topic, 8) AS topic_mix
FROM `staging.stg_enriched_mentions`;