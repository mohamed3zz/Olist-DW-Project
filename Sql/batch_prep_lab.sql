
MERGE etl.BatchState AS target
USING (VALUES
    ('B1', 1, '2017-01-01T00:00:00', '2018-01-01T00:00:00'),
    ('B2', 2, '2018-01-01T00:00:00', '2018-07-01T00:00:00'),
    ('B3', 3, '2018-07-01T00:00:00', '2018-09-01T00:00:00')
) AS src_b (BatchID, BatchOrder, WindowStart, WindowEnd)
ON target.BatchID = src_b.BatchID
WHEN NOT MATCHED THEN
    INSERT (BatchID, BatchOrder, WindowStart, WindowEnd, LastStatus)
    VALUES (src_b.BatchID, src_b.BatchOrder, src_b.WindowStart, src_b.WindowEnd, 'PENDING');
GO


IF OBJECT_ID('stg.BatchManifest', 'U') IS NULL
CREATE TABLE stg.BatchManifest (
    ManifestID      BIGINT IDENTITY(1,1) PRIMARY KEY,
    BatchID         VARCHAR(32)   NOT NULL,
    RecordType      VARCHAR(64)   NOT NULL,
    SourceKey       NVARCHAR(200) NOT NULL,
    Operation       VARCHAR(16)   NOT NULL, -- INSERT, UPDATE, ATTEMPT_OVERWRITE
    ChangeSeq       INT           NOT NULL DEFAULT 1,
    EffectiveFrom   DATETIME2(3)  NULL,
    Notes           NVARCHAR(400) NULL,
    CreatedAt       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_BatchManifest UNIQUE (BatchID, RecordType, SourceKey, Operation, ChangeSeq)
);

IF OBJECT_ID('stg.CustomersBatch', 'U') IS NULL
CREATE TABLE stg.CustomersBatch (
    BatchID            VARCHAR(32)   NOT NULL,
    ChangeSeq          INT           NOT NULL DEFAULT 1,
    Operation          VARCHAR(16)   NOT NULL DEFAULT 'INSERT',
    customer_id        VARCHAR(64)   NOT NULL,
    customer_unique_id VARCHAR(64)   NOT NULL,
    customer_city      NVARCHAR(120) NULL,
    customer_state     VARCHAR(10)   NULL,
    IsTestData         BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgCustomers PRIMARY KEY (BatchID, customer_id, ChangeSeq)
);

IF OBJECT_ID('stg.ProductsBatch', 'U') IS NULL
CREATE TABLE stg.ProductsBatch (
    BatchID                 VARCHAR(32)   NOT NULL,
    ChangeSeq               INT           NOT NULL DEFAULT 1,
    Operation               VARCHAR(16)   NOT NULL DEFAULT 'INSERT',
    product_id              VARCHAR(64)   NOT NULL,
    product_category_name   NVARCHAR(120) NULL,
    category_english_label  NVARCHAR(120) NULL,
    product_weight_g        DECIMAL(18,2) NULL,
    product_length_cm       DECIMAL(18,2) NULL,
    product_height_cm       DECIMAL(18,2) NULL,
    product_width_cm        DECIMAL(18,2) NULL,
    IsTestData              BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgProducts PRIMARY KEY (BatchID, product_id, ChangeSeq)
);

IF OBJECT_ID('stg.SellersBatch', 'U') IS NULL
CREATE TABLE stg.SellersBatch (
    BatchID               VARCHAR(32)   NOT NULL,
    ChangeSeq             INT           NOT NULL DEFAULT 1,
    Operation             VARCHAR(16)   NOT NULL DEFAULT 'INSERT',
    seller_id             VARCHAR(64)   NOT NULL,
    seller_city           NVARCHAR(120) NULL,
    seller_state          VARCHAR(10)   NULL,
    original_seller_state VARCHAR(10)   NULL, -- Used for SCD Type 0 attempt tests
    EffectiveFrom         DATETIME2(3)  NOT NULL,
    IsTestData            BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgSellers PRIMARY KEY (BatchID, seller_id, ChangeSeq)
);

IF OBJECT_ID('stg.OrdersBatch', 'U') IS NULL
CREATE TABLE stg.OrdersBatch (
    BatchID                       VARCHAR(32)  NOT NULL,
    ChangeSeq                     INT          NOT NULL DEFAULT 1,
    Operation                     VARCHAR(16)  NOT NULL DEFAULT 'INSERT',
    order_id                      VARCHAR(64)  NOT NULL,
    customer_id                   VARCHAR(64)  NOT NULL,
    order_status                  VARCHAR(32)  NOT NULL,
    order_purchase_timestamp      DATETIME2(3) NULL,
    order_approved_at             DATETIME2(3) NULL,
    order_delivered_carrier_date  DATETIME2(3) NULL,
    order_delivered_customer_date DATETIME2(3) NULL,
    order_estimated_delivery_date DATETIME2(3) NULL,
    IsTestData                    BIT          NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgOrders PRIMARY KEY (BatchID, order_id, ChangeSeq)
);

IF OBJECT_ID('stg.OrderItemsBatch', 'U') IS NULL
CREATE TABLE stg.OrderItemsBatch (
    BatchID       VARCHAR(32)   NOT NULL,
    ChangeSeq     INT           NOT NULL DEFAULT 1,
    Operation     VARCHAR(16)   NOT NULL DEFAULT 'INSERT',
    order_id      VARCHAR(64)   NOT NULL,
    order_item_id INT           NOT NULL,
    product_id    VARCHAR(64)   NOT NULL,
    seller_id     VARCHAR(64)   NOT NULL,
    price         DECIMAL(18,2) NOT NULL,
    freight_value DECIMAL(18,2) NOT NULL,
    IsTestData    BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgOrderItems PRIMARY KEY (BatchID, order_id, order_item_id, ChangeSeq)
);

IF OBJECT_ID('stg.PaymentsBatch', 'U') IS NULL
CREATE TABLE stg.PaymentsBatch (
    BatchID              VARCHAR(32)   NOT NULL,
    ChangeSeq            INT           NOT NULL DEFAULT 1,
    Operation            VARCHAR(16)   NOT NULL DEFAULT 'INSERT',
    order_id             VARCHAR(64)   NOT NULL,
    payment_sequential   INT           NOT NULL,
    payment_type         VARCHAR(32)   NOT NULL,
    payment_installments INT           NOT NULL,
    payment_value        DECIMAL(18,2) NOT NULL,
    IsTestData           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgPayments PRIMARY KEY (BatchID, order_id, payment_sequential, ChangeSeq)
);

IF OBJECT_ID('stg.ReviewsBatch', 'U') IS NULL
CREATE TABLE stg.ReviewsBatch (
    BatchID                 VARCHAR(32)  NOT NULL,
    ChangeSeq               INT          NOT NULL DEFAULT 1,
    Operation               VARCHAR(16)  NOT NULL DEFAULT 'INSERT',
    review_id               VARCHAR(64)  NOT NULL,
    order_id                VARCHAR(64)  NOT NULL,
    review_score            INT          NULL,
    review_creation_date    DATETIME2(3) NULL,
    review_answer_timestamp DATETIME2(3) NULL,
    IsTestData              BIT          NOT NULL DEFAULT 0,
    CONSTRAINT PK_StgReviews PRIMARY KEY (BatchID, review_id, order_id, ChangeSeq)
);
GO



CREATE OR ALTER PROCEDURE etl.usp_PrepareBatch
    @BatchID VARCHAR(32)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StartTS DATETIME2(3), @EndTS DATETIME2(3);
    SELECT @StartTS = WindowStart, @EndTS = WindowEnd
    FROM etl.BatchState
    WHERE BatchID = @BatchID;

    IF @StartTS IS NULL
        THROW 50001, 'Unknown BatchID in etl.BatchState.', 1;

    BEGIN TRAN;



    DELETE FROM stg.ReviewsBatch     WHERE BatchID = @BatchID;
    DELETE FROM stg.PaymentsBatch    WHERE BatchID = @BatchID;
    DELETE FROM stg.OrderItemsBatch  WHERE BatchID = @BatchID;
    DELETE FROM stg.OrdersBatch      WHERE BatchID = @BatchID;
    DELETE FROM stg.CustomersBatch   WHERE BatchID = @BatchID;
    DELETE FROM stg.ProductsBatch    WHERE BatchID = @BatchID;
    DELETE FROM stg.SellersBatch     WHERE BatchID = @BatchID;
    DELETE FROM stg.BatchManifest    WHERE BatchID = @BatchID;



    INSERT INTO stg.OrdersBatch (
        BatchID, ChangeSeq, Operation, order_id, customer_id, order_status,
        order_purchase_timestamp, order_approved_at, order_delivered_carrier_date,
        order_delivered_customer_date, order_estimated_delivery_date, IsTestData
    )
    SELECT
        @BatchID, 1, 'INSERT', o.order_id, o.customer_id, o.order_status,
        o.order_purchase_timestamp, o.order_approved_at, o.order_delivered_carrier_date,
        o.order_delivered_customer_date, o.order_estimated_delivery_date, 0
    FROM src.orders o
    WHERE o.order_purchase_timestamp >= @StartTS
      AND o.order_purchase_timestamp <  @EndTS;


    INSERT INTO stg.CustomersBatch (
        BatchID, ChangeSeq, Operation, customer_id, customer_unique_id,
        customer_city, customer_state, IsTestData
    )
    SELECT DISTINCT
        @BatchID, 1, 'INSERT', c.customer_id, c.customer_unique_id,
        c.customer_city, c.customer_state, 0
    FROM src.customers c
    JOIN stg.OrdersBatch o ON o.BatchID = @BatchID AND o.customer_id = c.customer_id;


    INSERT INTO stg.OrderItemsBatch (
        BatchID, ChangeSeq, Operation, order_id, order_item_id,
        product_id, seller_id, price, freight_value, IsTestData
    )
    SELECT
        @BatchID, 1, 'INSERT', oi.order_id, oi.order_item_id,
        oi.product_id, oi.seller_id, oi.price, oi.freight_value, 0
    FROM src.order_items oi
    JOIN stg.OrdersBatch o ON o.BatchID = @BatchID AND o.order_id = oi.order_id;


    INSERT INTO stg.ProductsBatch (
        BatchID, ChangeSeq, Operation, product_id, product_category_name,
        category_english_label, product_weight_g, product_length_cm,
        product_height_cm, product_width_cm, IsTestData
    )
    SELECT DISTINCT
        @BatchID, 1, 'INSERT', p.product_id, p.product_category_name,
        ct.product_category_name_english, p.product_weight_g, p.product_length_cm,
        p.product_height_cm, p.product_width_cm, 0
    FROM src.products p
    LEFT JOIN src.category_translation ct
        ON ct.product_category_name = p.product_category_name
    WHERE EXISTS (
        SELECT 1 FROM stg.OrderItemsBatch oi
        WHERE oi.BatchID = @BatchID AND oi.product_id = p.product_id
    );



    INSERT INTO stg.SellersBatch (
        BatchID, ChangeSeq, Operation, seller_id, seller_city, seller_state,
        original_seller_state, EffectiveFrom, IsTestData
    )
    SELECT DISTINCT
        @BatchID, 1, 'INSERT', s.seller_id, s.seller_city, s.seller_state,
        s.seller_state, '2017-01-01T00:00:00', 0
    FROM src.sellers s
    WHERE EXISTS (
        SELECT 1 FROM stg.OrderItemsBatch oi
        WHERE oi.BatchID = @BatchID AND oi.seller_id = s.seller_id
    );



    INSERT INTO stg.PaymentsBatch (
        BatchID, ChangeSeq, Operation, order_id, payment_sequential,
        payment_type, payment_installments, payment_value, IsTestData
    )
    SELECT
        @BatchID, 1, 'INSERT', pay.order_id, pay.payment_sequential,
        pay.payment_type, pay.payment_installments, pay.payment_value, 0
    FROM src.order_payments pay
    JOIN stg.OrdersBatch o ON o.BatchID = @BatchID AND o.order_id = pay.order_id;



    INSERT INTO stg.ReviewsBatch (
        BatchID, ChangeSeq, Operation, review_id, order_id,
        review_score, review_creation_date, review_answer_timestamp, IsTestData
    )
    SELECT
        @BatchID, 1, 'INSERT', r.review_id, r.order_id,
        r.review_score, r.review_creation_date, r.review_answer_timestamp, 0
    FROM src.order_reviews r
    JOIN stg.OrdersBatch o ON o.BatchID = @BatchID AND o.order_id = r.order_id;



    IF @BatchID = 'B1'
    BEGIN
        INSERT INTO stg.SellersBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_SELLER_01', N'sao paulo', 'SP', 'SP', '2017-01-01T00:00:00', 1);

        INSERT INTO stg.ProductsBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_PRODUCT_01', N'lab_training', N'Traning', 1000, 10, 10, 10, 1);

        INSERT INTO stg.CustomersBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_CUST_01', 'LAB_CUSTOMER_01', N'sao paulo', 'SP', 1);

        INSERT INTO stg.OrdersBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_ORDER_01', 'LAB_CUST_01', 'delivered',
             '2017-06-10T10:00:00', '2017-06-10T11:00:00', '2017-06-11T10:00:00',
             '2017-06-15T10:00:00', '2017-06-16T10:00:00', 1);

        INSERT INTO stg.OrderItemsBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_ORDER_01', 1, 'LAB_PRODUCT_01', 'LAB_SELLER_01', 100.00, 10.00, 1);

        INSERT INTO stg.PaymentsBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_ORDER_01', 1, 'credit_card', 1, 110.00, 1);

        INSERT INTO stg.ReviewsBatch VALUES
            ('B1', 1, 'INSERT', 'LAB_REVIEW_01', 'LAB_ORDER_01', 4,
             '2017-06-16T10:00:00', '2017-06-16T10:00:00', 1);

        INSERT INTO stg.BatchManifest (BatchID, RecordType, SourceKey, Operation, ChangeSeq, EffectiveFrom, Notes)
        VALUES
            ('B1', 'Seller',  'LAB_SELLER_01',  'INSERT', 1, '2017-01-01', 'Initial LAB seller in SP'),
            ('B1', 'Product', 'LAB_PRODUCT_01', 'INSERT', 1, NULL,         'Initial LAB product with Traning label'),
            ('B1', 'Order',   'LAB_ORDER_01',   'INSERT', 1, '2017-06-10', 'Sales 100, Freight 10, Payment 110');
    END

    IF @BatchID = 'B2'
    BEGIN


        INSERT INTO stg.SellersBatch VALUES
            ('B2', 1, 'UPDATE', 'LAB_SELLER_01', N'rio de janeiro', 'RJ', 'RJ', '2018-01-01T00:00:00', 1);



        INSERT INTO stg.ProductsBatch VALUES
            ('B2', 1, 'UPDATE', 'LAB_PRODUCT_01', N'lab_training', N'Training', 1000, 10, 10, 10, 1),
            ('B2', 1, 'INSERT', 'LAB_PRODUCT_02', N'lab_training', N'Training', 2000, 10, 10, 10, 1);

        INSERT INTO stg.CustomersBatch VALUES
            ('B2', 1, 'INSERT', 'LAB_CUST_02', 'LAB_CUSTOMER_01', N'sao paulo', 'SP', 1);

        INSERT INTO stg.OrdersBatch VALUES
            ('B2', 1, 'INSERT', 'LAB_ORDER_02', 'LAB_CUST_02', 'delivered',
             '2018-02-10T10:00:00', '2018-02-10T11:00:00', '2018-02-11T10:00:00',
             '2018-02-15T10:00:00', '2018-02-14T10:00:00', 1);

        INSERT INTO stg.OrderItemsBatch VALUES
            ('B2', 1, 'INSERT', 'LAB_ORDER_02', 1, 'LAB_PRODUCT_02', 'LAB_SELLER_01', 200.00, 20.00, 1);

        INSERT INTO stg.PaymentsBatch VALUES
            ('B2', 1, 'INSERT', 'LAB_ORDER_02', 1, 'credit_card', 1, 220.00, 1);

        INSERT INTO stg.ReviewsBatch VALUES
            ('B2', 1, 'INSERT', 'LAB_REVIEW_02', 'LAB_ORDER_02', 2,
             '2018-02-16T10:00:00', '2018-02-16T10:00:00', 1);

        INSERT INTO stg.BatchManifest (BatchID, RecordType, SourceKey, Operation, ChangeSeq, EffectiveFrom, Notes)
        VALUES
            ('B2', 'Seller',  'LAB_SELLER_01',  'UPDATE',            1, '2018-01-01', 'SCD2 move to RJ; SCD0 OriginalSellerState=RJ must be ignored'),
            ('B2', 'Product', 'LAB_PRODUCT_01', 'UPDATE',            1, NULL,         'SCD1 English label Traning -> Training'),
            ('B2', 'Product', 'LAB_PRODUCT_02', 'INSERT',            1, NULL,         'New LAB product'),
            ('B2', 'Order',   'LAB_ORDER_02',   'INSERT',            1, '2018-02-10', 'Sales 200, Freight 20, Payment 220, Score 2');
    END

    IF @BatchID = 'B3'
    BEGIN

        INSERT INTO stg.CustomersBatch VALUES
            ('B3', 1, 'INSERT', 'LAB_CUST_03', 'LAB_CUSTOMER_01', N'sao paulo', 'SP', 1);

        INSERT INTO stg.OrdersBatch VALUES
            ('B3', 1, 'INSERT', 'LAB_ORDER_03', 'LAB_CUST_03', 'delivered',
             '2017-11-10T10:00:00', '2017-11-10T11:00:00', '2017-11-11T10:00:00',
             '2017-11-15T10:00:00', '2017-11-16T10:00:00', 1);

        INSERT INTO stg.OrderItemsBatch VALUES
            ('B3', 1, 'INSERT', 'LAB_ORDER_03', 1, 'LAB_PRODUCT_01', 'LAB_SELLER_01', 300.00, 30.00, 1);

        INSERT INTO stg.PaymentsBatch VALUES
            ('B3', 1, 'INSERT', 'LAB_ORDER_03', 1, 'credit_card', 1, 330.00, 1);

        INSERT INTO stg.ReviewsBatch VALUES
            ('B3', 1, 'INSERT', 'LAB_REVIEW_03', 'LAB_ORDER_03', 5,
             '2017-11-16T10:00:00', '2017-11-16T10:00:00', 1);


        INSERT INTO stg.OrderItemsBatch VALUES
            ('B3', 2, 'UPDATE', 'LAB_ORDER_01', 1, 'LAB_PRODUCT_01', 'LAB_SELLER_01', 110.00, 10.00, 1);

        INSERT INTO stg.PaymentsBatch VALUES
            ('B3', 2, 'UPDATE', 'LAB_ORDER_01', 1, 'credit_card', 1, 120.00, 1);

        INSERT INTO stg.BatchManifest (BatchID, RecordType, SourceKey, Operation, ChangeSeq, EffectiveFrom, Notes)
        VALUES
            ('B3', 'Order',   'LAB_ORDER_03', 'INSERT', 1, '2017-11-10', 'Late-arriving 2017 order: Sales 300, Freight 30, Payment 330'),
            ('B3', 'Order',   'LAB_ORDER_01', 'UPDATE', 2, '2017-06-10', 'Price 100->110, Payment 110->120');
    END

    COMMIT TRAN;
END;
GO