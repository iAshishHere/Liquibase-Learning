# Branching Strategy

## Purpose

This document describes how release branches, Liquibase changelogs, and Argo CD deployments work together. It uses `release/27.1` and `release/27.2` as examples.

The examples use `main` as the primary branch.

## Recommended Approach

Use cumulative release branches, as proposed: start the first release from `main`, then start each later release from the previous release branch. This means `release/27.2` contains the changes in `release/27.1` as well as its own changes. If a release must exclude earlier release work, branch it from `main` instead and deliberately select the required changes.

Use a temporary integration branch only when an environment needs a combination of changes from multiple release or hotfix branches. Deploy the exact tested integration commit. For a single release, deploy that release candidate directly.

## Branches

| Branch | Created from | Used for |
| --- | --- | --- |
| `main` | Default branch | Baseline for the first release and home for completed production changes |
| `release/27.1` | `main` | First release line |
| `release/27.2` | `release/27.1` | Next cumulative release line |
| `feature/27.1-example` | `release/27.1` | Feature intended for release 27.1 |
| `hotfix/27.1-production-fix` | Exact production tag | Urgent fix for production |
| `integration/<env>-<date>-<id>` | Agreed baseline | Temporary, combined deployment snapshot for an environment |

## Release Flow

```mermaid
gitGraph
  commit id: "main baseline"
  branch "release/27.1"
  checkout "release/27.1"
  commit id: "27.1 work"
  branch "feature/27.1-example"
  checkout "feature/27.1-example"
  commit id: "feature change"
  checkout "release/27.1"
  merge "feature/27.1-example"
  commit id: "27.1 candidate" tag: "v27.1.0-rc.1"
  branch "release/27.2"
  checkout "release/27.2"
  commit id: "27.2 work, includes 27.1"
```

1. Create `release/27.1` from `main`.
2. Create feature branches from the release they target. Put each feature's changelog and SQL in that release's folder. Merge completed work back into the same release branch.
3. Create `release/27.2` from `release/27.1` when it should include all 27.1 changes. Bring required fixes forward into later active release branches.
4. Select the changes for a release candidate and record the exact commit. If only one release branch is being deployed, use that commit as the candidate. If the environment combines changes from several branches, create an integration branch from the agreed baseline and merge the selected commits into it.
5. Validate the candidate with Liquibase and test the database upgrade path. If validation or testing changes the candidate, create and validate a new candidate.
6. Configure Argo CD to deploy the candidate's exact commit or immutable artifact. Promote that same candidate through the lower environments and then production. Do not let each environment silently follow a different moving branch head.
7. After production succeeds, tag the exact deployed commit, for example `v27.1.0`, and merge the released changes into `main`.
8. Merge the production changes from `main` forward into active release branches that need them. Keep a release branch while that release is still being developed or supported.

The release branches in Argo configuration should identify what is selected for an environment. If Argo is configured with several branches, the deployment process must also define how their changelogs are combined and ordered. A list of branch names alone is not a reproducible release candidate.

## Liquibase Changelog Layout

A release may contain several changelog files, and a changelog may contain any number of changesets. Keep the release's files in its own folder, for example:

```text
changelog/
  release/27.1/
    db.changelog-27.1.xml
    feature-a.sql
    feature-b.sql
  release/27.2/
    db.changelog-27.2.xml
  hotfix/27.1/
    db.changelog-27.1-hotfix.xml
```

Use a root changelog or release manifest to list the changelogs that belong to a deployment and their execution order. For a cumulative release such as `release/27.2`, include the required changelogs inherited from `release/27.1` as well as the 27.2 changelogs. Liquibase skips changesets already recorded for that database in `DATABASECHANGELOG`, provided their identities remain stable. Do not rely on an unspecified folder scan to determine what runs.

Treat an applied changeset as immutable. Keep its `id`, `author`, and changelog path stable across branches. If work is deferred before it has been applied anywhere, move it carefully to the later release and remove it from the earlier release candidate. If it has already been applied to an environment, do not move or rename it. Add a new changeset for a correction instead.

## Fix During an Ongoing Release

```mermaid
gitGraph
  commit id: "main baseline"
  branch "release/27.1"
  checkout "release/27.1"
  commit id: "release work"
  commit id: "candidate 1" tag: "v27.1.0-rc.1"
  branch "fix/27.1-candidate-fix"
  checkout "fix/27.1-candidate-fix"
  commit id: "candidate fix"
  checkout "release/27.1"
  merge "fix/27.1-candidate-fix"
  commit id: "candidate deployed to production" tag: "v27.1.0"
  checkout main
  merge "release/27.1"
```

When a problem is found in a release candidate but is not yet in production:

1. Create a fix branch from the affected release branch, such as `release/27.1`.
2. Make and test the correction. Merge it back into that release branch using a new Liquibase changeset if the database change has already been applied anywhere.
3. Build a new candidate from the updated commit. The old candidate is no longer the release candidate.
4. Validate the new candidate and promote it through the required environments. After it reaches production, tag the deployed commit and merge the release into `main`.

If the issue is already in production while a release is ongoing, use the production hotfix flow below. Do not base a production fix on an unreleased release branch, because it may include changes that are not ready to ship. After the hotfix reaches production, bring it into the active release and build a new release candidate.

## Production Hotfix Flow

```mermaid
gitGraph
  commit id: "production baseline" tag: "v27.1.0"
  branch "release/27.2"
  checkout "release/27.2"
  commit id: "27.2 work in progress"
  checkout main
  branch "hotfix/27.1-production-fix"
  checkout "hotfix/27.1-production-fix"
  commit id: "production fix" tag: "v27.1.1"
  checkout main
  merge "hotfix/27.1-production-fix"
  checkout "release/27.2"
  merge "hotfix/27.1-production-fix"
```

1. Identify the exact commit currently deployed to production from its tag or deployment record.
2. Create `hotfix/27.1-production-fix` from that production commit. Starting from the deployed commit keeps unreleased features out of the hotfix.
3. Make and test the fix. Deploy a fixed candidate through the required environments using the same tested commit or artifact.
4. After production succeeds, tag the deployed commit, for example `v27.1.1`.
5. Merge or cherry-pick the complete fix into `main` and each active release branch that needs it. If an active feature branch was created before the fix and needs the change, bring the fix into that branch as well.
6. Validate the updated release branches. Any release candidate that changes must be rebuilt and tested before deployment.

> **Hotfix base:** Create a production hotfix from the exact commit or tag deployed to production, not from the current `main` branch. `main` may contain changes that have not reached production yet.

## Argo CD and Integration Branches

```mermaid
gitGraph
  commit id: "production baseline" tag: "v27.1.0"
  branch "release/27.2"
  checkout "release/27.2"
  commit id: "release changes"
  checkout main
  branch "hotfix/production-fix"
  checkout "hotfix/production-fix"
  commit id: "production hotfix" tag: "v27.1.1"
  checkout main
  merge "hotfix/production-fix"
  branch "integration/test-env"
  checkout "integration/test-env"
  merge "release/27.2"
  commit id: "tested environment snapshot"
```

Argo CD reconciles the desired configuration in Git. It does not merge several Git branches into one combined source by itself. A pipeline or another controlled process must create an integration branch if an environment needs combined branch contents, then update the Argo configuration to point to that integration commit.

The integration branch helps the team inspect and test the exact combination selected for an environment. It can reveal Git conflicts and allows Liquibase validation and database testing against the combined changelogs. Git merge checks cannot catch every database conflict, so test changes that may affect the same database objects together.

Use a temporary integration branch for a deployment snapshot rather than one permanent branch per environment. Record the source commits included in it. If it is tested as the candidate, Argo should deploy that exact commit or its immutable artifact to the next environments.

After production deployment succeeds, update the Argo configuration to remove the completed release or hotfix from the environment's selected sources when appropriate. Argo CD will apply the new desired configuration. Removal is not implied by a successful deployment, so automate that configuration update only if the workflow can verify the deployed revision and preserve its deployment record.

A long-lived environment branch may show intended source content, but it does not prove what is in the database. A deployment can fail, a database can be refreshed, or a manual change can occur. Use the Argo deployment history and Liquibase's `DATABASECHANGELOG` as evidence of what was deployed and applied.

## Summary

- Releases are cumulative in this strategy. `release/27.2` starts from `release/27.1` and inherits its changes.
- Features start from and return to their target release branch.
- Candidate fixes start from the affected release branch. Production hotfixes start from the exact production commit.
- An integration branch is a temporary snapshot when several branches must be tested together. It is not an environment branch and Argo CD does not create it automatically.
- Deploy and promote an exact tested commit or immutable artifact. Keep changelog order explicit and applied Liquibase changesets stable.
- After production, tag the deployed commit, merge changes into `main`, propagate needed fixes forward, and update Argo's desired source configuration.
