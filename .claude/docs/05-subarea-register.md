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

### Which sites are in the register (dev, established names, 2026-11-30)

67 sites in 11 water-based parks: 273 Green Lake Park (10), 300 Shuswap Lake
Marine Park (23), 303 Sechelt Inlets Marine Park (6), 308 Arrow Lakes Park
(4), 357 Kootenay Lake Park (5), 400 Babine Lake Marine Park (6), 406 Takla
Lake Marine Park (3), 486 Lower Skeena River Park (2), 6648 Adams Lake Marine
Park (3), 9601 Sue Channel Park (2), 9658 Stuart Lake Marine Park (3). A
register "site" is a separately named piece of such a park (a bay, point,
beach or island), not an operating area.

Strapi-only sites (not in the register's established names):
- all 24 sites numbered 101+ (operating zones: Berg Lake Trail 2-101 and its
  campgrounds 2-1012..2-1018, Garibaldi 7-101..7-106, Wells Gray
  24-101..24-108, Strathcona 1-101)
- 300-5, 300-16, 300-17, 300-19, 300-20, 300-25, 303-3, 303-7 (may be
  historical/repealed in the register, or never loaded)
- name difference: 357-5 is "Davis Creek and Lost Ledge sites" in the
  register, "Lost Ledge Site" in Strapi

Checked against the dev deployment's public CSV (`/parks/names/csv`,
established only); production does not serve that route yet.

### Rule: register site first, Strapi park area as fallback

- A **site** in the fee register is always a Parks Names Register site. A site
  never becomes a park area.
- A **Strapi-only site is not synced**. Fees for it attach to the Strapi
  **park areas** inside it, whose parent is the protected area until the
  register has the site. When the site is added to the register (the hope is
  that the data gets fixed), a new version of each park area row takes the
  site as its parent from that date; the park area's `subarea_id` and its fees
  are unchanged.
- No schema change was needed: park areas may already have the protected
  area as their parent.

Every Strapi-only zone that has fees has park areas to carry them:

| Strapi-only site | Park areas |
|---|---|
| 2-101 Berg Lake Trail | 2-1 Berg Lake Trail |
| 7-101 Diamond Head area | 7-2 Elfin Lakes Campground, 7-6 Rampart Ponds Campground, 7-12 Elfin Lakes Shelter |
| 7-102 Black Tusk/Garibaldi Lake area | 7-3 Garibaldi Lake, 7-7 Red Heather, 7-10 Taylor Meadows campgrounds |
| 7-103 Cheakamus Lake area | 7-1 Cheakamus Lake, 7-5 Helm Creek, 7-9 Singing Creek campgrounds |
| 7-104 Singing Pass area | 7-8 Russet Lake Campground |
| 7-105 Wedgemount Lake | 7-11 Wedgemount Lake Campground |
| 7-106 Wilderness camping zone | 7-4 Wilderness Camping Area |
| 24-101 Corridor area | 24-10 Pyramid Campground |
| 24-103 Mahood Lake | 24-3 Mahood Lake Campground, 24-4 Mahood Lake groupsites, 24-8 Mahood Lake backcountry |
| 24-104 Clearwater/Azure Marine | 24-1 Clearwater Lake Campground, 24-6 Azure Lake backcountry, 24-7 Clearwater Lake backcountry |
| 24-105 Trophy Mountain | 24-5 Trophy Mountain backcountry |
| 24-106 Murtle Lake | 24-9 Murtle Lake backcountry |
| 24-108 Clearwater River | 24-2 Falls Creek Campground |

Strapi-only sites with no park area: 1-101 Megin-Talbot, 24-102 Backcountry
areas, 24-107 Spahats Creek (no fees found for any of them), and 2-1012..2-1018
(individual Berg Lake campgrounds; their fees are on park area 2-1). Not yet
checked: whether the eight Strapi-only marine sites (300-x, 303-x) have park
areas.

### Fees found on the Strapi-only zones (2026-11-30)

| Zone | Fees |
|---|---|
| Berg Lake Trail | $10 adult (16+), $5 youth (6-15), free under 6, per night; non-resident $20 per adult per stay; no off-season camping fee; no picnic or day-hiking fee |
| Diamond Head (Elfin Lakes) | shelter $15 adult, $10 child (6-15), free under 6, per night (entered twice: camping type and facility); backcountry camping amount not stated, credit card only, reservations year-round |
| Garibaldi Wilderness Camping Area | $25 adult, $5 child (6-15), free under 6, per night (from the wilderness page) |
| Wells Gray Corridor, Clearwater River, Clearwater/Azure, Murtle Lake | $5 per person per night (6+), plus $20 non-resident; Corridor sani station $5 per discharge |
| Wells Gray Mahood Lake | frontcountry $23 per party/night, senior $11.50 (day after Labour Day to June 14); marine sites free |
| Wells Gray Trophy Mountain | free |
| Strathcona Megin-Talbot | no winter camping fee; nothing else |

Fees differ by zone within Wells Gray, so they must attach below the park.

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
