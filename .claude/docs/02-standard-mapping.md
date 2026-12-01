# BC Data Register Standard v1.0: how the schema enforces it

Source documents: *Data Register Standard*, Version 1.0, Oct 27, 2026, and
*Data Register Standard Guidelines*, Version 1.0, Oct 27, 2026 (Province of
British Columbia). Requirement numbers below are the Standard's (DRS x.y).
The migration file tags each rule with the same numbers.

## Enforced by the database

| DRS | Requirement (paraphrased) | Postgres feature |
|---|---|---|
| 4.4 | Stable, immutable, universally unique id per record. Guidelines: separate **entity** id and **record** id, UUIDv7, effective start/end dates, record with no end date is current | `fee.fee.fee_id` (entity) and `fee.fee_version.fee_version_id` (record), both `DEFAULT uuidv7()`; triggers block UPDATE/DELETE of entities; `effective_period daterange` with open end = current |
| 4.3 | No duplicate records; one active record per entity | `UNIQUE (subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code)` on the entity; `UNIQUE (fee_id, effective_period WITHOUT OVERLAPS)` on versions |
| 4.5 | Shared semantics | Code tables (activity, billing unit, charge unit, season) with label, definition and glossary link; domains `fee.code`, `fee.clean_text` |
| 4.8 | Refer to other registers | `ref` schema replicas, labelled non-authoritative with source and sync time; **temporal FKs** so a fee is only effective while its location and codes are valid; a location cannot exist outside its parent's dates |
| 1.3 | Do not duplicate other registers' authoritative data | Only identifiers and minimal fields copied into `ref.subarea`, marked NON-AUTHORITATIVE |
| 4.6 | Lifecycle management, history of all changes, never delete | No DELETE/TRUNCATE (triggers + privileges); versions immutable except end date; corrections keep the original; code sets retired by date |
| 2.6 | Users can access historical data | `api.fees_as_of(date)`, `api.fee_history(fee_id)` |
| 4.7 | Users can see when data last changed | `fee.change_log` (append-only, `change_seq` total order, old/new values, changed fields); `api.last_modified()`, `api.changes_since(ts)` (pull-based sync, as the Guidelines prefer over push) |
| 5.2 | Audit who changed what | `fee.actor` must be set for every write or it is rejected; stored in the change log |
| 2.4, 5.1 | Role-based access, least privilege | Roles `fee_reader`, `fee_editor`, `fee_owner`; no table write grants; writes only via `fee.*` functions |
| 3.1 | Data quality: validity, uniqueness | Domains reject blank, untrimmed, double-spaced and NBSP text, non-machine codes, negative amounts, periods without a start |
| 2.1 | Data dictionary | `COMMENT ON` every table and column, with examples; a test fails if any is missing |
| 2.3 | APIs for search/read/update | `api.*` read functions; `fee.*` write functions |

## Not enforceable by a schema (governance work)

- 1.1 documented purpose; 1.2/2.2 listing in the Authoritative Data
  Directory and BC Data Catalogue metadata
- 1.4 named data custodian (schema comments say TBD)
- 1.5 critical-system assessment
- 1.6 Indigenous data sovereignty review (relevant: Nisga'a Memorial Lava
  Bed interpretive programs, see doc 04)
- 2.5 OGL-BC licensing; 5.1 security classification sign-off (comments say Public)
- records retention schedule (change log retention)

## Known departures

- Code sets use the code text as identity, not UUID entity/record ids.
- `ref.subarea` versions have no record id of their own.
- `ref.subarea` keys come from the Parks Names Register `pk` (protected areas
  and sites) and Strapi `documentId` (park areas and park features) until those registers issue UUIDs
  (decisions D11, D13).
