```markdown
# Data Dictionary — OlistDW_Project

## Schemas

- `src`: Raw Olist source tables.
- `stg`: Batch staging tables (`BatchManifest`, `OrdersBatch`, `OrderItemsBatch`, `CustomersBatch`, `ProductsBatch`, `SellersBatch`, `PaymentsBatch`, `ReviewsBatch`).
- `dw`: Star Schema tables and Track J fact table.
- `sf`: Normalized Snowflake alternative (`DimCategory`, `DimProduct`, `vwFactSalesSnowflake`).
- `mart`: Reporting views (`vwReviewCoverageMonth`, `vwLowRatingsByState`).
- `etl`: Batch state, load logs, reject logs, and SCD Type 0 audit log.

## Core Tables & Grains

| Object | Grain | Key Columns | Notes |
| :--- | :--- | :--- | :--- |
| `dw.DimDate` | One row per calendar date | `DateKey` (PK) | Includes `0` unknown/missing sentinel key |
| `dw.DimCustomer` | One row per unique customer | `CustomerKey` (PK), `CustomerUniqueID` | Keyed by `customer_unique_id` |
| `dw.DimProduct` | One row per product | `ProductKey` (PK), `ProductID` | SCD Type 1 updates on category/dimensions |
| `dw.DimDeliveryLocation` | One row per normalized city/state | `DeliveryLocationKey` (PK), `City`, `State` | Lowercased city, uppercased state |
| `dw.DimSeller` | One row per seller version period | `SellerKey` (PK), `SellerID`, `ValidFrom`, `ValidTo` | SCD Type 2 + SCD Type 0 (`OriginalSellerState`) |
| `dw.FactSales` | One row per delivered order item | `FactSalesKey` (PK), `(OrderID, OrderItemID)` | `Quantity = 1`, `IsTestData` flags `LAB` rows |
| `dw.FactOrderReview` | One row per delivered order | `OrderID` (PK), `ReviewID` | `ReviewScore` `1..5` or `NULL`; `IsLowRating` (`1,2` -> `1`) |
| `sf.DimCategory` | One row per category code | `CategoryKey` (PK), `CategoryCode` | Snowflake normalization layer |
| `sf.DimProduct` | One row per product | `ProductKey` (PK), `CategoryKey` (FK) | Reconciles with `dw.FactSales` via `sf.vwFactSalesSnowflake` |

## Mart Views

- `mart.vwReviewCoverageMonth`: Monthly delivered orders, review coverage %, average score, and low-rating rate by `IsTestData`.
- `mart.vwLowRatingsByState`: Delivery state breakdown of coverage %, average score, and low-rating rate by `IsTestData`.
