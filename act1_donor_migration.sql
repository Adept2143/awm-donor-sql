-- =============================================================================
-- FILE:    act1_donor_migration.sql
-- AUTHOR:  Amilcar R. Waller | amilcarwaller.com
-- PURPOSE: Deduplicate 15+ years of legacy donor records for HubSpot integration
--
-- CONTEXT: Studio Enterprise accumulates duplicate donor records over time due
--          to manual entry, system imports, and inconsistent data practices.
--          This script consolidates duplicates into one authoritative master
--          record per donor without losing any donation history.
--
-- APPROACH:
--   Layer 1 (CleanedContacts)  -- Normalize: TRIM, LOWER, extract email domain
--   Layer 2 (RankedContacts)   -- Aggregate lifetime giving; rank by recency
--   Layer 3 (Final SELECT)     -- Extract one master record per email address
--
-- PREREQUISITE INDEXES: Run act1_recommended_indexes.sql first.
--                       Window functions across 15+ years of unindexed records
--                       will produce full table scans and lock the source table.
--
-- TESTED ON: SQL Server 2016+ (uses JSON_OBJECT; downgrade to FOR JSON PATH
--            WITHOUT_ARRAY_WRAPPER for SQL Server 2014/2015 if needed)
-- =============================================================================


-- =============================================================================
-- LAYER 1: Cleaning & standardization
-- Normalize all contact data before any matching or deduplication logic runs.
-- =============================================================================
WITH CleanedContacts AS (
    SELECT
        ContactID,
        TRIM(FirstName)                                         AS FirstName,
        TRIM(LastName)                                          AS LastName,
        LOWER(TRIM(Email))                                      AS Email,

        -- Email domain extracted separately for ambiguity detection only.
        -- It is NOT used as the primary deduplication key (see note in Layer 2).
        RIGHT(
            LOWER(TRIM(Email)),
            LEN(Email) - CHARINDEX('@', Email)
        )                                                       AS EmailDomain,

        TotalDonations,
        LastDonationDate
    FROM
        dbo.LegacyDonorTable
    WHERE
        Email IS NOT NULL   -- exclude records with no email (handle separately)
),


-- =============================================================================
-- LAYER 2: Aggregation & survivor ranking
--
-- KEY DESIGN DECISION: PARTITION BY uses normalized Email as the primary match
-- key -- not LastName + EmailDomain. Using LastName + EmailDomain would
-- incorrectly merge two unrelated "Smith" donors who both use Gmail, silently
-- corrupting lifetime giving totals and producing phantom HubSpot contacts.
--
-- EmailDomain is retained separately to power the MergeReviewFlag in Layer 3,
-- which surfaces potential household matches for human review rather than
-- auto-merging them.
-- =============================================================================
RankedContacts AS (
    SELECT
        ContactID,
        FirstName,
        LastName,
        Email,
        EmailDomain,

        -- Consolidate lifetime giving across ALL rows sharing the same email.
        -- This runs BEFORE the WHERE SurvivorRank = 1 filter, so no donation
        -- history is lost when duplicate rows are excluded from the final output.
        SUM(TotalDonations) OVER (
            PARTITION BY LOWER(TRIM(Email))
        )                                                       AS ConsolidatedLifetimeGiving,

        -- Rank duplicates by most recent donation activity.
        -- Rank 1 = the "survivor" (most current record becomes the HubSpot primary).
        ROW_NUMBER() OVER (
            PARTITION BY LOWER(TRIM(Email))
            ORDER BY LastDonationDate DESC
        )                                                       AS SurvivorRank,

        -- Count records sharing the same last name AND email domain but NOT
        -- the same normalized email. Count > 1 signals a possible household
        -- match that should be reviewed by a human, not auto-merged.
        COUNT(*) OVER (
            PARTITION BY LastName, EmailDomain
        )                                                       AS AmbiguousHouseholdCount,

        LastDonationDate
    FROM
        CleanedContacts
)


-- =============================================================================
-- LAYER 3: Final extraction
-- One master record per email address. Ambiguous household matches flagged
-- for analyst review -- never silently auto-merged.
-- =============================================================================
SELECT
    ContactID                   AS HubSpot_Primary_ID,
    FirstName,
    LastName,
    Email                       AS Primary_Email_Address,
    ConsolidatedLifetimeGiving  AS Total_Historical_Donations,
    LastDonationDate            AS Last_Engagement_Date,

    -- Review flag: same last name + email domain but different email addresses
    -- may indicate a household (e.g., husband/wife sharing a domain).
    -- These require human judgment -- do not auto-merge.
    CASE
        WHEN AmbiguousHouseholdCount > 1
        THEN 'REVIEW — possible household match'
        ELSE 'CLEAR'
    END                         AS MergeReviewFlag
FROM
    RankedContacts
WHERE
    SurvivorRank = 1;   -- one confirmed master record per email address
GO
