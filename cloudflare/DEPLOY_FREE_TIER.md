# Running 3dskydb on the Cloudflare free plan

The D1 alert ("Rows read" limit exceeded) was not traffic. It was the query shape:

| Request | Before | After |
|---|---|---|
| `GET /api/models` (page 1) | `COUNT(*)` over 1.23M rows + unindexed `ORDER BY` scan and sort (1.23M more) | index range scan, ~0.4k rows |
| `GET /api/categories` | `GROUP BY` over 1.23M rows | one read of a ~20-row table |
| `GET /api/stats` | five `COUNT(*)` scans, up to 4.27M rows | six primary-key reads |
| `GET /api/models?search=` | `LIKE '%x%'` over 1.23M rows, ~12M VM steps for a miss | FTS5, proportional to matches |

Two page loads used to cost about 7M of the 5M daily read budget. One page load now
costs about 30 rows, plus one small query per request for the settings counters.

## What the migration adds

- `001_indexes.sql`: `idx_model_sort` (the `COALESCE(version, created_at, slug_seeded_at)`
  expression index) and `idx_model_category_sort`.
- `002_counters.sql`: `site_stat` and `category_stat` tables plus triggers that keep them in
  step with writes.
- `003_seed_model_counts.sql`, `004_seed_categories.sql`: the one-off seeds for existing rows.
- `005_fts.sql`: the `model_fts` FTS5 table (external content, so titles are not copied),
  sync triggers, and the backfill cursor.

The Worker reads the counters instead of counting, and switches search to FTS5
automatically once `fts_ready` is 1.

## Order of operations

Cloudflare allows 5M rows read and 100k rows written per day on the free plan. Index
builds and count seeds each read the whole `model` table, so they have to be spread
over days. Run each step just after 00:00 UTC, when the quota resets.

```bash
cd cloudflare/worker
npx wrangler login      # this workstation: node node_modules/wrangler/bin/wrangler.js login
```

Day 1 (about 2.5M reads):

```bash
npx wrangler d1 execute 3dskydb --remote --file=../migrations/001_indexes.sql
npx wrangler d1 execute 3dskydb --remote --file=../migrations/002_counters.sql
```

Day 2 (about 2.5M reads):

```bash
npx wrangler d1 execute 3dskydb --remote --file=../migrations/003_seed_model_counts.sql
```

Day 3 (about 1.2M reads):

```bash
npx wrangler d1 execute 3dskydb --remote --file=../migrations/004_seed_categories.sql
npx wrangler d1 execute 3dskydb --remote --file=../migrations/005_fts.sql
npx wrangler deploy
```

Every file is idempotent. `002` and `005` are cheap; the numbered seeds are the ones that
spend the read budget.

## Filling the search index

`005_fts.sql` records `fts_seed_max` (the highest model id at that moment). Everything
inserted after it is indexed by the trigger. The rows that already existed are indexed by
`POST /api/admin/fts/backfill`, which walks a fixed id window per call:

```bash
curl -X POST https://3dskydb-api.maxschramp.workers.dev/api/admin/fts/backfill \
  -H "Authorization: Bearer $ADMIN_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"batch": 20000}'
```

At 20k ids per call, four calls a day (one per scrape run) is 80k rows written, which
leaves room under the 100k daily write limit for the scraper itself. The full index takes
about two weeks. Progress:

```bash
curl -H "Authorization: Bearer $ADMIN_API_KEY" \
  https://3dskydb-api.maxschramp.workers.dev/api/admin/fts/status
```

`{"ready": true}` means search has switched to FTS5. Until then the API keeps the old
`LIKE` search, so nothing is broken while the index fills.

The `Scrape 3dsky` workflow calls the backfill once per run when the
`CF_ADMIN_API_KEY` secret is set. Add it in the repository settings.

## Budget check after the migration

- Browse page: ~30 rows read.
- Category page: ~30 rows read.
- Search after FTS: rows read proportional to matches (tens to hundreds).
- Scraper: about 10 rows written per model, as before.

## Rollback

Each piece is independent and additive:

```sql
DROP INDEX IF EXISTS idx_model_sort;
DROP INDEX IF EXISTS idx_model_category_sort;
DROP TRIGGER IF EXISTS model_stat_ai; -- also model_stat_ad, model_stat_au
DROP TRIGGER IF EXISTS model_fts_ai;  -- also model_fts_ad, model_fts_au
DROP TABLE IF EXISTS model_fts;
```

The Worker falls back to the old SQL only if the counter tables are missing; deploy the
previous Worker version before dropping them.
