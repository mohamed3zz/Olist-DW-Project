# Short Report — Olist SQL Server Data Warehouse (Track J)

## 1. Scope & Architecture
This project implements a SQL Server Data Warehouse (`OlistDW_Project`) for the Olist Brazilian E-Commerce dataset covering the purchase window `2017-01-01` to `2018-08-31`. The architecture uses six schemas (`src`, `stg`, `dw`, `mart`, `etl`, `sf`) to separate raw ingestion, staging, analytical modeling, reporting views, operational logging, and a normalized Snowflake comparison layer.

## 2. Modeling & SCD Implementation
- **Star Schema (`dw`)**: Built around `FactSales` (delivered order-item grain) and conformed dimensions (`DimDate`, `DimCustomer`, `DimProduct`, `DimSeller`, `DimDeliveryLocation`).
- **Snowflake Layer (`sf`)**: Normalized `sf.DimCategory` and `sf.DimProduct`, reconciled against `dw.FactSales` via `sf.vwFactSalesSnowflake` with exact category-sales agreement (`0` diff rows).
- **SCD Types 0, 1, and 2**:
  - **SCD Type 0**: Enforced on `DimSeller.OriginalSellerState`; overwrite attempts are ignored and logged in `etl.SCD0IgnoredLog`.
  - **SCD Type 1**: Applied on `DimProduct` for English category label corrections (`Traning` -> `Training`).
  - **SCD Type 2**: Applied on `DimSeller` with non-overlapping effective periods (`ValidFrom`, `ValidTo`, `IsCurrent`) and point-in-time `SellerKey` lookup on `FactSales`.
- **Test Isolation**: Synthetic `LAB` rows are flagged with `IsTestData = 1` and excluded from all business and OLAP reports (`IsTestData = 0`).

## 3. Track J Extension (Customer Reviews)
- Added `dw.FactOrderReview` at the delivered-order grain (`OrderID`), selecting one valid review (`1–5`) per order using deterministic tie-breaking (latest `review_answer_timestamp`, then `review_creation_date`, `review_id`, and `review_score`).
- Created reporting views `mart.vwReviewCoverageMonth` and `mart.vwLowRatingsByState` to answer the three business questions (coverage/score trends over time, low-rating rates by state with a minimum volume filter, and rating differences across order value bands).
- Verified the **X1** review update test (`LAB_REVIEW_NEW`, score `5`, replacing score `2` on `LAB_ORDER_02`) and confirmed idempotent replay leaves row counts and aggregates unchanged.

## 4. Validation & Key Fix
- During validation (`06_validation_and_runbook.sql`), a CTE scoping issue (`Msg 208: Invalid object name 'LatestSeller'`) was resolved in `03_etl_load_procedures.sql` by replacing the CTE with a `#LatestSeller` temp table inside `etl.usp_RunBatch`.
- **Observed `LAB` results** (`06_validation_and_runbook.sql`): `FactSales` loaded `3` rows (`600.00` total sales, `60.00` total freight; `SP = 400.00`, `RJ = 200.00`), `TotalLabPayments = 780.00` across `3` orders, and `DimSeller` maintained `2` non-overlapping versions for `LAB_SELLER_01` (`SP` -> `RJ`) with `OriginalSellerState = SP` preserved on both rows.
