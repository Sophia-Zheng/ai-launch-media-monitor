-- Step 2: entity dictionary
-- One row per alias. Every downstream matcher (GDELT extract, staging views)
-- reads this table, so adding an alias here propagates everywhere on next run.
--
-- Design notes:
--  * match_pattern is a RE2 regex used with REGEXP_CONTAINS, (?i) = case-insensitive.
--  * is_ambiguous flags aliases that are common words or names ("Gemini" the
--    zodiac sign / crypto exchange, "Claude" the French name, "Sol/Terra/Luna").
--    Ambiguous aliases only count as a match when required_context ALSO matches
--    somewhere in the same document. Unambiguous aliases match alone.

CREATE OR REPLACE TABLE `marts.entities` (
  entity_id        STRING NOT NULL,   -- stable key: openai | anthropic | google_deepmind
  brand            STRING NOT NULL,   -- display name
  alias            STRING NOT NULL,   -- human-readable alias
  alias_kind       STRING NOT NULL,   -- brand | product | model
  match_pattern    STRING NOT NULL,   -- RE2 regex for REGEXP_CONTAINS
  is_ambiguous     BOOL   NOT NULL,
  required_context STRING,            -- RE2 regex, NULL when not needed
  added_date       DATE   NOT NULL
);

INSERT INTO `marts.entities` VALUES
-- ── OpenAI ────────────────────────────────────────────────────────────────
('openai', 'OpenAI', 'OpenAI',        'brand',   r'(?i)\bopenai\b',              FALSE, NULL, CURRENT_DATE()),
('openai', 'OpenAI', 'ChatGPT',       'product', r'(?i)\bchatgpt\b',             FALSE, NULL, CURRENT_DATE()),
('openai', 'OpenAI', 'GPT-5.6',       'model',   r'(?i)gpt[\s-]?5\.6',           FALSE, NULL, CURRENT_DATE()),
('openai', 'OpenAI', 'GPT-5 family',  'model',   r'(?i)gpt[\s-]?5(\.\d)?\b',     FALSE, NULL, CURRENT_DATE()),
('openai', 'OpenAI', 'Sol',           'model',   r'(?i)\bsol\b',                 TRUE,  r'(?i)openai|gpt', CURRENT_DATE()),
('openai', 'OpenAI', 'Terra',         'model',   r'(?i)\bterra\b',               TRUE,  r'(?i)openai|gpt', CURRENT_DATE()),
('openai', 'OpenAI', 'Luna',          'model',   r'(?i)\bluna\b',                TRUE,  r'(?i)openai|gpt', CURRENT_DATE()),

-- ── Anthropic ─────────────────────────────────────────────────────────────
('anthropic', 'Anthropic', 'Anthropic',     'brand',   r'(?i)\banthropic\b',                    FALSE, NULL, CURRENT_DATE()),
('anthropic', 'Anthropic', 'Claude',        'product', r'(?i)\bclaude\b',                       TRUE,  r'(?i)anthropic|\bai\b|model|chatbot', CURRENT_DATE()),
('anthropic', 'Anthropic', 'Claude Fable 5','model',   r'(?i)claude\s+fable|fable\s*5\b',       FALSE, NULL, CURRENT_DATE()),
('anthropic', 'Anthropic', 'Claude Mythos', 'model',   r'(?i)claude\s+mythos|mythos\s*5\b',     FALSE, NULL, CURRENT_DATE()),

-- ── Google DeepMind ───────────────────────────────────────────────────────
('google_deepmind', 'Google DeepMind', 'DeepMind', 'brand',   r'(?i)\bdeepmind\b', FALSE, NULL, CURRENT_DATE()),
('google_deepmind', 'Google DeepMind', 'Gemini',   'product', r'(?i)\bgemini\b',   TRUE,  r'(?i)google|deepmind|\bai\b|model', CURRENT_DATE());

-- Sanity check: 13 rows, 3 entities
SELECT entity_id, COUNT(*) AS aliases, COUNTIF(is_ambiguous) AS ambiguous
FROM `marts.entities`
GROUP BY entity_id
ORDER BY entity_id;