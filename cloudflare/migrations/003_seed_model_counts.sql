-- 3dskydb — free-tier read fix: seed the model counters
--
-- Reads the whole `model` table twice (about 2.5M rows), so run it on its own day.
-- Apply after 002_counters.sql created site_stat.
--
--   npx wrangler d1 execute 3dskydb --remote --file=cloudflare/migrations/003_seed_model_counts.sql

UPDATE site_stat SET value = (SELECT COUNT(*) FROM model) WHERE key = 'models_total';
UPDATE site_stat SET value = (SELECT COUNT(*) FROM model WHERE detail_fetched = 1) WHERE key = 'models_fetched';
