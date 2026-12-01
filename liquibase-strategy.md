# Liquibase Release Strategy

## 1. Folder Structure

```text
Ops/
Reports/
SQL/
Releases/
    Release-1.0.0/
        changelog.xml
    Release-1.0.1/
        changelog.xml
    Release-2.0.0/
        changelog.xml
```

- **Ops/** holds the pipeline definition and any supporting scripts. This is where the
  logic that picks a release and runs Liquibase lives.
- **Reports/** 
- **SQL/** 
- **Releases/** is the heart of the strategy. Each subfolder is one release, named to
  match a version number, and contains the `changelog.xml` for that release.

### Assumption: 
Relese folder is immutable, a folder is created once, reviewed, deployed, and then left alone. We do not go
back and add more changes into `Release-1.0.0` after it has shipped. If we find a bug in
an already-released changelog, we fix it in a new release e.g. `Release-1.1.0`, not by editing the old one.

## 2. How the Pipeline Picks a Release

### 2.1 Branch naming

Every release is deployed from its own Git branch, named like this:

```text
rel/Release-1.0.0
rel/Release-1.0.1
rel/Release-2.0.0
```

The part after `rel/` must exactly match a folder name under `Releases/`. This is the
one rule that makes automatic release selection possible: **the branch name is the
source of truth for which release is being deployed.**

### 2.2 What the pipeline does with the branch name

When the pipeline runs, it has access to the branch it was triggered from, for example
`refs/heads/rel/Release-1.0.1`. From there:

1. Strip `refs/heads/` and the `rel/` prefix, leaving `Release-1.0.1`.
2. Check that this value matches a strict, expected pattern, something like
   `Release-<number>.<number>.<number>`. If it does not match, the pipeline stops. We
   never use an unchecked value to build a file path.
3. Check that `Releases/Release-1.0.1/changelog.xml` actually exists. If it does not,
   the pipeline stops with a clear error instead of guessing.
4. Use that exact path, every time, to run Liquibase:

   ```bash
   liquibase --changelog-file=Releases/Release-1.0.1/changelog.xml update
   ```

This means a developer never has to tell the pipeline which folder to use by hand.
Creating the branch `rel/Release-1.0.1` and pushing to it is what triggers the
1.0.1 release to deploy.

### 2.3 Why we validate the branch name so strictly

A branch name is text that a person typed. We do not want that text to flow directly
into a shell command or a file path without being checked first; a typo, an unexpected
character, or an unusual branch name could otherwise cause the pipeline to do something
we did not intend. Validating it against a strict pattern before using it anywhere keeps
this safe and predictable.

## 3. Why Releases Must Be Immutable

Liquibase identifies every change it has applied using three things: the changeset's
`id`, its `author`, and the **path of the changelog file it came from**. That means
`Releases/Release-1.0.1/changelog.xml` is not just a file location, it is part of the
permanent identity of every changeset inside it, for every database it has been applied
to.

This has a direct consequence: **once a release has been deployed anywhere, its folder
must never be edited, renamed, or moved again.**

- If we add a new changeset into `Release-1.0.1` after it has already shipped, Liquibase
  does not retroactively know it needs to run there. Databases that already have
  `Release-1.0.1` deployed will not pick it up.
- If we rename the folder or move the changelog, Liquibase sees a different file path
  for changesets that were previously recorded, and it can either try to deploy them
  again or report an error, depending on the circumstances.
- If we edit SQL inside an already-deployed changeset, Liquibase detects that the
  stored checksum no longer matches and stops with an error on the next run.

If a bug is discovered in a change we already shipped, the fix goes into a **new**
release, for example `Release-1.0.2`, not into the old folder. This is the same
discipline used for application releases: you patch forward, you do not rewrite
history.

We enforce this in the pipeline itself: a release branch is only allowed to add a new
`Releases/<its own release>/` folder. If a commit tries to touch any other existing
release folder, the pipeline fails the check automatically, rather than relying on
people remembering the rule.

## 4. Summary

- One release = one folder under `Releases/`, containing one `changelog.xml`.
- One release = one Git branch, named `rel/<release folder name>`.
- The pipeline derives the release folder from the branch name, validates it strictly,
  and runs Liquibase against that exact changelog path, every time.
- A release folder is never edited after it has been deployed; fixes go into a new
  release.
