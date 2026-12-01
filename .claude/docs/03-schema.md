# Schema overview

File: `pdr-api/db/migrations/0001_fee_register.sql`.

## Schemas

| Schema | Holds |
|---|---|
| `fee` | Authoritative fee data, code sets, change log, write functions |
| `ref` | NON-authoritative replica of the subarea register (`ref.subarea`), loaded by a sync job |
| `api` | Read functions for consumers |

## Main tables

- **`fee.fee`** (entity, immutable): `fee_id`, `subarea_id`, `activity_code`,
  `billing_unit_code`, `charge_unit_code`, `season_code` (default `all_year`),
  `created_at`. Natural key unique.
- **`fee.fee_version`** (record): `fee_version_id`, identity columns copied
  from the entity (a composite FK forces them equal, so temporal FKs can use
  them), `amount fee.cad_amount`, `effective_period fee.valid_dates`,
  `effective_from`/`effective_to` (stored generated), `recorded_at`.
  - `UNIQUE (fee_id, effective_period WITHOUT OVERLAPS)`
  - temporal FKs to `ref.subarea` and each code set
- **Code sets** `fee.activity`, `fee.billing_unit`, `fee.charge_unit`,
  `fee.season`: `code`, `label`, `definition`, `glossary_uri`, `valid_period`;
  `PRIMARY KEY (code, valid_period WITHOUT OVERLAPS)`.
- **`fee.change_log`**: append-only; every insert/update/delete on register
  tables with actor, reason, transaction id, changed fields, old/new JSON.
- **`ref.subarea`**: see [05-subarea-register.md](05-subarea-register.md).

## Domains

| Domain | Rule |
|---|---|
| `fee.code` | `^[a-z][a-z0-9_]{0,62}$` |
| `fee.clean_text` | non-empty, trimmed, no doubled spaces, no NBSP/tab/newline |
| `fee.cad_amount` | `numeric(9,2) >= 0` |
| `fee.valid_dates` | daterange with a start; open end allowed; not empty |

## Time model

- `effective_period` = when a fee applies (valid time), BC calendar dates
  (`fee.today()` uses America/Vancouver).
- `fee.change_log` = when the register changed (system time).
- New versions and end dates must be today or later unless
  `fee.allow_retroactive` is on (set only by `fee.correct_version()` and by
  owner-run migrations/loads).

## Functions

Write (granted to `fee_editor`; require `fee.actor`):
- `fee.create_fee(subarea_id, activity, billing_unit, charge_unit, amount, effective_from, season default 'all_year')`
- `fee.set_amount(fee_id, amount, effective_from)`: splits the version in effect (manual `FOR PORTION OF`)
- `fee.end_fee(fee_id, end_date)`
- `fee.correct_version(fee_version_id, amount, reason)`: replaces a version with a new record id; original kept in the log

Read (granted to `fee_reader`):
- `api.fees_as_of(date default today)`: includes `orcs`, `subarea_type`, `subarea_source_key` (register `pk` or Strapi `documentId`), `orcs_subarea_number`, code labels
- `api.fee_history(fee_id)`: every version, oldest first, with `effective_from` / `effective_to` (dates, not the range, for the Data API)
- `api.changes_since(ts)`, `api.last_modified()`

## Proposed code sets (from legacy data; need business sign-off)

- **activity**: frontcountry_camping, backcountry_camping, group_camping,
  group_picnicking, cabin_rental, long_stay_camping, marine_camping,
  sani_station, docking, mooring_buoy, day_use, portage_equipment
- **billing_unit**: party, person, adult_16_plus, youth_6_to_15,
  child_under_6, family, group_site, vessel, party_or_vessel,
  vessel_or_aircraft, cabin, discharge, metre (+ senior_party,
  senior_or_student from later analysis)
- **charge_unit**: night, day, use, week, year, trip, one_way_trip, days_28
- **season**: all_year, winter, full_season, dec_to_may, jun_to_sep, jun_to_nov

Legacy "Child" in backcountry rows ($5) is the permit page's **youth** rate.

## The five dimensions compared with DynamoDB

A fee is identified by five dimensions (unique together, immutable on
`fee.fee`); each version adds an amount and effective dates.

| Postgres | DynamoDB today | Change |
|---|---|---|
| Location `subarea_id` | ORCS in `pk` + free-text `parkFeature` in `sk` | One reference to a real location at any of four levels; park-wide fees no longer copied onto every feature |
| `activity_code` | free text in `sk` | Dated code list (37 legacy spellings collapse to ~12) |
| `billing_unit_code` | `billingBy`, free text in `sk` | Dated code list (14 variants collapse) |
| `charge_unit_code` | one attribute per charge unit (`Night`, `Day`, ...) | Rows instead of columns: each amount gets its own dates |
| `season_code` | none (embedded in activity text) | New dimension |
| `amount` | string | `numeric(9,2) >= 0` |
| `effective_period` | none (edits overwrite) | New: versions, history, scheduled changes |

Existing enumerations in the DynamoDB API: only the charge unit has one
(`FEES_OPTIONAL_PUT_FIELDS`: Night, Day, Use, Week, Year, Trip,
DirectionOfTrip, Days28). ORCS, park feature, activity and billingBy are
unchecked free text, which is how the duplicate spellings got in. The bulk
loader wrote lowercase charge fields that this list rejects. `pdr-admin` has
no fee screens.

Migration mapping per DynamoDB item: feature text -> location (register site,
else Strapi park area/feature; "All sites" -> its park area); activity text ->
activity + season codes; billingBy -> billing code; each non-empty charge
field -> its own fee record.

## Not yet modelled

Site type, fee kind (base / add-on / deposit) with add-on applicability,
minimum/maximum charge and minimum headcount, tax included/added, components
of bundled prices. See `04-fee-source-analysis.md`.
