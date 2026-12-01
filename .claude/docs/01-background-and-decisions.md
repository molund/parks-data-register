# Background and decisions

## How fees are stored today (DynamoDB)

- Fees share the `NameRegister` table with park names.
  - `pk = <ORCS>::FEES`
  - `sk = <parkFeature>::<activity>::<billingBy>`
  - one attribute per charge unit holding the amount as a string:
    `Night`, `Day`, `Use`, `Week`, `Year`, `Trip`, `DirectionOfTrip`, `Days28`
- No history: an edit overwrites the amount; no way to schedule a price.
- Loaded from `pdr-api/tools/feereg2.xlsx` by `pdr-api/tools/FeeLoader.js`
  (607 rows). The data is messy:
  - 435 free-text park features, 37 activity spellings (case variants,
    leading non-breaking spaces, seasons embedded in names such as
    "June 1 - Sept 30 Cabin Rental"), 14 billing variants ("person"/"Person",
    " Vessel/Party ").
- `GET /fees` with no parameters scans the whole table.

## Why a separate Postgres register

- The fee register is meant to be its own data register under the BC Data
  Register Standard (minimum viable dataset: fees only).
- Temporal rules (one price per date, scheduled changes, nothing applies
  outside its location's or code's validity) can be enforced by PostgreSQL 18
  temporal constraints instead of application code.
- The park names register stays on DynamoDB.

## Platform facts (checked 2026-11-30)

- Aurora PostgreSQL 18 went GA on 2026-06-11 starting at 18.3; 18.4 is out.
- Aurora Serverless v2 supports 18.3+ in ca-central-1.
- RDS Data API supports Aurora PostgreSQL 18.3+ in Canada (Central).
- PostgreSQL 19 is only in the RDS preview environment for RDS for
  PostgreSQL (betas); the preview environment never offers Serverless.

## Decisions

| # | Decision | Why |
|---|---|---|
| D1 | Aurora Serverless v2, engine 18.x, min 0 ACU (auto-pause) in dev/test | Small dataset (~600 fees); cost |
| D2 | Lambdas reach the DB through the **RDS Data API**, not a VPC connection | Existing Lambdas are not in a VPC; avoids NAT/RDS Proxy |
| D3 | **Entity / record split**: `fee.fee` (entity, immutable) and `fee.fee_version` (record, dated amount) | Guidelines: two UUIDs, entity id stable across versions, record id per version |
| D4 | **UUIDv7** for every id, generated with PG18 `uuidv7()` | Guidelines recommend UUIDv7; no business meaning in ids |
| D5 | **One row per amount** (charge unit is a column), not one column per charge unit | Normalised; each amount gets its own dates |
| D6 | **Seasons are a code** (`season_code`), pulled out of activity names; default `all_year` | Legacy activity names embed seasons |
| D7 | **Back-dated changes are corrections** (`fee.correct_version`, reason required) | History must not be silently rewritten |
| D8 | **SKU column removed** | SKUs were a concept, not a meaningful data field (was added then removed) |
| D9 | **Senior and winter rates are stored as their own amounts**, not computed | CMS data shows the senior rate is not always 50% of base ($9 on $20; equal to regular in some winter rates) |
| D10 | Fees reference a **location (subarea)** at any of four levels, not only a park feature | Fees are set at different levels (park-wide backcountry rate, park-area campground rate) |
| D11 | Subarea source key for now: **Strapi `documentId` + type** for park areas and park features; fees point at a **local UUIDv7 `subarea_id`** mapped 1:1 to the source key | Fee rows are immutable: if the subarea register later issues UUIDs only the mapping changes |
| D12 | `orcsSiteNumber` / `orcsAreaNumber` / `orcsFeatureNumber` handled like `orcs` | Checked format `<orcs>-<n>`, prefix must equal the location's ORCS, never reused, never changes |
| D13 | Protected areas and sites come from the **Parks Names Register**, keyed by its `pk` (`<orcs>`, `<orcs>::Site::<n>`), not Strapi `protected-areas`/`sites`; names stay in that register | No duplication (standard 1.3); the SKU list's garbled "S⨱ótsaqel" shows why |
| D14 | Code sets are temporal tables `PRIMARY KEY (code, valid_period WITHOUT OVERLAPS)` | Code definitions change over time; temporal FKs stop a fee using a retired code |

## Not decided yet

See [06-open-questions.md](06-open-questions.md). The biggest: "most specific
fee wins" resolution, scope (transaction fees, third-party fees, goods), and
the model extensions listed in [04-fee-source-analysis.md](04-fee-source-analysis.md).
