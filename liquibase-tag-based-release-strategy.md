# Liquibase Tag-Based Release Strategy — Requirement Plan

## 1. Goal

Each release deploys a list of Git tags, one at a time, in a fixed order,
using Liquibase. The list of tags lives in a plain text file; the pipeline
reads it, checks out each tag in turn, and runs Liquibase against whatever
that tag contains.

This document walks through exactly how that consumption works, what the
pipeline needs to do at each step, and — just as importantly — the risks
and open decisions that come with trusting a tag list we didn't author
ourselves.

---

## 2. How a Release Maps to Tags

Each release is a branch, and each branch maps to one folder under
`Releases/`. That folder holds a single file whose contents are produced
upstream of the pipeline: `tags.txt`.

```text
Ops/
Reports/
SQL/
Releases/
    Release-1.0.0/
        tags.txt
    Release-26.0.1/
        tags.txt
    Release-27.0.1/
        tags.txt
```

Walk through a concrete example. Say the branch is `Release-27.0.1`. The
pipeline resolves that branch name to `Releases/Release-27.0.1/`. Inside, it
finds:

```text
1. TRAX-110020_SQL
2. AdTrax_27_1_sql
3. DTX_27_1_SQL
4. TRAX-110021_SQL
```

Four lines, four Git tags, read **top to bottom**. The position in this
file is the entire instruction set for ordering — there's no separate
version number, no metadata, nothing else to parse. `TRAX-110020_SQL`
deploys first, `AdTrax_27_1_sql` second, `DTX_27_1_SQL` third,
`TRAX-110021_SQL` fourth. Reordering a release means reordering this file,
not renaming tags.

---

## 3. What a Tag Actually Is

This is the part that's easy to skim past but matters a lot: a Git tag is
not a folder we designed. It's a label on a specific commit, frozen at the
moment someone created it. When the pipeline checks out `TRAX-110020_SQL`,
it isn't opening a subfolder we control — it's rewinding the entire
repository to however it looked on the day that tag was cut.

That has a direct consequence: **we don't get to assume a consistent layout
across tags.** One tag might have three SQL scripts; the next might have
twelve, organized differently. The only thing that's consistent is a
`SQL/` folder containing the scripts for that tag, organized however it was
at the point that tag was cut:

```text
SQL/
    DataScript/
        script1.sql
        script2.sql
    store-procedure/
        sp1.sql
        sp2.sql
    folder2/
        script1.sql
        script2.sql
```

So for every tag in `tags.txt`, the pipeline's actual job is: check it out,
figure out what's runnable inside `SQL/`, and hand that to Liquibase. The
two options below are two different ways to do that "figuring out" — a
decision to make once, not something the pipeline chooses per tag.

---

## 4. Two Implementation Options

There are two different ways a tag could be made runnable by Liquibase.
These are two candidate approaches to choose between before the pipeline
is built. Once one is chosen, every tag is expected to follow it
consistently.

### Option 1 — Every tag folder already has a `changelog.xml` file

Under this option, whatever produces a tag is also responsible for
committing a Liquibase-ready `changelog.xml` alongside it, listing the
changesets in the order they're meant to run:

**Assumption:** `changelog.xml` sits at the root of each tag's `SQL/`
folder (`SQL/changelog.xml`), not nested inside `folder1`,
`store-procedure`, or any other subfolder.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<databaseChangeLog
    xmlns="http://www.liquibase.org/xml/ns/dbchangelog"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    xsi:schemaLocation="http://www.liquibase.org/xml/ns/dbchangelog
                        http://www.liquibase.org/xml/ns/dbchangelog/dbchangelog-latest.xsd">

    <changeSet id="adtrax-002" author="example-team" context="@AdTrax">
        <addColumn tableName="campaigns">
            <column name="name" type="VARCHAR(100)"/>
        </addColumn>
    </changeSet>

    <changeSet id="orders-001" author="example-team" context="@Orders">
        <createTable tableName="orders">
            <column name="id" type="BIGINT">
                <constraints primaryKey="true" nullable="false"/>
            </column>
            <column name="campaign_id" type="BIGINT"/>
        </createTable>
    </changeSet>
</databaseChangeLog>
```

#### Rules for Creating the Changelog

- List changesets in the exact sequence they're meant to run — top to
  bottom in the file is execution order, same as `tags.txt` is deployment
  order.
- Every changeset needs an `id` that is unique across every tag that could
  ever run against the same database — reusing an `id` from an earlier
  tag causes Liquibase to treat it as already applied (Section 7).
- Every changeset needs an `author` — identifies who/what introduced the
  change; a fixed value like `example-team` is fine as long as it's
  consistent.
- Every changeset needs a `context` matching one of the database names
  used by the pipeline (`@AdTrax`, `@Orders`, etc.) — a changeset with no
  context or an unrecognized one won't be routed to any target.
- One changeset should do one logical change — don't combine unrelated
  table changes into a single `id`.
- Don't reuse an `id` + `author` pair for a different change later — if a
  changeset needs correcting after it has shipped, add a new changeset
  rather than editing the old one.

#### Use of Context

Liquibase identifies which database each changeset belongs to by its
`context` attribute — `context="@AdTrax"` scopes that changeset to the
AdTrax database, matched against the `--context-filter=AdTrax` passed when
deploying to that target:

```bash
liquibase update --changelog-file=SQL/changelog.xml --context-filter=AdTrax
```

#### Use of Tag

After a tag deploys successfully, tag the database with
`liquibase tag <tag-name>`, using the tag's own name as the value — for
example:

```bash
liquibase tag TRAX-110020_SQL
```

This records a readable checkpoint in that database's history, useful for
rolling back to exactly that point (`rollback-to-tag`) or for audit
(`history`). It's a marker of *where* a deployment ended, not what stops a
changeset from re-running — that protection already comes from Liquibase
tracking each changeset individually by id, author, and file path
(Section 7). A re-run skips already-applied changesets with or without
this tag; the tag only makes it easy to find and roll back to that exact
point later.

When this file exists, the pipeline doesn't need to interpret anything —
the authoring decisions (order, grouping, which database each changeset
targets) were already made when the tag was built. We still run
`validate` against it before trusting it, but we don't generate or rewrite
it.

---

### Option 2 — Every tag folder only has `.sql` scripts with no changelog

Under this option, a tag never contains a `changelog.xml` at all. Instead,
every `.sql` file carries a plain comment at the top describing where it
fits:

```sql
-- execution-order=1, database=xyz
```

Nothing about these scripts tells Liquibase anything on its own — they're
just SQL files with a convention-based comment. A separate supporting
script, built and owned outside this plan, is responsible for:

- scanning every `.sql` file under that tag's `SQL/` folder,
- reading its `execution-order` and `database` values,
- grouping and sorting them accordingly, and
- producing a `changelog.xml` that Liquibase can actually run.

**This plan treats that generator as a black box.** We assume it exists,
produces a valid changelog, and does so correctly — designing it is a
separate piece of work. What we do need to agree on here is what happens
immediately *after* it runs, which is covered in [Section 7](#7-changeset-identity-must-be-unique-across-tags), and whether this
option is the one we adopt at all.

---

## 5. End-to-End Execution Flow

```text
1. Pipeline triggers on the release branch (e.g. Release-27.0.1).
2. Read Releases/Release-27.0.1/tags.txt top to bottom.
3. For each tag, in that exact order:
     a. Check out that Git tag.
     b. Obtain its changelog.xml, using whichever option was chosen
        in Section 4:
          Option 1 → already present in the tag, use it directly
          Option 2 → run the generator script, then use its output
     c. Run Liquibase against that changelog:
          validate → update-sql (preview) → update
     d. If this tag fails, stop. Do not move to the next tag.
4. Done once every tag in tags.txt has deployed successfully.
```

```mermaid
flowchart TD
    A[Pipeline triggers on release branch\ne.g. Release-27.0.1] --> B[Read Releases/Release-27.0.1/tags.txt\ntop to bottom]
    B --> C{More tags left\nin the list?}
    C -- No --> H[Done — every tag\ndeployed successfully]
    C -- Yes --> D[Check out next tag]
    D --> E{Choose either\nOption 1 or Option 2}
    E -- Option 1 --> F1[Use changelog.xml\nalready present in tag]
    E -- Option 2 --> F2[Run generator script\nto produce changelog.xml]
    F1 --> G[Run Liquibase:\nvalidate → update-sql → update]
    F2 --> G
    G --> I{Did this tag\ndeploy cleanly?}
    I -- No --> J[Stop — do not move\nto the next tag]
    I -- Yes --> C
```

A few things worth calling out about this flow, since each step hides a
small decision:

- **Checkout happens before anything else**, because the changelog —
  whether it's already sitting in the tag or needs to be generated — only
  exists once the tag's actual files are on disk.
- **`validate` and `update-sql` run before `update`** to catch structural
  problems and preview the exact SQL before anything touches the database.
- **A failure stops the whole release, not just that tag.** Liquibase
  applies changesets one at a time and commits as it goes for most database
  engines, so a tag that fails partway through may have already applied
  some of its own changesets. That's expected — the fix is to correct the
  problem and re-run, not to silently skip to the next tag and hope it
  recovers on its own.

### 5.1 What If a New Tag Is Added Later in the Same Release?

A release isn't necessarily closed once it's deployed. Take
`Release-27.0.1` as an example: `tags.txt` has 10 tags and all 10 deploy
successfully. A few days later, an 11th tag is appended to that same
`tags.txt`. Re-running the pipeline for `Release-27.0.1` at that point is
safe:

- The pipeline still walks the full list top to bottom — tags 1 through
  11 — it has no separate memory of "already done."
- For tags 1–10, every changeset's `id` + `author` + filepath already
  exists in `DATABASECHANGELOG` on the target database, so Liquibase
  recognizes each one as already applied and skips it. Nothing re-runs,
  nothing breaks.
- For tag 11, none of its changesets exist in `DATABASECHANGELOG` yet, so
  those execute normally.

In other words, it's Liquibase's own bookkeeping — not the pipeline —
that knows which 10 tags are done and which 1 is new. The pipeline
doesn't need logic to detect "what's changed since last time"; replaying
the whole list is enough, as long as the global `id` uniqueness rule from
Section 7 is being followed. Re-checking out and re-validating the 10
already-done tags on every run is extra, avoidable work, but it isn't a
correctness problem.

---

## 6. Why Order Matters in the Changelog

Tags aren't independent units — they're a timeline. A concrete example:
`TRAX-110020_SQL` might create a `customers` table; `AdTrax_27_1_sql` might
add a foreign key from `orders` back to it. If `AdTrax_27_1_sql` ran first,
or if `TRAX-110020_SQL` failed and the pipeline moved on anyway,
`AdTrax_27_1_sql` would be deploying against a database that doesn't have
the table it depends on yet. The failure might not even show up
immediately — it could surface later as a constraint violation or a broken
query, long after the deployment "succeeded."

For that reason, the rule is absolute, not a best-effort guideline: deploy
`tags.txt` **strictly top to bottom**, and **stop completely** the moment
any tag fails.

---

## 7. Changeset Identity Must Be Unique Across Tags

This is the one technical detail in this whole plan that's easy to miss and
expensive to discover late, so it gets its own section.

#### The Problem

Liquibase doesn't know anything about Git tags. It only knows three things
about a changeset: the **file path** of the changelog it came from, the
**id**, and the **author**. When the pipeline checks out `TRAX-110020_SQL`,
runs its changelog, then checks out `AdTrax_27_1_sql` and runs *its*
changelog — if both of those changelogs happen to live at the same
repo-relative path (which is likely, since checking out a different tag
just replaces the file at the same location on disk), Liquibase has no
built-in way to know they came from different tags. It only ever sees
"the file at this path."

That means: if `TRAX-110020_SQL` and `AdTrax_27_1_sql` both happen to
contain a changeset with the same `author:id` pair, Liquibase will treat
the second one as a duplicate or a checksum mismatch of the first — not as
two legitimately different changes from two different points in history.

#### The Solution

Every changeset `id`, across every tag that will ever run against the same
database, needs to be unique. This matters under either option, but shows
up differently:

- **Option 1** — whoever authors the `changelog.xml` inside each tag needs
  to follow an id convention that can't collide with another tag's ids
  (for example, prefixing with the tag name).
- **Option 2** — the generator script needs to bake tag-awareness into the
  ids it produces, not just `execution-order` and filename, or two tags
  with similarly-named scripts will collide.

We're flagging this now because it's a one-line rule to follow if it's
agreed on up front, and a painful one to retrofit after a few releases have
already shipped under it.

---

## 8. Assumptions

- The tags listed in `tags.txt` are already in the correct, agreed-upon
  sequential order by the time the pipeline runs. The pipeline doesn't
  re-derive or validate that sequence — it simply iterates the file top to
  bottom and deploys each tag through Liquibase in that order.
- If Option 2 is the one adopted, the generator script it depends on
  exists, is reliable, and is maintained outside this plan. Without it,
  Option 2 isn't viable.
- Every tag name in `tags.txt` is a valid, existing Git tag by the time the
  pipeline runs — the pipeline is responsible for consuming tags, not for
  creating or validating them.
- Once a `tags.txt` has been used for a real deployment, the tags it lists
  are not renamed, reordered, or deleted. Rewriting a tag that's already
  been deployed would silently change what a past deployment actually ran,
  which this plan treats as unacceptable.
- Changeset ids are unique across every tag that could ever run against the
  same database
- If Option 2 is adopted, each `.sql` file has one, unambiguous
  `execution-order` per database. Two scripts claiming the same order for
  the same database is a conflict that needs to be caught before
  deployment, not discovered by Liquibase mid-run.

---

## 9. Open Questions

TBD
