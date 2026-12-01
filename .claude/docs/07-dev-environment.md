# Development environment and notes

## Local database: Docker (recommended)

Aurora itself cannot run locally. Everything the schema uses (temporal keys,
`uuidv7()`, `btree_gist`) is standard PostgreSQL 18, so the official image is
a faithful stand-in. `pdr-api/db/docker-compose.yml` runs `postgres:18.4`
(Aurora's current minor), applies `db/migrations/*` on first start, and mounts
`db/tests` at `/tests`:

```sh
cd pdr-api/db
docker compose up -d
docker compose exec db psql -U postgres -d feereg -v ON_ERROR_STOP=1 -f /tests/0001_fee_register_test.sql
docker compose down -v      # wipe; migrations rerun on next start
```

The test script creates test roles and rows, so run it against a database you
can throw away (`down -v` then `up -d`).

Differences from Aurora to remember:
- Aurora has no true superuser (the master user has `rds_superuser`). Run the
  migration once as a non-superuser that can create roles and extensions.
- Aurora only allows its own extension list (`btree_gist` is on it).

## Local Data API

| Option | Notes |
|---|---|
| `koxudaxi/local-data-api` (compose profile `dataapi`, port 8080) | Free proxy that turns Data API calls into SQL. Last pushed June 2024, image ~4 years old, predates PostgreSQL 18: verify transactions and type handling first. Check the container port mapping against its README. |
| LocalStack (paid) | Emulates RDS + Data API for `aurora-postgresql`; check it offers 18.x |
| Per-environment driver | `pg` locally, Data API client in AWS, behind one module; Data API behaviour only exercised in AWS dev |

Recommendation: try `local-data-api` first (one code path); fall back to the
per-environment driver if it cannot handle transactions or the types used.

## Running the schema tests without Docker

Needs PostgreSQL 18 with `btree_gist`, and a superuser (or `rds_superuser`
on Aurora) on an empty database:

```sh
createdb feereg
psql -d feereg -v ON_ERROR_STOP=1 -f pdr-api/db/migrations/0001_fee_register.sql
psql -d feereg -v ON_ERROR_STOP=1 -f pdr-api/db/tests/0001_fee_register_test.sql
# ends with: ALL TESTS PASSED (73 checks as of 2026-11-30)
```

Roles (`fee_owner`, `fee_reader`, `fee_editor`, plus `test_editor`,
`test_reader`) are cluster-wide and survive `DROP DATABASE`; the scripts
create them only if missing.

Without a local install, the npm package `@embedded-postgres/linux-x64`
(version `18.4.0-beta.17` matches Aurora 18.4) ships PostgreSQL binaries
including `btree_gist`:

```sh
npm i @embedded-postgres/linux-x64@18.4.0-beta.17
# create the symlinks listed in native/pg-symlinks.json, then, as a non-root user:
native/bin/initdb -D ./data -U postgres -A trust
native/bin/pg_ctl -D ./data -o '-p 5433 -k /tmp' -l pg.log start
psql -h /tmp -p 5433 -U postgres ...
```


## Aurora / Data API notes

- Data API statements are independent unless run in a transaction. Writes
  need `SET LOCAL fee.actor = '<idir email>'`, so call `BeginTransaction`,
  run the `SET LOCAL` and the `fee.*` function with the same `transactionId`,
  then `CommitTransaction`. Otherwise every write is rejected.
- The Data API maps a fixed set of PostgreSQL types; range types (`daterange`)
  do not appear to be among them. Read functions return dates
  (`effective_from`, `effective_to`), never ranges. Keep it that way.
- The Data API always returns `timestamptz` values in UTC (e.g. `changed_at`).
- With min ACU 0 the first call after a pause can fail with
  `DatabaseResumingException`: retry with backoff in the shared helper.
- Use separate Secrets Manager secrets for a reader login (granted
  `fee_reader`) and an editor login (granted `fee_editor`).
- Lambdas need `rds-data:*` on the cluster and `secretsmanager:GetSecretValue`
  on the secret, in place of `DynamoDBCrudPolicy`.
- The cluster still needs a DB subnet group in the Landing Zone (LZA) VPC.

## Problems noticed in the existing code (not fixed)

- `FeeLoader.js` writes lowercase charge fields (`night`), but the API
  validates against capitalised `FEES_OPTIONAL_PUT_FIELDS` (`Night`), so
  PUT and chargeBy-DELETE likely fail on bulk-loaded records.
- `template.yaml` CORS `AllowMethods` lacks `DELETE`.
- `GET /fees` without parameters scans the whole table.
