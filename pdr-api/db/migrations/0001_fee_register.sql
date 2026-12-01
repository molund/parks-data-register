-- =============================================================================
-- BC Parks Fee Register — schema v1
-- Target: Aurora PostgreSQL Serverless v2, engine 18.3+ (tested on PostgreSQL 18.4)
--
-- Conformance: BC Government Data Register Standard v1.0 (Oct 27, 2026) and
-- its Guidelines. Requirement numbers in comments, e.g. [DRS 4.4], refer to
-- the Standard. Every rule the Standard makes about the *data* is enforced by
-- the database itself (constraints, domains, triggers, privileges) so that no
-- client — API Lambda, migration script, or a person with psql — can bypass it.
--
-- Layout
--   fee   – the register: authoritative fee data + its own code sets   [DRS 4.2 MVD]
--   ref   – NON-authoritative replicas of other registers' data, with
--           lineage, kept only so foreign keys can be enforced         [Guidelines: "Does not duplicate"]
--   api   – read surface for consumers (views/functions)               [DRS 2.3]
--
-- Time model
--   effective_period (daterange)  = when a fee applies in the real world
--                                   (valid time; temporal PK/FK enforce it)
--   fee.change_log                = when the register changed (system time;
--                                   append-only, totally ordered)       [DRS 4.6, 4.7]
--   Dates are BC calendar dates (America/Vancouver); see fee.today().
-- =============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;  -- scalar columns inside WITHOUT OVERLAPS keys

-- -----------------------------------------------------------------------------
-- Roles  [DRS 2.4, 5.1 — role-based, least privilege]
--   fee_owner  : owns objects; NOLOGIN; nobody connects as it
--   fee_reader : read-only consumers (public API Lambda)
--   fee_editor : data operations (admin API Lambda); writes ONLY via fee.* functions
-- Login users for the Data API secrets are granted one of these roles.
-- -----------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fee_owner')  THEN CREATE ROLE fee_owner  NOLOGIN; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fee_reader') THEN CREATE ROLE fee_reader NOLOGIN; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fee_editor') THEN CREATE ROLE fee_editor NOLOGIN IN ROLE fee_reader; END IF;
END $$;

CREATE SCHEMA fee AUTHORIZATION fee_owner;
CREATE SCHEMA ref AUTHORIZATION fee_owner;
CREATE SCHEMA api AUTHORIZATION fee_owner;
REVOKE ALL ON SCHEMA fee, ref, api FROM PUBLIC;

COMMENT ON SCHEMA fee IS 'BC Parks Fee Register (authoritative). Data custodian: TBD. Security classification: Public. Licence: OGL-BC.';
COMMENT ON SCHEMA ref IS 'Non-authoritative replicas of data owned by other registers/systems. Each row records its source system, source identifier and sync time. Never edit by hand.';
COMMENT ON SCHEMA api IS 'Read interface for fee register consumers.';

SET LOCAL ROLE fee_owner;   -- everything below is owned by fee_owner

-- -----------------------------------------------------------------------------
-- Domains  [DRS 3.1 validity; DRS 4.5 shared semantics]
-- -----------------------------------------------------------------------------
CREATE DOMAIN fee.code AS text
  CHECK (VALUE ~ '^[a-z][a-z0-9_]{0,62}$');
COMMENT ON DOMAIN fee.code IS 'Machine-readable code: lower snake_case, no embedded meaning beyond the label it stands for.';

CREATE DOMAIN fee.clean_text AS text
  CHECK (VALUE <> ''
     AND VALUE = btrim(VALUE)
     AND VALUE !~ '\s{2,}'                   -- no doubled whitespace
     AND VALUE !~ '[ \t\r\n]');         -- no NBSP / control whitespace (seen in feereg2.xlsx)
COMMENT ON DOMAIN fee.clean_text IS 'Human-readable text: non-empty, trimmed, single-spaced, no non-breaking spaces or control whitespace.';

CREATE DOMAIN fee.cad_amount AS numeric(9,2)
  CHECK (VALUE >= 0);
COMMENT ON DOMAIN fee.cad_amount IS 'Amount in Canadian dollars, two decimal places, never negative.';

CREATE DOMAIN fee.valid_dates AS daterange
  CHECK (NOT isempty(VALUE)
     AND NOT lower_inf(VALUE)                -- every period has a known start
     AND lower(VALUE) > '-infinity'::date
     AND (upper_inf(VALUE) OR upper(VALUE) < 'infinity'::date));
COMMENT ON DOMAIN fee.valid_dates IS 'Effective period [start, end). Start is required. An open (infinite) end means "no end date": the record with no end date is the current state.';

-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------
CREATE FUNCTION fee.today() RETURNS date
  LANGUAGE sql STABLE PARALLEL SAFE
  RETURN (now() AT TIME ZONE 'America/Vancouver')::date;
COMMENT ON FUNCTION fee.today() IS 'Today''s date in British Columbia (fees take effect on BC calendar dates regardless of server time zone).';

CREATE FUNCTION fee.setting_on(name text) RETURNS boolean
  LANGUAGE sql STABLE
  RETURN coalesce(current_setting(name, true), '') = 'on';

CREATE FUNCTION fee.require_actor() RETURNS text
  LANGUAGE plpgsql STABLE AS $$
DECLARE a text := nullif(btrim(current_setting('fee.actor', true)), '');
BEGIN
  IF a IS NULL THEN
    RAISE EXCEPTION 'fee.actor is not set: every change must identify who made it'
      USING ERRCODE = 'insufficient_privilege',
            HINT = 'In the same transaction: SET LOCAL fee.actor = ''<idir email>''';
  END IF;
  RETURN a;
END $$;

-- -----------------------------------------------------------------------------
-- Code sets owned by this register  [DRS 4.5 shared semantics, DRS 4.6 history]
-- A code's definition can change over time, so each code set is itself temporal:
-- PRIMARY KEY (code, valid_period WITHOUT OVERLAPS). Fees reference codes with
-- temporal FKs, so a fee can only use a code during periods the code is valid.
-- -----------------------------------------------------------------------------
CREATE TABLE fee.activity (
  code          fee.code        NOT NULL,
  label         fee.clean_text  NOT NULL,
  definition    fee.clean_text  NOT NULL,
  glossary_uri  text            CHECK (glossary_uri ~ '^https://'),
  valid_period  fee.valid_dates NOT NULL,
  PRIMARY KEY (code, valid_period WITHOUT OVERLAPS)
);
COMMENT ON TABLE  fee.activity              IS 'Code set: the park activity a fee is charged for (e.g. frontcountry camping, sani station use).';
COMMENT ON COLUMN fee.activity.code         IS 'Stable machine code. Example: frontcountry_camping.';
COMMENT ON COLUMN fee.activity.label        IS 'Display label. Example: Frontcountry camping.';
COMMENT ON COLUMN fee.activity.definition   IS 'Plain-language definition for the data dictionary.';
COMMENT ON COLUMN fee.activity.glossary_uri IS 'Link to the enterprise glossary term, when one exists.';
COMMENT ON COLUMN fee.activity.valid_period IS 'Dates during which this code and definition are valid.';

CREATE TABLE fee.billing_unit (LIKE fee.activity INCLUDING ALL);
COMMENT ON TABLE fee.billing_unit IS 'Code set: who or what the fee is charged per (party, person, adult, child, vessel, group site, discharge, metre…).';

CREATE TABLE fee.charge_unit (LIKE fee.activity INCLUDING ALL);
COMMENT ON TABLE fee.charge_unit IS 'Code set: the period or event the fee covers (night, day, use, week, year, trip, direction of trip, 28 days).';

CREATE TABLE fee.season (LIKE fee.activity INCLUDING ALL);
COMMENT ON TABLE fee.season IS 'Code set: the operating season a fee applies to (all_year, winter, june_to_september…). Replaces seasons embedded in activity names in the legacy data.';

-- LIKE … INCLUDING ALL copies the temporal PK, domains and defaults; copy comments too.
DO $$
DECLARE t text; c text;
BEGIN
  FOREACH t IN ARRAY ARRAY['billing_unit','charge_unit','season'] LOOP
    FOREACH c IN ARRAY ARRAY['code','label','definition','glossary_uri','valid_period'] LOOP
      EXECUTE format('COMMENT ON COLUMN fee.%I.%I IS %L', t, c,
                     col_description('fee.activity'::regclass,
                       (SELECT attnum FROM pg_attribute WHERE attrelid = 'fee.activity'::regclass AND attname = c)));
    END LOOP;
  END LOOP;
END $$;

-- -----------------------------------------------------------------------------
-- Replica of the subarea register  [DRS 1.3 no duplication, 4.8 refer to other registers]
-- Locations a fee can apply to, at four levels, least to most granular:
--   protected_area > site > park_area > park_feature
-- Protected areas and sites are owned by the Parks Names Register and are keyed
-- by its key (pk): "<orcs>" for a protected area, "<orcs>::Site::<n>" for a site.
-- Park areas and park features are owned by the subarea register (for now the
-- bcparks.ca Strapi CMS collections park-areas, park-features) and are keyed by
-- Strapi documentId.
-- The levels do not strictly nest: a park feature's parent may be a park area,
-- a site or directly the protected area, so each row names its nearest parent,
-- and every location stays inside its own protected area (same ORCS as its parent).
-- Strapi park features named "All sites" are placeholders, not features: they are
-- not synced, and fees for them attach to their park area.
-- Copied here ONLY to make referential integrity enforceable; non-authoritative,
-- with lineage. Loaded by the sync jobs only.
--
-- Identity: fees point at subarea_id, a UUIDv7 assigned here on first sync and
-- mapped to the source key. When a source register issues its own UUIDs, only
-- this mapping changes; immutable fee rows do not.
-- -----------------------------------------------------------------------------
CREATE TABLE ref.subarea (
  subarea_id     uuid            NOT NULL DEFAULT uuidv7(),
  subarea_type   text            NOT NULL CHECK (subarea_type IN ('protected_area','site','park_area','park_feature')),
  document_id    text            CHECK (document_id ~ '^[a-z0-9]{24}$'),
  park_register_pk text          CHECK (park_register_pk ~ '^[0-9]{1,5}(::Site::[0-9]{1,4})?$'),
  parent_id      uuid,
  orcs                 text      NOT NULL CHECK (orcs ~ '^[0-9]{1,5}$'),
  -- the level's own ORCS number, like orcs: "<orcs>-<n>"
  orcs_site_number     text      CONSTRAINT subarea_site_number_format    CHECK (orcs_site_number    ~ '^[0-9]{1,5}-[0-9]{1,4}$' AND split_part(orcs_site_number,    '-', 1) = orcs),
  orcs_area_number     text      CONSTRAINT subarea_area_number_format    CHECK (orcs_area_number    ~ '^[0-9]{1,5}-[0-9]{1,4}$' AND split_part(orcs_area_number,    '-', 1) = orcs),
  orcs_feature_number  text      CONSTRAINT subarea_feature_number_format CHECK (orcs_feature_number ~ '^[0-9]{1,5}-[0-9]{1,4}$' AND split_part(orcs_feature_number, '-', 1) = orcs),
  name           fee.clean_text  NOT NULL,
  valid_period   fee.valid_dates NOT NULL,
  source_system  fee.clean_text  NOT NULL DEFAULT 'Strapi (cms.bcparks.ca)',
  synced_at      timestamptz     NOT NULL DEFAULT now(),
  PRIMARY KEY (subarea_id, valid_period WITHOUT OVERLAPS),
  -- source key by level: protected areas and sites come from the Parks Names Register,
  -- keyed by its pk; park areas and park features come from Strapi, keyed by documentId
  CONSTRAINT subarea_source_by_type     CHECK (
    CASE WHEN subarea_type IN ('protected_area','site')
         THEN document_id IS NULL     AND park_register_pk IS NOT NULL AND source_system = 'Parks Names Register'
         ELSE document_id IS NOT NULL AND park_register_pk IS NULL     AND source_system = 'Strapi (cms.bcparks.ca)' END),
  -- the register key agrees with the ORCS numbers: "<orcs>" / "<orcs>::Site::<n>" for site number "<orcs>-<n>"
  CONSTRAINT subarea_park_register_pk_matches CHECK (
    CASE subarea_type
      WHEN 'protected_area' THEN park_register_pk = orcs
      WHEN 'site'           THEN park_register_pk = orcs || '::Site::' || split_part(orcs_site_number, '-', 2)
      ELSE true END),
  -- a register key is one location, ever, and a location keeps its register key
  CONSTRAINT subarea_park_register_pk_unique EXCLUDE USING gist (park_register_pk WITH =, subarea_id WITH <>),
  CONSTRAINT subarea_park_register_pk_stable EXCLUDE USING gist (subarea_id WITH =, park_register_pk WITH <>),
  -- a documentId is one location at a time, and always the same location
  CONSTRAINT subarea_document_uq        UNIQUE (document_id, valid_period WITHOUT OVERLAPS),
  CONSTRAINT subarea_document_stable    EXCLUDE USING gist (document_id WITH =, subarea_id WITH <>),
  CONSTRAINT subarea_id_stable          EXCLUDE USING gist (subarea_id WITH =, document_id WITH <>),
  CONSTRAINT subarea_type_stable        EXCLUDE USING gist (subarea_id WITH =, subarea_type WITH <>),
  -- each level has exactly its own number (protected areas have orcs alone)
  CONSTRAINT subarea_number_by_type     CHECK (
        (orcs_site_number    IS NOT NULL) = (subarea_type = 'site')
    AND (orcs_area_number    IS NOT NULL) = (subarea_type = 'park_area')
    AND (orcs_feature_number IS NOT NULL) = (subarea_type = 'park_feature')),
  -- like orcs, a number names one location and is never reused for another; a location keeps its numbers
  CONSTRAINT subarea_orcs_stable            EXCLUDE USING gist (subarea_id WITH =, orcs WITH <>),
  CONSTRAINT subarea_site_number_unique     EXCLUDE USING gist (orcs_site_number    WITH =, subarea_id WITH <>),
  CONSTRAINT subarea_area_number_unique     EXCLUDE USING gist (orcs_area_number    WITH =, subarea_id WITH <>),
  CONSTRAINT subarea_feature_number_unique  EXCLUDE USING gist (orcs_feature_number WITH =, subarea_id WITH <>),
  CONSTRAINT subarea_site_number_stable     EXCLUDE USING gist (subarea_id WITH =, orcs_site_number    WITH <>),
  CONSTRAINT subarea_area_number_stable     EXCLUDE USING gist (subarea_id WITH =, orcs_area_number    WITH <>),
  CONSTRAINT subarea_feature_number_stable  EXCLUDE USING gist (subarea_id WITH =, orcs_feature_number WITH <>),
  -- only protected areas are top level; a child cannot exist outside its parent's dates
  CONSTRAINT subarea_parent_by_type     CHECK ((subarea_type = 'protected_area') = (parent_id IS NULL)),
  -- Strapi "All sites" features are placeholders that link a park area to its dates,
  -- not real features (such a park area has exactly that one feature). They are not
  -- synced: anything that points at one means its park area.
  CONSTRAINT subarea_no_all_sites_placeholder CHECK (NOT (subarea_type = 'park_feature' AND lower(name) = 'all sites')),
  -- target for the parent FK: lets a child name its parent's ORCS too
  CONSTRAINT subarea_id_orcs_uq         UNIQUE (subarea_id, orcs, valid_period WITHOUT OVERLAPS),
  -- parent must exist for the child's whole period AND be in the same protected area
  CONSTRAINT subarea_parent_fk          FOREIGN KEY (parent_id, orcs, PERIOD valid_period) REFERENCES ref.subarea (subarea_id, orcs, PERIOD valid_period)
);
COMMENT ON TABLE  ref.subarea               IS 'NON-AUTHORITATIVE replica of the locations fees can apply to: protected areas and sites (from the Parks Names Register) and park areas and park features (from the subarea register), each with the dates it exists. A location can only exist within its parent''s dates and protected area (temporal FK).';
COMMENT ON COLUMN ref.subarea.subarea_id    IS 'Stable UUIDv7 for the location, assigned here on first sync and mapped to its source key (Parks Names Register pk for protected areas and sites, Strapi documentId otherwise). Fees reference this.';
COMMENT ON COLUMN ref.subarea.subarea_type  IS 'Level: protected_area or site (Parks Names Register), park_area or park_feature (Strapi collections park-areas, park-features). Never changes for a location.';
COMMENT ON COLUMN ref.subarea.document_id   IS 'Strapi documentId of the source record, for park areas and park features: 24 lowercase letters and digits, unique and stable. Empty for protected areas and sites, which are keyed by park_register_pk. Example: wnmqyhn7qu738rkjijlssuj5 (Bedwell backcountry, Strathcona).';
COMMENT ON COLUMN ref.subarea.parent_id     IS 'Nearest higher-level location (park area, site or protected area). Empty only for protected areas.';
COMMENT ON COLUMN ref.subarea.park_register_pk IS 'Parks Names Register key (DynamoDB pk) for protected areas and sites: <orcs> for a protected area, <orcs>::Site::<n> for a site. Must agree with orcs and orcs_site_number; one location, never reused, never changes. Examples: 1 (Strathcona Park), 6648::Site::1 (Spillman Beaches Site).';
COMMENT ON COLUMN ref.subarea.orcs          IS 'ORCS number of the protected area the location is in; for a protected area, its Parks Names Register key (pk). Example: 1 (Strathcona Park). Never changes for a location.';
COMMENT ON COLUMN ref.subarea.orcs_site_number    IS 'Site number, sites only: <orcs>-<n>, the Parks Names Register displayId (same form as Strapi orcsSiteNumber). Example: 6648-1 (Spillman Beaches Site). One location, never reused, never changes.';
COMMENT ON COLUMN ref.subarea.orcs_area_number    IS 'Strapi orcsAreaNumber, park areas only: <orcs>-<n>. Example: 1-1 (Buttle Lake Campground). One location, never reused, never changes.';
COMMENT ON COLUMN ref.subarea.orcs_feature_number IS 'Strapi orcsFeatureNumber, park features only: <orcs>-<n>. Example: 1-2 (Bedwell). One location, never reused, never changes. The same text can also be an area number (1-1 is both); the column says which.';
COMMENT ON COLUMN ref.subarea.name          IS 'Name as held by the source. Example: Buttle Lake Campground.';
COMMENT ON COLUMN ref.subarea.valid_period  IS 'Dates the location exists with this name and parent.';
COMMENT ON COLUMN ref.subarea.source_system IS 'System this row was copied from: Parks Names Register for protected areas and sites, Strapi (cms.bcparks.ca) for park areas and park features.';
COMMENT ON COLUMN ref.subarea.synced_at     IS 'When this row was last synchronised from the source.';

-- -----------------------------------------------------------------------------
-- Fee ENTITY  [DRS 4.3 no duplicates, 4.4 stable immutable UUID]
-- One row per real-world fee: "this feature, this activity, billed per X,
-- charged per Y, in this season". Identity never changes; amounts live in
-- fee_version. Guidelines: "2 unique IDs, one for the entity and one for the record".
-- -----------------------------------------------------------------------------
CREATE TABLE fee.fee (
  fee_id             uuid      NOT NULL DEFAULT uuidv7() PRIMARY KEY,
  subarea_id         uuid      NOT NULL,
  activity_code      fee.code  NOT NULL,
  billing_unit_code  fee.code  NOT NULL,
  charge_unit_code   fee.code  NOT NULL,
  season_code        fee.code  NOT NULL DEFAULT 'all_year',
  created_at         timestamptz NOT NULL DEFAULT clock_timestamp(),
  -- what makes two fees "the same" — duplicates are impossible
  CONSTRAINT fee_natural_key_uq UNIQUE (subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code),
  -- lets fee_version carry the identity columns (needed for its temporal FKs)
  -- while guaranteeing they always match the entity
  CONSTRAINT fee_identity_uq    UNIQUE (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code)
);
COMMENT ON TABLE  fee.fee                   IS 'Fee entity: a chargeable fee identified by location (subarea), activity, billing unit, charge unit and season. Immutable; amounts and dates are in fee.fee_version.';
COMMENT ON COLUMN fee.fee.fee_id            IS 'Entity identifier (UUIDv7). Stable across all versions of the fee. Never reused.';
COMMENT ON COLUMN fee.fee.subarea_id        IS 'Location the fee applies to (ref.subarea): a protected area, site, park area or park feature.';
COMMENT ON COLUMN fee.fee.activity_code     IS 'Activity code (fee.activity). Example: frontcountry_camping.';
COMMENT ON COLUMN fee.fee.billing_unit_code IS 'Billing unit code (fee.billing_unit). Example: party.';
COMMENT ON COLUMN fee.fee.charge_unit_code  IS 'Charge unit code (fee.charge_unit). Example: night.';
COMMENT ON COLUMN fee.fee.season_code       IS 'Season code (fee.season). Example: all_year.';
COMMENT ON COLUMN fee.fee.created_at        IS 'When the entity was first registered.';

-- -----------------------------------------------------------------------------
-- Fee VERSION (record)  [DRS 4.4 record UUID, 4.6 lifecycle/history, temporal rules]
-- Each change of amount or dates is a NEW record with its own UUID. Records are
-- immutable except that an open-ended record may later be given an end date.
-- -----------------------------------------------------------------------------
CREATE TABLE fee.fee_version (
  fee_version_id     uuid            NOT NULL DEFAULT uuidv7() PRIMARY KEY,
  fee_id             uuid            NOT NULL,
  subarea_id         uuid            NOT NULL,
  activity_code      fee.code        NOT NULL,
  billing_unit_code  fee.code        NOT NULL,
  charge_unit_code   fee.code        NOT NULL,
  season_code        fee.code        NOT NULL,
  amount             fee.cad_amount  NOT NULL,
  effective_period   fee.valid_dates NOT NULL,
  effective_from     date GENERATED ALWAYS AS (lower(effective_period)) STORED,  -- STORED: PG18 virtual columns cannot use domain types yet
  effective_to       date GENERATED ALWAYS AS (upper(effective_period)) STORED,   -- NULL = no end date (current)
  recorded_at        timestamptz     NOT NULL DEFAULT clock_timestamp(),

  -- One active record per fee at any date: temporal unique key  [DRS 4.3]
  CONSTRAINT fee_version_no_overlap UNIQUE (fee_id, effective_period WITHOUT OVERLAPS),

  -- Identity columns must match the entity exactly
  CONSTRAINT fee_version_entity_fk FOREIGN KEY (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code)
    REFERENCES fee.fee (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code),

  -- Temporal FKs: the fee may only be effective while everything it refers to is valid  [DRS 4.8]
  CONSTRAINT fee_version_subarea_fk      FOREIGN KEY (subarea_id,        PERIOD effective_period) REFERENCES ref.subarea      (subarea_id, PERIOD valid_period),
  CONSTRAINT fee_version_activity_fk     FOREIGN KEY (activity_code,     PERIOD effective_period) REFERENCES fee.activity     (code, PERIOD valid_period),
  CONSTRAINT fee_version_billing_unit_fk FOREIGN KEY (billing_unit_code, PERIOD effective_period) REFERENCES fee.billing_unit (code, PERIOD valid_period),
  CONSTRAINT fee_version_charge_unit_fk  FOREIGN KEY (charge_unit_code,  PERIOD effective_period) REFERENCES fee.charge_unit  (code, PERIOD valid_period),
  CONSTRAINT fee_version_season_fk       FOREIGN KEY (season_code,       PERIOD effective_period) REFERENCES fee.season       (code, PERIOD valid_period)
);
COMMENT ON TABLE  fee.fee_version                   IS 'Fee record: the amount of a fee over an effective period. A new record (new UUID) is created for every change; at most one record per fee is effective on any date.';
COMMENT ON COLUMN fee.fee_version.fee_version_id    IS 'Record identifier (UUIDv7). Unique to this version; never reused.';
COMMENT ON COLUMN fee.fee_version.fee_id            IS 'Entity identifier of the fee this record is a version of.';
COMMENT ON COLUMN fee.fee_version.subarea_id        IS 'Copied from the entity (enforced equal) so temporal FKs can check the location exists for the whole effective period.';
COMMENT ON COLUMN fee.fee_version.activity_code     IS 'Copied from the entity (enforced equal); temporal FK to fee.activity.';
COMMENT ON COLUMN fee.fee_version.billing_unit_code IS 'Copied from the entity (enforced equal); temporal FK to fee.billing_unit.';
COMMENT ON COLUMN fee.fee_version.charge_unit_code  IS 'Copied from the entity (enforced equal); temporal FK to fee.charge_unit.';
COMMENT ON COLUMN fee.fee_version.season_code       IS 'Copied from the entity (enforced equal); temporal FK to fee.season.';
COMMENT ON COLUMN fee.fee_version.amount            IS 'Fee amount in CAD. Example: 20.00.';
COMMENT ON COLUMN fee.fee_version.effective_period  IS 'BC calendar dates [from, to) on which this amount applies.';
COMMENT ON COLUMN fee.fee_version.effective_from    IS 'First date the amount applies (derived).';
COMMENT ON COLUMN fee.fee_version.effective_to      IS 'Date the amount stops applying, exclusive (derived). Empty means no end date.';
COMMENT ON COLUMN fee.fee_version.recorded_at       IS 'When this record was written to the register.';

-- -----------------------------------------------------------------------------
-- Change log — append-only history of every change  [DRS 2.6, 4.6, 4.7, 5.2]
-- -----------------------------------------------------------------------------
CREATE TABLE fee.change_log (
  change_seq      bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,  -- total order, even within one millisecond
  changed_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  transaction_id  xid8        NOT NULL DEFAULT pg_current_xact_id(),
  actor           fee.clean_text NOT NULL,
  reason          fee.clean_text,
  table_name      text        NOT NULL CHECK (table_name IN ('fee','fee_version','activity','billing_unit','charge_unit','season')),
  operation       text        NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE')),
  record_id       text        NOT NULL,
  entity_id       uuid,
  changed_fields  text[]      NOT NULL,
  old_values      jsonb,
  new_values      jsonb,
  CHECK ((operation = 'INSERT' AND old_values IS NULL AND new_values IS NOT NULL)
      OR (operation = 'UPDATE' AND old_values IS NOT NULL AND new_values IS NOT NULL)
      OR (operation = 'DELETE' AND old_values IS NOT NULL AND new_values IS NULL))
);
CREATE INDEX change_log_changed_at_ix ON fee.change_log (changed_at);
CREATE INDEX change_log_entity_ix     ON fee.change_log (entity_id, change_seq);
COMMENT ON TABLE  fee.change_log                IS 'Append-only history of every change to register data. Rows can never be updated or deleted. Retention per the applicable information schedule.';
COMMENT ON COLUMN fee.change_log.change_seq     IS 'Strictly increasing sequence giving the order of changes.';
COMMENT ON COLUMN fee.change_log.changed_at     IS 'Wall-clock time of the change.';
COMMENT ON COLUMN fee.change_log.transaction_id IS 'Database transaction; groups changes made together.';
COMMENT ON COLUMN fee.change_log.actor          IS 'Who made the change (IDIR email or service identity).';
COMMENT ON COLUMN fee.change_log.reason         IS 'Why the change was made (required for corrections and retroactive changes).';
COMMENT ON COLUMN fee.change_log.table_name     IS 'Table that changed.';
COMMENT ON COLUMN fee.change_log.operation      IS 'INSERT, UPDATE or DELETE.';
COMMENT ON COLUMN fee.change_log.record_id      IS 'Record identifier of the changed row.';
COMMENT ON COLUMN fee.change_log.entity_id      IS 'Fee entity identifier, for fee and fee_version changes.';
COMMENT ON COLUMN fee.change_log.changed_fields IS 'Columns whose values changed.';
COMMENT ON COLUMN fee.change_log.old_values     IS 'Row before the change.';
COMMENT ON COLUMN fee.change_log.new_values     IS 'Row after the change.';

-- -----------------------------------------------------------------------------
-- Triggers enforcing immutability, no-delete and logging
-- -----------------------------------------------------------------------------
CREATE FUNCTION fee.tg_log_change() RETURNS trigger
  LANGUAGE plpgsql AS $$
DECLARE
  o jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  n jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
  r jsonb := coalesce(n, o);
BEGIN
  INSERT INTO fee.change_log (actor, reason, table_name, operation, record_id, entity_id, changed_fields, old_values, new_values)
  VALUES (
    fee.require_actor(),
    nullif(btrim(current_setting('fee.reason', true)), ''),
    TG_TABLE_NAME, TG_OP,
    coalesce(r->>'fee_version_id', r->>'fee_id', r->>'code' || '@' || (r->>'valid_period')),
    (r->>'fee_id')::uuid,
    CASE TG_OP
      WHEN 'UPDATE' THEN ARRAY(SELECT k FROM jsonb_object_keys(n) k WHERE n->k IS DISTINCT FROM o->k ORDER BY k)
      ELSE ARRAY(SELECT jsonb_object_keys(r) ORDER BY 1)
    END,
    o, n);
  RETURN NULL;
END $$;

CREATE FUNCTION fee.tg_forbid() RETURNS trigger
  LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% on %.% is not allowed: % ', TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_ARGV[0]
    USING ERRCODE = 'restrict_violation';
END $$;

-- fee.fee: identity is immutable and entities are never deleted
CREATE TRIGGER fee_immutable BEFORE UPDATE OR DELETE ON fee.fee
  FOR EACH ROW EXECUTE FUNCTION fee.tg_forbid('fee entities are immutable and permanent; end-date their versions instead');
CREATE TRIGGER fee_no_truncate BEFORE TRUNCATE ON fee.fee
  FOR EACH STATEMENT EXECUTE FUNCTION fee.tg_forbid('register data is never deleted');
CREATE TRIGGER fee_log AFTER INSERT ON fee.fee
  FOR EACH ROW EXECUTE FUNCTION fee.tg_log_change();

-- fee.fee_version: only change allowed is giving an open-ended record an end
-- date (or bringing an end date earlier). History may not be rewritten without
-- a correction (fee.correct_version), which sets fee.allow_retroactive.
CREATE FUNCTION fee.tg_fee_version_guard() RETURNS trigger
  LANGUAGE plpgsql AS $$
DECLARE
  retro boolean := fee.setting_on('fee.allow_retroactive');
  ignore text[] := ARRAY['effective_period','effective_from','effective_to'];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF lower(NEW.effective_period) < fee.today() AND NOT retro THEN
      RAISE EXCEPTION 'cannot add a fee version that starts in the past (%)', lower(NEW.effective_period)
        USING ERRCODE = 'check_violation', HINT = 'Back-dated changes are corrections: use fee.correct_version() with a reason.';
    END IF;
    RETURN NEW;

  ELSIF TG_OP = 'UPDATE' THEN
    IF (to_jsonb(NEW) - ignore) IS DISTINCT FROM (to_jsonb(OLD) - ignore)
       OR lower(NEW.effective_period) <> lower(OLD.effective_period) THEN
      RAISE EXCEPTION 'fee versions are immutable; only the end date may be set'
        USING ERRCODE = 'restrict_violation', HINT = 'To change an amount use fee.set_amount(); to fix a mistake use fee.correct_version().';
    END IF;
    IF NOT upper_inf(OLD.effective_period)
       AND (upper_inf(NEW.effective_period) OR upper(NEW.effective_period) > upper(OLD.effective_period)) THEN
      RAISE EXCEPTION 'an end date can only be set or moved earlier, not removed or extended'
        USING ERRCODE = 'restrict_violation', HINT = 'Reinstate a fee by adding a new version.';
    END IF;
    IF upper(NEW.effective_period) < fee.today() AND NOT retro THEN
      RAISE EXCEPTION 'cannot end a fee version in the past (%)', upper(NEW.effective_period)
        USING ERRCODE = 'check_violation', HINT = 'Back-dated changes are corrections: use fee.correct_version() with a reason.';
    END IF;
    RETURN NEW;

  ELSE -- DELETE
    IF NOT retro THEN
      RAISE EXCEPTION 'fee versions are never deleted'
        USING ERRCODE = 'restrict_violation', HINT = 'End-date the version, or use fee.correct_version() to replace a mistaken one (the original is kept in fee.change_log).';
    END IF;
    RETURN OLD;
  END IF;
END $$;

CREATE TRIGGER fee_version_guard BEFORE INSERT OR UPDATE OR DELETE ON fee.fee_version
  FOR EACH ROW EXECUTE FUNCTION fee.tg_fee_version_guard();
CREATE TRIGGER fee_version_no_truncate BEFORE TRUNCATE ON fee.fee_version
  FOR EACH STATEMENT EXECUTE FUNCTION fee.tg_forbid('register data is never deleted');
CREATE TRIGGER fee_version_log AFTER INSERT OR UPDATE OR DELETE ON fee.fee_version
  FOR EACH ROW EXECUTE FUNCTION fee.tg_log_change();

-- Code sets: logged; never deleted (retire a code by ending its valid_period)
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['activity','billing_unit','charge_unit','season'] LOOP
    EXECUTE format('CREATE TRIGGER %1$s_no_delete BEFORE DELETE ON fee.%1$I FOR EACH ROW EXECUTE FUNCTION fee.tg_forbid(%2$L)',
                   t, 'codes are never deleted; end their valid_period instead');
    EXECUTE format('CREATE TRIGGER %1$s_no_truncate BEFORE TRUNCATE ON fee.%1$I FOR EACH STATEMENT EXECUTE FUNCTION fee.tg_forbid(%2$L)',
                   t, 'register data is never deleted');
    EXECUTE format('CREATE TRIGGER %1$s_log AFTER INSERT OR UPDATE ON fee.%1$I FOR EACH ROW EXECUTE FUNCTION fee.tg_log_change()', t);
  END LOOP;
END $$;

-- change_log: append-only
CREATE TRIGGER change_log_append_only BEFORE UPDATE OR DELETE ON fee.change_log
  FOR EACH ROW EXECUTE FUNCTION fee.tg_forbid('the change log is append-only');
CREATE TRIGGER change_log_no_truncate BEFORE TRUNCATE ON fee.change_log
  FOR EACH STATEMENT EXECUTE FUNCTION fee.tg_forbid('the change log is append-only');

-- -----------------------------------------------------------------------------
-- Write API — the ONLY way fee_editor can change data  [DRS 2.3, 3.1]
-- SECURITY DEFINER, pinned search_path. Callers must SET LOCAL fee.actor.
-- -----------------------------------------------------------------------------

-- Register a fee and its first amount.
CREATE FUNCTION fee.create_fee(
  p_subarea_id uuid, p_activity fee.code, p_billing_unit fee.code, p_charge_unit fee.code,
  p_amount fee.cad_amount, p_effective_from date, p_season fee.code DEFAULT 'all_year')
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE v_fee_id uuid;
BEGIN
  PERFORM fee.require_actor();
  INSERT INTO fee.fee (subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code)
  VALUES (p_subarea_id, p_activity, p_billing_unit, p_charge_unit, p_season)
  RETURNING fee_id INTO v_fee_id;

  INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
  VALUES (v_fee_id, p_subarea_id, p_activity, p_billing_unit, p_charge_unit, p_season, p_amount, daterange(p_effective_from, NULL));
  RETURN v_fee_id;
END $$;

-- Change the amount from a date onward (today or future). Splits the version in
-- effect on that date — what PostgreSQL 19's UPDATE … FOR PORTION OF will do natively.
CREATE FUNCTION fee.set_amount(p_fee_id uuid, p_amount fee.cad_amount, p_effective_from date)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  cur  fee.fee_version;
  nxt  date;
  v_id uuid;
BEGIN
  PERFORM fee.require_actor();
  PERFORM 1 FROM fee.fee WHERE fee_id = p_fee_id FOR UPDATE;   -- serialise changes to one fee
  IF NOT FOUND THEN RAISE EXCEPTION 'fee % does not exist', p_fee_id USING ERRCODE = 'no_data_found'; END IF;

  SELECT * INTO cur FROM fee.fee_version
   WHERE fee_id = p_fee_id AND effective_period @> p_effective_from;

  IF FOUND AND lower(cur.effective_period) = p_effective_from THEN
    RAISE EXCEPTION 'a version already starts on %', p_effective_from
      USING ERRCODE = 'unique_violation', HINT = 'To fix that version''s amount use fee.correct_version().';
  END IF;

  -- next version after the change date bounds the new one
  SELECT min(lower(effective_period)) INTO nxt FROM fee.fee_version
   WHERE fee_id = p_fee_id AND lower(effective_period) > p_effective_from;

  IF cur.fee_version_id IS NOT NULL THEN
    UPDATE fee.fee_version
       SET effective_period = daterange(lower(effective_period), p_effective_from)
     WHERE fee_version_id = cur.fee_version_id;
  END IF;

  INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
  SELECT fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, p_amount,
         daterange(p_effective_from, coalesce(upper(cur.effective_period), nxt))
    FROM fee.fee WHERE fee_id = p_fee_id
  RETURNING fee_version_id INTO v_id;
  RETURN v_id;
END $$;

-- Stop charging a fee from a date (today or future).
CREATE FUNCTION fee.end_fee(p_fee_id uuid, p_end_date date)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM fee.require_actor();
  UPDATE fee.fee_version
     SET effective_period = daterange(lower(effective_period), p_end_date)
   WHERE fee_id = p_fee_id
     AND effective_period @> p_end_date
     AND lower(effective_period) < p_end_date;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'fee % has no version in effect on % that can be ended', p_fee_id, p_end_date USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- Replace a mistaken version (any dates, including the past). The original stays
-- in fee.change_log with the reason; the replacement gets a new record UUID.
CREATE FUNCTION fee.correct_version(p_fee_version_id uuid, p_amount fee.cad_amount, p_reason text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  old  fee.fee_version;
  v_id uuid;
BEGIN
  PERFORM fee.require_actor();
  IF nullif(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'a correction requires a reason' USING ERRCODE = 'not_null_violation';
  END IF;
  PERFORM set_config('fee.reason', p_reason, true);
  PERFORM set_config('fee.allow_retroactive', 'on', true);

  DELETE FROM fee.fee_version WHERE fee_version_id = p_fee_version_id RETURNING * INTO old;
  IF NOT FOUND THEN RAISE EXCEPTION 'fee version % does not exist', p_fee_version_id USING ERRCODE = 'no_data_found'; END IF;

  INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
  VALUES (old.fee_id, old.subarea_id, old.activity_code, old.billing_unit_code, old.charge_unit_code, old.season_code, p_amount, old.effective_period)
  RETURNING fee_version_id INTO v_id;

  PERFORM set_config('fee.allow_retroactive', 'off', true);
  PERFORM set_config('fee.reason', '', true);
  RETURN v_id;
END $$;

-- -----------------------------------------------------------------------------
-- Read API  [DRS 2.3 search/read, 2.6 historical access, 4.7 last changed]
-- -----------------------------------------------------------------------------
CREATE FUNCTION api.fees_as_of(p_date date DEFAULT fee.today())
RETURNS TABLE (fee_id uuid, fee_version_id uuid, orcs text, subarea_id uuid, subarea_type text, subarea_source_key text, orcs_subarea_number text, subarea text,
               activity_code text, activity text, billing_unit_code text, billing_unit text,
               charge_unit_code text, charge_unit text, season_code text, season text,
               amount numeric, effective_from date, effective_to date)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT v.fee_id, v.fee_version_id, sa.orcs, v.subarea_id, sa.subarea_type, coalesce(sa.park_register_pk, sa.document_id),
         coalesce(sa.orcs_site_number, sa.orcs_area_number, sa.orcs_feature_number), sa.name,
         v.activity_code, a.label, v.billing_unit_code, b.label,
         v.charge_unit_code, c.label, v.season_code, s.label,
         v.amount, v.effective_from, v.effective_to
    FROM fee.fee_version v
    JOIN ref.subarea       sa ON sa.subarea_id = v.subarea_id AND sa.valid_period @> p_date
    JOIN fee.activity      a  ON a.code = v.activity_code      AND a.valid_period @> p_date
    JOIN fee.billing_unit  b  ON b.code = v.billing_unit_code  AND b.valid_period @> p_date
    JOIN fee.charge_unit   c  ON c.code = v.charge_unit_code   AND c.valid_period @> p_date
    JOIN fee.season        s  ON s.code = v.season_code        AND s.valid_period @> p_date
   WHERE v.effective_period @> p_date
$$;
COMMENT ON FUNCTION api.fees_as_of(date) IS 'All fees in effect on a date (default: today in BC), with code labels as they were on that date.';

-- Returns dates, not the daterange: the RDS Data API does not map range types.
CREATE FUNCTION api.fee_history(p_fee_id uuid)
RETURNS TABLE (fee_version_id uuid, fee_id uuid, subarea_id uuid, activity_code text, billing_unit_code text,
               charge_unit_code text, season_code text, amount numeric, effective_from date, effective_to date,
               recorded_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT v.fee_version_id, v.fee_id, v.subarea_id, v.activity_code, v.billing_unit_code,
         v.charge_unit_code, v.season_code, v.amount, v.effective_from, v.effective_to, v.recorded_at
    FROM fee.fee_version v
   WHERE v.fee_id = p_fee_id
   ORDER BY v.effective_from
$$;
COMMENT ON FUNCTION api.fee_history(uuid) IS 'Every effective version of one fee, past, current and scheduled, oldest first. effective_to is exclusive; empty means no end date.';

CREATE FUNCTION api.changes_since(p_since timestamptz)
RETURNS SETOF fee.change_log
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT * FROM fee.change_log WHERE changed_at > p_since ORDER BY change_seq
$$;
COMMENT ON FUNCTION api.changes_since(timestamptz) IS 'All changes to register data after a point in time, in order, with previous and new values (pull-based synchronisation).';

CREATE FUNCTION api.last_modified()
RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT max(changed_at) FROM fee.change_log
$$;
COMMENT ON FUNCTION api.last_modified() IS 'When register data was last changed.';

-- -----------------------------------------------------------------------------
-- Privileges  [DRS 2.4, 5.1]
-- -----------------------------------------------------------------------------
RESET ROLE;

REVOKE ALL     ON ALL TABLES    IN SCHEMA fee, ref, api FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA fee, ref, api FROM PUBLIC;

GRANT USAGE ON SCHEMA api, fee TO fee_reader;            -- fee schema usage grants no table access
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA api TO fee_reader;
GRANT EXECUTE ON FUNCTION fee.today() TO fee_reader;      -- default argument of api.fees_as_of

GRANT EXECUTE ON FUNCTION
  fee.create_fee(uuid, fee.code, fee.code, fee.code, fee.cad_amount, date, fee.code),
  fee.set_amount(uuid, fee.cad_amount, date),
  fee.end_fee(uuid, date),
  fee.correct_version(uuid, fee.cad_amount, text)
TO fee_editor;
-- No role is granted INSERT/UPDATE/DELETE/TRUNCATE on any table. Code sets and
-- ref replicas are maintained by migrations and the sync job (run as fee_owner).

COMMIT;
