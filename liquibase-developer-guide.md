# Liquibase Developer Guide

**The quick-reference for writing SQL changesets and running Liquibase day to day.**

Written for our SQL Server (T-SQL) estate, where batches are split with `GO`.
On a different engine, the same rules apply — just drop `endDelimiter:GO`.

## Contents

1. [What Liquibase Does](#1-what-liquibase-does)
2. [Everyday Commands](#2-everyday-commands)
3. [The Two-Line Header](#3-the-two-line-header)
4. [Rules by Object Type](#4-rules-by-object-type)
5. [Copy-Paste Templates](#5-copy-paste-templates)
6. [Common Errors & Instant Fixes](#6-common-errors--instant-fixes)
7. [Do's and Don'ts](#7-dos-and-donts)
8. [Glossary](#8-glossary)
9. [30-Second Pre-PR Checklist](#9-30-second-pre-pr-checklist)

---

## 1. What Liquibase Does

Liquibase runs your SQL changesets in order and keeps a permanent record,
inside the database itself, of which ones already ran. That record lives in
a table called `DATABASECHANGELOG`. It's how Liquibase knows what to skip —
and how it catches a deployed changeset that was quietly edited.

> **The one rule that matters:** once a changeset is deployed, its file
> path, id, author, and SQL are set in stone. Found a bug? Fix forward with
> a new changeset. Never edit history.

---

## 2. Everyday Commands

Run these from wherever your changelog lives:

```bash
liquibase --version                                          # sanity check: is it installed?
liquibase --changelog-file=changelog.xml status --verbose     # what's pending?
liquibase --changelog-file=changelog.xml validate             # catch structural errors
liquibase --changelog-file=changelog.xml update-sql           # preview the exact SQL
liquibase --changelog-file=changelog.xml update               # ship it
liquibase --changelog-file=changelog.xml history               # what's already run?
liquibase --changelog-file=changelog.xml rollback-count 1     # undo last changeset (needs --rollback defined)
```

Scoping to one target? Append `--context-filter=<context>`, e.g.
`--context-filter=AdTrax`. Skip it and Liquibase considers every changeset.

`status` and `update-sql` are read-only — run them as often as you like.
`update` and the `rollback` family are the only commands that touch your
database, so make `update-sql` first, `update` second your muscle memory.

Connection details (`--url`, `--username`, `--password`) come from a
`liquibase.properties` file or environment variables — never type them on
the command line or commit them to Git. Ask your team lead which one to use
for your target database if you're not sure.

---

## 3. The Two-Line Header

Every `.sql` changelog starts with these two lines, no exceptions:

```sql
--liquibase formatted sql

--changeset firstname.lastname:ObjectOrTicketName-001
```

| Line | Meaning |
|---|---|
| 1 | Always `--liquibase formatted sql`. Tells Liquibase the file format. |
| 2 | `--changeset <author>:<id> <attributes>`. Your identity is the changelog's **file path + id + author**, together. Change any one after deployment and Liquibase either treats it as a new changeset or flags a checksum mismatch ([Section 6](#6-common-errors--instant-fixes)). |

Author = your name. Id = the object name (`dbo.TAgency`) or a ticket number
(`JIRA-1234`), plus a version suffix where that applies.

Writing the file isn't enough — it has to be pulled into the changelog with
an `<include>` line, or Liquibase never sees it:

```xml
<include file="YourFile.sql" relativeToChangelogFile="true"/>
```

---

## 4. Rules by Object Type

| Object type | Versioned? | Suffix | `runOnChange` |
|---|:---:|:---:|:---:|
| Data scripts (`INSERT` / `UPDATE` / `DELETE`) | Yes | `-001`, `-002`, ... | `false` |
| Tables & schemas (`CREATE TABLE`) | Yes | `-001` | `false` |
| Table alterations (`ALTER TABLE` / index changes) | Yes | `-002`+ | `false` |
| Foreign keys | Yes | `-001` | `false` |
| Procedures, views, functions, triggers | No — repeatable | — | `true` |

- **Data scripts** — set `splitStatements:false` so the whole statement runs
  as one unit. Never edit a deployed script; append `-002` instead.
- **Tables & schemas** — guard with `--precondition-sql-check` so a rerun
  doesn't try to recreate an existing table. Only add `endDelimiter:GO` if
  the script actually contains a `GO`.
- **Table alterations** — never touch the original `-001`. Every alteration
  is a new changeset at the bottom of the file, with its own precondition.
- **Foreign keys** — same as tables: precondition on both tables and the
  constraint before applying.
- **Procedures, views, functions, triggers** — use `CREATE OR ALTER`. Add
  `endDelimiter:GO` if the script ends in `GO`. Liquibase reruns these
  automatically whenever the body changes.

> **On `GO`:** it's a batch separator for `sqlcmd`/SSMS, not real T-SQL. If
> your script has one, set `endDelimiter:GO` so Liquibase splits on it
> instead of sending it to the database. Never pair `endDelimiter:GO` with
> `splitStatements:false` — that leaves a dangling `GO` and a syntax error.
> No `GO`, no need for either attribute.

---

## 5. Copy-Paste Templates

### A. Tables & Schemas — Guarded by Precondition

```sql
--liquibase formatted sql

--changeset firstname.lastname:dbo.TExampleTable-001
--preconditions onFail:MARK_RAN
--precondition-sql-check expectedResult:0 SELECT COUNT(*) FROM sys.tables t JOIN sys.schemas s ON s.schema_id = t.schema_id WHERE s.name = N'dbo' AND t.name = N'TExampleTable'

CREATE TABLE [dbo].[TExampleTable] (
    [ID] BIGINT IDENTITY(1,1) NOT NULL,
    [NAME] NVARCHAR(255) NOT NULL
);
```

`onFail:MARK_RAN` means: table already exists? Mark it applied and move on
— no error, no broken pipeline. Leave it out and the default, `HALT`, stops
the entire deployment the moment the precondition fails.

### B. Data Scripts — Versioned, Never Edited

```sql
--liquibase formatted sql

--changeset firstname.lastname:JIRA-123-UpdateAgencyType-001 splitStatements:false
--comment Updates active agency contracting type

UPDATE [dbo].[TAgencyAttribute]
SET [ATTRIBUTE_TYPE] = 'STANDARD'
WHERE [STATUS] = 'ACTIVE';
```

### C. Stored Procedures, Views & Functions — Repeatable

```sql
--liquibase formatted sql

--changeset firstname.lastname:dbo.usp_GetAgencyDetails runOnChange:true endDelimiter:GO

CREATE OR ALTER PROCEDURE [dbo].[usp_GetAgencyDetails]
    @AgencyId BIGINT
AS
BEGIN
    SELECT [ID], [NAME]
    FROM [dbo].[TExampleTable]
    WHERE [ID] = @AgencyId;
END
GO
```

---

## 6. Common Errors & Instant Fixes

| Error | Why | Fix |
|---|---|---|
| **Checksum mismatch** (`was: 9:a1... now: 9:b2...`) | A deployed changeset was edited — even a whitespace change — without a new id. | Accidental edit? Revert in Git. Added a precondition? Bump to `-002` instead of editing `-001`. Real SQL change? Revert `-001`, append `-002`. |
| **Duplicate identifier / checksum** | The same `<include>` appears twice, or two changesets share an `author:id`. | Remove the duplicate `<include>`, or rename one of the ids. |
| **Syntax error near `GO`** | `GO` is in the script but `endDelimiter:GO` isn't set — or the reverse. | Set `endDelimiter:GO` only when the script actually has a `GO`. |

---

## 7. Do's and Don'ts

| Do | Don't |
|---|---|
| Append a new changeset for every change, even a typo fix. | Edit a changeset that's already deployed. |
| Run `update-sql`, read it, then `update`. | Run `update` straight from a first draft. |
| Reserve `runOnChange:true` for procedures, views, functions, triggers. | Set `runOnChange:true` on anything with side effects that shouldn't repeat. |
| Guard tables, alterations, and foreign keys with a precondition. | Assume a changeset only ever hits an empty database. |
| Keep the filename, id, and author fixed once deployed. | Rename or move a deployed `.sql` file. |

---

## 8. Glossary

| Term | Meaning |
|---|---|
| **Changelog** | The file Liquibase reads to know what to deploy. In formatted SQL, it's the `.sql` file itself. |
| **Changeset** | One unit of change, marked by `--changeset`. The smallest thing Liquibase tracks and can roll back. |
| **Context** | An optional tag (`context:AdTrax`) that scopes a changeset to one target via `--context-filter`. |
| **Precondition** | A check Liquibase runs before a changeset, to proceed, skip, or fail. |
| **Checksum** | A fingerprint of a changeset's contents, stored so Liquibase can detect edits after deployment. |
| **Rollback** | The reverse of a changeset. Liquibase can auto-generate one for simple structural changes (`createTable`, etc.), but a raw SQL changeset needs an explicit `--rollback` line — without it, there's nothing to roll back. |
| **Tag** | A label stamped onto deployment history, marking "everything up to here is release X." |

---

## 9. 30-Second Pre-PR Checklist

| # | Check |
|:---:|---|
| 1 | **Header & attributes** match the object type (Section 4). |
| 2 | **Versioned vs. repeatable** is correct — `-001`/`-002` suffixes, or `runOnChange:true`, not both. |
| 3 | **Nothing deployed was renamed** — filename, id, and object name are untouched. |
| 4 | **One include per file** — your `.sql` path appears exactly once in `changelog.xml`. |
| 5 | **`update-sql` run and read** before you ask for review. |
