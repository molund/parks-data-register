# Subarea register (locations fees apply to)

Locations will come from a **separate subarea data register**. Today they
are spread across four Strapi collections, least to most granular:

| Level | Collection | Count (2026-11-30) | Business key | Example |
|---|---|---|---|---|
| protected_area | `protected-areas` | ~1,000 | `orcs` | Strathcona Park, 1 |
| site | `sites` | 98 | `orcsSiteNumber` | Spillman Beaches Site, 6648-1 |
| park_area | `park-areas` | 434 | `orcsAreaNumber` | Buttle Lake Campground, 1-1 |
| park_feature | `park-features` | 620 | `orcsFeatureNumber` | Bedwell (backcountry), 1-2 |

Every record also has a Strapi `documentId` (24 lowercase letters/digits),
which is unique.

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

## How the fee register references it (`ref.subarea`)

- `subarea_id uuid` (UUIDv7) assigned here on first sync; **fees reference
  this**, so if the subarea register later issues its own UUIDs only this
  mapping changes (fee rows are immutable).
- `subarea_type` (protected_area / site / park_area / park_feature) and
  `document_id` (Strapi documentId) are the source key.
- `orcs`, `orcs_site_number`, `orcs_area_number`, `orcs_feature_number`
  (each only on its own level), `parent_id`, `name`, `valid_period`, lineage.

Enforced:
- a documentId is one location at a time and always the same location
- a location keeps its documentId, type, ORCS and level number
- level numbers match `<orcs>-<n>` and start with the location's own ORCS;
  never reused for another location
- only protected areas have no parent; a location cannot exist outside its
  parent's dates (self-referencing temporal FK)
- a location cannot be ended while a fee using it is effective

## Not built yet

- "Most specific fee wins": when a park-wide fee and a feature fee both
  exist, `api.fees_as_of()` returns both. Needs a walk up `parent_id`.
- Golden Ears backcountry Tier A / Tier B: check whether the tiers match park
  areas. Tier A ($17 adult): Viewpoint Beach, Hiker's Beach, Alder Flats,
  Halfmoon Beach, Panorama Ridge. Tier B ($5 per person): East Beach, Moyer
  Creek, The Narrows, Alouette River, Raven Creek, Osprey Creek South,
  Osprey Creek North.
- A sync job from Strapi into `ref.subarea`.
