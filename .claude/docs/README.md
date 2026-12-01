# Fee register documentation

Context gathered while designing the fee register on Aurora PostgreSQL 18.
Read in order the first time.

| Doc | What it covers |
|---|---|
| [01-background-and-decisions.md](01-background-and-decisions.md) | How fees are stored today, why Postgres, the decisions made so far and why |
| [02-standard-mapping.md](02-standard-mapping.md) | BC Data Register Standard v1.0 requirements mapped to the Postgres feature that enforces each one, and what a schema cannot enforce |
| [03-schema.md](03-schema.md) | Tables, identifiers, time model, functions, roles, proposed code sets |
| [04-fee-source-analysis.md](04-fee-source-analysis.md) | What the fees on bcparks.ca (Strapi CMS) look like, and which ones the model does not fit yet |
| [05-subarea-register.md](05-subarea-register.md) | The four Strapi location collections the fees attach to, and how the fee register references them |
| [06-open-questions.md](06-open-questions.md) | Decisions still needed, from the business/data custodian and from the team |
| [07-dev-environment.md](07-dev-environment.md) | Aurora / Data API facts, running tests locally, problems noticed in the existing code |

Status as of 2026-11-30: schema and tests done and passing on PostgreSQL 18.4
(73 checks); `pdr-api/db/docker-compose.yml` added (validated, not yet run);
handlers not ported; model extensions in `04` not built; nothing deployed.

## Next steps (pick up here)

1. `cd pdr-api/db && docker compose up -d`, then run the test script in the
   container (`07-dev-environment.md`). Confirm `ALL TESTS PASSED`.
2. Try `docker compose --profile dataapi up -d` and call the read/write
   functions through the `rds-data` SDK client against `localhost:8080`,
   including a write inside `BeginTransaction` with `SET LOCAL fee.actor`.
   Decide: `local-data-api`, or a per-environment driver.
3. Add a shared data-access module to the `awsUtils` layer: Data API calls,
   transactions, `fee.actor`, retry on `DatabaseResumingException`, UTC
   timestamps.
4. Port `pdr-api/handlers/fees/{GET,POST,PUT,DELETE}` to the `api.*` / `fee.*`
   functions, keeping today's routes and response shape (GET pivots rows back
   to per-charge-unit fields). Add `asOf` and history.
5. SAM: Aurora Serverless v2 cluster (engine 18.4, Data API on, min 0 ACU in
   dev), secrets for reader/editor logins, subnet group in the LZA VPC,
   `rds-data` permissions; migration runner in the deploy workflow.
6. Sync jobs into `ref.subarea`: Parks Names Register (protected areas,
   sites) and Strapi (park areas, park features; skip "All sites").
7. Implement "most specific fee wins" in `api.fees_as_of()` once confirmed.
8. Data migration from DynamoDB (mapping in `03-schema.md`), after the code
   sets are signed off (`06-open-questions.md`).
