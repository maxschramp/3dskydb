-- 3dskydb — free-tier read fix, part 1 of 3: indexes
--
-- The list query ordered by COALESCE(version, created_at, slug_seeded_at), which
-- no index could serve: SQLite scanned all 1.23M rows and sorted them in a temp
-- B-tree on every page request. The expression index makes the same ORDER BY a
-- range scan of the first `limit` rows (measured: 60s -> 2ms locally).
--
-- Apply:  npx wrangler d1 execute 3dskydb --remote --file=cloudflare/migrations/001_indexes.sql
-- Cost:   one full read of `model` per index (about 1.23M rows each). Run this on
--         its own day: two indexes plus the count seeds in 002 exceed the 5M/day
--         free read budget if applied together.

CREATE INDEX IF NOT EXISTS idx_model_sort
  ON model(COALESCE(version, created_at, slug_seeded_at) DESC);

-- Category pages filter on category_slug and then sort the same way. A composite
-- index keeps that subset scan ordered instead of sorting it in memory.
CREATE INDEX IF NOT EXISTS idx_model_category_sort
  ON model(category_slug, COALESCE(version, created_at, slug_seeded_at) DESC);
