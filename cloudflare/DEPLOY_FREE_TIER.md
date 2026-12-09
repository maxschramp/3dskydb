# Running 3dskydb on the Cloudflare free plan

The D1 alert ("Rows read" limit exceeded) was not traffic. It was the query shape:

| Request | Before | After |
|---|---|---|
| `GET /api/models` (page 1) | `COUNT(*)` over 1.23M rows + unindexed `ORDER BY` scan and sort (1.23M more) | rowid scan, ~24 rows |
| `GET /api/categories` | `GROUP BY` over 1.23M rows | one read of a ~20-row table |
| `GET /api/stats` | five `COUNT(*)` scans, up to 4.27M rows | six primary-key reads |
| `GET /api/models?search=` | `LIKE '%x%'` over 1.23M rows, ~12M VM steps for a miss | FTS5, proportional to matches |

Two page loads used to cost about 7M of the 5M daily read budget. One page load now
costs about 30 rows, plus one small query per request for the settings counters.

## Two hard limits that shape the design

1. A single D1 query may run for at most 30 seconds. An index on
   `COALESCE(version, created_at, slug_seeded_at)` takes 56 seconds to build on the
   local copy of the database (1,230,793 rows, 3.1 GB), so it cannot be created
   through D1 at all. `001_indexes.sql` is therefore not applied. The list is ordered
   by `id DESC` instead, which is a rowid scan, and category pages use the existing
   `idx_model_category`, whose entries are already ordered by rowid inside a category.
2. The free plan allows 5M rows read and 100k rows written per day. Count seeds read
   the whole table, so they have to be spread across days.

Also note: the database is 3.1 GB while the current free tier lists a 500 MB maximum
database size. This database predates that limit and writes are still accepted, but
check it before adding large tables.

## What the migration adds

- `002_counters.sql`: `site_stat` and `category_stat` tables plus triggers that keep them in
  step with writes.
- `003_seed_model_counts.sql`, `004_seed_categories.sql`: the one-off seeds for existing rows.
- `005_fts.sql`: the `model_fts` FTS5 table (external content, so titles are not copied),
  sync triggers, and the backfill cursor.

The Worker reads the counters instead of counting, orders by rowid, and switches search
to FTS5 automatically once `fts_ready` is 1.

## Order of operations

Run this just after 00:00 UTC, when the quota resets. The Worker is already deployed;
before the counters exist it reports zeros rather than scanning.

```bash
cd cloudflare/worker
export CLOUDFLARE_ACCOUNT_ID=<account that owns 3dskydb>
export CI=1
node node_modules/wrangler/bin/wrangler.js d1 execute 3dskydb --remote --file=../migrations/002_counters.sql
node node_modules/wrangler/bin/wrangler.js d1 execute 3dskydb --remote --file=../migrations/003_seed_model_counts.sql
node node_modules/wrangler/bin/wrangler.js d1 execute 3dskydb --remote --file=../migrations/004_seed_categories.sql
node node_modules/wrangler/bin/wrangler.js d1 execute 3dskydb --remote --file=../migrations/005_fts.sql
```

Estimated cost: 002 and 005 are free, 003 is one 1.23M-row scan, 004 is one
1.23M-row grouped scan, so about 2.5M of the 5M daily reads. Half the budget stays
free for the site that day.

Verify:

```bash
curl -s https://3dskydb-api.maxschramp.workers.dev/api/stats
curl -s "https://3dskydb-api.maxschramp.workers.dev/api/models?limit=2"
curl -s https://3dskydb-api.maxschramp.workers.dev/api/categories
```

`/api/stats` should report `total_models: 1230793` and a matching `detail_fetched`.
`/api/models` should return two models with a non-zero total.

Every file is idempotent; a step that fails can be re-run the next day.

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

`{"ready": true}` means search has switched to FTS5. Until then
`/api/models?search=` returns `search_pending: true` and an empty list, because the old
`LIKE` fallback cost the entire daily read budget per query.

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
DROP TRIGGER IF EXISTS model_stat_ai;   -- also model_stat_ad, model_stat_au
DROP TABLE IF EXISTS category_stat;
DROP TABLE IF EXISTS site_stat;
DROP TRIGGER IF EXISTS model_fts_ai;    -- also model_fts_ad, model_fts_au
DROP TABLE IF EXISTS model_fts;
```

Drop the triggers before the tables they write to. The deployed Worker reports zeros when
`site_stat` is missing, so dropping the counters does not take the site down.
