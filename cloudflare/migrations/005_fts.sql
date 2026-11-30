-- 3dskydb — free-tier read fix, full-text search (apply last)
--
-- Free-text search was the other whole-table scan: a term that matches nothing
-- costs about 1.2M rows read (measured 12.3M VM steps locally), so one search
-- emptied the day's budget. FTS5 makes it proportional to the matches.
--
-- The table is external-content (no copy of the titles), and triggers keep it in
-- sync for everything the Worker writes from now on. Rows that already exist are
-- indexed in batches by POST /api/admin/fts/backfill, because building the whole
-- index at once writes 1.2M rows and the free plan allows 100k writes a day.
--
--   npx wrangler d1 execute 3dskydb --remote --file=cloudflare/migrations/003_fts.sql

CREATE VIRTUAL TABLE IF NOT EXISTS model_fts USING fts5(
  title,
  title_en,
  slug,
  content='model',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS model_fts_ai AFTER INSERT ON model BEGIN
  INSERT INTO model_fts (rowid, title, title_en, slug)
    VALUES (new.id, new.title, new.title_en, new.slug);
END;

CREATE TRIGGER IF NOT EXISTS model_fts_ad AFTER DELETE ON model BEGIN
  INSERT INTO model_fts (model_fts, rowid, title, title_en, slug)
    VALUES ('delete', old.id, old.title, old.title_en, old.slug);
END;

CREATE TRIGGER IF NOT EXISTS model_fts_au AFTER UPDATE ON model BEGIN
  INSERT INTO model_fts (model_fts, rowid, title, title_en, slug)
    VALUES ('delete', old.id, old.title, old.title_en, old.slug);
  INSERT INTO model_fts (rowid, title, title_en, slug)
    VALUES (new.id, new.title, new.title_en, new.slug);
END;

-- The backfill walks ids up to the maximum that exists now; anything inserted
-- later is already covered by the trigger, so it must not be indexed twice.
INSERT OR IGNORE INTO site_stat (key, value) VALUES ('fts_seed_max', 0), ('fts_ready', 0);
UPDATE site_stat SET value = (SELECT COALESCE(MAX(id), 0) FROM model) WHERE key = 'fts_seed_max';
