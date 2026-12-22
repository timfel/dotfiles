---
name: openproject-time-logging
description: Gather real work evidence (OpenProject meetings, created work packages, GitHub pull-request reviews/comments, existing time entries) and propose weekly time entries. Use when asked what meetings I was in, which work packages I created/updated, which PRs I reviewed/opened, what I worked on with agent-shell, or for time logging/timesheet/"log my week". Reads everything, proposes a per-day breakdown, and only writes after explicit approval.
---

# OpenProject time logging (personal)

Reconstruct what actually happened in a date range, then propose hours. The value is in the
evidence and the judgement about where hours belong — not in typing numbers into the API.

## Non-negotiable rules

1. **Never change anything without asking first.** Gathering is read-only. A proposal is not
   permission to write. Wait for an explicit "log this", "yes, do it", "use these numbers" for
   the exact entries, then create them. If the user edits the proposal, that edited version is
   what is approved — nothing else.
2. **Never delete anything** in this flow: not time entries, not work packages, not comments,
   not PR threads, not branches. If something looks wrong, duplicated, or was created by
   mistake, **report it** with its id and a copy/paste command the user can run, and move on.
   "It looks like a duplicate, here is the id" is the correct output. Deleting is the user's call.
3. Do not create new work packages, comments, or meetings unless asked in that moment.
4. Prefer `PUT`-free reads while exploring. A validation probe must not be able to write:
   if unsure whether an endpoint is read-only, do not call it.
5. When writing is approved, verify afterwards by reading back the entries and summing hours per
   day. Report ids and totals. Never claim success from a tool response alone (see API notes).

## Identity and context

- OpenProject and Github user: find out via `gh` binary, active OpenProject mcp, and `who`
- "This week and the last" = current Mon–Fri and previous Mon–Fri. Compute from today's date;
  note the day the user still has left.
- You can figure out the API token from the MCP config.

## Gather (all read-only)

**Existing time entries** — MCP `search_time_entries` with `user_id: 100412`,
`spent_since` / `spent_until` (one week at a time; results are capped at 40 per page). Also
fetch the previous week: it shows the user's logging habits and reveals gaps.

**Meetings** — the MCP has no meetings tool. Use APIv3: `GET /api/v3/meetings` has **no date or
participant filter**. Paginate `sortBy=[["startTime","asc"]]` with `pageSize=100` using the
**`offset=`** query param (it is the page number; `page=` is silently ignored and returns page 1
forever) to reach the wanted range, then `GET /api/v3/meetings/{id}` per candidate and keep
meetings where `_embedded.participants` (or `invitees`, or `author`) contains user `100412`.
~100–140 meetings per two weeks, so only fetch details for the in-range slice. Recurring meetings
usually have **no subject/name** — judge by time slot and participation.

**Work packages created** — `GET /api/v3/work_packages` with
`filters=[{"author":{"operator":"=","values":["100412"]}}]` and `sortBy=[["createdAt","desc"]]`.
Adding a second filter (e.g. `createdAt` or `type`) often fails with "Multiple field constraints
have been violated" — filter dates client-side instead. List elements carry `displayId` (not
`identifier`) and **no `_embedded.status`**; fetch `GET /api/v3/work_packages/{id}` per candidate
for the status. Same quirk on `time_entries` list elements.

**Agent shell** — Emacs' `agent-shell` creates `.agent-shell/transcripts` directories and worktrees
under the repository root where it is used, so recursively searching for those under the openproject
repo (usually the CWD) and reading heads and tails can surface work packages that were looked into.

**Pull requests** — `gh` is authenticated. Build a candidate list, then per PR fetch reviews,
review comments, issue comments and the timeline:

```bash
gh api -X GET search/issues -f q='repo:opf/openproject is:pr involves:$GITHUB_USERNAME updated:2026-11-29..2026-12-12' --jq '.items[].number'
gh api repos/opf/openproject/pulls/<n>/reviews          # my APPROVED / CHANGES_REQUESTED = a real review
gh api repos/opf/openproject/pulls/<n>/comments         # inline review comments
gh api repos/opf/openproject/issues/<n>/comments        # drive-by issue comments
gh api repos/opf/openproject/issues/<n>/timeline        # review_requested with requested_reviewer == timfel
```

Keep the distinction: **requested reviewer + real approval** vs **drive-by comment**.

**Local evidence** — `git log --all --author=Felgentreff --since=…`, `git for-each-ref
--sort=-committerdate`, `git reflog`, plus `~/dev` mtimes and especially anything modified
under `.agent-shell/transcript` folders beneath `~/dev`. Useful for days with no GitHub
trace (investigation, spikes, local comparisons).

Resolve display ids (SD-82, AA-263, OP-20992, TF-75) to work package ids before proposing, and
check the status: closed packages are a bad place to log.

## How to decide where hours go

- Catch-all ticket: something like **TF-75** (`77434`, project *Tim Felgentreff*) — "Meetings,
  organization, pull request reviews". Meetings and organisation go here, and it is what gets
  topped up to 8 hours with a comment describing the leftovers.
- Log time on a work package **only for work I actually did myself**.
- Drive-by PR comments are **not** logged on the PR's package; they get a line in the catch-all
  comment. A proper review I was asked for may get a small amount on that package.
- Target: at least 8 hours per working day. Days off get no top-up — do not "fix" a day off
  that has little or no time on it.
- Gaps in the evidence (e.g. a meeting on the calendar but no logged time the previous week)
  are worth **flagging**, not silently filling.

Then present a per-day table: hours, work package (display id + subject), activity, comment.
Say which numbers are inferred from weak evidence. Ask before writing.

## Writing (only after explicit approval)

**MCP `create_time_entry` does not work** ("Project can't be blank" / "not writable", whatever
shape you pass). Use the REST API directly with this exact shape — flat body, `_links`, **no
`timeEntry` wrapper** (ignored → 422 blank-field errors), **no `user` link** (read-only → 422);
project is derived from the entity:

```bash
post() { curl -s -o /tmp/te.json -w '%{http_code}\n' -X POST -H "Authorization: $T" \
  -H 'Content-Type: application/json' https://community.openproject.org/api/v3/time_entries -d "$1"; }
L(){ echo "\"_links\":{\"entity\":{\"href\":\"/api/v3/work_packages/$1\"},\"activity\":{\"href\":\"/api/v3/time_entries/activities/$2\"}}"; }
post "{\"hours\":\"PT1H15M\",\"spentOn\":\"2026-12-18\",\"comment\":{\"raw\":\"...\"},$(L 85079 9)}"
```

201 = created. A 422/500 persists nothing (verified), so a failed probe is safe; but never POST
the same valid payload twice.

**Some MCP tools silently no-op**: they return `isError: false` and an empty
payload and do nothing. Double check with a read afterwards.

- Activities: Development `9`, Coordination `19`, Testing `14`, Specification `18`,
  Design `8`, Organisation `21`, Code Review `65` (drive-by PR reviews). (`time_entries/activities/{id}`
  works for lookups; there is no index endpoint.)
- Verifying via REST: `GET /api/v3/time_entries` returns **all users'** entries and a `spentOn`
  range filter fails ("Filters Date is not set to one of the allowed values") — filter client-side
  or use MCP `search_time_entries` with `user_id` for the read-back.
- `hours` is ISO-8601 duration: `PT45M`, `PT2H30M`, `PT1H30M`.
- Do not POST twice "to check the shape": that creates a real duplicate, and per rule 2 the fix
  is to report it, not delete it. If a duplicate is created during a probe, say so immediately.
- Verify with a read-back. When summing durations, parse hours **and** minutes (`PT2H30M` is not
  120 minutes).

## Reporting afterwards

Per-day totals for the whole span, the ids created, and anything still odd: over/under 8 hours,
untouched days off, closed packages, last week's gaps.
