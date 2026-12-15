# Drift Detection Strategy

## Purpose

The pipeline compares selected lower-environment databases against production (PROD), with PROD as the reference/source and each lower environment as the target. It reports differences for the selected Liquibase object types and generates reconciliation changelogs for review.

## Selection and validation

At run time, the user selects one or both PROD tenant types, one or more lower-environment databases, the schemas to compare, and the `diffTypes` to include. QARELEASE and UAT offer Single Tenant and Multi Tenant databases; QAPROD, QASOW, and Stage offer Multi Tenant databases only.

The pipeline validates the selections before starting database work. Each lower database must match a selected PROD tenant type. Comparisons are paired Single Tenant to Single Tenant and Multi Tenant to Multi Tenant; incompatible selections stop the run.

## How comparisons find drift

1. Liquibase captures an immutable snapshot for each selected PROD tenant.
2. For every selected lower database, Liquibase compares that database (target) with the matching PROD snapshot (reference).
3. Only the selected `diffTypes` are compared. These can include tables, columns, keys, constraints, indexes, sequences, views, procedures, functions, and triggers, subject to the installed Liquibase engine and Secure edition.
4. The pipeline generates environment- and tenant-specific HTML/text drift reports and a reconciliation XML changelog candidate. Generating a candidate does not apply it.

## Summary and review

The summary collects available PROD snapshot and lower-environment comparison results. It lists each expected environment/tenant operation and its status, and identifies the corresponding candidate changelog. Missing, failed, invalid, duplicate, or incomplete results are reported as incomplete rather than treated as zero drift.

The consolidated `Drift-Summary` artifact contains the summary and collected results. Each environment's `Drift-<environment>` artifact contains its detailed drift reports and reconciliation changelog candidates. Reviewers should inspect these artifacts, confirm the differences are expected, and review each candidate changelog—especially for destructive changes—before any update is approved.

## Applying reconciliation changes

Reconciliation is opt-in. If `applyLowerEnvironmentChanges` is `No`, no database updates run. If it is `Yes`, the pipeline creates apply stages for selected lower environments and pauses at a manual approval gate. After approval, it applies only the changelog for the selected tenant/database pair. Before execution, the pipeline verifies the changelog identity and SHA-256 against the comparison result record. Update results are published as `Update-<environment>` artifacts.

The process therefore separates **detecting and documenting drift** from **reviewing and applying changes**. A successful comparison means the comparison ran; it does not mean there is no drift or that a generated change is approved.
