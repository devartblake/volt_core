# Changelog

All notable changes to Volt Core, newest first. The version number format and
when to change it are described in [docs/release_versioning.md](docs/release_versioning.md).
Add a line under **Unreleased** with every change worth telling a user about;
`python -I tool/bump_version.py` moves those lines under the new version.

## [Unreleased]

### Added

- In-app updates (Android): the app checks for a newer build, shows an update icon on the dashboard and an "App updates" row in Settings ("Check" / "Install"), downloads the file, verifies its SHA-256 and hands it to Android's installer (one tap to confirm; data on the device is kept). Builds are published by pushing a tag `vX.Y.Z`, signed with the permanent release key, to a private Supabase bucket with the public GitHub release as the fallback. Needs `20261201110000_app_releases.sql`; a tablet running a debug build needs one uninstall and reinstall first (`docs/app_updates.md`)
- Find inspections: a search button on the Inspections list looks up the company's inspections in the cloud by site, technician or address and by date range. Results are short summaries; the full inspection is downloaded and kept on the device only when it is opened, so a device no longer has to hold every inspection (needs a connection)
- Notifications bell on the dashboard with an unread count and an inbox. First use: the creator of a schedule task is told when someone else reassigns or moves it ("Your task was changed"). Checked when the app opens and every 3 minutes; not a push notification. Needs `20261201100000_supervisor_reschedule.sql`
- Record ownership: the person who creates an inspection, maintenance job, job (work order) or schedule task keeps full access to it; everyone else in the company can view it but not change it. Admins can always change it, and the creator or an admin can "Share access" with named people for that one record. Assigned jobs and tasks can be worked by whoever they are assigned to. A record opens "View only" with a banner ("Created by Sam. Ask them or an admin to share it with you."). Existing records have no owner recorded and stay editable by everyone until an admin sets one ("Set owner"). Needs `20261116100000_record_ownership.sql` then `20261116110000_record_ownership_policies.sql`
- Sync centre: an edit the server refuses because you no longer have edit access shows "Not saved: you no longer have edit access to this record" and is not retried
- Admins see a "Parts cost" row (total, parts count, "N not priced", tap for the lines) under Parts & Materials on an inspection or maintenance record once parts have been issued to it. Admin only by role (not a permission override); not added to PDFs
- Settings, Notifications: admins, supervisors and dispatchers can switch off the daily summary email ("Email me the daily summary"; needs a connection; run `20261115100000_digest_opt_out.sql`)
- Division names now show under each technician's name in the Assign technician sheet and on the dashboard's "Who is on what today" card
- Admins can override what one person may do: Technicians, Permissions. Each of 13 permissions (sign off work, delete records, manage inventory, assign schedule and more) is Role default, Allow or Deny; the app enforces it, database access still follows the role
- A person can belong to more than one division (pick several on Technicians and in the Invite sheet; Settings, Account lists them all)
- New Apprentice role: works like a technician but cannot sign off, complete or delete work (signatures, Job Completed, Complete, Mark completed, deleting records and reports); shows "A technician or supervisor needs to sign this off."
- Divisions: admins keep a company list (Admin settings, Divisions) and give each person any number; shown on Technicians, in the Invite sheet and under Settings, Account
- Admin audit log: who deleted or changed inspections, prices, vendors, orders, stock adjustments and team roles
- Admins see the parts cost of each job (at the last price paid) on Job Needs
- Admins can invite new users by email
- Nightly retention cleanup and daily summary email (server functions)

### Changed

- A scheduled or pending task can be moved to a new date and time with "Reschedule task" on the task page (before, only a cancelled task could). It keeps its status; a cancelled task still goes back to scheduled
- The Assign / Reassign button on the Schedule page (list, Day, Week and every Month layout) now shows only on tasks you may change: ones you created, ones assigned to or shared with you, and every task for a supervisor or admin. Before, it showed on every task and the save was refused
- A long site code no longer overflows its chip in the Month daily agenda layout
- Supervisors can reassign or reschedule a schedule task they did not create (the database allows it; they still cannot delete it or edit anyone else's inspections, maintenance jobs or jobs). The task page shows them Assign / Reassign and Reschedule with a note that the creator will be notified; the creator gets an in-app notification. Dispatchers keep the ownership rule. Needs `20261201100000_supervisor_reschedule.sql`
- Release builds are signed with a permanent key instead of the debug key (local builds through `android/key.properties`, CI through GitHub secrets)
- Supervisors and dispatchers can no longer edit other people's inspections, maintenance jobs, jobs or tasks just because of their role; share the record with them or make them admins
- The job form's dropdowns no longer overflow at large text sizes
- New Core Ring logo and navy/grey/white colour theme, with matching light and dark modes (`docs/branding.md`)
- PDF footer shows the A&S Electric company logo (pale, on the navy band) before the company name; PDFs do not use the app logo
- New app icon and splash screen

## [0.9.0] - 2026-11-08

### Added
- Generator Fleet Readiness dashboard: which generators are ready, due soon, need attention or are not ready, with reasons, charts, filters, bulk scheduling and CSV / PDF export.
- Inventory: parts catalog, stock grouped by manufacturer, spreadsheet import with cleaning, vendors and prices, purchase orders, truck stock and transfers, movements and usage reports, part photos and descriptions, parts barcode scan.
- Technician profile edit proposals with a Parts approvals page for reviewers.
- Schedule day / week / month views, technician filter and assign; Documents hub with undo and multi-select; sync centre, offline banner and "Not uploaded yet" badges.
- Inspections: finish rule (checklist at least 50% plus the five required parts), filter presets, swipe actions, density toggle.
- Vehicle inspections now upload to the cloud.
- The app shows its real version in Settings and About.

### Changed
- Settings regrouped; login page rebuilt with validation; signature pads use a theme-independent paper surface.
- Inspections can be deleted by admins and dispatchers only.
- Every share, export, print and email action reports failures in plain language.

### Fixed
- Large uploads no longer stop after about 100 queued changes.
- Unassigning a task now clears the assignee in the cloud.

