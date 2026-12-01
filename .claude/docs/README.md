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

Status as of 2026-11-30: schema and tests done and passing on PostgreSQL 18.4;
handlers not ported; model extensions in `04` not built; nothing deployed.
