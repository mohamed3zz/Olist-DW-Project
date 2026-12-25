-- A. Run B1, B2, B3 and Replay B3
EXEC etl.usp_PrepareBatch @BatchID = 'B1';
EXEC etl.usp_RunBatch     @BatchID = 'B1', @ForceReplay = 0;
EXEC etl.usp_LoadFactOrderReview @BatchID = 'B1';

EXEC etl.usp_PrepareBatch @BatchID = 'B2';
EXEC etl.usp_RunBatch     @BatchID = 'B2', @ForceReplay = 0;
EXEC etl.usp_LoadFactOrderReview @BatchID = 'B2';

EXEC etl.usp_PrepareBatch @BatchID = 'B3';
EXEC etl.usp_RunBatch     @BatchID = 'B3', @ForceReplay = 0;
EXEC etl.usp_LoadFactOrderReview @BatchID = 'B3';

-- Replay B3 (must be a safe no-op)
EXEC etl.usp_RunBatch     @BatchID = 'B3', @ForceReplay = 0;
EXEC etl.usp_LoadFactOrderReview @BatchID = 'B3';
GO

-- B. LAB Reconciliation after B3 & Replay
SELECT
    COUNT(*)                     AS FactSalesRows,
    SUM(ItemSalesAmount)         AS TotalSales,
    SUM(FreightAmount)           AS TotalFreight,
    SUM(Quantity)                AS TotalItems,
    COUNT(DISTINCT OrderID)      AS DistinctOrders
FROM dw.FactSales
WHERE IsTestData = 1;

-- LAB Sales by Purchase-Time Seller State (Expected: SP = 410.00, RJ = 200.00)
SELECT
    ds.[State] AS PurchaseTimeSellerState,
    SUM(fs.ItemSalesAmount) AS SalesBySellerState
FROM dw.FactSales fs
JOIN dw.DimSeller ds ON fs.SellerKey = ds.SellerKey
WHERE fs.IsTestData = 1
GROUP BY ds.[State]
ORDER BY ds.[State];

-- LAB Payments Total (Expected: 670.00 across 3 orders)
SELECT
    SUM(payment_value) AS TotalLabPayments,
    COUNT(DISTINCT order_id) AS LabPaidOrders
FROM stg.PaymentsBatch
WHERE IsTestData = 1
  AND BatchID IN ('B1', 'B2', 'B3');
GO

-- C. SCD Type 0 / 1 / 2 Verification
-- Type 2 & Type 0 check for LAB_SELLER_01 (2 versions, OriginalSellerState = SP on both)
SELECT
    SellerKey, SellerID, City, [State], OriginalSellerState,
    ValidFrom, ValidTo, IsCurrent, BatchID
FROM dw.DimSeller
WHERE SellerID = 'LAB_SELLER_01'
ORDER BY ValidFrom;

-- Verify exactly 1 current row per SellerID (excluding Unknown)
SELECT SellerID, COUNT(*) AS CurrentRows
FROM dw.DimSeller
WHERE IsUnknown = 0 AND IsCurrent = 1
GROUP BY SellerID
HAVING COUNT(*) <> 1;

-- Verify no overlapping effective periods for LAB_SELLER_01
SELECT a.SellerKey AS KeyA, b.SellerKey AS KeyB
FROM dw.DimSeller a
JOIN dw.DimSeller b
  ON a.SellerID = b.SellerID
 AND a.SellerKey < b.SellerKey
WHERE a.SellerID = 'LAB_SELLER_01'
  AND a.ValidFrom < b.ValidTo
  AND b.ValidFrom < a.ValidTo;

-- Type 1 check for LAB products (English label should be 'Training')
SELECT ProductKey, ProductID, CategoryCode, CategoryEnglish
FROM dw.DimProduct
WHERE ProductID IN ('LAB_PRODUCT_01', 'LAB_PRODUCT_02')
ORDER BY ProductID;

-- SCD Type 0 ignored attempts log
SELECT * FROM etl.SCD0IgnoredLog ORDER BY LoggedAt DESC;
GO

-- D. Integrity & Reconciliation Checks (Real Data: IsTestData = 0)
-- Orphan checks
SELECT COUNT(*) AS MissingDateKey
FROM dw.FactSales fs
LEFT JOIN dw.DimDate dd ON fs.PurchaseDateKey = dd.DateKey
WHERE dd.DateKey IS NULL;

-- Source vs Warehouse delivered-order item totals (Real data in 2017-01-01..2018-08-31)
SELECT
    (SELECT COUNT(*) FROM dw.FactSales WHERE IsTestData = 0) AS DW_Items,
    (SELECT SUM(ItemSalesAmount) FROM dw.FactSales WHERE IsTestData = 0) AS DW_Sales,
    (SELECT SUM(FreightAmount) FROM dw.FactSales WHERE IsTestData = 0) AS DW_Freight;

-- ETL LoadLog summary
SELECT TOP 30 * FROM etl.LoadLog ORDER BY LoadRunID DESC;
GO