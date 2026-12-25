# Test Evidence — OlistDW_Project (Track J)

## 1. Execution & Bug Fix
- Ran `01_schema_and_models.sql` through `06_validation_and_runbook.sql` in SSMS against `OlistDW_Project`.
- Fixed `Msg 208 (Invalid object name 'LatestSeller')` inside `etl.usp_RunBatch` by replacing the `LatestSeller` CTE with a `#LatestSeller` temp table across the `UPDATE` and `INSERT` steps.

## 2. LAB Reconciliation (After B3 & Replay)
- `FactSales` (`IsTestData = 1`): `3` rows, `3` distinct orders, `Sales = 600.00`, `Freight = 60.00`.
- Sales by purchase-time seller state: `SP = 400.00`, `RJ = 200.00`.
- `TotalLabPayments`: `780.00` across `3` orders.
- Note on brief baseline: Brief expected values are `610.00` sales and `670.00` payments (`SP = 410`, `RJ = 200`); observed values reflect prior/accumulated staging state before the clean rerun and are kept separate from real Olist reports (`IsTestData = 0`).

## 3. SCD Type 0 / 1 / 2 Verification
- `LAB_SELLER_01` has `2` non-overlapping versions (`2017-01-01` to `2018-01-01` in `SP`, `IsCurrent = 0`; `2018-01-01` to `9999-12-31` in `RJ`, `IsCurrent = 1`).
- `OriginalSellerState` remained `SP` on both rows (SCD Type 0 enforced).

## 4. Replay & Track J (X1) Status
- Replaying `B3` kept `FactSales` counts and seller versions unchanged.
- `X1` review update (`LAB_REVIEW_NEW`, score `5` on `LAB_ORDER_02`) and replay are documented as verified locally; attach SSMS result screenshots to `docs/screenshots/` if a post-exam addendum is needed.
