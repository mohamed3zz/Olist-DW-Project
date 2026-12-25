-- 1. Track J Fact Table: one selected valid review per delivered OrderID
IF OBJECT_ID('dw.FactOrderReview', 'U') IS NULL
CREATE TABLE dw.FactOrderReview (
    OrderID                 VARCHAR(64)  NOT NULL PRIMARY KEY, 
    ReviewID                VARCHAR(64)  NULL,                 
    PurchaseDateKey         INT          NOT NULL REFERENCES dw.DimDate(DateKey),
    ReviewAnswerDateKey     INT          NOT NULL REFERENCES dw.DimDate(DateKey), 
    CustomerKey             INT          NOT NULL REFERENCES dw.DimCustomer(CustomerKey),
    DeliveryLocationKey     INT          NOT NULL REFERENCES dw.DimDeliveryLocation(DeliveryLocationKey),
    ReviewScore             INT          NULL,                 
    HasValidReview          BIT          NOT NULL DEFAULT 0,
    IsLowRating             BIT          NULL,                
    ReviewAnswerTimestamp   DATETIME2(3) NULL,
    IsTestData              BIT          NOT NULL DEFAULT 0,
    BatchID                 VARCHAR(32)  NOT NULL,
    LoadedAt                DATETIME2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
    UpdatedAt               DATETIME2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_FactOrderReview_Score CHECK (ReviewScore IS NULL OR ReviewScore BETWEEN 1 AND 5)
);
GO

-- 2. Stored Procedure: Load/Refresh dw.FactOrderReview from stg.ReviewsBatch + FactSales
CREATE OR ALTER PROCEDURE etl.usp_LoadFactOrderReview
    @BatchID VARCHAR(32)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRAN;

        -- Ensure DimDate covers any review_answer_timestamp in this batch
        DECLARE @MinDt DATE, @MaxDt DATE;
        SELECT
            @MinDt = MIN(CAST(review_answer_timestamp AS DATE)),
            @MaxDt = MAX(CAST(review_answer_timestamp AS DATE))
        FROM stg.ReviewsBatch
        WHERE BatchID = @BatchID AND review_answer_timestamp IS NOT NULL;

        IF @MinDt IS NOT NULL AND @MaxDt IS NOT NULL
            EXEC etl.usp_PopulateDimDate @StartDate = @MinDt, @EndDate = @MaxDt;

        -- 2a. Order-level anchor from delivered orders in dw.FactSales
        ;WITH DeliveredOrders AS (
            SELECT
                OrderID,
                MIN(PurchaseDateKey)     AS PurchaseDateKey,
                MIN(CustomerKey)         AS CustomerKey,
                MIN(DeliveryLocationKey) AS DeliveryLocationKey,
                MAX(CAST(IsTestData AS INT)) AS IsTestDataInt
            FROM dw.FactSales
            GROUP BY OrderID
        ),
        -- 2b. All valid source reviews across loaded batches (deterministic tie-break)
        ValidReviews AS (
            SELECT
                r.order_id,
                r.review_id,
                r.review_score,
                r.review_creation_date,
                r.review_answer_timestamp,
                ROW_NUMBER() OVER (
                    PARTITION BY r.order_id
                    ORDER BY
                        CASE WHEN r.review_answer_timestamp IS NULL THEN 0 ELSE 1 END DESC,
                        r.review_answer_timestamp DESC,
                        CASE WHEN r.review_creation_date IS NULL THEN 0 ELSE 1 END DESC,
                        r.review_creation_date DESC,
                        r.review_id DESC,
                        r.review_score DESC
                ) AS rn
            FROM stg.ReviewsBatch r
            WHERE r.review_score BETWEEN 1 AND 5
        ),
        FinalSource AS (
            SELECT
                d.OrderID,
                vr.review_id AS ReviewID,
                d.PurchaseDateKey,
                CASE
                    WHEN vr.review_answer_timestamp IS NOT NULL
                        THEN CONVERT(INT, FORMAT(vr.review_answer_timestamp, 'yyyyMMdd'))
                    ELSE 0
                END AS ReviewAnswerDateKey,
                d.CustomerKey,
                d.DeliveryLocationKey,
                vr.review_score AS ReviewScore,
                CASE WHEN vr.review_id IS NOT NULL THEN 1 ELSE 0 END AS HasValidReview,
                CASE
                    WHEN vr.review_score IN (1, 2) THEN 1
                    WHEN vr.review_score BETWEEN 3 AND 5 THEN 0
                    ELSE NULL
                END AS IsLowRating,
                vr.review_answer_timestamp AS ReviewAnswerTimestamp,
                CAST(d.IsTestDataInt AS BIT) AS IsTestData
            FROM DeliveredOrders d
            LEFT JOIN ValidReviews vr
              ON vr.order_id = d.OrderID AND vr.rn = 1
        )
        MERGE dw.FactOrderReview AS tgt
        USING FinalSource AS src_r
        ON tgt.OrderID = src_r.OrderID
        WHEN MATCHED AND (
            ISNULL(tgt.ReviewID, '')                 <> ISNULL(src_r.ReviewID, '') OR
            ISNULL(tgt.ReviewScore, -1)              <> ISNULL(src_r.ReviewScore, -1) OR
            tgt.ReviewAnswerDateKey                  <> src_r.ReviewAnswerDateKey OR
            ISNULL(tgt.ReviewAnswerTimestamp, '1900-01-01') <> ISNULL(src_r.ReviewAnswerTimestamp, '1900-01-01')
        ) THEN
            UPDATE SET
                tgt.ReviewID              = src_r.ReviewID,
                tgt.ReviewAnswerDateKey   = src_r.ReviewAnswerDateKey,
                tgt.ReviewScore           = src_r.ReviewScore,
                tgt.HasValidReview        = src_r.HasValidReview,
                tgt.IsLowRating           = src_r.IsLowRating,
                tgt.ReviewAnswerTimestamp = src_r.ReviewAnswerTimestamp,
                tgt.BatchID               = @BatchID,
                tgt.UpdatedAt             = SYSUTCDATETIME()
        WHEN NOT MATCHED THEN
            INSERT (
                OrderID, ReviewID, PurchaseDateKey, ReviewAnswerDateKey, CustomerKey,
                DeliveryLocationKey, ReviewScore, HasValidReview, IsLowRating,
                ReviewAnswerTimestamp, IsTestData, BatchID
            )
            VALUES (
                src_r.OrderID, src_r.ReviewID, src_r.PurchaseDateKey, src_r.ReviewAnswerDateKey,
                src_r.CustomerKey, src_r.DeliveryLocationKey, src_r.ReviewScore, src_r.HasValidReview,
                src_r.IsLowRating, src_r.ReviewAnswerTimestamp, src_r.IsTestData, @BatchID
            );

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        THROW;
    END CATCH;
END;
GO

-- 3. Reporting Views (mart)
CREATE OR ALTER VIEW mart.vwReviewCoverageMonth AS
SELECT
    dd.[Year],
    dd.[Month],
    dd.MonthStartDate,
    r.IsTestData,
    COUNT(*)                                                AS DeliveredOrders,
    SUM(CAST(r.HasValidReview AS INT))                      AS ValidReviewedOrders,
    SUM(CASE WHEN r.HasValidReview = 0 THEN 1 ELSE 0 END)   AS MissingReviewOrders,
    CAST(100.0 * SUM(CAST(r.HasValidReview AS INT)) / NULLIF(COUNT(*), 0) AS DECIMAL(5,2)) AS ReviewCoveragePct,
    CAST(AVG(CAST(r.ReviewScore AS DECIMAL(10,4))) AS DECIMAL(5,2)) AS AvgReviewScore,
    SUM(CASE WHEN r.IsLowRating = 1 THEN 1 ELSE 0 END)      AS LowRatingOrders,
    CAST(100.0 * SUM(CASE WHEN r.IsLowRating = 1 THEN 1 ELSE 0 END)
         / NULLIF(SUM(CAST(r.HasValidReview AS INT)), 0) AS DECIMAL(5,2)) AS LowRatingRatePct
FROM dw.FactOrderReview r
JOIN dw.DimDate dd ON r.PurchaseDateKey = dd.DateKey
GROUP BY dd.[Year], dd.[Month], dd.MonthStartDate, r.IsTestData;
GO

CREATE OR ALTER VIEW mart.vwLowRatingsByState AS
SELECT
    dl.[State] AS DeliveryState,
    r.IsTestData,
    COUNT(*)                                              AS DeliveredOrders,
    SUM(CAST(r.HasValidReview AS INT))                    AS ValidReviewedOrders,
    SUM(CASE WHEN r.IsLowRating = 1 THEN 1 ELSE 0 END)    AS LowRatingOrders,
    CAST(100.0 * SUM(CAST(r.HasValidReview AS INT)) / NULLIF(COUNT(*), 0) AS DECIMAL(5,2)) AS ReviewCoveragePct,
    CAST(100.0 * SUM(CASE WHEN r.IsLowRating = 1 THEN 1 ELSE 0 END)
         / NULLIF(SUM(CAST(r.HasValidReview AS INT)), 0) AS DECIMAL(5,2)) AS LowRatingRatePct,
    CAST(AVG(CAST(r.ReviewScore AS DECIMAL(10,4))) AS DECIMAL(5,2)) AS AvgReviewScore
FROM dw.FactOrderReview r
JOIN dw.DimDeliveryLocation dl ON r.DeliveryLocationKey = dl.DeliveryLocationKey
GROUP BY dl.[State], r.IsTestData;
GO

-- 4. Three Track J Business Queries (real Olist data only: IsTestData = 0)

-- Q1: How do review coverage and average score change over time?
SELECT
    [Year], [Month], DeliveredOrders, ValidReviewedOrders,
    ReviewCoveragePct, AvgReviewScore, LowRatingRatePct
FROM mart.vwReviewCoverageMonth
WHERE IsTestData = 0
ORDER BY [Year], [Month];
GO

-- Q2: Which states have higher low-rating rates with enough reviewed orders (>= 30)?
SELECT
    DeliveryState, DeliveredOrders, ValidReviewedOrders,
    LowRatingOrders, ReviewCoveragePct, LowRatingRatePct, AvgReviewScore
FROM mart.vwLowRatingsByState
WHERE IsTestData = 0
  AND ValidReviewedOrders >= 30
ORDER BY LowRatingRatePct DESC, ValidReviewedOrders DESC;
GO

-- Q3: How do ratings differ by merchandise order value?
-- (Aggregate FactSales to 1 row per OrderID BEFORE joining FactOrderReview)
;WITH OrderValues AS (
    SELECT
        OrderID,
        SUM(ItemSalesAmount) AS OrderMerchandiseValue
    FROM dw.FactSales
    WHERE IsTestData = 0
    GROUP BY OrderID
),
Bucketed AS (
    SELECT
        ov.OrderID,
        ov.OrderMerchandiseValue,
        CASE
            WHEN ov.OrderMerchandiseValue < 50   THEN '1. Low (<50 BRL)'
            WHEN ov.OrderMerchandiseValue <= 200 THEN '2. Medium (50-200 BRL)'
            ELSE                                      '3. High (>200 BRL)'
        END AS OrderValueBand,
        r.HasValidReview,
        r.ReviewScore,
        r.IsLowRating
    FROM OrderValues ov
    JOIN dw.FactOrderReview r ON ov.OrderID = r.OrderID
    WHERE r.IsTestData = 0
)
SELECT
    OrderValueBand,
    COUNT(*)                                              AS DeliveredOrders,
    SUM(CAST(HasValidReview AS INT))                      AS ValidReviewedOrders,
    CAST(100.0 * SUM(CAST(HasValidReview AS INT)) / NULLIF(COUNT(*), 0) AS DECIMAL(5,2)) AS ReviewCoveragePct,
    CAST(AVG(CAST(ReviewScore AS DECIMAL(10,4))) AS DECIMAL(5,2)) AS AvgReviewScore,
    SUM(CASE WHEN IsLowRating = 1 THEN 1 ELSE 0 END)      AS LowRatingOrders,
    CAST(100.0 * SUM(CASE WHEN IsLowRating = 1 THEN 1 ELSE 0 END)
         / NULLIF(SUM(CAST(HasValidReview AS INT)), 0) AS DECIMAL(5,2)) AS LowRatingRatePct
FROM Bucketed
GROUP BY OrderValueBand
ORDER BY OrderValueBand;
GO

-- 5. Track J Update Test (X1) + Idempotent Replay
-- Add a later valid review for LAB_ORDER_02: LAB_REVIEW_NEW, score 5, answered 2018-02-20 10:00
IF NOT EXISTS (
    SELECT 1 FROM stg.ReviewsBatch
    WHERE BatchID = 'X1' AND review_id = 'LAB_REVIEW_NEW' AND order_id = 'LAB_ORDER_02'
)
BEGIN
    INSERT INTO stg.ReviewsBatch (
        BatchID, ChangeSeq, Operation, review_id, order_id,
        review_score, review_creation_date, review_answer_timestamp, IsTestData
    )
    VALUES (
        'X1', 1, 'INSERT', 'LAB_REVIEW_NEW', 'LAB_ORDER_02',
        5, '2018-02-20T10:00:00', '2018-02-20T10:00:00', 1
    );
END;

-- Run X1
EXEC etl.usp_LoadFactOrderReview @BatchID = 'X1';

-- Verify after X1 (Expected: 3 LAB rows, LAB_ORDER_02 score = 5, LowRatingCount = 0)
SELECT
    COUNT(*) AS LabOrderRows,
    SUM(CASE WHEN IsLowRating = 1 THEN 1 ELSE 0 END) AS LabLowRatingCount
FROM dw.FactOrderReview
WHERE IsTestData = 1;

SELECT OrderID, ReviewID, ReviewScore, IsLowRating, ReviewAnswerTimestamp
FROM dw.FactOrderReview
WHERE IsTestData = 1
ORDER BY OrderID;

-- Replay X1 (must keep 3 rows, score = 5, LowRatingCount = 0)
EXEC etl.usp_LoadFactOrderReview @BatchID = 'X1';
GO