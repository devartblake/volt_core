# Remaining tasks

Last updated 2026-12-21 (covers commits up to 2026-12-01). Sections I and J bring in the open work recorded in the other docs, so this is the one list to work from. This lists what is still open, who owns it, and the decisions already made. Detail lives in the design docs linked from [README.md](README.md). A tour of the screens is in [app_tour.md](app_tour.md).

## Decisions recorded

| Topic | Decision |
|---|---|
| Inspection "finished" | Counted as finished only when the **post-inspection checklist is at least 50% complete** and the **Parts & Materials list has a part number for each of: air filter, fuel filter, oil or lube filter, coolant filter, battery**. Saving a draft is always allowed. |
| Deleting inspections | **Admins and dispatchers** only (supervisors and technicians cannot). |
| Vehicle inspection reads | Restricted: managers (admin, supervisor, dispatcher), the inspector, or the vehicle's assigned user. |
| Part names | The part "name" is a free-text **description**. Part photos are wanted in the part bottom sheet. |
| Apprentice role | A technician who **cannot sign off or delete work**. Same screens and stock access as a technician. Enforced in the app only. |
| Divisions | A **company-defined list** managed by admins; any user can be in **more than one**; a label only (no data restriction). |
| Permission overrides | Per user, per named permission: Role default / Allow / Deny. **App-side only for now**; database rules stay role-based. User and permission management, the audit log and admin settings are never overridable. |
| Zapier / BusyBusy | On hold until BusyBusy answers what its API and Zapier actions allow (see section C). |
| Microsoft Teams / SharePoint | Possible through Microsoft Graph, but **not planned** for now. |
| Record ownership | The creator and admins change a record; everyone else views it; sharing is per record, to named people. **Supervisors** may also reassign or reschedule a schedule task they did not create (not delete it), and the creator is told in the app. Dispatchers get no exception. |
| Inspections on a device | A device keeps only the inspections made or opened on it. Others are found with the cloud search and downloaded when opened. |
| Release | Releases are built by GitHub from a tag `vX.Y.Z`, signed with the permanent key, and offered to tablets through in-app updates (Supabase private storage first, public GitHub release as the fallback). `pubspec.yaml` still says **0.9.0+1**; **no release has been tagged yet**. Release build numbers are `100 + workflow run number`. |
| Leaked-password protection | Owner: you. |

## A. Needs you now

| Task | Why |
|---|---|
| **Redeploy `invite-user`** | The live copy rejects the apprentice role and several divisions. The repo version is tested (27 tests). Deploy it from the dashboard (Edge Functions, `invite-user`, paste `index.ts`, `plan.ts`, `validate.ts`, `cors.ts`, Verify JWT **on**), or reconnect Supabase to the assistant and ask for a redeploy. |
| **Check the receipt disclaimer** | The five liability clauses were typed from a photo of the paper form. Compare them with the original before anyone signs (every signature is given against this text). Also confirm the disclaimer seed landed: `select version, published_at from fleet_disclaimers;` should return version 1. The depot seed is confirmed ("Brooklyn Yard"). |
| **Leaked-password protection** | Turn it on in Supabase Auth, and rotate the two passwords that appeared in an earlier chat. |
| **Cron functions** | Set the `CRON_SECRET` secret and the `SMTP_*` secrets (the digest needs them). Run `retention-cleanup` as a **dry run** first: by default it deletes every completed maintenance job (and its files) older than the retention policy. Then schedule both using the SQL in `supabase/functions/README.md`. Nothing is scheduled today. |
| **Invite emails** | In Supabase Auth, allow the redirect address (URL Configuration) and set up custom SMTP (the built-in sender is heavily limited). Invited people must open the emailed link and set a password. |
| **Back up the signing key** | The folder `voltcore-release-key` (keystore and `key.properties`) exists on one computer only. If it is lost, no tablet can be updated in place again. Copy it to a password manager or an encrypted drive. See [app_updates.md](app_updates.md). |
| **Turn on in-app updates** | 1. Run `20261201110000_app_releases.sql`. 2. Add the GitHub Actions secret `SUPABASE_SERVICE_ROLE_KEY` (without it a release goes to GitHub only). 3. Publish the first release: `git tag v0.9.1` and push the tag. 4. Move each tablet off the debug build once: **sync first**, uninstall, install the release APK, sign in again. |
| **Add your users** | After `invite-user` is redeployed (or via Admin > Technicians > Add member for people who have signed in once). Create the divisions first. |

## B. SQL state

All files below have been run and verified unless noted. The four marked **to run** could not be checked against the live database when this page was updated (Supabase was not connected), so confirm their state before running them.

| File | What it does | State |
|---|---|---|
| `20261110100000` to `20261110130000` | Inspection delete policy, part images, housekeeping policies and indexes, two follow-up indexes | applied and verified |
| `20261111100000_po_numbers.sql` | Server-assigned purchase order numbers (`PO-0001`); new orders show "Number pending" until they sync | applied |
| `20261111110000_approve_profile_change.sql` | Approving a generator profile change in one server step | applied |
| `20261111120000_stale_write_guard.sql` | Older edits to six tables are skipped instead of overwriting newer ones (2-minute grace) | applied |
| `20261112100000_audit_log.sql`, `20261112110000_job_costs.sql` | Admin-only audit log with triggers; job parts-cost functions | applied |
| `20261113100000_apprentice_role.sql`, `20261113110000_divisions.sql` | The `apprentice` role value; divisions table and `division_id` on members | applied and verified |
| `20261114100000_member_permission_overrides.sql`, `20261114110000_member_divisions.sql` | Per-user permission overrides; several divisions per user | applied (tables confirmed) |
| `20261115100000_digest_opt_out.sql` | `user_profiles.daily_digest_opt_out` for the Settings "Email me the daily summary" switch (no policy change) | **to run** |
| `20261116100000_record_ownership.sql` | **Run 1st of 2.** Owner column (`created_by`) on inspections, maintenance jobs, work orders, schedule tasks; owner trigger; `record_shares`; `can_edit_record` and friends; `set_record_owner`; `company_member_names`. Changes nothing for users by itself | **to run** |
| `20261116110000_record_ownership_policies.sql` | **Run 2nd.** Update and delete policies on those four tables and their child tables now ask `can_edit_record`. Drops five hand-made `FOR ALL` policies found on the live database (see [record_ownership.md](record_ownership.md)). Stops without changing anything if any other update / delete policy is found. Then run `supabase/manual/test_record_ownership.sql` (ends with an error that is the report) | **to run** |
| `20261201100000_supervisor_reschedule.sql` | **Run after both ownership files.** `can_reschedule_task` (ownership rule, or any active supervisor) replaces the update policy on `schedule_tasks`; new `user_notifications` inbox (own rows only, only `read_at` can change); trigger that tells a task's creator when someone else changes its assignee, date or time. `test_record_ownership.sql` now checks these too | **to run** |
| `20261201110000_app_releases.sql` | `app_releases` table and the private `app-releases` storage bucket for in-app updates (signed-in users read; only the release workflow writes) | **to run** |
| `20260825200000_vehicle_asset_checks.sql` | Fleet depots, disclaimers, signed asset receipts and lines, work order links | applied (tables confirmed); seeds run (depot confirmed) |

Edge Functions: `invite-user` (needs redeploy, see A), `retention-cleanup` and `daily-digest` are deployed (dry-run by default, return 401 without credentials). The deployed copies are comment-stripped and import shared code from `./_shared/`; the repo files are authoritative. A command-line deploy would realign them.

## C. Your other tasks

- **Stock and pricing data.** All imported parts show 0 on hand. Enter opening counts, minimums, vendors and prices.
- **Unimported spreadsheet data.** You are working on it. Three generators (Q313, Q680, Q419) have no make, model or serial, so they have no parts list yet. Ask for an import when the data is ready.
- **Part descriptions.** Replace the generic names (or run the cleanup action first).
- **BusyBusy.** Ask: is there a public API with write access? Which Zapier triggers and actions exist? Which plan is needed? Then decide which data flows each way.
- **Technician sign-in for testing.** Fill in the technician entries in `dev_credentials.local.json` (git-ignored), and add an apprentice entry to test the sign-off limits.

## D. Test on the tablet (never run on real data)

- **Server rules:** create a purchase order (number should change from "Number pending" to `PO-####` after sync), approve a generator profile change, edit the same record from two devices (stale-write guard), check the audit log page after a few changes, and view job cost on Job Needs.
- **New screens:** fleet asset receipt end to end (header, scroll-to-end disclaimer, driver signature, dispatch counter-signature, missing tool alert, PDF); Permissions screen; Divisions manager and multi-select; apprentice limits (no signature pads, no completing or deleting).
- **Earlier unviewed screens:** Orders, Locations and transfers, Movements and usage report, Parts approvals, schedule Day / Week, equipment two-pane, Documents hub, signature pads in dark mode.
- **Record ownership (after both migrations):** with two accounts, create an inspection / maintenance job / job / task on one, open it on the other (banner "View only", nothing editable), share it from the first (Share access), confirm the second can now edit, and that an admin can always edit. Check an old record shows "No owner recorded" for the admin and Set owner works. Edit offline as the second user after the share is removed and look for "Not saved: you no longer have edit access" in the sync centre.
- **Vehicle inspections:** save one real vehicle inspection to prove the upload end to end.
- **Supervisor reschedule (after `20261201100000`):** as a supervisor, reassign a task created by someone else with Assign on the Schedule page (moving the date needs the task detail page fix in section F); the creator should see the bell count go up and "Your task was changed" in the inbox within 3 minutes. Confirm a dispatcher is still refused and a supervisor cannot delete the task.
- **Find inspections:** on a second device, open Inspections, tap the search button, search by site, technician and date range, open a result (it downloads, then shows the phone icon). Check it opens "View only" when someone else created it.
- **In-app update (after the first tagged release):** on a tablet running a release build, the update icon appears on the dashboard; Settings, App updates, Install; Android asks once to allow "Install unknown apps"; data is still there afterwards.
- **First run after the merge:** the app now asks for camera, photo and location permissions.

## E. Features not started

The roadmap phases (electrical template packs, estimates, customer portal, more verticals, staged retention enforcement) and the dedicated backend proposal are in section J.

1. **Compliance calendar**: weekly, monthly and annual recurring checks for emergency generators with reminders. Confirm intervals against NFPA 110 and your contracts first.
2. **Run-hour or date maintenance triggers.**
3. **Remote monitoring**: needs controller data and hardware; not recommended unless customers ask.
4. **BusyBusy integration**: blocked on section C.
5. **Push notifications.** The app now has an in-app inbox (bell on the dashboard, checked every 3 minutes while the app is open), used so far only for task changes. Real push (a message when the app is closed) and a missing-tools message are not built.
6. ~~**Job cost in reports**~~ Done: admin-only "Parts cost" row on inspection and maintenance records and on Job Needs. Deliberately not in PDFs (no export options UI, and PDFs are emailed or shared automatically); add an admin-only "Include parts cost" toggle first if wanted.

Done since the last update: Generator Fleet Readiness, analytics graphs, brand theme and logos, versioning, PDF footer, server-assigned PO numbers, atomic profile approval, stale-write guard, audit log, job cost on Job Needs and on inspection and maintenance records (admin only), invite by email (function and Admin screen), retention cleanup and daily digest (deployed, dry-run), apprentice role, divisions, permission overrides, fleet phase 4 (signed asset receipts, site check-in, device permissions), division labels in schedule assignment, daily digest opt-out (Settings switch; needs the migration in section B), record ownership and per-record sharing, supervisor reassign / reschedule with a creator notification, the notifications inbox, cloud search for inspections, release signing, the release workflow and in-app updates.

## F. Known gaps in what is built

| Area | Gap |
|---|---|
| Record ownership | List rows do not yet show a "View only" marker. Parts issued to a job that someone else owns are still allowed (stock ledger untouched). |
| Supervisor reschedule | The database lets a supervisor reassign or move someone else's task, but the **task detail page still hides Assign and Reschedule** for them (it asks `canEdit`; `canReschedule` exists in `record_access_providers.dart` and is not used yet). Today a supervisor can only reassign, using the Assign button on the Schedule page (`schedule_page.dart`), which is not hidden from anyone: a dispatcher or technician can still tap it on someone else's task and the save is refused. Changing the date of someone else's task has no working button yet. The notification gives the new time in UTC, not local time. |
| Notifications | Polled, not pushed; only one kind of message (task changed); tapping a message does not open the task; opening the inbox marks everything read. |
| Inspections on a device | Another person's inspection reaches a device only through Find inspections (needs a connection). A downloaded copy is not refreshed if the original changes later. The search page is not a named route. |
| In-app updates | Android only, and never silent. Nothing is published yet. The `mandatory` column is reserved and not enforced. The public GitHub release lets anyone download the APK (it contains the public Supabase URL and publishable key, no passwords). |
| Permissions | Overrides and the apprentice limits are **app-side only**. An Allow on something the database refuses for that role (for example manage inventory for a technician) shows the buttons and the write fails. Fleet override also changes whether a user sees all vehicles or only their own. |
| Stale-write guard | Skips a stale update silently. A device clock more than 2 minutes off can still lose edits. Not yet checked live that a skipped upsert returns success to the app's queue. |
| Truck stock | "Own truck first" is enforced in the app only. |
| Mark used | Removing an item already marked used does not reverse its stock; changing the quantity afterwards does not update the ledger; work orders have no Mark used. |
| Purchase orders | No adding a line after creation; share is text only, no PDF. A receive done before the order syncs stores the provisional `NEW-xxxx` number in the stock note. |
| Profile approvals | Approving now needs a connection ("Connect to approve"); rejecting still works offline. |
| Retention cleanup | Report PDFs are only cleaned while there is a single company (paths carry no company). The app has no "archive" step, so completed jobs count as archived. |
| Daily digest | Inspections "next due" is estimated as last inspection plus 365 days (the app does not store a due date). |
| Vehicle inspections | A second device sees the record but its signature and photo file paths point at the first device's files. |
| Fleet receipts | Disclaimer wording unverified (see A). `pod install` has never run for iOS. Play Store Data Safety needs a location entry. |
| Admin overview | Shows 29 inspections (records) while lists and Analytics show 25 (one per site). Consider relabelling. |
| Login | Dev sign-in code in `auth_controller.dart` is gated only by the build flag. |
| Settings | Keeps an "Advanced" group outside the five planned groups. |
| Android app name | The label under the icon reads "voltcore"; probably should read "Volt Core". |
| Generator Fleet Readiness | Load-test dates are inferred from inspections with the load bank switch on; borough only for `Q_` and `X_` site codes; saved filter presets not built; filters remembered for the session only. |
| Documents / inspections history | Not paged; the Documents hub and inspections lists load everything. |
| Screenshots | `docs/images/app/` still shows customer site addresses on a few screens (names, emails, phones and plates are covered). |

## G. Security and performance review (Supabase advisors, 2026-11-10)

**Security**
- *Leaked password protection disabled*: yours (see A).
- *14 functions marked "SECURITY DEFINER" that signed-in users can call*: mostly the policy helpers, which is intended. Candidates to review for removal of `EXECUTE`: `admin_lookup_user_by_email`, `get_tech_dashboard_stats`, `publish_form_template_revision`, `save_form_template_draft`, `storage_job_id`, `storage_tenant_id`. Check each against the app first.
- Two overlapping insert policies on `inspections`. Worth tidying.
- ~~*`inspections_update` allows any tenant member to update any inspection*~~ Replaced by the record ownership policies once `20261116110000` is run.
- New tables added since (audit log, divisions, overrides, receipts, `record_shares`, `user_notifications`, `app_releases`) have not been through the advisors. Run them once.

**Performance**
- *Fixed:* four policies re-evaluating `auth.uid()` per row, a duplicate select policy, and 17 unindexed foreign keys on the tables we added.
- *Left alone:* about 40 more unindexed foreign keys, 148 "multiple permissive policies" warnings on older tables, and 65 unused indexes (drop only after real usage data exists).
- `profile_change_requests` still has two UPDATE policies (review and withdraw).

## H. Housekeeping

- **Release workflow** (`.github/workflows/release.yml`) runs on a tag `vX.Y.Z` with the same Flutter pin as CI. It passes its own build number, so the `+N` in `pubspec.yaml` is not what a released APK carries (see [release_versioning.md](release_versioning.md)).
- **CI** is pinned to Flutter 3.47.2 (CI had picked up stable 3.50.0, which deprecates `material.dart` and failed analyze on about 300 untouched files). Moving to 3.50 later means switching imports to `package:material_ui` across the project and bumping the pin.
- **Older tables:** see [database_tables.md](database_tables.md). Four unused tables are safe to drop before real users (take a backup first); `technicians` and `role_assignments` stay until the admin code stops reading them.
- Not committed on purpose: `.mcp.json` (your change) and `assets/Shop Steward Procurement Tracker.xlsx` (business data).
- Everything else is on GitHub (`main`), last commit 2026-12-01, CI green. PR #78 (fleet phase 4) is merged. There are no tags or releases yet.

## I. Phase 3 generator template pilot: done

The on-device pilot of the template-driven generator inspection and maintenance forms (readiness, offline and restart recovery, completion lock, PDF, sync, revision lock, PDF comparison with the legacy report, rollback) was reported complete by the owner on 2026-12-21. The steps are in [phase3_pilot_certification_runbook.md](phase3_pilot_certification_runbook.md). What follows from it:

| Task | Why |
|---|---|
| **Add the signoff details to issue #77** | The issue was closed on 2026-12-21. It still lacks the date of the run, the commit that was tested and who ran it, so the certification has no full record yet. |
| **Decide when the template forms become the default** | The forms are still behind `VOLTCORE_GENERATOR_TEMPLATE_PILOT`, off in normal and release builds. The legacy forms stay as the rollback path until you switch. |
| **Phase 4 can begin** | The roadmap held the first electrical template packs until this signoff (section J). |

## J. From the other docs

**Small code items**

| Item | Source |
|---|---|
| `/tech-dashboard` is still a route that nothing navigates to. Remove the route, its constants, its `route_roles` entry and the page, or wire it into the navigation. | [routing_audit.md](routing_audit.md) |
| `test/inspections/pdf_export_test.dart` is flaky inside the full suite (a temp directory is removed while the sync queue writes); it passes alone. | [ui_ux_revamp_plan.md](ui_ux_revamp_plan.md) |
| The Signatures section builds a `ListTile` inside a coloured box, which Flutter flags in debug. | [ui_ux_revamp_plan.md](ui_ux_revamp_plan.md) |
| The swipe-right schedule action on inspections has no widget test. | [ui_ux_revamp_plan.md](ui_ux_revamp_plan.md) |
| Page transitions, Generator Fleet Readiness and Analytics have not been seen on a real device (add to the tablet pass in section D). | [ui_ux_revamp_plan.md](ui_ux_revamp_plan.md) |
| The upload queue drains only on a connectivity change or a new save; consider `workmanager` for periodic drains. | [offline_sync_and_backup.md](offline_sync_and_backup.md) |
| Replacing or removing a part photo leaves the old file in storage. | [materials_and_inventory_design.md](materials_and_inventory_design.md) |

**Decisions wanted**

| Question | Source |
|---|---|
| Is a retention period needed for signed fleet asset receipts? None is enforced today. | [fleet_and_vehicle_assets_plan.md](fleet_and_vehicle_assets_plan.md) section 9 |
| Is real push notification (FCM, APNs, device tokens, store disclosure) worth building? See also E5. | [fleet_and_vehicle_assets_plan.md](fleet_and_vehicle_assets_plan.md) section 9 |
| Replace Supabase with a dedicated .NET backend? This is a proposal with a 10-item first step; nothing is started. | [architecture/](architecture/VoltCore_Alpha_Beta_Readiness_and_Backend_Migration.md) |

**Roadmap, now that the pilot is done (none started)**

- **Phase 4 (next):** template packs for ATS / transfer switch, switchgear / panel / transformer, emergency lighting and exit signs.
- **Phase 5:** estimates and approvals, customer portal, reliability and service dashboards (parts and truck inventory is built).
- **Phase 6:** UPS, EV charging, energy storage and solar, selected facilities assets.
- **Staged retention enforcement:** eligibility engine, holds, dependency manifests, preview queue, dry-run disposition, grace period, certified purge with audit. Until then the deployed `retention-cleanup` stays in dry-run.

Detail: [voltcore_fieldops_roadmap.md](voltcore_fieldops_roadmap.md) and [voltcore_phase3_onward_and_retention_action_plan.md](voltcore_phase3_onward_and_retention_action_plan.md).
