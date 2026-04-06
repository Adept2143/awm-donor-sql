# AWM Donor Systems — SQL Case Study

**Author:** Amilcar R. Waller | [amilcarwaller.com](https://amilcarwaller.com)  
**Role:** Donor Systems / Data Analyst — Andrew Wommack Ministries  
**Full case study:** [amilcarwaller.com/awm](https://amilcarwaller.com/awm)

---

## Overview

This repository contains the SQL scripts referenced in my technical case study for AWM's Donor Systems / Data Analyst role. Each file maps to one act of the case study and addresses a real operational challenge in AWM's Studio Enterprise → HubSpot integration and broader digital ecosystem.

All scripts are written for **SQL Server 2016+** (SSMS/T-SQL). Notes in each file indicate compatibility considerations for SQL Server 2014/2015 where relevant.

---

## Files

### Act I — The Extraction Enigma

**`act1_donor_migration.sql`**  
Deduplicates 15+ years of legacy donor records for clean integration with HubSpot. Uses CTEs and window functions (`ROW_NUMBER`, `SUM OVER`) to consolidate lifetime giving across duplicate rows, rank survivors by most recent activity, and flag ambiguous household matches for human review rather than auto-merging them.

**`act1_recommended_indexes.sql`**  
Index prerequisites for the migration query. Run this first in any production or staging environment. Without these indexes, window functions across large legacy datasets produce full table scans and lock the source table during execution.

---

### Act II — The Silent Break

**`act2_delta_sync_recovery.sql`**  
Two-part script covering: (1) safe recovery from a failed Studio → HubSpot sync using delta extraction from the last confirmed successful sync timestamp, and (2) a daily health monitor query that surfaces record count variance between systems before it becomes a data quality incident.

> **Architecture note:** For sync and migration scripts, HubSpot Private App tokens are preferred over OAuth. Private App tokens do not expire, eliminating the refresh token revocation risk that causes silent integration failures.

---

### Act III — The Visibility Gap

**`act3_usp_DonorHealthSnapshot.sql`**  
Stored procedure powering AWM's daily SSRS donor systems health dashboard. Captures four KPI values into variables first (preventing read skew between the report output and the audit log), returns a result set to SSRS, and archives every execution to `dbo.ReportAuditLog` for historical queryability. Includes the `CREATE TABLE` statement for the audit log if it doesn't exist.

---

### Act IV — The Blind Spot

**`act4_ecommerce_reconciliation.sql`**  
Two-part script covering AWM's broader digital commerce and video platform ecosystem: (1) daily reconciliation across WooCommerce orders, Studio Enterprise transactions, and Gospel Truth Network entitlements — surfacing any order where revenue was collected but the donor record wasn't updated or GTN access wasn't provisioned; (2) GTN engagement sync prep query that identifies active subscribers whose HubSpot contact properties haven't been updated with recent content engagement metrics.

---

## How to Use

1. Run `act1_recommended_indexes.sql` before any migration work
2. Run `act1_donor_migration.sql` to generate the deduplicated export
3. Deploy `act3_usp_DonorHealthSnapshot.sql` and schedule via SQL Agent
4. Schedule `act2_delta_sync_recovery.sql` (Part 2) and `act4_ecommerce_reconciliation.sql` (Part 1) as daily SQL Agent jobs
5. Connect `usp_DonorHealthSnapshot` as a dataset source in SSRS

---

## Contact

- **Website:** [amilcarwaller.com](https://amilcarwaller.com)  
- **LinkedIn:** [linkedin.com/in/abdulwaller](https://linkedin.com/in/abdulwaller)  
- **Schedule:** [calendly.com/amilcar-amilcarwaller/30min](https://calendly.com/amilcar-amilcarwaller/30min)
