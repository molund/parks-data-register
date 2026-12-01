# Parks Data Register: working notes for Claude

This repo is the BC Parks Data Register (park names register on DynamoDB,
API in `pdr-api/`, admin UI in `pdr-admin/`). Work in progress here adds a
**fee register** on **Aurora PostgreSQL Serverless v2, engine 18**, separate
from the DynamoDB park names data.

## Where things are

| What | Path |
|---|---|
| Fee register schema (single migration) | `pdr-api/db/migrations/0001_fee_register.sql` |
| Enforcement tests (psql script) | `pdr-api/db/tests/0001_fee_register_test.sql` |
| Local PostgreSQL 18.4 (+ optional Data API emulator) | `pdr-api/db/docker-compose.yml` |
| Next steps | `.claude/docs/README.md` |
| Background, decisions, open questions | `.claude/docs/` (start with `README.md`) |

Current fee handlers (`pdr-api/handlers/fees/*`) still read/write DynamoDB
(`pk = <ORCS>::FEES`). They have not been ported to Postgres yet.

## Rules for working on the fee register

- **The BC Government Data Register Standard v1.0 (Oct 27, 2026) and its
  Guidelines govern the schema.** Every data rule the standard implies is
  enforced by the database (constraints, domains, temporal keys, triggers,
  privileges), not by application code. See `docs/02-standard-mapping.md`.
- **Use PostgreSQL 18 built-ins**: `uuidv7()`, `UNIQUE/PRIMARY KEY (... WITHOUT OVERLAPS)`,
  temporal foreign keys `FOREIGN KEY (..., PERIOD p) REFERENCES t (..., PERIOD p)`
  (`RETURNING OLD/NEW` is available but not used yet). `btree_gist` is required.
- **Nothing is deleted or edited in place.** Fee entities are immutable; fee
  versions are immutable except setting/shortening the end date; corrections
  go through `fee.correct_version()` (reason required) and the original stays
  in `fee.change_log`. Code sets are retired by ending `valid_period`.
- **Writes only through `fee.*` functions** (SECURITY DEFINER). No role has
  table INSERT/UPDATE/DELETE. Every write needs `SET LOCAL fee.actor = '<idir>'`
  in the same transaction (with the RDS Data API that means
  `BeginTransaction` + `transactionId` on every statement).
- **Every new table and column gets a `COMMENT`** (the data dictionary). A test
  fails if one is missing.
- **Add a test for every rule**, both the accepted and the rejected case, using
  `t.ok(...)` / `t.rejects(sql, sqlstate, name)` in the test script.
- PG18 limitation hit so far: virtual generated columns cannot use domain
  types, so `effective_from` / `effective_to` are `STORED`.
- `UPDATE/DELETE ... FOR PORTION OF` arrives in PostgreSQL 19; until Aurora
  supports 19, `fee.set_amount()` splits ranges by hand.

## Running the tests locally

See `docs/07-dev-environment.md`. Short version: `cd pdr-api/db && docker
compose up -d`, then
`docker compose exec db psql -U postgres -d feereg -v ON_ERROR_STOP=1 -f /tests/0001_fee_register_test.sql`.
The script ends with `ALL TESTS PASSED` or aborts on the first failure.

Data API rule: read functions return dates, never ranges (the Data API does
not map `daterange`); timestamps come back in UTC.
