# Updating the ICRP database schema on stage and production

Terse procedure. Background and reasoning are in `docs/deployment-and-database-migration.md`;
servers, logins and the bastion are in the access detail sheet, shared separately.

Example commands are for **stage**. For production substitute `master` for the branch and `prod`
for the tier throughout.

## Before you start

- NIH VPN, and Docker Desktop running.
- The tier's SQL Server login and password. The password is the `password` value in the **second**
  `$config['icrp_database']` block of `settings.php` on that tier's server.
- A target file `scripts/local-db/remote-stage.env`, copied from `scripts/local-db/remote.env.example`
  and filled in, then excluded from git because it names hosts:

```bash
printf '/scripts/local-db/remote-stage.env\n/scripts/local-db/run-logs/\n' >> .git/info/exclude
```

## Order

Database first, then code, then cache. Deploying the code first makes the pages that read the new
columns fail until the database catches up.

## Steps

1. Get the branch the tier will run, and build the package from it:

```bash
git checkout stage && git pull
```

```bash
scripts/local-db/release-11791/build.sh
```

2. Precheck. Changes nothing:

```bash
scripts/local-db-run-sql-tier.sh --tier stage scripts/local-db/release-11791/precheck.sql
```

3. Read the output. **Stop and ask** if any of these:

   - section 1 `compatibility_level` is below 110
   - section 2 has any `0` — the login cannot create tables or procedures
   - section 4 `found_of_33` is not 33
   - section 6 shows blocked requests or a session with an open transaction

4. Apply. Takes minutes: it rewrites every row of `Project` and `ProjectFunding`. Run it in a quiet
   period:

```bash
scripts/local-db-run-sql-tier.sh --tier stage scripts/local-db/release-11791/apply.sql
```

   Expect at the end: four column lengths, five `1`s, `replaced` = 33, `inactive_projects` = 0.

5. Deploy the code:

```bash
gh workflow run deploy.yml --repo CBIIT/icrp --ref stage -f tier=stage
```

6. Rebuild Drupal's cache. **Required** — the workflow only does this on dev, and without it new
   routes return 404. On the tier's EC2 instance (Session Manager, or SSH via the bastion):

```bash
sudo docker exec --user icrp --workdir /var/www/html icrp \
  /var/www/html/vendor/bin/drush --uri=https://icrpartnership-stage.org cr
```

7. Verify:

```bash
scripts/local-tier-status.sh stage
```

   Everything should pass. A 404 means step 6 was skipped. A 500 on Project Details means step 4
   did not take.

## Notes

- Steps 2, 4 and 7 save their full output under `scripts/local-db/run-logs/`.
- For prod the runner makes you type `prod` in full instead of `yes`.
- `apply.sql` is guarded throughout, so re-running it after a failure is safe.

## If it goes wrong

```bash
scripts/local-db-run-sql-tier.sh --tier stage scripts/local-db/release-11791/rollback.sql
```

Rollback drops the status columns, so any project inactivated since the release loses that flag.
On production, export `Project(ProjectID, IsActive)` and `ProjectFunding(ProjectFundingID, IsActive)`
first. Roll the code back before the database.
