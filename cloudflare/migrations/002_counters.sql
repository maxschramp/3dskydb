-- 3dskydb — free-tier read fix, part 2 of 3: counters
--
-- Every list request counted the whole table (SELECT COUNT(*)) and the categories
-- endpoint grouped the whole table, so a single page load cost about 3.7M of the
-- 5M daily free reads. These counters turn those scans into primary-key lookups.
--
-- Apply in the order below, one block per day if the day's read budget is tight:
--   Block A  (models_total, models_fetched)  ~2.5M reads
--   Block B  (category_stat seed)            ~1.2M reads
-- Each block is idempotent.
--
--   npx wrangler d1 execute 3dskydb --remote --file=cloudflare/migrations/002_counters.sql

-- ── Tables and triggers (cheap; no scan) ─────────────────────────────

CREATE TABLE IF NOT EXISTS site_stat (
  key   TEXT PRIMARY KEY,
  value INTEGER NOT NULL DEFAULT 0
);

INSERT OR IGNORE INTO site_stat (key, value) VALUES
  ('models_total',   0),
  ('models_fetched', 0),
  ('fts_indexed',    0),
  ('fts_cursor',     0);

CREATE TABLE IF NOT EXISTS category_stat (
  slug     TEXT PRIMARY KEY,
  title    TEXT,
  title_en TEXT,
  count    INTEGER NOT NULL DEFAULT 0
);

-- The Worker is the only writer, so the counters follow its inserts, updates and
-- deletes. Each trigger adds one or two primary-key writes per model.

CREATE TRIGGER IF NOT EXISTS model_stat_ai AFTER INSERT ON model BEGIN
  UPDATE site_stat SET value = value + 1 WHERE key = 'models_total';
  UPDATE site_stat SET value = value + 1
    WHERE key = 'models_fetched' AND new.detail_fetched = 1;
  INSERT INTO category_stat (slug, title, title_en, count)
    SELECT new.category_slug, new.category_title, new.category_title_en, 1
    WHERE new.category_slug IS NOT NULL AND new.category_slug <> ''
    ON CONFLICT(slug) DO UPDATE SET count = count + 1;
END;

CREATE TRIGGER IF NOT EXISTS model_stat_ad AFTER DELETE ON model BEGIN
  UPDATE site_stat SET value = value - 1 WHERE key = 'models_total';
  UPDATE site_stat SET value = value - 1
    WHERE key = 'models_fetched' AND old.detail_fetched = 1;
  UPDATE category_stat SET count = count - 1 WHERE slug = old.category_slug;
  DELETE FROM category_stat WHERE count <= 0;
END;

CREATE TRIGGER IF NOT EXISTS model_stat_au AFTER UPDATE ON model BEGIN
  UPDATE site_stat SET value = value + 1
    WHERE key = 'models_fetched' AND old.detail_fetched = 0 AND new.detail_fetched = 1;
  UPDATE site_stat SET value = value - 1
    WHERE key = 'models_fetched' AND old.detail_fetched = 1 AND new.detail_fetched = 0;

  UPDATE category_stat SET count = count - 1
    WHERE old.category_slug IS NOT NULL AND old.category_slug <> ''
      AND slug = old.category_slug AND old.category_slug IS NOT new.category_slug;
  DELETE FROM category_stat WHERE count <= 0;

  INSERT INTO category_stat (slug, title, title_en, count)
    SELECT new.category_slug, new.category_title, new.category_title_en, 1
    WHERE new.category_slug IS NOT NULL AND new.category_slug <> ''
      AND new.category_slug IS NOT old.category_slug
    ON CONFLICT(slug) DO UPDATE SET
      count = count + 1,
      title = COALESCE(excluded.title, title),
      title_en = COALESCE(excluded.title_en, title_en);
END;
