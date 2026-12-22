# Liquibase release build and deployment

Create two Azure DevOps pipelines from this repository:

1. **Liquibase-Release-Build**, using `liquibase-build.yml`. The deployment
   pipeline resource refers to this exact pipeline name; update its `source` if
   your Azure DevOps pipeline has a different name.
2. A deployment pipeline using `liquibase-release.yml`.

Run the build manually against the desired branch or commit and provide a
release folder name, such as `POC-Release-27.1`. It checks the release name
and changelog XML, copies the entire release folder to a staging directory,
installs Java and Liquibase, then runs `validate` and Liquibase Secure
`checks run --checks-scope=changelog` against an **offline SQL Server**
connection. Only a successful build publishes `release-package/release.zip`.
The zip contains:

```text
manifest.json
Liquibase-Argo/Releases/<release name>/changelog.xml
Liquibase-Argo/Releases/<release name>/scripts/...
reports/release-changelog-check.txt
reports/liquibase-validate.txt
reports/liquibase-checks.txt
```

The manifest records the release name, build ID, and source commit. The same
relative changelog path is used for build and deployment. Symbolic links are
rejected so that the package does not depend on files outside the release.
Place all referenced changelogs and scripts inside the selected release folder;
the build runs Liquibase against the staged copy, not the source checkout.
Review the packaged reports and protect artifact access: SQL and check results
may contain sensitive information.

The offline checks do not inspect the state of any real database or prove that
the update will succeed on a target. `status` is not run in the build. Default
enabled changelog-scoped Secure checks are used; their availability and output
depend on the installed Liquibase version and license.

Run the deployment pipeline manually. In the **Resources** version picker,
select the successful `Liquibase-Release-Build` run to deploy and choose the
target environment. If no version is selected, Azure DevOps may select the
latest eligible build automatically; always explicitly select and verify the
intended run. The pipeline downloads that run's artifact, verifies its build ID
and source commit, and runs Liquibase validate, status, and update in that
order on its packaged changelog. Status reports pending changes without applying
them; if it fails, update does not run. Select the same build run for each
environment to promote the same release contents.

The deployment uses its own checked-out pipeline templates and runner, so pin
or govern that pipeline's source branch and the Liquibase version as well as
the artifact when reproducibility matters. Configure Azure DevOps approvals,
permissions, and protected variable groups for sensitive environments before
deploying. The pipeline itself does not add an approval gate.

## Configuration and prerequisites

- Authorize `TRAX-LIQUIBASE-SHARED` for both pipelines. It must provide
  `LIQUIBASE_VERSION` and a secret `LIQUIBASE_LICENSE_KEY` valid for Liquibase
  Secure checks.
- Authorize `Trax-Dev`, `Trax-QA`, `Trax-QA2`, `Trax-QA3`, `Trax-Stage`,
  `Trax-UAT`, and `Trax-Prod` as needed. Each target group must provide
  `DB_URL`, `DB_USERNAME`, and secret `DB_PASSWORD`. Avoid defining these names
  or the shared variables in multiple groups.
- Both pipelines use the existing `ubuntu-22.04` agent pool. Ensure its agents
  have PowerShell, Bash, archive utilities, and any needed JDBC driver.
- The Java and Liquibase installer templates are assumed to exist at
  `adoTemplates/steps/steps-install-java.yml` and
  `adoTemplates/steps/steps-install-liquibase.yml`. The latter accepts
  `liquibaseInstallDir` and `liquibaseVersion` and must install an executable
  at `<liquibaseInstallDir>/liquibase`. These two templates are not included
  here and must be provided before Azure DevOps can compile the pipelines.
- The included validate, status, and update templates use the shared
  `scripts/run-liquibase.sh` runner; the build uses it for checks as well.
  Credentials and the license are passed through environment variables, not
  command arguments.

The POC release folders are placeholders: the 27.1 changelog is empty and the
27.2 changelog is not yet present. Add valid changelogs and scripts before
running either release.
