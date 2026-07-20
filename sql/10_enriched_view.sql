-- Step 10b: enriched mentions -- classification results joined back by title hash.
-- LEFT JOIN so unclassified rows (e.g. if enrichment is still running) survive
-- with NULL sentiment/topic rather than disappearing from counts.

CREATE OR REPLACE VIEW `staging.stg_enriched_mentions` AS
SELECT
  m.*,
  e.sentiment,
  e.topic
FROM `marts.mentions` m
LEFT JOIN `raw.enrichment_raw` e
  ON TO_HEX(MD5(m.title)) = e.title_hash;

-- Validation once enrichment has run:
-- coverage should be near 100%, and the topic mix is your first taxonomy read
SELECT
  ROUND(COUNTIF(topic IS NOT NULL) / COUNT(*) * 100, 1) AS pct_classified,
  APPROX_TOP_COUNT(topic, 8) AS topic_mix
FROM `staging.stg_enriched_mentions`;