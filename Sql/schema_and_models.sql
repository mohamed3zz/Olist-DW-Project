IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'src') EXEC('CREATE SCHEMA src');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'stg') EXEC('CREATE SCHEMA stg');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'dw')  EXEC('CREATE SCHEMA dw');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'mart')EXEC('CREATE SCHEMA mart');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'etl') EXEC('CREATE SCHEMA etl');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'sf')  EXEC('CREATE SCHEMA sf');
GO


CREATE TABLE etl.LoadLog (
    LoadRunID           BIGINT IDENTITY(1,1) PRIMARY KEY,
    BatchID             VARCHAR(32)   NOT NULL,
    StepName            VARCHAR(100)  NOT NULL,
    StartedAt           DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    EndedAt             DATETIME2(3)  NULL,
    Status              VARCHAR(20)   NOT NULL, -- RUNNING, SUCCEEDED, FAILED, SKIPPED_REPLAY
    RowsExtracted       INT           NOT NULL DEFAULT 0,
    RowsInserted        INT           NOT NULL DEFAULT 0,
    RowsUpdated         INT           NOT NULL DEFAULT 0,
    RowsRejected        INT           NOT NULL DEFAULT 0,
    ErrorMessage        NVARCHAR(MAX) NULL
);

CREATE TABLE etl.BatchState (
    BatchID             VARCHAR(32)   PRIMARY KEY,
    BatchOrder          INT           NOT NULL UNIQUE,
    WindowStart         DATETIME2(3)  NULL,
    WindowEnd           DATETIME2(3)  NULL,
    LastStatus          VARCHAR(20)   NOT NULL DEFAULT 'PENDING',
    LastSucceededAt     DATETIME2(3)  NULL
);

CREATE TABLE etl.RejectLog (
    RejectID            BIGINT IDENTITY(1,1) PRIMARY KEY,
    BatchID             VARCHAR(32)   NOT NULL,
    SourceTable         VARCHAR(64)   NOT NULL,
    SourceKey           NVARCHAR(200) NULL,
    RejectReason        NVARCHAR(500) NOT NULL,
    RawPayload          NVARCHAR(MAX) NULL,
    RejectedAt          DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME()
);

CREATE TABLE etl.SCD0IgnoredLog (
    LogID               BIGINT IDENTITY(1,1) PRIMARY KEY,
    BatchID             VARCHAR(32)   NOT NULL,
    SellerID            VARCHAR(64)   NOT NULL,
    ExistingOriginalState VARCHAR(10) NOT NULL,
    AttemptedState      VARCHAR(10)   NOT NULL,
    LoggedAt            DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME()
);
GO


CREATE TABLE src.customers (
    customer_id              VARCHAR(64)   NOT NULL,
    customer_unique_id       VARCHAR(64)   NOT NULL,
    customer_zip_code_prefix VARCHAR(16)   NULL,
    customer_city            NVARCHAR(120) NULL,
    customer_state           VARCHAR(10)   NULL
);

CREATE TABLE src.orders (
    order_id                      VARCHAR(64)  NOT NULL,
    customer_id                   VARCHAR(64)  NOT NULL,
    order_status                  VARCHAR(32)  NOT NULL,
    order_purchase_timestamp      DATETIME2(3) NULL,
    order_approved_at             DATETIME2(3) NULL,
    order_delivered_carrier_date  DATETIME2(3) NULL,
    order_delivered_customer_date DATETIME2(3) NULL,
    order_estimated_delivery_date DATETIME2(3) NULL
);

CREATE TABLE src.order_items (
    order_id            VARCHAR(64)    NOT NULL,
    order_item_id       INT            NOT NULL,
    product_id          VARCHAR(64)    NOT NULL,
    seller_id           VARCHAR(64)    NOT NULL,
    shipping_limit_date DATETIME2(3)   NULL,
    price               DECIMAL(18,2)  NOT NULL,
    freight_value       DECIMAL(18,2)  NOT NULL
);

CREATE TABLE src.products (
    product_id                 VARCHAR(64)   NOT NULL,
    product_category_name      NVARCHAR(120) NULL,
    product_name_lenght        INT           NULL,
    product_description_lenght INT           NULL,
    product_photos_qty         INT           NULL,
    product_weight_g           DECIMAL(18,2) NULL,
    product_length_cm          DECIMAL(18,2) NULL,
    product_height_cm          DECIMAL(18,2) NULL,
    product_width_cm           DECIMAL(18,2) NULL
);

CREATE TABLE src.sellers (
    seller_id              VARCHAR(64)   NOT NULL,
    seller_zip_code_prefix VARCHAR(16)   NULL,
    seller_city            NVARCHAR(120) NULL,
    seller_state           VARCHAR(10)   NULL
);

CREATE TABLE src.category_translation (
    product_category_name         NVARCHAR(120) NOT NULL,
    product_category_name_english NVARCHAR(120) NOT NULL
);

CREATE TABLE src.order_payments (
    order_id             VARCHAR(64)   NOT NULL,
    payment_sequential   INT           NOT NULL,
    payment_type         VARCHAR(32)   NOT NULL,
    payment_installments INT           NOT NULL,
    payment_value        DECIMAL(18,2) NOT NULL
);

CREATE TABLE src.order_reviews (
    review_id               VARCHAR(64)    NOT NULL,
    order_id                VARCHAR(64)    NOT NULL,
    review_score            INT            NULL,
    review_comment_title    NVARCHAR(255)  NULL,
    review_comment_message  NVARCHAR(MAX)  NULL,
    review_creation_date    DATETIME2(3)   NULL,
    review_answer_timestamp DATETIME2(3)   NULL
);
GO


CREATE TABLE dw.DimDate (
    DateKey        INT         NOT NULL PRIMARY KEY, -- YYYYMMDD; 0 = Unknown
    DateValue      DATE        NOT NULL,
    [Day]          TINYINT     NOT NULL,
    [Month]        TINYINT     NOT NULL,
    MonthName      VARCHAR(15) NOT NULL,
    [Quarter]      TINYINT     NOT NULL,
    [Year]         SMALLINT    NOT NULL,
    MonthStartDate DATE        NOT NULL,
    DayOfWeekNum   TINYINT     NOT NULL,
    DayOfWeekName  VARCHAR(15) NOT NULL
);

CREATE TABLE dw.DimProduct (
    ProductKey            INT IDENTITY(1,1) PRIMARY KEY,
    ProductID             VARCHAR(64)    NOT NULL UNIQUE,
    CategoryCode          NVARCHAR(120)  NULL,
    CategoryEnglish       NVARCHAR(120)  NULL,
    WeightGrams           DECIMAL(18,2)  NULL,
    LengthCm              DECIMAL(18,2)  NULL,
    HeightCm              DECIMAL(18,2)  NULL,
    WidthCm               DECIMAL(18,2)  NULL,
    IsUnknown             BIT            NOT NULL DEFAULT 0,
    LoadedAt              DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    UpdatedAt             DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME()
);

CREATE TABLE dw.DimCustomer (
    CustomerKey        INT IDENTITY(1,1) PRIMARY KEY,
    CustomerUniqueID   VARCHAR(64)   NOT NULL UNIQUE,
    BusinessCustomerID VARCHAR(64)   NULL,
    IsUnknown          BIT           NOT NULL DEFAULT 0,
    LoadedAt           DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    UpdatedAt          DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME()
);

CREATE TABLE dw.DimSeller (
    SellerKey           INT IDENTITY(1,1) PRIMARY KEY,
    SellerID            VARCHAR(64)   NOT NULL,
    City                NVARCHAR(120) NULL,
    [State]             VARCHAR(10)   NULL,
    OriginalSellerState VARCHAR(10)   NULL, -- SCD Type 0
    ValidFrom           DATETIME2(3)  NOT NULL,
    ValidTo             DATETIME2(3)  NOT NULL, -- '9999-12-31 23:59:59.997' for current
    IsCurrent           BIT           NOT NULL DEFAULT 1,
    IsUnknown           BIT           NOT NULL DEFAULT 0,
    BatchID             VARCHAR(32)   NOT NULL,
    LoadedAt            DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_DimSeller_Period CHECK (ValidFrom < ValidTo)
);

-- Enforce at most ONE current row per SellerID (excluding unknown key 0 if needed)
CREATE UNIQUE INDEX UX_DimSeller_Current_SellerID
    ON dw.DimSeller (SellerID)
    WHERE IsCurrent = 1 AND IsUnknown = 0;

CREATE TABLE dw.DimDeliveryLocation (
    DeliveryLocationKey INT IDENTITY(1,1) PRIMARY KEY,
    City                NVARCHAR(120) NOT NULL,
    [State]             VARCHAR(10)   NOT NULL,
    IsUnknown           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT UQ_DimDeliveryLocation_CityState UNIQUE (City, [State])
);



SET IDENTITY_INSERT dw.DimProduct ON;
INSERT INTO dw.DimProduct (ProductKey, ProductID, CategoryCode, CategoryEnglish, IsUnknown)
VALUES (0, N'UNKNOWN', N'unknown', N'Unknown', 1);
SET IDENTITY_INSERT dw.DimProduct OFF;

SET IDENTITY_INSERT dw.DimCustomer ON;
INSERT INTO dw.DimCustomer (CustomerKey, CustomerUniqueID, BusinessCustomerID, IsUnknown)
VALUES (0, N'UNKNOWN', N'UNKNOWN', 1);
SET IDENTITY_INSERT dw.DimCustomer OFF;

SET IDENTITY_INSERT dw.DimSeller ON;
INSERT INTO dw.DimSeller (SellerKey, SellerID, City, [State], OriginalSellerState, ValidFrom, ValidTo, IsCurrent, IsUnknown, BatchID)
VALUES (0, N'UNKNOWN', N'Unknown', N'UNK', N'UNK', '1900-01-01', '9999-12-31 23:59:59.997', 0, 1, N'INIT');
SET IDENTITY_INSERT dw.DimSeller OFF;

SET IDENTITY_INSERT dw.DimDeliveryLocation ON;
INSERT INTO dw.DimDeliveryLocation (DeliveryLocationKey, City, [State], IsUnknown)
VALUES (0, N'Unknown', N'UNK', 1);
SET IDENTITY_INSERT dw.DimDeliveryLocation OFF;

INSERT INTO dw.DimDate (DateKey, DateValue, [Day], [Month], MonthName, [Quarter], [Year], MonthStartDate, DayOfWeekNum, DayOfWeekName)
VALUES (0, '1900-01-01', 1, 1, 'Unknown', 1, 1900, '1900-01-01', 1, 'Unknown');
GO



CREATE TABLE dw.FactSales (
    FactSalesKey        BIGINT IDENTITY(1,1) PRIMARY KEY,
    OrderID             VARCHAR(64)    NOT NULL,
    OrderItemID         INT            NOT NULL,
    PurchaseDateKey     INT            NOT NULL REFERENCES dw.DimDate(DateKey),
    ProductKey          INT            NOT NULL REFERENCES dw.DimProduct(ProductKey),
    CustomerKey         INT            NOT NULL REFERENCES dw.DimCustomer(CustomerKey),
    SellerKey           INT            NOT NULL REFERENCES dw.DimSeller(SellerKey),
    DeliveryLocationKey INT            NOT NULL REFERENCES dw.DimDeliveryLocation(DeliveryLocationKey),
    OrderPurchaseTS     DATETIME2(3)   NOT NULL,
    ItemSalesAmount     DECIMAL(18,2)  NOT NULL,
    FreightAmount       DECIMAL(18,2)  NOT NULL,
    Quantity            INT            NOT NULL DEFAULT 1,
    IsTestData          BIT            NOT NULL DEFAULT 0,
    BatchID             VARCHAR(32)    NOT NULL,
    LoadedAt            DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    UpdatedAt           DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_FactSales_SourcePair UNIQUE (OrderID, OrderItemID)
);
GO



CREATE TABLE sf.DimCategory (
    CategoryKey     INT IDENTITY(1,1) PRIMARY KEY,
    CategoryCode    NVARCHAR(120) NOT NULL UNIQUE,
    CategoryEnglish NVARCHAR(120) NOT NULL
);

CREATE TABLE sf.DimProduct (
    ProductKey  INT           NOT NULL PRIMARY KEY, -- Maps 1:1 to dw.DimProduct.ProductKey
    ProductID   VARCHAR(64)   NOT NULL UNIQUE,
    CategoryKey INT           NOT NULL REFERENCES sf.DimCategory(CategoryKey),
    WeightGrams DECIMAL(18,2) NULL
);
GO

CREATE OR ALTER VIEW sf.vwFactSalesSnowflake AS
SELECT
    fs.FactSalesKey,
    fs.OrderID,
    fs.OrderItemID,
    fs.PurchaseDateKey,
    sp.ProductKey,
    sp.CategoryKey,
    fs.CustomerKey,
    fs.SellerKey,
    fs.DeliveryLocationKey,
    fs.ItemSalesAmount,
    fs.FreightAmount,
    fs.Quantity,
    fs.IsTestData
FROM dw.FactSales fs
JOIN sf.DimProduct sp ON fs.ProductKey = sp.ProductKey;
GO