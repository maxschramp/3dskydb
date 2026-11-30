-- 3dskydb — free-tier read fix: seed the category counts
--
-- One grouped read of `model` (about 1.2M rows). Run it on a day with budget to spare.
--
--   npx wrangler d1 execute 3dskydb --remote --file=cloudflare/migrations/004_seed_categories.sql

INSERT INTO category_stat (slug, title, title_en, count)
  SELECT category_slug, MAX(category_title), MAX(category_title_en), COUNT(*)
  FROM model
  WHERE category_slug IS NOT NULL AND category_slug <> ''
  GROUP BY category_slug
  ON CONFLICT(slug) DO UPDATE SET
    count = excluded.count,
    title = excluded.title,
    title_en = excluded.title_en;
