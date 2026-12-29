/*
===============================================================================
PROJECT: Banking Data Model & ETL Demonstration
DIALECT: Microsoft SQL Server (T-SQL)
PURPOSE:
  Demonstrates relational modelling, constraints, sample data, SCD Type 2,
  data-quality checks, reconciliation, and reporting queries.

PUBLIC-REPOSITORY SAFETY:
  - All records below are synthetic.
  - No real customer, account, loan, employee, or bank information is used.
  - Run in a development/test SQL Server database only.

HOW TO RUN:
  1. Create an empty database (or change the database name below).
  2. Execute this script in SQL Server Management Studio or Azure Data Studio.
  3. Run the reporting queries in the final section.

NOTE:
  This script creates objects if they do not already exist. It does not drop
  existing databases or tables. Re-running the sample INSERT section can
  create duplicate sample rows unless the database is reset or rows are removed.
===============================================================================
*/

-- ---------------------------------------------------------------------------
-- 1. DATABASE
-- ---------------------------------------------------------------------------
IF DB_ID(N'BankingPortfolioDB') IS NULL
BEGIN
    CREATE DATABASE BankingPortfolioDB;
END;
GO

USE BankingPortfolioDB;
GO

-- ---------------------------------------------------------------------------
-- 2. SCHEMAS
-- ---------------------------------------------------------------------------
IF SCHEMA_ID(N'stg') IS NULL EXEC(N'CREATE SCHEMA stg');
IF SCHEMA_ID(N'core') IS NULL EXEC(N'CREATE SCHEMA core');
IF SCHEMA_ID(N'mart') IS NULL EXEC(N'CREATE SCHEMA mart');
GO

-- ---------------------------------------------------------------------------
-- 3. STAGING TABLES
--    Staging tables retain source-shaped data before standardisation.
-- ---------------------------------------------------------------------------
IF OBJECT_ID(N'stg.CustomerSource', N'U') IS NULL
BEGIN
    CREATE TABLE stg.CustomerSource
    (
        SourceCustomerID  VARCHAR(30)  NOT NULL,
        FullName          NVARCHAR(150) NOT NULL,
        EmailAddress      VARCHAR(254) NULL,
        DateOfBirth       DATE NULL,
        CustomerSegment   VARCHAR(30) NULL,
        SourceUpdatedAt   DATETIME2(0) NOT NULL,
        LoadDts           DATETIME2(0) NOT NULL
            CONSTRAINT DF_CustomerSource_LoadDts DEFAULT SYSUTCDATETIME()
    );
END;
GO

IF OBJECT_ID(N'stg.LoanSource', N'U') IS NULL
BEGIN
    CREATE TABLE stg.LoanSource
    (
        SourceLoanID      VARCHAR(30) NOT NULL,
        SourceCustomerID  VARCHAR(30) NOT NULL,
        LoanType          VARCHAR(30) NOT NULL,
        CurrencyCode      CHAR(3) NOT NULL,
        PrincipalAmount   DECIMAL(18,2) NOT NULL,
        OutstandingAmount DECIMAL(18,2) NOT NULL,
        InterestRate      DECIMAL(7,4) NOT NULL,
        LoanStatus        VARCHAR(20) NOT NULL,
        OriginationDate   DATE NOT NULL,
        MaturityDate      DATE NULL,
        SourceUpdatedAt   DATETIME2(0) NOT NULL,
        LoadDts           DATETIME2(0) NOT NULL
            CONSTRAINT DF_LoanSource_LoadDts DEFAULT SYSUTCDATETIME()
    );
END;
GO

-- ---------------------------------------------------------------------------
-- 4. CORE MODEL
-- ---------------------------------------------------------------------------
IF OBJECT_ID(N'core.Customer', N'U') IS NULL
BEGIN
    CREATE TABLE core.Customer
    (
        CustomerKey       INT IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_Customer PRIMARY KEY,
        SourceCustomerID  VARCHAR(30) NOT NULL,
        FullName          NVARCHAR(150) NOT NULL,
        EmailAddress      VARCHAR(254) NULL,
        DateOfBirth       DATE NULL,
        CustomerSegment   VARCHAR(30) NULL,
        CreatedAt         DATETIME2(0) NOT NULL
            CONSTRAINT DF_Customer_CreatedAt DEFAULT SYSUTCDATETIME(),
        CONSTRAINT UQ_Customer_SourceCustomerID UNIQUE (SourceCustomerID)
    );
END;
GO

IF OBJECT_ID(N'core.Loan', N'U') IS NULL
BEGIN
    CREATE TABLE core.Loan
    (
        LoanKey             INT IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_Loan PRIMARY KEY,
        SourceLoanID        VARCHAR(30) NOT NULL,
        CustomerKey         INT NOT NULL,
        LoanType            VARCHAR(30) NOT NULL,
        CurrencyCode        CHAR(3) NOT NULL,
        PrincipalAmount     DECIMAL(18,2) NOT NULL,
        OutstandingAmount   DECIMAL(18,2) NOT NULL,
        InterestRate        DECIMAL(7,4) NOT NULL,
        LoanStatus          VARCHAR(20) NOT NULL,
        OriginationDate     DATE NOT NULL,
        MaturityDate        DATE NULL,
        CreatedAt           DATETIME2(0) NOT NULL
            CONSTRAINT DF_Loan_CreatedAt DEFAULT SYSUTCDATETIME(),
        CONSTRAINT UQ_Loan_SourceLoanID UNIQUE (SourceLoanID),
        CONSTRAINT FK_Loan_Customer FOREIGN KEY (CustomerKey)
            REFERENCES core.Customer(CustomerKey),
        CONSTRAINT CK_Loan_Principal CHECK (PrincipalAmount >= 0),
        CONSTRAINT CK_Loan_Outstanding CHECK
            (OutstandingAmount >= 0 AND OutstandingAmount <= PrincipalAmount),
        CONSTRAINT CK_Loan_InterestRate CHECK (InterestRate >= 0),
        CONSTRAINT CK_Loan_Dates CHECK
            (MaturityDate IS NULL OR MaturityDate >= OriginationDate)
    );
END;
GO

-- SCD Type 2 customer dimension: a new row is inserted when tracked attributes
-- change. Exactly one current version should exist per source customer.
IF OBJECT_ID(N'mart.DimCustomer', N'U') IS NULL
BEGIN
    CREATE TABLE mart.DimCustomer
    (
        CustomerDimKey    INT IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_DimCustomer PRIMARY KEY,
        SourceCustomerID  VARCHAR(30) NOT NULL,
        FullName          NVARCHAR(150) NOT NULL,
        EmailAddress      VARCHAR(254) NULL,
        CustomerSegment   VARCHAR(30) NULL,
        EffectiveFrom     DATETIME2(0) NOT NULL,
        EffectiveTo       DATETIME2(0) NOT NULL,
        IsCurrent         BIT NOT NULL,
        RecordHash        VARBINARY(32) NOT NULL,
        CONSTRAINT CK_DimCustomer_EffectiveDates
            CHECK (EffectiveTo > EffectiveFrom)
    );

    CREATE UNIQUE INDEX UX_DimCustomer_Current
        ON mart.DimCustomer(SourceCustomerID)
        WHERE IsCurrent = 1;
END;
GO

IF OBJECT_ID(N'mart.FactLoanSnapshot', N'U') IS NULL
BEGIN
    CREATE TABLE mart.FactLoanSnapshot
    (
        SnapshotDate      DATE NOT NULL,
        LoanKey           INT NOT NULL,
        CustomerKey       INT NOT NULL,
        CurrencyCode      CHAR(3) NOT NULL,
        PrincipalAmount   DECIMAL(18,2) NOT NULL,
        OutstandingAmount DECIMAL(18,2) NOT NULL,
        LoanStatus        VARCHAR(20) NOT NULL,
        LoadDts           DATETIME2(0) NOT NULL
            CONSTRAINT DF_FactLoanSnapshot_LoadDts DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FactLoanSnapshot
            PRIMARY KEY (SnapshotDate, LoanKey),
        CONSTRAINT FK_FactLoanSnapshot_Loan FOREIGN KEY (LoanKey)
            REFERENCES core.Loan(LoanKey),
        CONSTRAINT FK_FactLoanSnapshot_Customer FOREIGN KEY (CustomerKey)
            REFERENCES core.Customer(CustomerKey),
        CONSTRAINT CK_FactLoanSnapshot_Amounts CHECK
            (PrincipalAmount >= 0 AND OutstandingAmount >= 0
             AND OutstandingAmount <= PrincipalAmount)
    );
END;
GO

-- ---------------------------------------------------------------------------
-- 5. SYNTHETIC SOURCE DATA
-- ---------------------------------------------------------------------------
INSERT INTO stg.CustomerSource
    (SourceCustomerID, FullName, EmailAddress, DateOfBirth,
     CustomerSegment, SourceUpdatedAt)
VALUES
    ('CUST-1001', N'Aarav Sharma', 'aarav.sharma@example.test',
     '1988-04-12', 'RETAIL', '2026-12-01T09:00:00'),
    ('CUST-1002', N'Maya Iyer', 'maya.iyer@example.test',
     '1991-09-23', 'PREMIUM', '2026-12-01T09:15:00'),
    ('CUST-1003', N'Kabir Rao', 'kabir.rao@example.test',
     '1985-02-08', 'RETAIL', '2026-12-01T09:30:00');

INSERT INTO stg.LoanSource
    (SourceLoanID, SourceCustomerID, LoanType, CurrencyCode,
     PrincipalAmount, OutstandingAmount, InterestRate, LoanStatus,
     OriginationDate, MaturityDate, SourceUpdatedAt)
VALUES
    ('LN-5001', 'CUST-1001', 'HOUSING', 'INR',
     6500000.00, 5900000.00, 8.2500, 'ACTIVE',
     '2022-06-15', '2042-06-15', '2026-12-01T10:00:00'),
    ('LN-5002', 'CUST-1002', 'PERSONAL', 'INR',
     800000.00, 420000.00, 11.5000, 'ACTIVE',
     '2024-03-10', '2029-03-10', '2026-12-01T10:10:00'),
    ('LN-5003', 'CUST-1003', 'VEHICLE', 'INR',
     1200000.00, 0.00, 9.1000, 'CLOSED',
     '2020-01-20', '2025-01-20', '2026-12-01T10:20:00');
GO

-- ---------------------------------------------------------------------------
-- 6. LOAD STAGING DATA INTO CORE TABLES
--    NOT EXISTS makes this load safe to rerun for the same source IDs.
-- ---------------------------------------------------------------------------
INSERT INTO core.Customer
    (SourceCustomerID, FullName, EmailAddress, DateOfBirth, CustomerSegment)
SELECT s.SourceCustomerID, s.FullName, s.EmailAddress,
       s.DateOfBirth, s.CustomerSegment
FROM stg.CustomerSource AS s
WHERE NOT EXISTS
(
    SELECT 1
    FROM core.Customer AS c
    WHERE c.SourceCustomerID = s.SourceCustomerID
);

INSERT INTO core.Loan
    (SourceLoanID, CustomerKey, LoanType, CurrencyCode,
     PrincipalAmount, OutstandingAmount, InterestRate, LoanStatus,
     OriginationDate, MaturityDate)
SELECT s.SourceLoanID, c.CustomerKey, s.LoanType, s.CurrencyCode,
       s.PrincipalAmount, s.OutstandingAmount, s.InterestRate,
       s.LoanStatus, s.OriginationDate, s.MaturityDate
FROM stg.LoanSource AS s
INNER JOIN core.Customer AS c
    ON c.SourceCustomerID = s.SourceCustomerID
WHERE NOT EXISTS
(
    SELECT 1
    FROM core.Loan AS l
    WHERE l.SourceLoanID = s.SourceLoanID
);
GO

-- ---------------------------------------------------------------------------
-- 7. SCD TYPE 2 LOAD
--    Hash comparison detects changes in tracked descriptive attributes.
--    Existing current versions are expired; changed versions are inserted.
-- ---------------------------------------------------------------------------
DECLARE @LoadDts DATETIME2(0) = SYSUTCDATETIME();

;WITH SourceRows AS
(
    SELECT
        s.SourceCustomerID,
        s.FullName,
        s.EmailAddress,
        s.CustomerSegment,
        HASHBYTES
        (
            'SHA2_256',
            CONCAT(
                UPPER(LTRIM(RTRIM(s.FullName))), '|',
                LOWER(LTRIM(RTRIM(COALESCE(s.EmailAddress, '')))), '|',
                UPPER(LTRIM(RTRIM(COALESCE(s.CustomerSegment, ''))))
            )
        ) AS RecordHash
    FROM stg.CustomerSource AS s
),
ChangedRows AS
(
    SELECT src.*
    FROM SourceRows AS src
    LEFT JOIN mart.DimCustomer AS tgt
        ON tgt.SourceCustomerID = src.SourceCustomerID
       AND tgt.IsCurrent = 1
    WHERE tgt.SourceCustomerID IS NULL
       OR tgt.RecordHash <> src.RecordHash
)
UPDATE tgt
SET
    tgt.EffectiveTo = DATEADD(SECOND, -1, @LoadDts),
    tgt.IsCurrent = 0
FROM mart.DimCustomer AS tgt
INNER JOIN ChangedRows AS ch
    ON ch.SourceCustomerID = tgt.SourceCustomerID
WHERE tgt.IsCurrent = 1;

;WITH SourceRows AS
(
    SELECT
        s.SourceCustomerID,
        s.FullName,
        s.EmailAddress,
        s.CustomerSegment,
        HASHBYTES
        (
            'SHA2_256',
            CONCAT(
                UPPER(LTRIM(RTRIM(s.FullName))), '|',
                LOWER(LTRIM(RTRIM(COALESCE(s.EmailAddress, '')))), '|',
                UPPER(LTRIM(RTRIM(COALESCE(s.CustomerSegment, ''))))
            )
        ) AS RecordHash
    FROM stg.CustomerSource AS s
)
INSERT INTO mart.DimCustomer
    (SourceCustomerID, FullName, EmailAddress, CustomerSegment,
     EffectiveFrom, EffectiveTo, IsCurrent, RecordHash)
SELECT
    src.SourceCustomerID,
    src.FullName,
    src.EmailAddress,
    src.CustomerSegment,
    @LoadDts,
    CONVERT(DATETIME2(0), '9999-12-31T23:59:59'),
    1,
    src.RecordHash
FROM SourceRows AS src
LEFT JOIN mart.DimCustomer AS tgt
    ON tgt.SourceCustomerID = src.SourceCustomerID
   AND tgt.IsCurrent = 1
WHERE tgt.SourceCustomerID IS NULL;
GO

-- ---------------------------------------------------------------------------
-- 8. MONTHLY / DAILY SNAPSHOT EXAMPLE
--    This example takes a snapshot for the current date.
-- ---------------------------------------------------------------------------
DECLARE @SnapshotDate DATE = CONVERT(DATE, GETDATE());

INSERT INTO mart.FactLoanSnapshot
    (SnapshotDate, LoanKey, CustomerKey, CurrencyCode,
     PrincipalAmount, OutstandingAmount, LoanStatus)
SELECT
    @SnapshotDate,
    l.LoanKey,
    l.CustomerKey,
    l.CurrencyCode,
    l.PrincipalAmount,
    l.OutstandingAmount,
    l.LoanStatus
FROM core.Loan AS l
WHERE NOT EXISTS
(
    SELECT 1
    FROM mart.FactLoanSnapshot AS f
    WHERE f.SnapshotDate = @SnapshotDate
      AND f.LoanKey = l.LoanKey
);
GO

-- ---------------------------------------------------------------------------
-- 9. DATA QUALITY CHECKS
-- ---------------------------------------------------------------------------

-- 9.1 Duplicate source customer IDs in staging
SELECT SourceCustomerID, COUNT(*) AS RecordCount
FROM stg.CustomerSource
GROUP BY SourceCustomerID
HAVING COUNT(*) > 1;

-- 9.2 Loans with no matching customer
SELECT l.SourceLoanID, l.SourceCustomerID
FROM stg.LoanSource AS l
LEFT JOIN stg.CustomerSource AS c
    ON c.SourceCustomerID = l.SourceCustomerID
WHERE c.SourceCustomerID IS NULL;

-- 9.3 Invalid loan amount relationships
SELECT SourceLoanID, PrincipalAmount, OutstandingAmount
FROM stg.LoanSource
WHERE PrincipalAmount < 0
   OR OutstandingAmount < 0
   OR OutstandingAmount > PrincipalAmount;

-- 9.4 More than one current SCD2 record per customer
SELECT SourceCustomerID, COUNT(*) AS CurrentRecordCount
FROM mart.DimCustomer
WHERE IsCurrent = 1
GROUP BY SourceCustomerID
HAVING COUNT(*) > 1;

-- 9.5 Gaps or overlaps in SCD2 effective periods
WITH Versions AS
(
    SELECT
        SourceCustomerID,
        EffectiveFrom,
        EffectiveTo,
        LEAD(EffectiveFrom) OVER
            (PARTITION BY SourceCustomerID ORDER BY EffectiveFrom) AS NextEffectiveFrom
    FROM mart.DimCustomer
)
SELECT *
FROM Versions
WHERE NextEffectiveFrom IS NOT NULL
  AND EffectiveTo >= NextEffectiveFrom;

-- ---------------------------------------------------------------------------
-- 10. RECONCILIATION CHECKS
-- ---------------------------------------------------------------------------

-- Source versus core customer counts
SELECT
    (SELECT COUNT(DISTINCT SourceCustomerID)
     FROM stg.CustomerSource) AS SourceCustomerCount,
    (SELECT COUNT(*)
     FROM core.Customer) AS CoreCustomerCount;

-- Source versus core loan principal totals by currency
SELECT
    s.CurrencyCode,
    SUM(s.PrincipalAmount) AS SourcePrincipalAmount,
    c.CorePrincipalAmount
FROM stg.LoanSource AS s
INNER JOIN
(
    SELECT CurrencyCode, SUM(PrincipalAmount) AS CorePrincipalAmount
    FROM core.Loan
    GROUP BY CurrencyCode
) AS c
    ON c.CurrencyCode = s.CurrencyCode
GROUP BY s.CurrencyCode, c.CorePrincipalAmount;

-- ---------------------------------------------------------------------------
-- 11. BUSINESS / REPORTING QUERIES
-- ---------------------------------------------------------------------------

-- 11.1 Loan portfolio summary
SELECT
    LoanType,
    CurrencyCode,
    LoanStatus,
    COUNT(*) AS LoanCount,
    SUM(PrincipalAmount) AS TotalPrincipal,
    SUM(OutstandingAmount) AS TotalOutstanding
FROM core.Loan
GROUP BY LoanType, CurrencyCode, LoanStatus
ORDER BY LoanType, LoanStatus;

-- 11.2 Customer-level exposure
SELECT
    c.SourceCustomerID,
    c.FullName,
    COUNT(l.LoanKey) AS NumberOfLoans,
    SUM(l.OutstandingAmount) AS TotalOutstanding
FROM core.Customer AS c
LEFT JOIN core.Loan AS l
    ON l.CustomerKey = c.CustomerKey
GROUP BY c.SourceCustomerID, c.FullName
ORDER BY TotalOutstanding DESC;

-- 11.3 Active loans ranked by outstanding balance
SELECT
    SourceLoanID,
    LoanType,
    OutstandingAmount,
    DENSE_RANK() OVER (ORDER BY OutstandingAmount DESC) AS ExposureRank
FROM core.Loan
WHERE LoanStatus = 'ACTIVE';

-- 11.4 Current customer dimension records
SELECT
    SourceCustomerID,
    FullName,
    CustomerSegment,
    EffectiveFrom,
    EffectiveTo
FROM mart.DimCustomer
WHERE IsCurrent = 1
ORDER BY SourceCustomerID;

-- 11.5 Snapshot trend by date and currency
SELECT
    SnapshotDate,
    CurrencyCode,
    COUNT(*) AS LoanCount,
    SUM(OutstandingAmount) AS TotalOutstanding
FROM mart.FactLoanSnapshot
GROUP BY SnapshotDate, CurrencyCode
ORDER BY SnapshotDate, CurrencyCode;
GO

/*
===============================================================================
SUGGESTED EXTENSIONS
  1. Add a payment transaction fact table at transaction grain.
  2. Add SCD Type 1 handling for non-historical attributes.
  3. Add source-system and batch-control metadata.
  4. Add TRY/CATCH error handling and ETL audit logging.
  5. Add incremental watermark processing using SourceUpdatedAt.
  6. Add row-level security and dynamic data masking in a controlled test DB.
  7. Add indexes based on measured query plans and workload.
===============================================================================
*/
