-- 3dskydb — free-tier read fix: indexes (NOT APPLIED, kept for reference)
--
-- D1 caps a single query at 30 seconds. Building these indexes takes 56 seconds
-- locally on the real 1.23M-row table, so the statement cannot complete through
-- D1 and the migration is not used. The Worker orders by id DESC instead, which
-- is a rowid scan, and category pages use the existing idx_model_category.
--
-- Do not apply this on the free plan; it will time out after spending the reads.
--
-- The list query ordered by COALESCE(version, created_at, slug_seeded_at), which
-- no index could serve: SQLite scanned all 1.23M rows and sorted them in a temp
-- B-tree on every page request.

CREATE INDEX IF NOT EXISTS idx_model_sort
  ON model(COALESCE(version, created_at, slug_seeded_at) DESC);

-- Category pages filter on category_slug and then sort the same way. A composite
-- index keeps that subset scan ordered instead of sorting it in memory.
CREATE INDEX IF NOT EXISTS idx_model_category_sort
  ON model(category_slug, COALESCE(version, created_at, slug_seeded_at) DESC);
