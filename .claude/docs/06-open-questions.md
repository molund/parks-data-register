# Open questions

## For the business / data custodian

1. **Scope**: are transaction fees, refund rules, third-party fees, goods
   (firewood, showers), deposits, fines and donations in the fee register?
2. **Non-resident fee unit**: per person, per permit, per stay or per night?
   (the CMS says all of these)
3. **Age bands**: are 16-year-olds adults or youths? (6-15 vs 6-16 vs 5-16)
4. **Two price sets** on one hot springs/picnic fee ($5/$3/$10 vs $10/$20):
   what separates them?
5. **Nisga'a Memorial Lava Bed interpretive programs** (third-party operator):
   if the operator is a Nisga'a organization, standard 1.6 (Indigenous data
   sovereignty) applies before holding those fees.
6. **Season dates**: fixed dates, or per park per year? Who maintains them?
7. Sign-off on the proposed code sets (doc 03), including what "annual
   vessel camping" is.
8. Data custodian, security classification, licence, retention schedule.

## For the team

9. **"Most specific fee wins"** when fees exist at several levels: confirm the rule,
   then implement in `api.fees_as_of()`.
10. Golden Ears tiers: park areas, or a grouping the subarea register needs?
11. Which model extensions from doc 04 to build first (add-ons and min/max are
    the most common).
12. Should code sets and `ref.subarea` get UUID entity/record ids for full
    4.4 conformance?
13. Who reads `/fees` at runtime? If a public site does, keep prod min ACU
    above 0 or cache (resume from pause takes seconds).
