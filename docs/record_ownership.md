# Record ownership and sharing

Added 2026-11-16, supervisor exception and notifications added 2026-12-01. Applies to four kinds of record: **inspections**, **maintenance jobs**, **jobs (work orders)** and **schedule tasks**.

## The rule

The person who **creates** a record keeps every privilege on it. Everyone else in the company can **view** it but cannot change it, except:

- **Admins** (there is no separate superadmin) can always change it.
- People the creator or an admin has **shared that one record with** (sharing is per record, to named people).
- For jobs and schedule tasks, the person it is **assigned to** counts as shared: they have to be able to work what they were given. Inspections and maintenance jobs have no such rule (the app does not store an assignee for them).
- **Supervisors, schedule tasks only:** a supervisor can reassign or reschedule a task they did not create, and the creator is told (see below). They cannot delete it.
- **Legacy records** (see below).

Apart from that one exception, supervisors and dispatchers get **no** extra editing right on other people's records. Share the record with them, or make them admins. This is enforced in both the app and the database (row level security); the database is the real gate, the app just opens the record as "View only" so nobody types into something that cannot be saved.

Role and permission rules still apply on top: an apprentice who may edit a record still cannot sign off or delete it, per-person permission overrides still work, and deleting an inspection still needs admin or dispatcher (maintenance: admin, supervisor or dispatcher) **and** edit access. Schedule tasks: any member with edit access.

Child rows follow their parent: parts used, attachments, the maintenance detail record, nameplate and test intervals, and job material lines can only be changed by someone who may change the job or inspection they belong to. Reading stays open.

## Supervisors and schedule tasks

Added by `20261201100000_supervisor_reschedule.sql`. The update rule on `schedule_tasks` is `can_reschedule_task`: the ownership rule above, **or** any active supervisor of the company. Deleting still needs the ownership rule, and inspections, maintenance jobs and jobs are unchanged. Dispatchers are not included.

When the assignee, date or time of a task is changed by someone other than its creator, the database writes a message to the creator's inbox (`user_notifications`): "Your task was changed", then for example "Sam assigned it to Alex and moved it to Dec 04, 2026 09:00 UTC: Generator check". The app shows it under the bell on the dashboard, with an unread count. The inbox is read when the app opens and every 3 minutes; it is not a push notification. A person can read and clear only their own messages, and nothing but the read mark can be changed.

**In the app:** on someone else's task a supervisor still sees the "View only" banner, with the line "As a supervisor you can still reassign or reschedule this task. Its creator will be notified." under it, and gets the Assign / Reassign and Reschedule buttons (`RecordAccess.canReschedule`, which mirrors the database rule). Mark completed, Cancel and Delete stay hidden. Reschedule is offered only on a cancelled task, for everyone, so the date of a live task cannot be moved from the app yet.

## Viewing inspections made on another device

Inspections are not downloaded in bulk. **Find inspections** (the search button on the Inspections list) searches the company's inspections in the cloud by site, technician or address and by date range, 30 at a time. Opening a result downloads that one inspection and keeps it on the device; the ownership rule then decides whether it opens for editing or "View only".

## Legacy records

Everything that exists today has no creator recorded (`created_by` is empty). Those records stay editable by everyone who could edit them before, so nothing stops working on the day the migrations run. The app shows "No owner recorded" with an admin-only **Set owner**; once an owner is set the rule above applies. Editing a legacy record never gives the editor ownership.

Backfill (best effort, never guessed): work orders took their creator from the database's own "created" history entry. Inspections and maintenance jobs have nothing reliable on file (the last-editor column is not the creator), and schedule tasks store no creator, so those start as legacy.

## Using it

- **Share access** (creator or admin): on the record, "Share access" opens a list of team members to add or remove. Needs a connection ("Connect to the internet to share this."). The list of shares is cached on the device so edit access is judged offline.
- **Set owner** (admin, legacy records only): needs a connection.
- A record you cannot change opens read only with the banner "View only. Created by Sam. Ask them or an admin to share it with you." and no Save, Complete, Delete, Assign, Reschedule or signature buttons.

## Sync behaviour

New records are stamped with the creator on the device and again by the database, which ignores any value a device sends and never lets an edit change the owner. If a queued edit is refused because access was lost (database error 42501), the sync centre shows **"Not saved: you no longer have edit access to this record"**, the item is not retried, and the rest of the queue carries on. The local copy stays visible; the next refresh of jobs and tasks takes the server's version in its place so no phantom edit lingers. A refused delete returns no error from the server (the row simply is not removed), so it reappears on the next refresh.

## SQL

Run in order: `20261116100000_record_ownership.sql`, then `20261116110000_record_ownership_policies.sql`, then `20261201100000_supervisor_reschedule.sql`. The second stops, changing nothing, if it finds another update, delete or all policy on these tables (permissive policies add up, so a leftover one would let people edit around the rule). Then run `supabase/manual/test_record_ownership.sql` in the SQL editor: it creates its own throwaway company and users, checks the rules for owner, other member, admin, shared person, assignee, dispatcher, supervisor and an outsider on all four tables and their children, plus the supervisor reschedule rule, the creator notification and that an inbox is private (these need the third file), and rolls everything back; the run ends with an error whose text is the pass/fail report.

**Legacy hand-made policies.** The live database carried older `FOR ALL` policies that no migration ever recorded: `maintenance_attachments_write`, `maintenance_parts_write` (on `maintenance_parts_used`), `maintenance_records_write`, `nameplate_write` (on `nameplate_data`) and `intervals_write` (on `test_intervals`). Their exact definitions were never saved. The policies migration drops them and replaces them with read / insert / update / delete policies that follow the parent record. Rolling back restores company-wide `*_all` policies, not those exact originals.

Not changed: stock ledger policies (`inventory_movements`), so someone allowed to issue stock can still issue it to a job someone else owns; the storage bucket policy (files); `project_tasks` and `form_responses`.

## Where it lives in the code

`lib/modules/permissions/domain/record_access.dart` (the rule, mirrors `can_edit_record`), `lib/modules/permissions/presenter/record_access_providers.dart` (shares cache, names, `recordAccessProvider`), `lib/modules/permissions/presenter/record_access_widgets.dart` (banner, Share access and Set owner sheets, read-only scope), `lib/core/services/sync/permission_denied.dart` (refused-edit handling), `lib/modules/notifications/` (inbox and bell), `lib/modules/inspections/presenter/pages/inspection_cloud_search_page.dart` (Find inspections).
