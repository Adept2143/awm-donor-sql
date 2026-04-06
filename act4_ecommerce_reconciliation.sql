-- =============================================================================
-- FILE:    act4_ecommerce_reconciliation.sql
-- AUTHOR:  Amilcar R. Waller | amilcarwaller.com
-- PURPOSE: Daily reconciliation across AWM's digital commerce and video
--          platform ecosystem: WooCommerce, Studio Enterprise, and the
--          Gospel Truth Network (GTN) entitlement system.
--
-- CONTEXT: AWM operates a multi-platform digital ecosystem:
--   - WooCommerce storefront (books, teaching materials, digital products)
--   - Studio Enterprise (donor CRM -- should reflect all transactions)
--   - Gospel Truth Network (video streaming -- requires entitlement records)
--   - HubSpot (marketing CRM -- should reflect engagement and purchases)
--
--   When a supporter completes a purchase, data must flow correctly into
--   ALL downstream systems. Integration failures are silent by default --
--   no error fires, no alert triggers. The supporter simply can't access
--   content they paid for, or stewardship staff make decisions without
--   knowing a major purchase happened.
--
-- THIS QUERY surfaces three failure categories every morning:
--   1. WooCommerce orders with no matching Studio transaction (revenue posted
--      but not reflected in the donor record -- stewardship data is wrong)
--   2. Subscriptions with no GTN entitlement (supporter paid but is locked out)
--   3. Entitlements that exist but are inactive (access silently blocked)
--
-- SCHEDULE: SQL Agent job, daily at 06:50 AM.
--           Output feeds the Act III SSRS dashboard eCommerce/Video section.
--           Configure email alert if any row returns a non-OK status.
--
-- ROLLING WINDOW: 48 hours (catches both same-day and prior-day failures).
--                 Adjust DATEADD interval based on AWM's SLA requirements.
-- =============================================================================


-- =============================================================================
-- PART 1: ECOMMERCE & ENTITLEMENT RECONCILIATION
-- =============================================================================
SELECT
    o.OrderID,
    o.CustomerEmail,
    o.OrderTotal,
    o.OrderDate,
    o.ProductName,
    o.ProductSKU,
    o.SubscriptionType,         -- NULL for one-time purchases, populated for GTN subs

    -- -------------------------------------------------------------------------
    -- STUDIO RECONCILIATION
    -- Match on normalized email + order date + amount within $1.00 tolerance.
    -- Loose amount match handles minor rounding differences between systems.
    -- -------------------------------------------------------------------------
    CASE
        WHEN s.TransactionID IS NULL
        THEN 'MISSING — order not posted to Studio'
        WHEN ABS(o.OrderTotal - s.TransactionAmount) > 0.01
        THEN 'AMOUNT MISMATCH — review required'
        ELSE 'OK'
    END                         AS StudioReconciliationStatus,

    s.TransactionID             AS Studio_TransactionID,
    s.TransactionAmount         AS Studio_Amount,

    -- -------------------------------------------------------------------------
    -- GTN ENTITLEMENT STATUS
    -- Only evaluated for subscription-type products. One-time purchases
    -- (physical products, digital downloads) do not require entitlements.
    -- -------------------------------------------------------------------------
    CASE
        WHEN o.SubscriptionType IS NULL
        THEN 'N/A — not a subscription product'
        WHEN e.EntitlementID IS NULL
        THEN 'ENTITLEMENT MISSING — subscriber is locked out'
        WHEN e.EntitlementStatus != 'ACTIVE'
        THEN 'ENTITLEMENT INACTIVE — access is blocked (Status: ' + e.EntitlementStatus + ')'
        ELSE 'OK'
    END                         AS GTNEntitlementStatus,

    e.EntitlementID             AS GTN_EntitlementID,
    e.EntitlementStatus         AS GTN_Status,
    e.EntitlementExpiryDate     AS GTN_ExpiryDate

FROM
    dbo.WooCommerceOrders       o

    -- LEFT JOIN preserves all WooCommerce orders even when Studio has no match.
    -- This is intentional -- missing joins are the failure we're detecting.
    LEFT JOIN dbo.StudioTransactions s
        ON  LOWER(TRIM(o.CustomerEmail)) = LOWER(TRIM(s.DonorEmail))
        AND CAST(o.OrderDate AS DATE)    = CAST(s.TransactionDate AS DATE)
        AND ABS(o.OrderTotal - s.TransactionAmount) < 1.00  -- $1 tolerance

    LEFT JOIN dbo.GTNEntitlements e
        ON  LOWER(TRIM(o.CustomerEmail)) = LOWER(TRIM(e.SubscriberEmail))
        AND o.ProductSKU                 = e.ContentSKU

WHERE
    -- Rolling 48-hour window to catch same-day and prior-day failures.
    o.OrderDate    >= DATEADD(DAY, -2, GETDATE())

    -- Only evaluate completed orders. Pending/cancelled orders are excluded.
    AND o.OrderStatus = 'completed'

    -- Only return rows with at least one problem -- clean rows are not
    -- actionable and would clutter the daily action list.
    AND (
        s.TransactionID    IS NULL                      -- missing from Studio
        OR ABS(o.OrderTotal - ISNULL(s.TransactionAmount, 0)) > 0.01  -- amount mismatch
        OR (o.SubscriptionType IS NOT NULL
            AND (e.EntitlementID IS NULL                -- entitlement not provisioned
              OR e.EntitlementStatus != 'ACTIVE'))       -- entitlement blocked
    )

ORDER BY
    o.OrderDate DESC;
GO


-- =============================================================================
-- PART 2: GTN ENGAGEMENT SYNC PREP
--
-- PURPOSE: Surface donors with significant GTN engagement whose HubSpot
--          contact record has not been updated with engagement metrics.
--          These donors should receive personalized follow-up based on the
--          content they are actively consuming.
--
-- NOTE:    The actual write to HubSpot is handled by the integration middleware
--          (Zapier/Make/custom API). This query identifies the candidates and
--          prepares the engagement summary for the ETL payload.
-- =============================================================================
SELECT
    e.SubscriberEmail,
    d.DonorID,
    d.FirstName,
    d.LastName,

    -- Engagement summary metrics to be written to HubSpot contact properties.
    COUNT(DISTINCT v.ContentID)         AS UniqueContentItemsWatched,
    SUM(v.WatchMinutes)                 AS TotalWatchMinutes,
    MAX(v.LastWatchedAt)                AS MostRecentEngagement,
    AVG(v.CompletionPct)                AS AvgContentCompletionPct,

    -- Flag donors whose HubSpot engagement score is stale (not updated in 7 days).
    CASE
        WHEN h.LastEngagementSyncAt IS NULL
        THEN 'NEVER SYNCED — priority update'
        WHEN DATEDIFF(DAY, h.LastEngagementSyncAt, GETDATE()) > 7
        THEN 'STALE — last synced ' + CAST(DATEDIFF(DAY, h.LastEngagementSyncAt, GETDATE()) AS VARCHAR) + ' days ago'
        ELSE 'CURRENT'
    END                                 AS HubSpotSyncStatus

FROM
    dbo.GTNEntitlements             e
    JOIN  dbo.GTNViewingHistory     v   ON e.SubscriberEmail = v.SubscriberEmail
    JOIN  dbo.StudioDonors          d   ON LOWER(TRIM(e.SubscriberEmail)) = LOWER(TRIM(d.Email))
    LEFT JOIN dbo.HubSpotMirrorCache h  ON d.DonorID = h.DonorID

WHERE
    e.EntitlementStatus = 'ACTIVE'
    AND v.LastWatchedAt >= DATEADD(DAY, -30, GETDATE())  -- active in last 30 days

GROUP BY
    e.SubscriberEmail,
    d.DonorID,
    d.FirstName,
    d.LastName,
    h.LastEngagementSyncAt

HAVING
    -- Only surface donors with meaningful engagement (10+ minutes watched).
    SUM(v.WatchMinutes) >= 10
    AND (
        h.LastEngagementSyncAt IS NULL
        OR DATEDIFF(DAY, h.LastEngagementSyncAt, GETDATE()) > 7
    )

ORDER BY
    TotalWatchMinutes DESC;
GO
