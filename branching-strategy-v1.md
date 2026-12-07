# Branching Strategy

## Purpose

This document explains how releases work and how to handle hotfixes during an ongoing release or after a release reaches production. The repository's default branch is `main`.

This document uses `release-27.1` as an example.

## Branches

| Branch | Created from | Purpose |
| --- | --- | --- |
| `main` | Default branch | Starting point for releases |
| `release-27.1` | `main` | Prepare and deliver release 27.1 |
| `feature/27.1-any-feature` | `release-27.1` | Develop a feature for the release |
| `hotfix/27.1-fix-name` | Release branch or production tag | Fix an issue |

`main` is an integration baseline, not necessarily an exact representation of production. The production tag and deployment record identify what is actually deployed. Never assume that the current tip of `main` is the production version.

## Branching Flow

These diagrams show representative Git history; time flows from left to right. A tag marks an exact commit, not a separate branch. Deployment happens between the illustrated commits and merges.

### Release and ongoing-release fix

```mermaid
gitGraph
	commit id: "shared baseline"
	branch release-27.1
	checkout release-27.1
	commit id: "27.1 work"
	branch feature/27.1-example
	commit id: "27.1 feature"
	checkout release-27.1
	merge feature/27.1-example
	branch hotfix/27.1-candidate-fix
	commit id: "candidate fix"
	checkout release-27.1
	merge hotfix/27.1-candidate-fix
	commit id: "27.1 candidate and production" tag: "v27.1.0"
	checkout main
	merge release-27.1
```

The candidate fix above is for an issue not yet in production. Tag the candidate commit as `v27.1.0-rc.1` and promote its artifact through all six environments. After production succeeds, add the final `v27.1.0` tag to that same commit, as shown, and merge `release-27.1` into `main`.

### Production hotfix after release

```mermaid
gitGraph
	commit id: "previous baseline"
	branch release-27.1
	commit id: "deployed 27.1" tag: "v27.1.0"
	checkout main
	merge release-27.1
	checkout release-27.1
	branch hotfix/27.1-production-fix
	commit id: "production fix" tag: "v27.1.1"
	checkout main
	merge hotfix/27.1-production-fix
	checkout release-27.1
	merge hotfix/27.1-production-fix
```

Here the hotfix branches from the `v27.1.0` production commit, not from the current `main` tip. Tag `v27.1.1` only after that exact hotfix commit passes the required promotion and reaches production; then propagate it to `main` and the maintained release branch. Selectively cherry-pick when merging the hotfix branch would carry unrelated changes. The same production-based hotfix flow applies while a release is still ongoing.

### Artifact promotion

```mermaid
flowchart LR
	A[Release candidate commit] --> B[Build immutable artifact]
	B --> E1[Environment 1]
	E1 --> E2[Environment 2]
	E2 --> E3[Environment 3]
	E3 --> E4[Environment 4]
	E4 --> E5[Environment 5]
	E5 --> P[Production]
	P --> T[Tag deployed commit]
	T --> M[Merge released changes to main]
```

Environment names are placeholders. Every stage promotes the same artifact; fixes require a new candidate and artifact.

## Release Workflow

1. Create `release-27.1` from `main`. Create feature branches from the release branch and merge them back when complete.
2. Integrate and test features on the release branch.
3. Select a release commit and create a release-candidate tag, such as `v27.1.0-rc.1`. Build a deployment artifact from that commit.
4. Promote the same artifact through all six environments, including production, using the configuration for each environment.
5. After production deployment, create a final release tag, such as `v27.1.0`, pointing to the exact deployed commit.
6. Merge the released changes into `main`. If `main` has moved, the resulting merge commit differs from the deployed commit and should be validated before it is used for a future release.
7. Retain the release branch while the version needs support, then archive or delete it.

**Release freeze:** Do not merge unrelated work into a release branch between selecting a candidate and merging the released changes to `main`. If a correction changes the candidate, create a new candidate and promote that new artifact through the required environments again. If development must continue during promotion, use a separate branch or controlled release mechanism and ensure the merge to `main` contains only the deployed changes.

The six environment names and promotion order depend on the deployment process. The repository's current pipeline example is development-only; implementing six-environment promotion requires pipeline changes.

## Hotfix 1: Release Is Ongoing

The starting point depends on where the issue exists:

### Issue in the release candidate, not production

1. Create `hotfix/27.1-fix-name` from `release-27.1`, or from the candidate commit if the release branch has moved. Keep the fix scoped to the issue.
2. Test the fix, then merge it into `release-27.1`. Create a new candidate tag and artifact from the corrected release commit.
3. Promote the new artifact through the six environments. Environments that received the old candidate must receive the corrected candidate before promotion continues.
4. After production succeeds, merge the released changes to `main`.

### Issue already in production while a release is ongoing

Do not branch from an unreleased release branch: it may contain features that must not ship with the urgent fix. Instead, follow the production hotfix workflow below from the exact deployed production tag, then propagate the fix into the ongoing release. Rebuild and revalidate the candidate before it is promoted.

## Hotfix 2: Release Already Merged to Main

1. Identify the exact production version from the deployment record and its tag, for example `v27.1.0`. Create `hotfix/27.1-fix-name` from that tag. Do not assume the tip of `main` or the retained release branch matches production.
2. Implement and test the correction, then build a hotfix artifact and promote it through the six environments.
3. On production success, tag the exact deployed commit, for example `v27.1.1`, and record the deployment. Ensure there has not been a conflicting production deployment since the hotfix base was chosen; if there has, reconcile and revalidate before deploying.
4. Merge or cherry-pick the fix into `main` and the maintained `release-27.1` branch if applicable. Avoid bringing unrelated changes into either branch.

A version-specific patch branch such as `release-27.1.1` is justified only when that patch must have an independent maintenance lifecycle; otherwise, the hotfix branch and production tag are sufficient.

## Environment Branches

**Recommendation: do not create a branch per environment.** Branches represent development or support lines; environments represent deployment destinations. Environment branches can drift, invite different merges or commits in each environment, and make it harder to prove that production received the same artifact that passed testing.

Use the pipeline to promote the same artifact to each environment with environment-specific configuration. A new source commit is a new candidate, not a promotion of the old one.

An environment branch may be warranted only for a documented exceptional constraint, with explicit controls for synchronizing it and proving what was deployed. It is not required for normal promotion.

## Database Change Rules

- Treat a deployed Liquibase changeset as immutable. Correct it with a new changeset rather than editing an applied one.
- Keep each changeset's identity stable across branches: Liquibase tracks the combination of `id`, `author`, and changelog path, unless a stable logical path is explicitly configured. Do not copy the same change into a new file under a different identity and assume Liquibase will recognize it as applied.
- Review ordering and dependencies when merging or cherry-picking changesets. Test upgrade paths from every supported deployed version, including production plus any hotfix, to the candidate release. A valid Git merge does not guarantee a valid database migration.
- Plan backward-compatible application and database changes where versions may coexist, and document recovery or rollback procedures. Do not assume every schema change can be rolled back safely.
