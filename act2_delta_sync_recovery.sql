-- =============================================================================
-- FILE:    act2_delta_sync_recovery.sql
-- AUTHOR:  Amilcar R. Waller | amilcarwaller.com
-- PURPOSE: Safe recovery pattern for a failed Studio Enterprise → HubSpot sync
--          and proactive daily health monitoring to prevent silent recurrence.
--
-- CONTEXT: HubSpot OAuth refresh tokens can be silently revoked without warning
--          (caused by scope changes, security heuristics, or concurrent refresh
--          race conditions). When this happens the integration returns HTTP 401,
--          which middleware often swallows silently. The result: donor records
--          in HubSpot go stale for days with no alert fired.
--
-- ARCHITECTURE RECOMMENDATION:
--   For migration and scheduled sync scripts, use HubSpot Private App tokens
--   instead of OAuth. Private App tokens do not expire and eliminate refresh
--   token revocation risk entirely. Reserve OAuth only for marketplace-listed
--   integrations that require multi-account authorization.
--
-- CONTAINS:
--   Part 1 -- Delta sync recovery query (run once during incident response)
--   Part 2 -- Daily sync health monitor (schedule via SQL Agent)
-- =============================================================================


-- =============================================================================
-- PART 1: DELTA SYNC RECOVERY
--
-- PURPOSE: Extract only the records that changed during the outage window.
--          Never perform a full re-sync -- it risks overwriting intentional
--          manual edits made in HubSpot while the outage was undetected.
--
-- SAFE PATTERN:
--   1. Find the last confirmed successful sync timestamp from the audit log.
--   2. Pull only Studio records modified after that timestamp.
--   3. Compare against the HubSpot mirror cache to detect anomalies.
--   4. Flag records with unusual giving spikes for analyst review before push.
--   5. Process in ascending ModifiedDate order to preserve correct write order.
--
-- ASSUMPTION: dbo.IntegrationSyncLog is populated by the sync middleware.
--             If not present, create it -- this table is essential for audit
--             and recovery operations across all integration scenarios.
-- =============================================================================

DECLARE @LastGoodSync DATETIME;

-- Retrieve the most recent successful sync timestamp.
-- If this returns NULL, the sync has never completed successfully --
-- treat as a full initial load and coordinate with the DBA.
SELECT @LastGoodSync = MAX(SyncCompletedAt)
FROM   dbo.IntegrationSyncLog
WHERE  SyncStatus    = 'SUCCESS'
  AND  TargetSystem  = 'HubSpot';

-- Raise an informational message so the analyst knows the recovery window.
PRINT 'Recovering records modified after: ' + CAST(@LastGoodSync AS VARCHAR(30));
PRINT 'Current time: ' + CAST(GETDATE() AS VARCHAR(30));
GO

-- Extract changed records with an anomaly flag for analyst review.
-- Records flagged REVIEW_REQUIRED should be validated manually before
-- being pushed to HubSpot to prevent corrupt data reaching the CRM.
SELECT
    d.DonorID,
    d.FirstName,
    d.LastName,
    d.Email,
    d.Phone,
    d.MailingAddress,
    d.TotalLifetimeGiving,
    d.LastGiftDate,
    d.ModifiedDate,

    -- Flag records where lifetime giving increased by more than 50% since
    -- the last sync. Could indicate a legitimate major gift or a data entry
    -- error. Either way, human review before pushing to HubSpot is safer.
    CASE
        WHEN d.TotalLifetimeGiving > ISNULL(h.CachedLifetimeGiving, 0) * 1.5
        THEN 'REVIEW_REQUIRED — giving spike detected'
        ELSE 'CLEAR_TO_SYNC'
    END                             AS SyncApprovalStatus

FROM
    dbo.StudioDonors            d
    LEFT JOIN dbo.HubSpotMirrorCache h  ON d.DonorID = h.DonorID

WHERE
    d.ModifiedDate > @LastGoodSync

ORDER BY
    d.ModifiedDate ASC;  -- oldest first = correct write order to HubSpot
GO


-- =============================================================================
-- PART 2: DAILY SYNC HEALTH MONITOR
--
-- PURPOSE: Proactive daily reconciliation that surfaces sync drift before
--          it becomes a data quality incident or a support ticket.
--
-- SCHEDULE: Run via SQL Agent every morning before business hours.
--           Configure the job to email the Database Systems Manager if
--           SyncHealthStatus returns anything other than 'OK'.
--
-- THRESHOLDS (adjust based on AWM's daily record volume):
--   > 50 record variance  = ALERT  (investigate immediately)
--   > 10 record variance  = WARNING (monitor next cycle)
--   <= 10                 = OK
-- =============================================================================
SELECT
    s.RecordCount               AS Studio_Active_Donors,
    h.RecordCount               AS HubSpot_Contact_Count,
    s.RecordCount - h.RecordCount  AS Variance,
    GETDATE()                   AS CheckedAt,

    CASE
        WHEN ABS(s.RecordCount - h.RecordCount) > 50
        THEN 'ALERT — sync drift detected, investigate immediately'
        WHEN ABS(s.RecordCount - h.RecordCount) > 10
        THEN 'WARNING — minor variance, monitor next cycle'
        ELSE 'OK — systems in alignment'
    END                         AS SyncHealthStatus

FROM
    (SELECT COUNT(*) AS RecordCount
     FROM   dbo.StudioDonors
     WHERE  IsActive = 1)       s,

    (SELECT COUNT(*) AS RecordCount
     FROM   dbo.HubSpotMirrorCache
     WHERE  IsActive = 1)       h;
GO
