---
name: openproject-merged-prs
description: Audit recently merged GitHub pull requests against their linked OpenProject work packages — find which tickets are still open after the PR merged, enforce the `merged`-means-QA assignment rule (the developer unassigns themselves), and propose the correct follow-up status. Use for "check my merged PRs", "are my tickets closed", "which of my tickets still need work", "set these to merged/closed", PR/ ticket hygiene sweeps, and before release cut overs. Reads everything, proposes a per-ticket change list, and waits for explicit human approval before touching any ticket.
---

# OpenProject merged-PR / work-package hygiene

The value is in the **classification** (is this ticket actually done, or is the code merged but
unreleased?) and in the **links** the human clicks. Writing statuses is a separate, approved step.

## Non-negotiable rules

1. **Find out, then propose. Never modify a work package before explicit human approval.**
   "Check my merged PRs" and "these should be merged" are *investigation* requests. A proposal is
   not permission to write. Wait for an explicit "do it", "yes, close that one", "apply these"
   naming the exact ticket list, then write.
2. The human will often **modify** the proposal (different status, only some tickets, "I already
   did that one myself"). Apply only the modified list, and re-read the tickets before writing —
   they change under you: colleagues and the human edit them while you work.
3. **Never delete anything** (tickets, comments, relations, PR metadata). If something looks wrong
   or duplicated, report it with its id and a copy/paste command the human can run.
4. Prefer read-only calls while exploring. If you are unsure an endpoint is read-only, do not call
   it. Never probe a write "to check the shape".
5. After any approved write, **verify by reading back** status, %done and `updatedAt`. Never claim
   success from the tool response alone.

## Identity and window

- GitHub user: `gh api user --jq .login` (this user: `timfel`). OpenProject user: MCP
  `current_user` (this user: id `100412`, `Tim Felgentreff`). Also `git config user.email`.
- "Last two weeks" = today minus 14 days → today. Compute from `date` and state the window you used.
- Repo is `opf/openproject`. Confirm nothing was missed by also querying without the `repo:`
  qualifier — the count should match.

## Step 1 — the merged PRs

```bash
gh api -X GET search/issues \
  -f q='repo:opf/openproject is:pr author:timfel is:merged merged:2026-11-30..2026-12-14' \
  --jq '.total_count, (.items[] | "#\(.number)\t\(.pull_request.merged_at)\t\(.title)")'
```

`author:<user>` + `is:pr is:merged merged:<range>` is the definition of **"my merged PRs"**.
Do **not** substitute `involves:<user>`: that also returns PRs the user merely commented on or is
subscribed to (for this user, dozens of colleagues' PRs). Gather those separately, in a clearly
labelled "involved only, not my PRs" section.

## Step 2 — resolve the linked work packages

Two sources, both needed:

1. **PR title**: tickets appear as `[OP-20992]`, `[OP-20961][AA-255]` — one PR can carry several.
2. **PR body**: the `## Ticket` section holds URLs such as
   `https://community.openproject.org/projects/AA/work_packages/AA-255`.

```bash
gh api repos/opf/openproject/pulls/<n> --jq '.user.login, .merged_at, .body'
gh api repos/opf/openproject/pulls/<n>/files --paginate --jq '.[].filename'   # needed in step 4
```

GitHub's **linked issues are usually empty** here: `closingIssuesReferences` returns `[]` because
the PR template uses plain URLs, so never rely on it alone:

```bash
gh api graphql -f query='{ repository(owner:"opf",name:"openproject"){ pullRequest(number:N){ closingIssuesReferences(first:20){ nodes{ number title } } } } }' -q '.data.repository.pullRequest.closingIssuesReferences.nodes'
```

(`gh api graphql` has **no `--json` flag** — use `-q`/`--jq`.)

Display ids (`OP-`, `AA-`, `SD-`, `AI-`, `TF-`, …) resolve as-is:
`mcp__openproject__search_work_packages({ id: 'AA-255', level_of_detail: 'full' })`.

## Step 3 — open vs closed, and the assignment flag

- Status comes from `_links.status.title`. **`isClosed` is not present** on the work package
  payload — closedness comes from the status collection, via MCP `list_statuses`, whose body sits
  in `content[0].resource.text`.
- On this instance (re-derive the ids, they can change): **open** → `new`(1), `in development`(2),
  `needs review`(9), `in review`(16), `review approved`(135), **`merged`(8)**, `in test`(17),
  `test failed`(23), `on hold`(4). **Closed** → `closed`(5), `rejected`(6), `tested`(3),
  `resolved`(14), `released`(28), `deployed`(27).
- **`merged` is NOT a closed status.** It means **QA has to verify it later**. A ticket at `merged`
  legitimately shows up as "still open": the code is in `dev`, the release has not shipped or been
  verified yet.
- There is **no status called `done`**. When the human says "set it to done", pick a closing status
  and say which one and why (step 4) instead of inventing one.
- **Assignment rule for `merged`: the developer unassigns themselves.** Moving a ticket to
  `merged` hands it to QA, so the assignee should be empty — a QA engineer assigns themselves when
  they pick it up. Therefore:
  - ticket at `merged` **assigned to the user** → flag: propose unassigning;
  - ticket at `merged` **unassigned** → correct, no flag (do NOT propose assigning the author);
  - moving a ticket to `merged` as part of an approved write → unassign in the same write with
    `_links: { assignee: { href: null } }` (verified 2026-12-22: an unassigned ticket reports
    `_links.assignee.href === null`, and sending `href: null` clears it and bumps `updatedAt`;
    this is the one exception to "only touch the changed field").
  - For tickets NOT at `merged`, the old rule still holds: user authored the PR and assignee is
    not them → flag as mis-assigned.
- Flag without asking too: PR merged but ticket still `new` / 0% done — somebody forgot it.
- **Version flags** (the payload has NO `_embedded.version`; target versions live in
  `_links.targetVersions`, an array of `{ href, title }`):
  - a `closed` or `merged` ticket with **no target version** is a hygiene problem — the fix shipped
    with nowhere to verify it. Flag and propose assigning the current dev version.
  - a `merged` ticket whose target version is already `closed`/shipped (older than the current dev
    version, e.g. < 18.2 while dev is 18.2) should move to a closing status — QA already had its
    window. Version shipped-ness comes from `search_versions({ name })` → `status`.
  - Verified write shape (2026-12-22): setting a target version sends
    `_links: { targetVersions: [{ href: '/api/v3/versions/<id>' }] }` — the field **replaces the
    whole list**, so include any versions to keep. Discover writable fields and allowed version
    hrefs via `get_work_package_form({ work_package_id })` → `_embedded.schema`.

## Step 4 — propose the right follow-up status

Decide from **what the PR touched** and **whether the target version has shipped**:

| Situation | Propose |
|---|---|
| Docs-only change (`docs/**`, `AGENTS.md`, `.devcontainer*`, spec-only) — nothing for QA to verify | `closed` |
| Runtime behaviour change (`app/`, `modules/`), target version still `status: open` | **`merged`** — QA / release testing pending |
| Runtime change whose target version has shipped and been verified | a closing status (`closed`, or `released`/`tested` where that is the project's habit) |

- Version check: `search_versions({ name: '18.2.0' })` → `status: open` and no release link means
  nothing shipped, so release testing cannot have happened yet.
- **Check precedent instead of guessing conventions.** Sample other tickets in the *same project*
  carrying the candidate status (`search_work_packages({ status_id: 8, project_id: <id> })`) and
  look at what finished siblings use. Habits differ per project: the semantic-search teams sit at
  `merged`, project OpenProject closes most things.
- Do not claim a QA workflow exists for a status you have not seen used in that project; state what
  you did not verify.

## Step 5 — present the proposal

Per-ticket table, every row clickable, with the PR it came from:

```
| Ticket (link) | Ticket title | PR (link) | current status | proposed status | why |
```

- **Every row must carry the ticket's subject** (from the work package payload) — the human reads
  the table in the chat and should not have to open the browser to know what a ticket is about.
- Ticket link: `https://community.openproject.org/wp/<DISPLAY-ID>` (e.g. `/wp/AA-255`).
- PR link: `https://github.com/opf/openproject/pull/<number>`.
- Separate **my PRs** from **involved only**; name the tickets already correctly closed so the
  human sees nothing was missed.
- End with a concrete question ("say the word and I'll move AA-255 to `merged`"). Never write in
  the same turn as the proposal.

## Step 6 — write (only after approval), then verify

```js
const wp = JSON.parse((await tools.mcp__openproject__search_work_packages({ id })).content.map(c => c.text || '').join('')).items[0];
await tools.mcp__openproject__update_work_package({
  id,
  data: { lockVersion: wp.lockVersion, _links: { status: { href: '/api/v3/statuses/5' } } },
});
```

- **Re-read `lockVersion` immediately before each write** — stale locks are rejected, and parallel
  humans are common mid-conversation.
- Send only the changed field. Do not also touch `percentageDone`, versions or assignee unless asked.
- Some MCP tools silently no-op (`isError: false` and nothing happened): always read back.
- **A write that changes nothing does not bump `updatedAt`.** If the read-back timestamp predates
  your call, someone already made that change — report it as theirs, and note that you inferred it
  from the timestamps because the activity log is not reachable through the MCP tools.
- Report afterwards: final table (status, %done, timestamp), which rows you wrote vs. which a
  colleague or the human had already changed, and what is still open.
