-- Enforcement tests for 0001_fee_register.sql.
-- Run against a scratch database as a superuser (or rds_superuser):
--   psql -v ON_ERROR_STOP=1 -f db/migrations/0001_fee_register.sql
--   psql -v ON_ERROR_STOP=1 -f db/tests/0001_fee_register_test.sql
-- Every test prints PASS or aborts the script.
\set QUIET on
\pset tuples_only on

-- ---------------------------------------------------------------- harness
CREATE SCHEMA IF NOT EXISTS t;
CREATE OR REPLACE FUNCTION t.ok(cond boolean, name text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', name; END IF;
  RETURN 'PASS  ' || name;
END $$;
-- Runs sql; passes only if it fails with the expected SQLSTATE.
CREATE OR REPLACE FUNCTION t.rejects(sql text, state text, name text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = state THEN RETURN 'PASS  ' || name || '  [' || SQLSTATE || ': ' || left(SQLERRM, 90) || ']'; END IF;
    RAISE EXCEPTION 'FAIL: % — expected %, got %: %', name, state, SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL: % — statement was accepted', name;
END $$;
GRANT USAGE ON SCHEMA t TO PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA t TO PUBLIC;

DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='test_editor') THEN CREATE ROLE test_editor LOGIN IN ROLE fee_editor; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='test_reader') THEN CREATE ROLE test_reader LOGIN IN ROLE fee_reader; END IF;
END $$;

-- ---------------------------------------------------------------- seed (sync job / migration, as owner)
SET fee.actor = 'seed@gov.bc.ca';
SET fee.allow_retroactive = 'on';
SET ROLE fee_owner;
INSERT INTO fee.activity     VALUES ('frontcountry_camping','Frontcountry camping','Overnight camping in a vehicle-accessible campground.',NULL,'[2020-01-01,)');
INSERT INTO fee.activity     VALUES ('sani_station','Sani station','Use of a sanitary dump station.',NULL,'[2020-01-01,2027-01-01)');
INSERT INTO fee.billing_unit VALUES ('party','Party','Charged once per camping party.',NULL,'[2020-01-01,)');
INSERT INTO fee.charge_unit  VALUES ('night','Night','Charged per night of stay.',NULL,'[2020-01-01,)');
INSERT INTO fee.charge_unit  VALUES ('use','Use','Charged per use.',NULL,'[2020-01-01,)');
INSERT INTO fee.season       VALUES ('all_year','All year','Applies in every season.',NULL,'[2020-01-01,)');
INSERT INTO fee.season       VALUES ('winter','Winter','Applies in the winter operating season.',NULL,'[2020-01-01,)');
-- protected areas: from the Parks Names Register, keyed by its pk (ORCS)
INSERT INTO ref.subarea (subarea_id, subarea_type, park_register_pk, parent_id, orcs, name, valid_period, source_system)
VALUES ('0193a000-0000-7000-8000-0000000000f1','protected_area','1',NULL,'1','Strathcona Park','[1911-03-01,)','Parks Names Register'),
       ('0193a000-0000-7000-8000-0000000000f2','protected_area','6648',NULL,'6648','Test Protected Area 6648','[1961-01-01,)','Parks Names Register');
-- park areas and park features: from Strapi, keyed by documentId
INSERT INTO ref.subarea (subarea_id, subarea_type, document_id, parent_id, orcs, orcs_area_number, orcs_feature_number, name, valid_period)
VALUES ('0193a000-0000-7000-8000-000000000001','park_area','k787k310uxx63r57ot61z6ky','0193a000-0000-7000-8000-0000000000f1','1','1-1',NULL,'Buttle Lake Campground','[2020-01-01,)'),
       ('0193a000-0000-7000-8000-000000000002','park_area','zz12cd34ef56gh78ij90kl99','0193a000-0000-7000-8000-0000000000f1','1','1-9',NULL,'Ralph River Campground','[2026-06-01,)'),
       ('0193a000-0000-7000-8000-000000000003','park_feature','wnmqyhn7qu738rkjijlssuj5','0193a000-0000-7000-8000-0000000000f1','1',NULL,'1-2','Bedwell','[2020-01-01,)');
RESET ROLE;
RESET fee.allow_retroactive;

-- ---------------------------------------------------------------- tests run as the admin API's role
SET ROLE test_editor;
SET fee.actor = 'editor@gov.bc.ca';

\echo '--- identifiers and entities  [DRS 4.3, 4.4]'
SELECT set_config('test.fee', fee.create_fee('0193a000-0000-7000-8000-000000000001','frontcountry_camping','party','night', 20.00, fee.today())::text, false);
RESET ROLE;  -- inspect as superuser
SELECT t.ok(uuid_extract_version(current_setting('test.fee')::uuid) = 7, 'entity id is UUIDv7');
SELECT t.ok((SELECT uuid_extract_version(fee_version_id) = 7 AND fee_version_id <> fee_id FROM fee.fee_version WHERE fee_id = current_setting('test.fee')::uuid), 'record id is a separate UUIDv7');
SET ROLE test_editor;
SELECT t.rejects($$SELECT fee.create_fee('0193a000-0000-7000-8000-000000000001','frontcountry_camping','party','night', 25, fee.today())$$,
                 '23505', 'duplicate fee entity rejected');

\echo '--- access control  [DRS 2.4, 5.1]'
SELECT t.rejects($$INSERT INTO fee.fee (subarea_id, activity_code, billing_unit_code, charge_unit_code) VALUES ('0193a000-0000-7000-8000-000000000001','sani_station','party','use')$$, '42501', 'editor cannot write tables directly');
SELECT t.rejects($$UPDATE fee.fee_version SET amount = 1$$, '42501', 'editor cannot UPDATE tables directly');
SELECT t.rejects($$DELETE FROM fee.change_log$$, '42501', 'editor cannot DELETE directly');
RESET ROLE; SET ROLE test_reader;
SELECT t.rejects($$SELECT fee.set_amount(gen_random_uuid(), 1, fee.today())$$, '42501', 'reader cannot call write functions');
SELECT t.ok((SELECT count(*) = 1 FROM api.fees_as_of()), 'reader can read current fees');
RESET ROLE; SET ROLE test_editor;

\echo '--- every change identifies its actor  [DRS 5.2]'
RESET fee.actor;
SELECT t.rejects($$SELECT fee.set_amount(current_setting('test.fee')::uuid, 22, fee.today() + 30)$$, '42501', 'change without fee.actor rejected');
SET fee.actor = 'editor@gov.bc.ca';

\echo '--- effective dating with temporal keys'
SELECT fee.set_amount(current_setting('test.fee')::uuid, 24.00, fee.today() + 120) IS NOT NULL AS scheduled;
SELECT t.ok((SELECT amount = 20 FROM api.fees_as_of(fee.today() + 119) WHERE fee_id = current_setting('test.fee')::uuid), 'old amount applies until the change date');
SELECT t.ok((SELECT amount = 24 FROM api.fees_as_of(fee.today() + 120) WHERE fee_id = current_setting('test.fee')::uuid), 'new amount applies from the change date');
SELECT t.ok((SELECT count(*) = 2 AND count(*) FILTER (WHERE effective_to IS NULL) = 1 FROM api.fee_history(current_setting('test.fee')::uuid)), 'exactly one open-ended (current) record');
SELECT fee.set_amount(current_setting('test.fee')::uuid, 22.00, fee.today() + 60) IS NOT NULL AS inserted_between;
SELECT t.ok((SELECT string_agg(amount::text || '@' || effective_from || '..' || coalesce(effective_to::text, ''), ' ' ORDER BY effective_from) FROM api.fee_history(current_setting('test.fee')::uuid))
            = format('20.00@%s..%s 22.00@%s..%s 24.00@%s..', fee.today(), fee.today()+60, fee.today()+60, fee.today()+120, fee.today()+120),
            'mid-period change splits correctly and stops at the next version');
SELECT t.rejects($$SELECT fee.set_amount(current_setting('test.fee')::uuid, 30, fee.today() - 10)$$, '23514', 'back-dated change outside a correction rejected');
SELECT t.rejects($$SELECT fee.set_amount(current_setting('test.fee')::uuid, 30, fee.today() + 60)$$, '23505', 'second version on the same start date rejected');

\echo '--- the database itself prevents overlaps and dangling periods (owner bypassing the functions)'
RESET ROLE; SET ROLE fee_owner; SET fee.allow_retroactive = 'on';
SELECT t.rejects($$INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
                   SELECT fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, 99, daterange(fee.today()+10, fee.today()+20) FROM fee.fee WHERE fee_id = current_setting('test.fee')::uuid$$,
                 '23P01', 'overlapping versions rejected (UNIQUE … WITHOUT OVERLAPS)');
SELECT t.rejects($$INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
                   SELECT fee_id, subarea_id, 'sani_station', billing_unit_code, charge_unit_code, season_code, 99, '[2021-01-01,2021-02-01)' FROM fee.fee WHERE fee_id = current_setting('test.fee')::uuid$$,
                 '23503', 'version identity must match its entity');
SELECT t.rejects($$INSERT INTO fee.fee_version (fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, amount, effective_period)
                   SELECT fee_id, subarea_id, activity_code, billing_unit_code, charge_unit_code, season_code, 99, 'empty' FROM fee.fee WHERE fee_id = current_setting('test.fee')::uuid$$,
                 '23514', 'empty period rejected');
RESET fee.allow_retroactive; RESET ROLE; SET ROLE test_editor;

\echo '--- temporal foreign keys  [DRS 4.8]'
SELECT t.rejects($$SELECT fee.create_fee('0193a000-0000-7000-8000-000000000001','sani_station','party','use', 5, '2027-01-01')$$,
                 '23503', 'fee cannot use a code after the code is retired');
SELECT t.rejects($$SELECT fee.create_fee('0193a000-0000-7000-8000-000000000001','sani_station','party','use', 5, fee.today())$$,
                 '23503', 'open-ended fee cannot outlive a code that ends');
SELECT t.rejects($$SELECT fee.create_fee('0193a000-0000-7000-8000-000000000001','frontcountry_camping','party','night', 11, fee.today(), 'shoulder')$$,
                 '23503', 'unknown season code rejected');
SELECT t.rejects($$SELECT fee.create_fee(gen_random_uuid(),'frontcountry_camping','party','night', 11, fee.today())$$,
                 '23503', 'fee at an unknown park feature rejected');
RESET ROLE; SET ROLE fee_owner;
SELECT t.rejects($$UPDATE fee.activity SET valid_period = daterange('2020-01-01', fee.today()+30) WHERE code = 'frontcountry_camping'$$,
                 '23503', 'cannot retire a code while a fee still uses it');
RESET ROLE; SET ROLE test_editor;

\echo '--- immutability and never-delete  [DRS 4.4, 4.6]'
RESET ROLE; SET ROLE fee_owner;
SELECT t.rejects($$UPDATE fee.fee_version SET amount = 1 WHERE fee_id = current_setting('test.fee')::uuid$$, '23001', 'version amount cannot be edited in place');
SELECT t.rejects($$UPDATE fee.fee SET charge_unit_code = 'use'$$, '23001', 'entity identity cannot be edited');
SELECT t.rejects($$DELETE FROM fee.fee_version$$, '23001', 'versions cannot be deleted');
SELECT t.rejects($$DELETE FROM fee.fee$$, '23001', 'entities cannot be deleted');
SELECT t.rejects($$TRUNCATE fee.fee_version$$, '23001', 'register cannot be truncated');
SELECT t.rejects($$DELETE FROM fee.activity WHERE code = 'sani_station'$$, '23001', 'codes cannot be deleted');
SELECT t.rejects($$UPDATE fee.change_log SET actor = 'someone.else@gov.bc.ca'$$, '23001', 'change log cannot be edited');
SELECT t.rejects($$DELETE FROM fee.change_log$$, '23001', 'change log cannot be deleted');
SELECT t.rejects($$TRUNCATE fee.change_log$$, '23001', 'change log cannot be truncated');
RESET ROLE; SET ROLE test_editor;

\echo '--- ending and reinstating'
SELECT fee.end_fee(current_setting('test.fee')::uuid, fee.today() + 200);
SELECT t.ok((SELECT count(*) = 0 FROM api.fees_as_of(fee.today() + 200) WHERE fee_id = current_setting('test.fee')::uuid), 'ended fee is not in effect after its end date');
RESET ROLE; SET ROLE fee_owner;
SELECT t.rejects($$UPDATE fee.fee_version SET effective_period = daterange(lower(effective_period), NULL) WHERE fee_id = current_setting('test.fee')::uuid AND effective_to = fee.today() + 200$$,
                 '23001', 'an end date cannot be removed (reinstate with a new version)');
RESET ROLE; SET ROLE test_editor;
SELECT fee.set_amount(current_setting('test.fee')::uuid, 26.00, fee.today() + 365) IS NOT NULL AS reinstated;
SELECT t.ok((SELECT amount = 26 FROM api.fees_as_of(fee.today() + 400) WHERE fee_id = current_setting('test.fee')::uuid), 'fee reinstated after a gap');

\echo '--- corrections keep the original  [DRS 2.6, 4.6]'
SELECT set_config('test.old_version', (SELECT fee_version_id::text FROM api.fee_history(current_setting('test.fee')::uuid) WHERE amount = 20), false);
SELECT t.rejects($$SELECT fee.correct_version(current_setting('test.old_version')::uuid, 21, '  ')$$, '23502', 'correction without a reason rejected');
SELECT fee.correct_version(current_setting('test.old_version')::uuid, 21.00, 'Typo: 2026 rate is $21 per Fee Schedule 2026-03') IS NOT NULL AS corrected;
SELECT t.ok((SELECT amount = 21 FROM api.fees_as_of() WHERE fee_id = current_setting('test.fee')::uuid), 'corrected amount is current');
RESET ROLE; SET ROLE test_reader;
SELECT t.ok((SELECT old_values->>'amount' = '20.00' AND reason LIKE 'Typo:%' AND actor = 'editor@gov.bc.ca'
               FROM api.changes_since('-infinity') WHERE operation = 'DELETE' AND record_id = current_setting('test.old_version')),
            'original record, actor and reason preserved in change log');
SELECT t.ok((SELECT bool_and(change_seq > prev) FROM (SELECT change_seq, lag(change_seq, 1, 0::bigint) OVER (ORDER BY changed_at, change_seq) prev FROM api.changes_since('-infinity')) s),
            'changes are totally ordered');
SELECT t.ok((SELECT array['effective_period','effective_to'] <@ changed_fields FROM api.changes_since('-infinity') WHERE operation = 'UPDATE' LIMIT 1),
            'change log records which fields changed');
SELECT t.ok(api.last_modified() >= now() - interval '1 minute', 'last modified time available  [DRS 4.7]');
RESET ROLE;

\echo '--- data quality domains  [DRS 3.1]'
SET ROLE fee_owner; SET fee.allow_retroactive = 'on';
SELECT t.rejects($$INSERT INTO fee.activity VALUES ('docking','Docking'||chr(160),'Moorage at a dock.',NULL,'[2020-01-01,)')$$, '23514', 'non-breaking space rejected');
SELECT t.rejects($$INSERT INTO fee.activity VALUES ('docking',' Docking','Moorage at a dock.',NULL,'[2020-01-01,)')$$, '23514', 'untrimmed label rejected');
SELECT t.rejects($$INSERT INTO fee.activity VALUES ('Day Use','Day use','Day use.',NULL,'[2020-01-01,)')$$, '23514', 'non-machine code rejected');
SELECT t.rejects($$INSERT INTO fee.activity VALUES ('docking','Docking','Moorage at a dock.',NULL,'(,)')$$, '23514', 'period without a start rejected');
RESET fee.allow_retroactive; RESET ROLE;
SET ROLE test_editor;
SELECT t.rejects($$SELECT fee.create_fee('0193a000-0000-7000-8000-000000000002','frontcountry_camping','party','night', -5, fee.today())$$, '23514', 'negative amount rejected');
RESET ROLE;

\echo '--- subarea replica: source keys (Parks Names Register pk, Strapi documentId)  [DRS 4.4, 4.8]'
SET ROLE fee_owner; SET fee.actor = 'sync@gov.bc.ca';
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','wnmqyhn7qu738rkjijlssuj5','0193a000-0000-7000-8000-0000000000f1','1','1-60','Bedwell copy','[2020-01-01,)')$$, '23P01', 'a documentId cannot map to two locations');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','wnmqyhn7qu738rkjijlssuj5','0193a000-0000-7000-8000-0000000000f1','1','1-61','Bedwell earlier','[2000-01-01,2010-01-01)')$$, '23P01', 'a documentId always means the same location, even in other periods');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_id, subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('0193a000-0000-7000-8000-000000000003','park_feature','qq12cd34ef56gh78ij90kl00','0193a000-0000-7000-8000-0000000000f1','1','1-2','Bedwell','[2000-01-01,2010-01-01)')$$, '23P01', 'a location keeps the same documentId over time');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_id, subarea_type, document_id, parent_id, orcs, orcs_area_number, name, valid_period) VALUES ('0193a000-0000-7000-8000-000000000003','park_area','wnmqyhn7qu738rkjijlssuj5','0193a000-0000-7000-8000-0000000000f1','1','1-62','Bedwell','[2000-01-01,2010-01-01)')$$, '23P01', 'a location keeps the same type over time');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','nn12cd34ef56gh78ij90kl01','0193a000-0000-7000-8000-0000000000f1','1','1-2','Another feature','[2020-01-01,)')$$, '23P01', 'an orcsFeatureNumber names one location');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','nn12cd34ef56gh78ij90kl02','0193a000-0000-7000-8000-0000000000f1','1','1-2','Reused number','[1990-01-01,2000-01-01)')$$, '23P01', 'an orcsFeatureNumber is never reused, even in another period');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_id, subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('0193a000-0000-7000-8000-000000000003','park_feature','wnmqyhn7qu738rkjijlssuj5','0193a000-0000-7000-8000-0000000000f1','1','1-77','Bedwell','[2000-01-01,2010-01-01)')$$, '23P01', 'a location keeps its orcsFeatureNumber');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_area_number, name, valid_period) VALUES ('park_area','nn12cd34ef56gh78ij90kl03','0193a000-0000-7000-8000-0000000000f1','1','6648-1','Wrong park','[2020-01-01,)')$$, '23514', 'an area number must start with its own ORCS');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_area_number, name, valid_period) VALUES ('park_feature','nn12cd34ef56gh78ij90kl04','0193a000-0000-7000-8000-0000000000f1','1','1-50','Feature with area number','[2020-01-01,)')$$, '23514', 'a park feature cannot carry an orcsAreaNumber');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, park_register_pk, parent_id, orcs, name, valid_period, source_system) VALUES ('site','6648::Site::5','0193a000-0000-7000-8000-0000000000f2','6648','Site without number','[2020-01-01,)','Parks Names Register')$$, '23514', 'a site must have its orcsSiteNumber');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_site_number, name, valid_period) VALUES ('site','l5dl2xt8d37weurndvtjucph','0193a000-0000-7000-8000-0000000000f2','6648','6648-1','Strapi site','[2020-01-01,)')$$, '23514', 'sites come from the Parks Names Register, not Strapi');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, park_register_pk, parent_id, orcs, orcs_site_number, name, valid_period, source_system) VALUES ('site','6648::Site::2','0193a000-0000-7000-8000-0000000000f2','6648','6648-1','Mismatched site','[2020-01-01,)','Parks Names Register')$$, '23514', 'a site''s register key <orcs>::Site::<n> must match its number <orcs>-<n>');
INSERT INTO ref.subarea (subarea_type, park_register_pk, parent_id, orcs, orcs_site_number, name, valid_period, source_system) VALUES ('site','6648::Site::1','0193a000-0000-7000-8000-0000000000f2','6648','6648-1','Spillman Beaches Site','[2020-01-01,)','Parks Names Register');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, park_register_pk, parent_id, orcs, orcs_site_number, name, valid_period, source_system) VALUES ('site','6648::Site::1','0193a000-0000-7000-8000-0000000000f2','6648','6648-1','Spillman again','[1990-01-01,2000-01-01)','Parks Names Register')$$, '23P01', 'a register key is one location, ever');
INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','jec278p0ov83vy9cdjh1i3vd','0193a000-0000-7000-8000-0000000000f1','1','1-1','Baby Bedwell','[2020-01-01,)');
SELECT t.ok((SELECT count(*) = 2 FROM ref.subarea WHERE '1-1' IN (orcs_area_number, orcs_feature_number)), '1-1 can be both an area number and a feature number');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, name, valid_period, source_system) VALUES ('protected_area','ab12cd34ef56gh78ij90kl12',NULL,'7','Strapi park','[2020-01-01,)','Parks Names Register')$$, '23514', 'a protected area is keyed by ORCS, not a Strapi documentId');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, name, valid_period) VALUES ('protected_area',NULL,NULL,'7','Wrong source','[2020-01-01,)')$$, '23514', 'protected areas must come from the Parks Names Register');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, park_register_pk, parent_id, orcs, name, valid_period, source_system) VALUES ('protected_area','1',NULL,'1','Strathcona again','[1800-01-01,1900-01-01)','Parks Names Register')$$, '23P01', 'an ORCS is one protected area, ever');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_area_number, name, valid_period, source_system) VALUES ('park_area','rr12cd34ef56gh78ij90kl01','0193a000-0000-7000-8000-0000000000f1','1','1-70','Park-register area','[2020-01-01,)','Parks Names Register')$$, '23514', 'park areas and features come from Strapi');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_area_number, name, valid_period) VALUES ('park_area','rr12cd34ef56gh78ij90kl02','0193a000-0000-7000-8000-0000000000f2','1','1-71','Wrong park parent','[2020-01-01,)')$$, '23503', 'a location''s parent must be in the same protected area');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','aa12cd34ef56gh78ij90kl77','0193a000-0000-7000-8000-000000000001','1','1-5','All sites','[2020-01-01,)')$$, '23514', 'an "All sites" placeholder is not synced as a park feature');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','aa12cd34ef56gh78ij90kl78','0193a000-0000-7000-8000-000000000001','1','1-66','All Sites','[2020-01-01,)')$$, '23514', 'the "All sites" check ignores case');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','Not-A-DocumentId','0193a000-0000-7000-8000-0000000000f1','1','1-63','Bad','[2020-01-01,)')$$, '23514', 'malformed documentId rejected');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','pp12cd34ef56gh78ij90kl00',NULL,'1','1-64','Orphan','[2020-01-01,)')$$, '23514', 'non-protected-area location must have a parent');
SELECT t.rejects($$INSERT INTO ref.subarea (subarea_type, document_id, parent_id, orcs, orcs_feature_number, name, valid_period) VALUES ('park_feature','pp12cd34ef56gh78ij90kl01','0193a000-0000-7000-8000-000000000002','1','1-65','Early feature','[2026-01-01,)')$$, '23503', 'a location cannot exist before its parent');
SELECT t.rejects($$UPDATE ref.subarea SET valid_period = '[2020-01-01,2026-01-01)' WHERE subarea_id = '0193a000-0000-7000-8000-000000000001'$$, '23503', 'a location used by a fee cannot end while the fee is effective');
RESET ROLE; SET ROLE test_editor; SET fee.actor = 'editor@gov.bc.ca';
RESET ROLE; SET ROLE fee_owner; SET fee.allow_retroactive = 'on';
INSERT INTO fee.activity VALUES ('backcountry_camping','Backcountry camping','Overnight camping in a park''s backcountry.',NULL,'[2020-01-01,)');
INSERT INTO fee.billing_unit VALUES ('adult_16_plus','Adult (16+)','A person aged 16 or over.',NULL,'[2020-01-01,)');
RESET fee.allow_retroactive; RESET ROLE; SET ROLE test_editor;
SELECT fee.create_fee('0193a000-0000-7000-8000-0000000000f1','backcountry_camping','adult_16_plus','night', 10, fee.today()) IS NOT NULL AS park_wide_fee;
RESET ROLE; SET ROLE test_reader;
SELECT t.ok((SELECT subarea_type = 'protected_area' AND subarea = 'Strathcona Park' FROM api.fees_as_of() WHERE activity_code = 'backcountry_camping'), 'a fee can apply at protected-area level');
RESET ROLE;

\echo '--- data dictionary  [DRS 2.1]'
SELECT t.ok(NOT EXISTS (
  SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
  WHERE n.nspname IN ('fee','ref') AND c.relkind = 'r'
    AND (obj_description(c.oid, 'pg_class') IS NULL OR col_description(c.oid, a.attnum) IS NULL)),
  'every table and column is documented');

\echo 'ALL TESTS PASSED'
