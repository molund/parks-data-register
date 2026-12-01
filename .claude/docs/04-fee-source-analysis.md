# Fee source analysis (bcparks.ca Strapi CMS)

Reviewed 2026-11-30. Strapi 5 API at `https://cms.bcparks.ca/api/`.
Useful query shape (keeps responses small):
`<collection>?fields[0]=name&fields[1]=description&filters[description][$contains]=$&pagination[pageSize]=250&pagination[page]=N`

| Source | Fee-bearing entries |
|---|---|
| `pages` (95 pages; ~14 about fees: camping fees, senior discount, social services exemption, group camping, picnic shelters, cancellations, backcountry reservations/shelters/wilderness/canoe circuits, frontcountry, permit registration) | text |
| `park-camping-types` | 302 entries with a `$` |
| `park-activities` | 5 |
| `park-facilities` | 98 |

Also referenced: the 2026 recreation user fee schedule PDF and the 2026
camping fees information sheet (objectstore.gov.bc.ca).

Roughly 500 fee mentions in total, all as free text in CMS pages.

## What fits the model already

Fixed amount per location × activity × billing unit × charge unit × season
over dated versions: frontcountry base fees (peak/shoulder/senior/winter as
separate rows), backcountry per person per night by age band, group site
base fees, Bowron circuits ($60 full / $30 West Side per person, charge unit
`trip`), shelters, sani stations ($5 per discharge, 50 entries), picnic
shelters ($35/$50 per group, $200/day hall), boat launch ($10/day, $50/year),
docks ($2 per metre per night), moorage ($12-$14 per night, $600 per vessel
per year), long-stay weekly rates, hot springs day use ($3 per person per day),
winching ($50 per vessel each way), free under-6 rates ($0 rows).

The 2026 schedule itself shows why versions are needed, e.g. Mount Assiniboine
backcountry $10 adult/night Jan 30 to May 14 2026, then $25 from May 15.

## Gaps: what the model does not fit yet

| # | Gap | Examples |
|---|---|---|
| G1 | **Add-ons on top of a base fee** | $20 non-resident fee (from May 15 2026; 2027 for groupsites, picnic shelters, Berg Lake, Bowron; children/youth exempt); electrical hook-up $5-$10/night, mandatory on electrical sites; $20 lunch on interpretive programs |
| G2 | **Price below the location level (site type)** | bush vs beach (Kilby), 30 vs 50 amp, double sites, cabin vs campsite. The subarea data only has counts (`electrifiedSites`, `doubleSites`), so site type should be a fee code, not a location |
| G3 | **Minimum/maximum charge, minimum headcount** | group camping charged for at least 15 adults; youth groups $50 min / $150 max; Bowron groups of 7-14 pay for 7; interpretive programs four-person minimum |
| G4 | **Fee derived from another fee** | second vehicle 50% of base capped at $12/night; "extra half camping fee" / "extra full fee for second RV" |
| G5 | **Season dates per location and year** | peak = June 15 to Labour Day (moves yearly); winter dates vary by park; Kilby has five bands; some sites collect only June 1-Sept 15 |
| G6 | **Amount kind and tax** | Manning Skyview utilities deposits $100/$200 (refundable); camping fees include tax, transaction fees add it |
| G7 | **Bundled prices** | Tribune Bay cabin $158 = $51 camping + $99 cabin surcharge + $8 electrical |
| G8 | **Eligibility rules** | senior rate (B.C. resident 65+, every adult a senior or spouse, off-season, frontcountry only); social services exemption (14 nights/year, one site) |

Proposed extensions: add-on fee type + an applicability table
`(fee_id, subarea_id, valid_period WITHOUT OVERLAPS)`; site-type code;
min/max/min-headcount columns on versions; season-dates table per location
and year; amount kind + tax-included flag; fee components; eligibility as
documented data checked by the booking system.

## Probably out of scope (custodian to confirm)

- Reservation-service **transaction fees** ($6/night capped at $18, $6
  change/cancel, $5 call centre, $18 per canoe at Bowron) and refund rules
- **Third-party** fees (Alpine Club of Canada huts, a community park board,
  Manning Park Resort, Assiniboine Lodge, City of Chilliwack sani station)
- **Goods** (firewood $8/bundle or $20/wheelbarrow, coin showers $1 per ~4 min)
- **Fines** ($575) and **donations** ($2 encouraged)
- **Payment method** notes (cash only, coins, tokens, where to pay)

## Data quality problems in the CMS (argument for the register)

- Non-resident fee unit written six ways: per stay, per night, per adult per
  stay, per adult per trip, per group per stay, per party
- Youth age band: 6-15 almost everywhere, 6-16 on group camping, 5-16 on one site
- Typos in prices typed as prose ("yourth", "childeren")
- Expired dates still published (a 2023 season)
- Two unexplained price sets for one hot springs/picnic fee

## Earlier SKU concept (dropped)

A backcountry registration SKU list (`BCP-BC-<park>-<ADT|YTH|CHD>`, plus
`BCP-BC-NRS-ADD`) was reviewed. Backcountry is the location (feature); age
bands map to billing units. The SKU column was added and then removed
(decision D8).
