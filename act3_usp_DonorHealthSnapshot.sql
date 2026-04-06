-- =============================================================================
-- FILE:    act3_usp_DonorHealthSnapshot.sql
-- AUTHOR:  Amilcar R. Waller | amilcarwaller.com
-- PURPOSE: SSRS dataset source for the daily Donor Systems Health dashboard
--
-- CONTEXT: Leadership should not need to run a query to know if systems are
--          working. This stored procedure powers a scheduled SSRS report
--          delivered to the Database Systems Manager's inbox every morning
--          at 7 AM. The report shows sync health, record counts, and errors
--          using green/yellow/red conditional formatting -- no SQL required.
--
-- DESIGN DECISIONS:
--
--   1. VARIABLES BEFORE SELECT:
--      All four KPI values are captured into local variables FIRST, then used
--      in both the report SELECT and the audit INSERT. This prevents read skew
--      -- a subtle bug where the audit log captures different numbers than the
--      report if any rows change between the two reads. One read, one truth.
--
--   2. AUDIT LOG:
--      Every execution archives its KPI snapshot to dbo.ReportAuditLog.
--      When someone asks "what did the sync look like three weeks ago?",
--      the answer is a single SELECT -- not a mystery.
--
--   3. SET NOCOUNT ON:
--      Suppresses row-count messages that SSRS interprets as additional
--      result sets, which can cause the report dataset to mis-parse.
--
-- USAGE:
--   EXEC dbo.usp_DonorHealthSnapshot                  -- today's snapshot
--   EXEC dbo.usp_DonorHealthSnapshot @ReportDate = '2025-03-15'  -- historical
--
-- SCHEDULE: SQL Agent job, daily at 06:55 AM (5 min before report delivery).
-- =============================================================================

CREATE PROCEDURE dbo.usp_DonorHealthSnapshot
    @ReportDate DATE = NULL     -- defaults to today; pass a date for historical re-runs
AS
BEGIN
    SET NOCOUNT ON;

    -- Default to today if no date provided.
    SET @ReportDate = ISNULL(@ReportDate, CAST(GETDATE() AS DATE));


    -- =========================================================================
    -- STEP 1: Capture all KPI values into variables.
    --
    -- Each metric gets its own SELECT to keep the logic readable and debuggable.
    -- All four variables are populated before any output is produced, ensuring
    -- the report and the audit log always reflect the exact same numbers.
    -- =========================================================================
    DECLARE
        @StudioActive       INT,
        @HubSpotSynced      INT,
        @MinutesSinceSync   INT,
        @ErrorsToday        INT;

    SELECT @StudioActive     = COUNT(*)
    FROM   dbo.StudioDonors
    WHERE  IsActive = 1;

    SELECT @HubSpotSynced    = COUNT(*)
    FROM   dbo.HubSpotMirrorCache
    WHERE  IsActive = 1;

    SELECT @MinutesSinceSync = DATEDIFF(MINUTE, MAX(SyncCompletedAt), GETDATE())
    FROM   dbo.IntegrationSyncLog
    WHERE  SyncStatus = 'SUCCESS';

    SELECT @ErrorsToday      = COUNT(*)
    FROM   dbo.IntegrationSyncLog
    WHERE  SyncStatus = 'ERROR'
      AND  CAST(SyncStartedAt AS DATE) = @ReportDate;


    -- =========================================================================
    -- STEP 2: Return KPI result set to SSRS.
    -- SSRS maps these column names to report fields and applies conditional
    -- formatting (green/yellow/red) based on thresholds configured in the
    -- report definition.
    -- =========================================================================
    SELECT
        @StudioActive       AS StudioActive,
        @HubSpotSynced      AS HubSpotSynced,
        @StudioActive
            - @HubSpotSynced AS RecordVariance,
        @MinutesSinceSync   AS MinutesSinceLastSync,
        @ErrorsToday        AS ErrorsToday,
        @ReportDate         AS ReportDate,
        GETDATE()           AS GeneratedAt;


    -- =========================================================================
    -- STEP 3: Archive snapshot to audit log.
    -- Uses the same @variables as Step 2 -- no second read of the source tables.
    -- Historical snapshots are queryable with a simple WHERE ReportDate = '...'
    -- =========================================================================
    INSERT INTO dbo.ReportAuditLog
        (ReportName, SnapshotDate, MetricJSON)
    VALUES (
        'DonorHealthSnapshot',
        @ReportDate,
        JSON_OBJECT(
            'StudioActive'      : @StudioActive,
            'HubSpotSynced'     : @HubSpotSynced,
            'RecordVariance'    : @StudioActive - @HubSpotSynced,
            'MinutesSinceSync'  : @MinutesSinceSync,
            'ErrorsToday'       : @ErrorsToday
        )
    );

END;
GO


-- =============================================================================
-- SUPPORTING TABLE: dbo.ReportAuditLog
-- Create this table if it does not already exist.
-- =============================================================================
IF NOT EXISTS (
    SELECT 1
    FROM   sys.tables
    WHERE  name = 'ReportAuditLog'
      AND  schema_id = SCHEMA_ID('dbo')
)
BEGIN
    CREATE TABLE dbo.ReportAuditLog (
        AuditID       INT           IDENTITY(1,1)   PRIMARY KEY,
        ReportName    NVARCHAR(100) NOT NULL,
        SnapshotDate  DATE          NOT NULL,
        MetricJSON    NVARCHAR(MAX) NOT NULL,
        CreatedAt     DATETIME      NOT NULL DEFAULT GETDATE()
    );
END;
GO
