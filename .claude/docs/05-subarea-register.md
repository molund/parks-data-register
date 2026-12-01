# Subarea register (locations fees apply to)

Fees can apply at four levels, least to most granular. Protected areas
(parks) and sites come from the **Parks Names Register**; park areas and park
features will come from a **separate subarea data register**, and today live
in Strapi collections:

| Level | Source | Count (2026-11-30) | Key used here | Example |
|---|---|---|---|---|
| protected_area | Parks Names Register (DynamoDB `NameRegister`, `pk` = ORCS, `sk` = `Details`) | ~1,000 | ORCS (the register's `pk`) | Strathcona Park, 1 |
| site | Parks Names Register (`pk` = `<orcs>::Site::<n>`, `sk` = `Details`; `displayId` = `<orcs>-<n>`) | 98 in Strapi | register `pk`; site number `<orcs>-<n>` | Spillman Beaches Site, 6648::Site::1 / 6648-1 |
| park_area | `park-areas` | 434 | `orcsAreaNumber` | Buttle Lake Campground, 1-1 |
| park_feature | `park-features` | 620 | `orcsFeatureNumber` | Bedwell (backcountry), 1-2 |

Every Strapi record has a `documentId` (24 lowercase letters/digits), which
is unique. Strapi's `protected-areas` and `sites` collections are **not**
used: parks and sites are linked by the Parks Names Register key instead.

Site numbers: the register builds both its site `pk` (`<orcs>::Site::<n>`) and
its `displayId` (`<orcs>-<n>`) from the same `siteNumber`
(`pdr-api/migrations/2024-02-08_addSites.js`). In Strapi, `siteNumber` equals
the part of `orcsSiteNumber` after the hyphen for all 98 sites (checked
2026-11-30). Not yet checked: that each site's number is the same in the
register and in Strapi (compare register `displayId` to Strapi
`orcsSiteNumber`).

Strapi `sites` also contains backcountry zones numbered 101+ (e.g. Berg Lake
Trail 2-101 and 2-1012..2-1018, Garibaldi 7-101..7-106, Wells Gray 24-101..24-108,
Strathcona 1-101). These are probably not named sites in the register, and
the register only loaded `established` sites. They need a home (park areas?)
before fees can attach to them.

Park features also have a `featureId` (e.g. `1_497`). It is being dropped,
so the fee register does not store or use it.

## Things to know about the source data

- **Levels do not strictly nest.** Park features always link to a protected
  area, but `site` and `parkArea` are often null (e.g. Strathcona's Bedwell
  and Baby Bedwell backcountry features have neither). So each location
  stores its *nearest* parent, which can be any higher level.
- `orcsAreaNumber` "1-1" and `orcsFeatureNumber` "1-1" are different
  locations (Buttle Lake Campground vs Baby Bedwell). Numbers are unique only
  within a level.
- Park areas and features carry `hasWinterFee`: fee data living in location
  data. Once the fee register exists this can be derived and dropped
  (standard 1.3).
- Park features carry `parkDates` (operating dates). Those belong to the
  subarea register; fee seasons stay in the fee register.
- Site-level detail (electrified, double, walk-in, RV, cabins) exists only as
  counts, not records.
- **"All sites" park features are placeholders**, not real features: they link
  a park area to its dates. When a park area has an "All sites" feature it
  has exactly that one feature. Strapi has 362 of them (2026-11-30); the first
  250 checked all had a park area with exactly one feature and none shared a
  park area (the other 112 were not checked because the API truncated).
  The fee register does not sync them (`subarea_no_all_sites_placeholder`
  rejects a park feature named "All sites", any case); anything that points
  at one (legacy fees, dates) means its park area.

## How the fee register references it (`ref.subarea`)

- `subarea_id uuid` (UUIDv7) assigned here on first sync; **fees reference
  this**, so if the subarea register later issues its own UUIDs only this
  mapping changes (fee rows are immutable).
- Source key by level: protected areas and sites use `park_register_pk` (the
  Parks Names Register `pk`: `<orcs>` or `<orcs>::Site::<n>`) with
  `source_system = 'Parks Names Register'` and no `document_id`; park areas
  and park features use `document_id` (Strapi documentId) with
  `source_system = 'Strapi (cms.bcparks.ca)'`.
- `orcs`, `orcs_site_number`, `orcs_area_number`, `orcs_feature_number`
  (each only on its own level), `parent_id`, `name`, `valid_period`, lineage.

Enforced:
- each level uses its own source and key (above)
- a register key agrees with the numbers: `<orcs>` for a protected area;
  `<orcs>::Site::<n>` for a site whose number is `<orcs>-<n>`
- a register key is one location, ever (so an ORCS is one protected area, ever)
- a documentId is one location at a time and always the same location
- a location keeps its documentId, type, ORCS and level number
- level numbers match `<orcs>-<n>` and start with the location's own ORCS;
  never reused for another location
- only protected areas have no parent; a location cannot exist outside its
  parent's dates, and its parent must be in the same protected area (same
  ORCS), via a self-referencing temporal FK on `(parent_id, orcs, PERIOD valid_period)`
- a location cannot be ended while a fee using it is effective

## Not built yet

- "Most specific fee wins": when a park-wide fee and a feature fee both
  exist, `api.fees_as_of()` returns both. Needs a walk up `parent_id`.
- Golden Ears backcountry Tier A / Tier B: check whether the tiers match park
  areas. Tier A ($17 adult): Viewpoint Beach, Hiker's Beach, Alder Flats,
  Halfmoon Beach, Panorama Ridge. Tier B ($5 per person): East Beach, Moyer
  Creek, The Narrows, Alouette River, Raven Creek, Osprey Creek South,
  Osprey Creek North.
- Sync jobs into `ref.subarea`: protected areas and sites from the Parks
  Names Register (established/historical/repealed status and `effectiveDate`
  give the dates), park areas and park features from Strapi.
