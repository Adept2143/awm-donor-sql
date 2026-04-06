-- =============================================================================
-- FILE:    act1_recommended_indexes.sql
-- AUTHOR:  Amilcar R. Waller | amilcarwaller.com
-- PURPOSE: Index prerequisites for act1_donor_migration.sql
--
-- RUN THIS BEFORE the migration query in any production or staging environment.
--
-- REASON:  act1_donor_migration.sql uses window functions partitioned by Email
--          and ordered by LastDonationDate. Without supporting indexes, SQL
--          Server performs full table scans on every partition evaluation.
--          Against 15+ years of records this causes:
--            - Query runtimes measured in minutes rather than seconds
--            - Shared locks held on LegacyDonorTable for the duration
--            - Potential blocking of concurrent reads on the source table
--
-- VALIDATION: After creating indexes, re-run the migration query with
--             SET STATISTICS IO ON / SET STATISTICS TIME ON and confirm
--             the execution plan shows Index Seek (not Table Scan) on
--             LegacyDonorTable.
-- =============================================================================


-- =============================================================================
-- INDEX 1: Composite covering index
-- Supports:  PARTITION BY LOWER(TRIM(Email))
--            ORDER BY LastDonationDate DESC
-- INCLUDE:   All columns referenced in the SELECT list so the engine can
--            satisfy the query from the index alone (no key lookup needed).
-- =============================================================================
CREATE NONCLUSTERED INDEX IX_LegacyDonor_Email_Date
    ON dbo.LegacyDonorTable (Email, LastDonationDate DESC)
    INCLUDE (ContactID, FirstName, LastName, TotalDonations);
GO


-- =============================================================================
-- INDEX 2: Filtered index for the WHERE Email IS NOT NULL predicate
-- SQL Server can use this narrow filtered index to skip NULL email rows
-- entirely during the initial scan, reducing I/O before Layer 1 runs.
-- =============================================================================
CREATE NONCLUSTERED INDEX IX_LegacyDonor_EmailNotNull
    ON dbo.LegacyDonorTable (Email)
    WHERE Email IS NOT NULL;
GO


-- =============================================================================
-- VERIFICATION: Run after index creation.
-- Look for Index Seek on LegacyDonorTable in the execution plan.
-- Table Scan = indexes not being used; investigate statistics and index hints.
-- =============================================================================
SET STATISTICS IO ON;
SET STATISTICS TIME ON;
GO
