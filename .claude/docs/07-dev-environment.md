# Development environment and notes

## Running the schema tests

Needs PostgreSQL 18 with `btree_gist`, and a superuser (or `rds_superuser`
on Aurora) on an empty database:

```sh
createdb feereg
psql -d feereg -v ON_ERROR_STOP=1 -f pdr-api/db/migrations/0001_fee_register.sql
psql -d feereg -v ON_ERROR_STOP=1 -f pdr-api/db/tests/0001_fee_register_test.sql
# ends with: ALL TESTS PASSED (63 checks as of 2026-11-30)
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

`postgres:18` in Docker works too.

## Aurora / Data API notes

- Data API statements are independent unless run in a transaction. Writes
  need `SET LOCAL fee.actor = '<idir email>'`, so call `BeginTransaction`,
  run the `SET LOCAL` and the `fee.*` function with the same `transactionId`,
  then `CommitTransaction`. Otherwise every write is rejected.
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
