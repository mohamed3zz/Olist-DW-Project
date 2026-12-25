-- 1. ROLLUP: Sales by Year, Quarter, and Month with subtotals
SELECT
    GROUPING_ID(dd.[Year], dd.[Quarter], dd.[Month]) AS GroupingLevel,
    CASE
        WHEN GROUPING(dd.[Year])    = 1 THEN 'GRAND TOTAL'
        ELSE CAST(dd.[Year] AS VARCHAR(10))
    END AS [Year],
    CASE
        WHEN GROUPING(dd.[Year])    = 1 THEN '-'
        WHEN GROUPING(dd.[Quarter]) = 1 THEN 'Year Subtotal'
        ELSE CONCAT('Q', dd.[Quarter])
    END AS [Quarter],
    CASE
        WHEN GROUPING(dd.[Quarter]) = 1 THEN '-'
        WHEN GROUPING(dd.[Month])   = 1 THEN 'Quarter Subtotal'
        ELSE RIGHT(CONCAT('0', dd.[Month]), 2)
    END AS [Month],
    SUM(fs.ItemSalesAmount)         AS MerchandiseSales,
    SUM(fs.FreightAmount)           AS FreightAmount,
    SUM(fs.Quantity)                AS ItemCount,
    COUNT(DISTINCT fs.OrderID)      AS DistinctOrders
FROM dw.FactSales fs
JOIN dw.DimDate dd ON fs.PurchaseDateKey = dd.DateKey
WHERE fs.IsTestData = 0
GROUP BY ROLLUP (dd.[Year], dd.[Quarter], dd.[Month])
ORDER BY
    GROUPING(dd.[Year]), dd.[Year],
    GROUPING(dd.[Quarter]), dd.[Quarter],
    GROUPING(dd.[Month]), dd.[Month];
GO

-- 2. DRILL-DOWN: Starting summary (Year 2017) -> Quarters -> Months
-- 2a. Starting Summary (2017 Total)
SELECT
    dd.[Year],
    SUM(fs.ItemSalesAmount)    AS Sales2017,
    COUNT(DISTINCT fs.OrderID) AS Orders2017
FROM dw.FactSales fs
JOIN dw.DimDate dd ON fs.PurchaseDateKey = dd.DateKey
WHERE fs.IsTestData = 0 AND dd.[Year] = 2017
GROUP BY dd.[Year];

-- 2b. Drill-down to Quarters & Months (reconciles to 2017 total)
SELECT
    dd.[Year],
    dd.[Quarter],
    dd.[Month],
    dd.MonthName,
    SUM(fs.ItemSalesAmount)    AS MerchandiseSales,
    COUNT(DISTINCT fs.OrderID) AS DistinctOrders
FROM dw.FactSales fs
JOIN dw.DimDate dd ON fs.PurchaseDateKey = dd.DateKey
WHERE fs.IsTestData = 0 AND dd.[Year] = 2017
GROUP BY dd.[Year], dd.[Quarter], dd.[Month], dd.MonthName
ORDER BY dd.[Quarter], dd.[Month];
GO

-- 3. SLICE: Sales for one selected year (2018) by category
SELECT
    COALESCE(dp.CategoryEnglish, N'Unknown') AS CategoryEnglish,
    SUM(fs.ItemSalesAmount)                  AS MerchandiseSales,
    COUNT(DISTINCT fs.OrderID)               AS DistinctOrders
FROM dw.FactSales fs
JOIN dw.DimDate dd    ON fs.PurchaseDateKey = dd.DateKey
JOIN dw.DimProduct dp ON fs.ProductKey = dp.ProductKey
WHERE fs.IsTestData = 0
  AND dd.[Year] = 2018
GROUP BY COALESCE(dp.CategoryEnglish, N'Unknown')
ORDER BY MerchandiseSales DESC;
GO

-- 4. DICE: Selected years/months, categories, and delivery states
SELECT
    dd.[Year],
    dd.[Month],
    dl.[State] AS DeliveryState,
    COALESCE(dp.CategoryEnglish, N'Unknown') AS CategoryEnglish,
    SUM(fs.ItemSalesAmount)                  AS MerchandiseSales,
    COUNT(DISTINCT fs.OrderID)               AS DistinctOrders
FROM dw.FactSales fs
JOIN dw.DimDate dd            ON fs.PurchaseDateKey = dd.DateKey
JOIN dw.DimProduct dp          ON fs.ProductKey = dp.ProductKey
JOIN dw.DimDeliveryLocation dl ON fs.DeliveryLocationKey = dl.DeliveryLocationKey
WHERE fs.IsTestData = 0
  AND dd.[Year] = 2018
  AND dd.[Month] IN (1, 2, 3, 4, 5, 6)
  AND dl.[State] IN ('SP', 'RJ', 'MG')
  AND COALESCE(dp.CategoryEnglish, N'Unknown') IN ('health_beauty', 'bed_bath_table', 'computers_accessories')
GROUP BY dd.[Year], dd.[Month], dl.[State], COALESCE(dp.CategoryEnglish, N'Unknown')
ORDER BY dd.[Month], dl.[State], MerchandiseSales DESC;
GO

-- 5. PIVOT: Categories as rows and months (01..12) as columns for 2017
;WITH SalesByCatMonth AS (
    SELECT
        COALESCE(dp.CategoryEnglish, N'Unknown') AS CategoryEnglish,
        dd.[Month],
        fs.ItemSalesAmount
    FROM dw.FactSales fs
    JOIN dw.DimDate dd    ON fs.PurchaseDateKey = dd.DateKey
    JOIN dw.DimProduct dp ON fs.ProductKey = dp.ProductKey
    WHERE fs.IsTestData = 0 AND dd.[Year] = 2017
)
SELECT
    CategoryEnglish,
    ISNULL([1],  0) AS M01_Jan,
    ISNULL([2],  0) AS M02_Feb,
    ISNULL([3],  0) AS M03_Mar,
    ISNULL([4],  0) AS M04_Apr,
    ISNULL([5],  0) AS M05_May,
    ISNULL([6],  0) AS M06_Jun,
    ISNULL([7],  0) AS M07_Jul,
    ISNULL([8],  0) AS M08_Aug,
    ISNULL([9],  0) AS M09_Sep,
    ISNULL([10], 0) AS M10_Oct,
    ISNULL([11], 0) AS M11_Nov,
    ISNULL([12], 0) AS M12_Dec
FROM SalesByCatMonth
PIVOT (
    SUM(ItemSalesAmount)
    FOR [Month] IN ([1],[2],[3],[4],[5],[6],[7],[8],[9],[10],[11],[12])
) AS p
ORDER BY CategoryEnglish;
GO

-- 6. STAR vs. SNOWFLAKE Reconciliation Query (Category Sales)
-- 6a. Star Schema (dw)
SELECT
    COALESCE(dp.CategoryEnglish, N'Unknown') AS CategoryEnglish,
    SUM(fs.ItemSalesAmount)                  AS StarSales,
    COUNT(*)                                 AS StarItems
FROM dw.FactSales fs
JOIN dw.DimProduct dp ON fs.ProductKey = dp.ProductKey
WHERE fs.IsTestData = 0
GROUP BY COALESCE(dp.CategoryEnglish, N'Unknown')

EXCEPT

-- 6b. Snowflake Alternative (sf)
SELECT
    sc.CategoryEnglish,
    SUM(vfs.ItemSalesAmount) AS SnowflakeSales,
    COUNT(*)                 AS SnowflakeItems
FROM sf.vwFactSalesSnowflake vfs
JOIN sf.DimCategory sc ON vfs.CategoryKey = sc.CategoryKey
WHERE vfs.IsTestData = 0
GROUP BY sc.CategoryEnglish;
-- Expected: 0 rows returned (exact agreement between Star and Snowflake)
GO