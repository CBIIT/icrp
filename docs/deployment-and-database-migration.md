# ICRP deployment and database migration

How a change reaches a tier, and how the database changes that go with it are applied. Written so
that anyone on the team can run a qa, stage or prod release.

This repository is **public**. Nothing here names a server, an IP address, an AWS account or a key
file. Those are in the access detail sheet, which is shared separately and is not committed.

---

## 1. The two halves of a release

An ICRP release has two independent halves, and they are applied by different means:

- **Code** — a container image built by the Deploy workflow from a branch and started on the
  tier's EC2 instance.
- **Database** — schema and stored procedure changes applied directly to that tier's SQL Server.
  The Deploy workflow does **not** touch the database. Nothing is automatic.

**The database half goes first.** Most ICRP changes add columns, views or procedures that the new
code reads. Deploy the code onto a database that does not have them and the site returns errors on
whatever pages use them, until the database catches up. Applying the database first is safe in the
other direction: the schema scripts are additive, so the old code keeps working until the new code
arrives.

The exception is a release where an existing stored procedure changes shape — a new required
parameter, a changed result set. Then neither order is safe on its own and the two halves must be
done back to back, in one sitting. Check for this before planning the window.

## 2. Branches and tiers

| Branch | Tier | Site |
|---|---|---|
| `dev` | dev | icrpartnership-dev.org |
| `qa` | qa | icrpartnership-test.org |
| `stage` | stage | icrpartnership-stage.org |
| `master` | prod | icrpartnership.org |

Work happens on `dev_<ticket>` branches, which are merged to `dev` by pull request. Promotion
upward is `dev` → `qa` → `stage` → `master`, each a merge of the whole lower branch, so a tier
always contains everything below it.

Before promoting, confirm the lower branch really holds what you think:

```bash
scripts/local-tier-status.sh <tier> --code-only
```

## 3. What the Deploy workflow does

`.github/workflows/deploy.yml`, run from the Actions tab or with `gh`:

```bash
gh workflow run deploy.yml --repo CBIIT/icrp --ref <branch> -f tier=<tier>
```

In order, it:

1. Assumes the tier's AWS deploy role. The account id and role come from the GitHub **environment**
   named after the tier, so the environment's variables decide which account and instance are used.
2. Builds the container image from `docker/icrp.dockerfile` **at the branch given by `--ref`**, and
   pushes it to ECR tagged `<branch>-<timestamp>` and `<branch>-latest`.
3. Finds the running EC2 instance whose `Name` tag matches the environment variable
   `EC2_INSTANCE_NAME`.
4. Through AWS Systems Manager, on that instance: logs in to ECR, pulls `<branch>-latest`, stops
   and removes the existing `icrp` container, and starts a new one on port 80 with the server's own
   `settings.php` mounted read-only, plus the `files`, `data`, `sync` and log directories mounted
   read-write.
5. Polls the SSM command for up to five minutes and fails if it does not succeed.

### Two things to know before running it

**The branch and the tier are independent inputs.** Nothing stops `--ref dev -f tier=prod`. The
workflow will cheerfully build `dev` and start it on production. Always pass the branch that
matches the tier from the table above, and check the run summary afterwards: it prints the tier and
the branch it actually used.

**The cache rebuild only runs on dev.** The final SSM step is wrapped in a condition that fires
only when the tier is `dev`. On dev the workflow waits for the site to answer and then runs
`drush cr`. On **qa, stage and prod it does neither**. Drupal's caches, including the compiled
router, live in the tier's MySQL database and therefore survive the container being replaced, so a
release that adds routes, services or permissions will appear to deploy successfully while the new
paths return 404. On those three tiers the cache rebuild is a manual step — see section 5.

## 4. The database half

Database changes are delivered as a release package rather than applied by hand, so that the same
reviewed scripts run on every tier. A package has four parts:

| Part | Purpose |
|---|---|
| `build.sh` | Regenerates the scripts below from the working tree and stamps the git ref it built from. |
| `precheck.sql` | Read-only. Changes nothing. Reports whether the tier is ready and whether anything would block. |
| `apply.sql` | The release. Guarded throughout, so it is safe to run again after a failure. |
| `rollback.sql` | Restores the previous stored procedure definitions and reverses the schema. |

Build the package from **the same ref the tier will run**, so that the stored procedure bodies
match the deployed PHP. `build.sh` records the ref in a header comment in each file; check it
before running anything.

### How the scripts are written

Three conventions make a package re-runnable and reversible. New packages should follow them.

- **Guarded.** Every change is wrapped in a test — `IF NOT EXISTS` before adding a column,
  `DROP ... IF EXISTS` before creating a procedure — so running the file twice is harmless.
- **Self-backing.** Before replacing any stored procedure, the apply script copies the current
  definitions out of `sys.sql_modules` into a backup table in the same database. Rollback restores
  from that table, not from the repository, because a tier's procedures drift from the repository
  over time. The backup is taken once per server and marked with a sentinel row, so a second run
  can never record post-release definitions as the baseline.
- **Tier-agnostic.** The scripts name no server and no tier. The runner chooses the target.

### Running a package

Whatever tool you use to reach the tier's SQL Server, the order is the same:

1. Run `precheck.sql` and read every section. Do not continue past a stop condition.
2. Run `apply.sql`. Its last section verifies itself.
3. Verify the tier as a whole (section 5).

Two properties the runner must have, however you connect: it must stop at the first error rather
than carrying on through the rest of the file, and it must save its output somewhere, because the
verification sections are the record that the release worked.

A runner that does both and reaches any tier through the bastion is in the repository as
`scripts/local-db-run-sql-tier.sh`; the access detail sheet covers its prerequisites. It is one
option, not a requirement.

### Stop conditions

Stop and investigate rather than pressing on if the precheck shows:

- **Insufficient rights.** The login must be able to create tables and procedures in both
  `icrp_data` and `icrp_dataload` on that tier.
- **A procedure count that does not match the package.** The server is not the version the package
  was built against.
- **Blocked requests, or a session holding an open transaction.** `ALTER TABLE` takes a schema
  modification lock. It will queue behind that session and then block everything that arrives
  after it, which turns a slow release into an outage.
- **A database compatibility level below what the release needs.** Newer T-SQL — `THROW`,
  `STRING_SPLIT` — fails at the statement that uses it, which may be in the middle of the release.

### Timing

On SQL Server Web and Standard Edition, which is what every ICRP tier runs, adding a `NOT NULL`
column with a default rewrites every row of the table rather than being a metadata-only change.
On `Project` and `ProjectFunding` that takes minutes and holds locks throughout. Run it in a quiet
period, and on prod inside an agreed window.

## 5. After deploying

1. **Rebuild Drupal's caches.** Required on qa, stage and prod, because the workflow only does this
   on dev. Run on the tier's EC2 instance:

   ```bash
   sudo docker exec --user icrp --workdir /var/www/html icrp \
     /var/www/html/vendor/bin/drush --uri=https://<tier site> cr
   ```

2. **Check for pending database updates and configuration changes.** A release that ships Drupal
   update hooks or configuration needs these; most ICRP releases do not. Check before running:

   ```bash
   sudo docker exec --user icrp --workdir /var/www/html icrp \
     /var/www/html/vendor/bin/drush updatedb:status
   ```

3. **Verify the tier.** This checks the branch, the deployed commit and the live site together,
   including a database probe:

   ```bash
   scripts/local-tier-status.sh <tier>
   ```

   A 404 on a new route after a successful deploy almost always means step 1 was skipped. A 500 on
   a page that reads new columns means the database half has not been applied.

4. **Move the tickets.** Once qa is verified, the tickets go to Ready for QA Testing and are
   assigned to the tester. QA tests on qa only.

## 6. If a release goes wrong

**Code.** Re-run the Deploy workflow with the previous branch state. Because images are tagged
`<branch>-latest` and the container always pulls that tag, rolling back means deploying a ref whose
build produces the correct image, not re-pointing a tag.

**Database.** Run the package's `rollback.sql`. Read its warnings first: reversing a schema change
drops the columns it added, so any data entered into those columns since the release is lost. On
prod, export the affected columns before rolling back. Rollback refuses to reverse the schema if it
could not restore every procedure, so that a half-restored tier is not left looking complete.

**Both.** Roll the code back first, then the database. That is the reverse of the apply order and
keeps the site on code that matches whatever the database currently is.

## 7. Before your first upper-tier release

- Access to the tier's EC2 instance, either by SSH through the bastion or through the AWS console's
  Session Manager.
- A way to run SQL against the tier's SQL Server, and a login with rights on both databases.
- Repository write access, and permission to run workflows against the `stage` and `prod` GitHub
  environments.
- The site hosts resolve only on the NIH network or VPN.

The access detail sheet lists the specific instances, endpoints and logins. It is not in this
repository.
