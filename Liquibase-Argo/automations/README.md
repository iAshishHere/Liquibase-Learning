# Release Liquibase pipeline

Create an Azure DevOps pipeline using `Liquibase-Argo/automations/liquibase-release.yml`.
Run it manually on the branch or commit containing the release, and enter the
folder name (for example, `POC-Release-27.1`) and select the target environment.
The available environments are QA, QA2, QA3, Stage, UAT, and Prod; QA is the
default. The pipeline checks that
`Liquibase-Argo/Releases/<release name>/changelog.xml` exists, is non-empty,
and is well-formed XML with a Liquibase `databaseChangeLog` root element.
It rejects XML document type declarations. It then installs Java and
Liquibase, validates the changelog with Liquibase, and updates the selected
database. The XML check does not replace Liquibase validation, which must
succeed before update runs. The selected changelog must explicitly reference
the SQL scripts or other changelogs that should run.

The pipeline currently loads `VG-QASOW` for every environment, regardless of
the selection. Before using environment-specific targets, create and authorize
the variable groups `Trax-QA`, `Trax-QA2`, `Trax-QA3`, `Trax-Stage`, `Trax-UAT`,
and `Trax-Prod` in Azure DevOps, and switch the pipeline to its commented
`Trax-${{ parameters.environment }}` group reference. The active group must contain:

| Variable | Description |
| --- | --- |
| `DB_URL` | Target database JDBC URL |
| `DB_USERNAME` | Target database username |
| `DB_PASSWORD` | Target database password; mark this variable secret |

Set `LIQUIBASE_VERSION` as a pipeline variable or in each environment's variable
group.

The pipeline uses the `Xchange-Build` agent pool, as in the drift-detection
pipeline. Configure its database variables and any required driver or license
before running it. Restrict permission to run the pipeline and use the database
credentials, since update applies changes immediately.

## Assumed template contract

The included `adoTemplates/steps/steps-check-release-changelog.yml` template
accepts `releaseName` and exposes the checked, repository-relative path as
`$(releaseChangelogFile)` to later steps in the same job. It checks the release
name as well as the changelog so callers cannot bypass the name check.

The four templates referenced by the pipeline are external prerequisites and
must be present under `adoTemplates/steps/` before Azure DevOps can compile it.
The Java installer takes no parameters; the Liquibase installer takes
`liquibaseInstallDir` and `liquibaseVersion`, matching the drift pipeline.
Both the validate and update templates are assumed to take `changelogFile`,
`dbUrl`, `dbUsername`, `dbPassword`, and `liquibaseInstallDir`. They must
propagate Liquibase failures to the job and must not override the normal
success-only condition for update.

The `changelogFile` parameter is a path relative to the repository root.
Both templates must run Liquibase from that root and use the supplied path
consistently so changeset identities remain stable across runs. They must pass
credentials securely without printing them.

The POC release folders are placeholders: the 27.1 changelog is empty and the
27.2 changelog is not yet present. Add valid changelogs and scripts before
running either release.
