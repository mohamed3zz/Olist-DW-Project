
CREATE OR ALTER PROCEDURE etl.usp_PopulateDimDate
    @StartDate DATE,
    @EndDate   DATE
AS
BEGIN
    SET NOCOUNT ON;
    IF @StartDate IS NULL OR @EndDate IS NULL OR @StartDate > @EndDate RETURN;

    ;WITH Dates AS (
        SELECT @StartDate AS Dt
        UNION ALL
        SELECT DATEADD(DAY, 1, Dt)
        FROM Dates
        WHERE Dt < @EndDate
    )
    INSERT INTO dw.DimDate (
        DateKey, DateValue, [Day], [Month], MonthName, [Quarter], [Year],
        MonthStartDate, DayOfWeekNum, DayOfWeekName
    )
    SELECT
        CONVERT(INT, FORMAT(d.Dt, 'yyyyMMdd')),
        d.Dt,
        DAY(d.Dt),
        MONTH(d.Dt),
        DATENAME(MONTH, d.Dt),
        DATEPART(QUARTER, d.Dt),
        YEAR(d.Dt),
        DATEFROMPARTS(YEAR(d.Dt), MONTH(d.Dt), 1),
        DATEPART(WEEKDAY, d.Dt),
        DATENAME(WEEKDAY, d.Dt)
    FROM Dates d
    WHERE NOT EXISTS (
        SELECT 1 FROM dw.DimDate dd WHERE dd.DateKey = CONVERT(INT, FORMAT(d.Dt, 'yyyyMMdd'))
    )
    OPTION (MAXRECURSION 0);
END;
GO


CREATE OR ALTER PROCEDURE etl.usp_RunBatch
    @BatchID     VARCHAR(32),
    @ForceReplay BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @RunID BIGINT;
    DECLARE @LastStatus VARCHAR(20);
    DECLARE @RejectedCount INT = 0;

    SELECT @LastStatus = LastStatus
    FROM etl.BatchState
    WHERE BatchID = @BatchID;

    IF @LastStatus IS NULL
        THROW 50010, 'BatchID not found in etl.BatchState.', 1;


    IF @LastStatus = 'SUCCEEDED' AND @ForceReplay = 0
    BEGIN
        INSERT INTO etl.LoadLog (BatchID, StepName, StartedAt, EndedAt, Status, ErrorMessage)
        VALUES (@BatchID, 'usp_RunBatch', SYSUTCDATETIME(), SYSUTCDATETIME(), 'SKIPPED_REPLAY',
                'Batch already SUCCEEDED; replay skipped safely.');
        RETURN;
    END

    INSERT INTO etl.LoadLog (BatchID, StepName, Status)
    VALUES (@BatchID, 'usp_RunBatch', 'RUNNING');
    SET @RunID = SCOPE_IDENTITY();

    BEGIN TRY
        BEGIN TRAN;


        INSERT INTO etl.RejectLog (BatchID, SourceTable, SourceKey, RejectReason, RawPayload)
        SELECT
            oi.BatchID, 'stg.OrderItemsBatch',
            CONCAT(oi.order_id, ':', oi.order_item_id),
            'Invalid price or freight_value',
            CONCAT('price=', oi.price, ', freight=', oi.freight_value)
        FROM stg.OrderItemsBatch oi
        WHERE oi.BatchID = @BatchID
          AND (oi.price IS NULL OR oi.freight_value IS NULL OR oi.price < 0 OR oi.freight_value < 0);

        SET @RejectedCount = @@ROWCOUNT;


        DECLARE @MinDt DATE, @MaxDt DATE;
        SELECT
            @MinDt = MIN(MinCandidate),
            @MaxDt = MAX(MaxCandidate)
        FROM (
            SELECT MIN(CAST(order_purchase_timestamp AS DATE)) AS MinCandidate,
                   MAX(CAST(COALESCE(order_delivered_customer_date, order_estimated_delivery_date, order_purchase_timestamp) AS DATE)) AS MaxCandidate
            FROM stg.OrdersBatch WHERE BatchID = @BatchID
            UNION ALL
            SELECT MIN(CAST(review_answer_timestamp AS DATE)),
                   MAX(CAST(review_answer_timestamp AS DATE))
            FROM stg.ReviewsBatch WHERE BatchID = @BatchID AND review_answer_timestamp IS NOT NULL
        ) Bounds;

        EXEC etl.usp_PopulateDimDate @StartDate = @MinDt, @EndDate = @MaxDt;


        ;WITH NormLoc AS (
            SELECT DISTINCT
                LOWER(LTRIM(RTRIM(COALESCE(c.customer_city, N'unknown')))) AS City,
                UPPER(LTRIM(RTRIM(COALESCE(c.customer_state, 'UNK'))))   AS [State]
            FROM stg.CustomersBatch c
            WHERE c.BatchID = @BatchID
        )
        INSERT INTO dw.DimDeliveryLocation (City, [State])
        SELECT nl.City, nl.[State]
        FROM NormLoc nl
        WHERE NOT EXISTS (
            SELECT 1 FROM dw.DimDeliveryLocation dl
            WHERE dl.City = nl.City AND dl.[State] = nl.[State]
        );


        ;WITH DedupCust AS (
            SELECT
                customer_unique_id,
                MAX(customer_id) AS BusinessCustomerID
            FROM stg.CustomersBatch
            WHERE BatchID = @BatchID
            GROUP BY customer_unique_id
        )
        MERGE dw.DimCustomer AS tgt
        USING DedupCust AS src_c
        ON tgt.CustomerUniqueID = src_c.customer_unique_id
        WHEN MATCHED AND ISNULL(tgt.BusinessCustomerID, '') <> ISNULL(src_c.BusinessCustomerID, '') THEN
            UPDATE SET tgt.BusinessCustomerID = src_c.BusinessCustomerID,
                       tgt.UpdatedAt = SYSUTCDATETIME()
        WHEN NOT MATCHED THEN
            INSERT (CustomerUniqueID, BusinessCustomerID)
            VALUES (src_c.customer_unique_id, src_c.BusinessCustomerID);


        ;WITH LatestProd AS (
            SELECT *,
                   ROW_NUMBER() OVER (PARTITION BY product_id ORDER BY ChangeSeq DESC) AS rn
            FROM stg.ProductsBatch
            WHERE BatchID = @BatchID
        )
        MERGE dw.DimProduct AS tgt
        USING (SELECT * FROM LatestProd WHERE rn = 1) AS src_p
        ON tgt.ProductID = src_p.product_id
        WHEN MATCHED AND (
            ISNULL(tgt.CategoryCode, N'')    <> ISNULL(src_p.product_category_name, N'') OR
            ISNULL(tgt.CategoryEnglish, N'') <> ISNULL(src_p.category_english_label, N'') OR
            ISNULL(tgt.WeightGrams, -1)      <> ISNULL(src_p.product_weight_g, -1)
        ) THEN
            UPDATE SET
                tgt.CategoryCode    = src_p.product_category_name,
                tgt.CategoryEnglish = src_p.category_english_label,
                tgt.WeightGrams     = src_p.product_weight_g,
                tgt.LengthCm        = src_p.product_length_cm,
                tgt.HeightCm        = src_p.product_height_cm,
                tgt.WidthCm         = src_p.product_width_cm,
                tgt.UpdatedAt       = SYSUTCDATETIME()
        WHEN NOT MATCHED THEN
            INSERT (ProductID, CategoryCode, CategoryEnglish, WeightGrams, LengthCm, HeightCm, WidthCm)
            VALUES (
                src_p.product_id, src_p.product_category_name, src_p.category_english_label,
                src_p.product_weight_g, src_p.product_length_cm, src_p.product_height_cm, src_p.product_width_cm
            );

   
        INSERT INTO etl.SCD0IgnoredLog (BatchID, SellerID, ExistingOriginalState, AttemptedState)
        SELECT
            sb.BatchID,
            sb.seller_id,
            ds.OriginalSellerState,
            UPPER(LTRIM(RTRIM(sb.original_seller_state)))
        FROM stg.SellersBatch sb
        JOIN dw.DimSeller ds
          ON ds.SellerID = sb.seller_id
         AND ds.IsCurrent = 1
         AND ds.IsUnknown = 0
        WHERE sb.BatchID = @BatchID
          AND sb.original_seller_state IS NOT NULL
          AND UPPER(LTRIM(RTRIM(sb.original_seller_state))) <> ds.OriginalSellerState
          AND NOT EXISTS (
              SELECT 1 FROM etl.SCD0IgnoredLog l
              WHERE l.BatchID = sb.BatchID
                AND l.SellerID = sb.seller_id
                AND l.AttemptedState = UPPER(LTRIM(RTRIM(sb.original_seller_state)))
          );

        IF OBJECT_ID('tempdb..#LatestSeller') IS NOT NULL
            DROP TABLE #LatestSeller;

        ;WITH RankedSeller AS (
            SELECT
                seller_id,
                LOWER(LTRIM(RTRIM(COALESCE(seller_city, N'unknown')))) AS City,
                UPPER(LTRIM(RTRIM(COALESCE(seller_state, 'UNK'))))     AS [State],
                EffectiveFrom,
                ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY ChangeSeq DESC) AS rn
            FROM stg.SellersBatch
            WHERE BatchID = @BatchID
        )
        SELECT seller_id, City, [State], EffectiveFrom
        INTO #LatestSeller
        FROM RankedSeller
        WHERE rn = 1;


        UPDATE ds
        SET ds.ValidTo   = ls.EffectiveFrom,
            ds.IsCurrent = 0
        FROM dw.DimSeller ds
        JOIN #LatestSeller ls
          ON ls.seller_id = ds.SellerID
        WHERE ds.IsCurrent = 1
          AND ds.IsUnknown = 0
          AND (ds.City <> ls.City OR ds.[State] <> ls.[State])
          AND ls.EffectiveFrom > ds.ValidFrom;


        INSERT INTO dw.DimSeller (
            SellerID, City, [State], OriginalSellerState,
            ValidFrom, ValidTo, IsCurrent, IsUnknown, BatchID
        )
        SELECT
            ls.seller_id,
            ls.City,
            ls.[State],
            prev.OriginalSellerState,
            ls.EffectiveFrom,
            '9999-12-31T23:59:59.997',
            1,
            0,
            @BatchID
        FROM #LatestSeller ls
        CROSS APPLY (
            SELECT TOP 1 ds.OriginalSellerState, ds.City, ds.[State], ds.ValidFrom
            FROM dw.DimSeller ds
            WHERE ds.SellerID = ls.seller_id AND ds.IsUnknown = 0
            ORDER BY ds.ValidFrom DESC
        ) prev
        WHERE (prev.City <> ls.City OR prev.[State] <> ls.[State])
          AND ls.EffectiveFrom > prev.ValidFrom
          AND NOT EXISTS (
              SELECT 1 FROM dw.DimSeller ex
              WHERE ex.SellerID = ls.seller_id AND ex.ValidFrom = ls.EffectiveFrom
          );


        INSERT INTO dw.DimSeller (
            SellerID, City, [State], OriginalSellerState,
            ValidFrom, ValidTo, IsCurrent, IsUnknown, BatchID
        )
        SELECT
            ls.seller_id,
            ls.City,
            ls.[State],
            ls.[State],
            ls.EffectiveFrom,
            '9999-12-31T23:59:59.997',
            1,
            0,
            @BatchID
        FROM #LatestSeller ls
        WHERE NOT EXISTS (
            SELECT 1 FROM dw.DimSeller ds
            WHERE ds.SellerID = ls.seller_id AND ds.IsUnknown = 0
        );

        DROP TABLE #LatestSeller;


        ;WITH LatestItems AS (
            SELECT *,
                   ROW_NUMBER() OVER (PARTITION BY order_id, order_item_id ORDER BY ChangeSeq DESC) AS rn
            FROM stg.OrderItemsBatch
            WHERE BatchID = @BatchID
              AND price >= 0 AND freight_value >= 0
        ),
        Resolved AS (
            SELECT
                oi.order_id AS OrderID,
                oi.order_item_id AS OrderItemID,
                CONVERT(INT, FORMAT(o.order_purchase_timestamp, 'yyyyMMdd')) AS PurchaseDateKey,
                COALESCE(dp.ProductKey, 0) AS ProductKey,
                COALESCE(dc.CustomerKey, 0) AS CustomerKey,
                COALESCE(ds.SellerKey, 0) AS SellerKey,
                COALESCE(dl.DeliveryLocationKey, 0) AS DeliveryLocationKey,
                o.order_purchase_timestamp AS OrderPurchaseTS,
                oi.price AS ItemSalesAmount,
                oi.freight_value AS FreightAmount,
                1 AS Quantity,
                oi.IsTestData
            FROM LatestItems oi
            JOIN stg.OrdersBatch o
              ON o.BatchID = @BatchID AND o.order_id = oi.order_id
            LEFT JOIN stg.CustomersBatch c
              ON c.BatchID = @BatchID AND c.customer_id = o.customer_id
            LEFT JOIN dw.DimCustomer dc
              ON dc.CustomerUniqueID = c.customer_unique_id
            LEFT JOIN dw.DimProduct dp
              ON dp.ProductID = oi.product_id
            LEFT JOIN dw.DimDeliveryLocation dl
              ON dl.City  = LOWER(LTRIM(RTRIM(COALESCE(c.customer_city, N'unknown'))))
             AND dl.[State] = UPPER(LTRIM(RTRIM(COALESCE(c.customer_state, 'UNK'))))
            OUTER APPLY (
                SELECT TOP 1 s.SellerKey
                FROM dw.DimSeller s
                WHERE s.SellerID = oi.seller_id
                  AND s.IsUnknown = 0
                  AND s.ValidFrom <= o.order_purchase_timestamp
                  AND o.order_purchase_timestamp < s.ValidTo
                ORDER BY s.ValidFrom DESC
            ) ds
            WHERE oi.rn = 1
              AND o.order_status = 'delivered'
              AND o.order_purchase_timestamp IS NOT NULL
        )
        MERGE dw.FactSales AS tgt
        USING Resolved AS src_f
        ON tgt.OrderID = src_f.OrderID AND tgt.OrderItemID = src_f.OrderItemID
        WHEN MATCHED AND (
            tgt.ItemSalesAmount <> src_f.ItemSalesAmount OR
            tgt.FreightAmount   <> src_f.FreightAmount   OR
            tgt.SellerKey       <> src_f.SellerKey
        ) THEN
            UPDATE SET
                tgt.ItemSalesAmount = src_f.ItemSalesAmount,
                tgt.FreightAmount   = src_f.FreightAmount,
                tgt.SellerKey       = src_f.SellerKey,
                tgt.BatchID         = @BatchID,
                tgt.UpdatedAt       = SYSUTCDATETIME()
        WHEN NOT MATCHED THEN
            INSERT (
                OrderID, OrderItemID, PurchaseDateKey, ProductKey, CustomerKey,
                SellerKey, DeliveryLocationKey, OrderPurchaseTS,
                ItemSalesAmount, FreightAmount, Quantity, IsTestData, BatchID
            )
            VALUES (
                src_f.OrderID, src_f.OrderItemID, src_f.PurchaseDateKey, src_f.ProductKey, src_f.CustomerKey,
                src_f.SellerKey, src_f.DeliveryLocationKey, src_f.OrderPurchaseTS,
                src_f.ItemSalesAmount, src_f.FreightAmount, src_f.Quantity, src_f.IsTestData, @BatchID
            );

        -- Step 8: Sync Snowflake Alternative (sf.DimCategory & sf.DimProduct)
        INSERT INTO sf.DimCategory (CategoryCode, CategoryEnglish)
        SELECT DISTINCT
            COALESCE(dp.CategoryCode, N'unknown'),
            COALESCE(dp.CategoryEnglish, N'Unknown')
        FROM dw.DimProduct dp
        WHERE NOT EXISTS (
            SELECT 1 FROM sf.DimCategory sc
            WHERE sc.CategoryCode = COALESCE(dp.CategoryCode, N'unknown')
        );

        UPDATE sc
        SET sc.CategoryEnglish = COALESCE(dp.CategoryEnglish, N'Unknown')
        FROM sf.DimCategory sc
        JOIN dw.DimProduct dp
          ON sc.CategoryCode = COALESCE(dp.CategoryCode, N'unknown')
        WHERE sc.CategoryEnglish <> COALESCE(dp.CategoryEnglish, N'Unknown');

        MERGE sf.DimProduct AS tgt
        USING (
            SELECT dp.ProductKey, dp.ProductID, sc.CategoryKey, dp.WeightGrams
            FROM dw.DimProduct dp
            JOIN sf.DimCategory sc
              ON sc.CategoryCode = COALESCE(dp.CategoryCode, N'unknown')
        ) AS src_sp
        ON tgt.ProductKey = src_sp.ProductKey
        WHEN MATCHED AND (tgt.CategoryKey <> src_sp.CategoryKey OR ISNULL(tgt.WeightGrams,-1) <> ISNULL(src_sp.WeightGrams,-1)) THEN
            UPDATE SET tgt.CategoryKey = src_sp.CategoryKey, tgt.WeightGrams = src_sp.WeightGrams
        WHEN NOT MATCHED THEN
            INSERT (ProductKey, ProductID, CategoryKey, WeightGrams)
            VALUES (src_sp.ProductKey, src_sp.ProductID, src_sp.CategoryKey, src_sp.WeightGrams);

        UPDATE etl.BatchState
        SET LastStatus = 'SUCCEEDED', LastSucceededAt = SYSUTCDATETIME()
        WHERE BatchID = @BatchID;

        UPDATE etl.LoadLog
        SET EndedAt = SYSUTCDATETIME(), Status = 'SUCCEEDED', RowsRejected = @RejectedCount
        WHERE LoadRunID = @RunID;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF OBJECT_ID('tempdb..#LatestSeller') IS NOT NULL
            DROP TABLE #LatestSeller;

        IF @@TRANCOUNT > 0 ROLLBACK TRAN;

        UPDATE etl.BatchState SET LastStatus = 'FAILED' WHERE BatchID = @BatchID;
        UPDATE etl.LoadLog
        SET EndedAt = SYSUTCDATETIME(), Status = 'FAILED', ErrorMessage = ERROR_MESSAGE()
        WHERE LoadRunID = @RunID;

        THROW;
    END CATCH;
END;
GO