# Emergency guide: MySQL crashed, now what?

Follow these steps in order. The first ones are the least risky, so don't skip straight to the end.

- [1. Stop and make a copy](#1-stop-and-make-a-copy)
- [2. Try to start the old server in recovery mode](#2-try-to-start-the-old-server-in-recovery-mode)
- [3. Prepare a clean MySQL server](#3-prepare-a-clean-mysql-server)
- [4. Get the table definitions](#4-get-the-table-definitions)
- [5. Run the recovery](#5-run-the-recovery)
- [6. Check the result](#6-check-the-result)
- [7. Afterwards](#7-afterwards)

---

## 1. Stop and make a copy

Every recovery attempt changes files. Make a full copy of the data directory first, and only ever work from the copy.

```bash
sudo systemctl stop mysql            # the service is called mysqld on Fedora/RHEL
sudo cp -a /var/lib/mysql /backup/mysql-crashed
sudo du -sh /var/lib/mysql /backup/mysql-crashed   # the sizes should match
```

`cp -a` keeps owners and permissions. If the disk itself is failing, copy the data to a different disk.

Not sure where the data directory is? Look for `datadir` in the config:

```bash
grep -r datadir /etc/mysql /etc/my.cnf /etc/my.cnf.d 2>/dev/null
```

A data directory looks like this:

```
/var/lib/mysql/
├── auto.cnf
├── ibdata1                 # InnoDB system tablespace
├── #ib_redo*/ or ib_logfile0, ib_logfile1   # InnoDB redo log
├── mysql.ibd               # MySQL 8 data dictionary
├── mysql_upgrade_info      # MySQL version (older 8.0 releases only)
├── mysql/  performance_schema/  sys/
├── shop/                   # one folder per database
│   ├── customers.ibd       # InnoDB table: data + definition
│   ├── orders.ibd
│   ├── settings.MYD        # MyISAM table: data
│   ├── settings.MYI        #               indexes
│   └── settings_372.sdi    #               definition (JSON)
└── blog/
    └── ...
```

## 2. Try to start the old server in recovery mode

If the old server can still start in **read-only recovery mode**, a normal `mysqldump` is the cleanest way out. It also keeps the most recent changes, which file-level recovery can lose (see [How it works](how-it-works.md#what-can-be-lost)).

Do this on the copy or on the original, but never on your only copy. Add this to the `[mysqld]` section of the config:

```ini
[mysqld]
innodb_force_recovery = 1
```

Start MySQL. If it doesn't start, raise the value one step at a time, up to `6`. Values of `4` and above can permanently damage data files, which is why you made a copy first.

If it starts, dump everything and restore the dump on a healthy server:

```bash
mysqldump -u root -p --all-databases --routines --events > everything.sql
```

If it won't start at any level, or the dump fails on some tables, continue with file-level recovery below.

## 3. Prepare a clean MySQL server

You need a running, healthy MySQL server to import into. That can be the same machine after a reinstall, a new machine, or a Docker container.

- **Use the same MySQL version as the crashed server.** Every table definition records the version that wrote it as `mysqld_version_id` (`80036` means 8.0.36). The script reads it and warns you when it differs. To look it up yourself:
  ```bash
  sudo cat /backup/mysql-crashed/mysql_upgrade_info          # older 8.0 releases only
  sudo grep -o '"mysqld_version_id":[0-9]*' /backup/mysql-crashed/shop/*.sdi | head -1
  sudo ibd2sdi /backup/mysql-crashed/shop/customers.ibd | grep -m1 mysqld_version_id
  ```
  Docker makes it easy to run an exact version: `docker run -d -e MYSQL_ROOT_PASSWORD=secret -v /backup/mysql-crashed:/crashed:ro mysql:8.0.36`
- **Start it with an empty data directory.** Don't point it at the crashed folder.
- **For MyISAM tables**, check that `secure_file_priv` is set (MySQL uses that folder to import `.sdi` files):
  ```sql
  SELECT @@secure_file_priv;   -- e.g. /var/lib/mysql-files/ ; NULL means import is disabled
  ```

Reinstalling MySQL on the same machine (Ubuntu/Debian example, **only after step 1**):

```bash
sudo systemctl stop mysql
sudo mv /var/lib/mysql /var/lib/mysql.broken      # move it aside; don't delete it yet
sudo apt-get install --reinstall mysql-server     # or purge and install again
sudo mysqld --initialize-insecure --user=mysql    # only if the data directory wasn't recreated
sudo systemctl start mysql
```

## 4. Get the table definitions

Every table has to be created on the new server with **exactly** the same definition it had before. See [Getting the schema](getting-the-schema.md) for where to find it.

## 5. Run the recovery

Check which engines your tables use. In the copy, `.ibd` files are InnoDB and `.MYD`/`.MYI` files are MyISAM:

```bash
sudo ls /backup/mysql-crashed/shop
```

Run the script for each database:

```bash
./mysql-recover.sh -d shop -b /backup/mysql-crashed -s shop-schema.sql --check 2>&1 | tee recover-shop.log
```

It shows the plan, asks you to type the database name, and then prints one line per table.

For several databases with the same structure (one application with many customers, for example):

```bash
for db in client_a client_b client_c; do
    ./mysql-recover.sh -y --check -d "$db" -b /backup/mysql-crashed -s app-schema.sql 2>&1 | tee "recover-$db.log"
done
```

## 6. Check the result

- Read the summary at the end of the run. Everything listed there needs attention.
- With `--check`, every restored table has already been through `CHECK TABLE`.
- Compare row counts with what you expect, and open the application and try it.
- Failed tables: see [Troubleshooting](troubleshooting.md). Fix the cause, recreate the table, and rerun only that table:
  ```bash
  ./mysql-recover.sh -d shop -b /backup/mysql-crashed --skip-schema -t orders
  ```

## 7. Afterwards

- Make a proper dump right away: `mysqldump --single-transaction --routines --events shop > shop.sql`
- Rebuild the tables so the files get rewritten cleanly: `mysqlcheck -u root -p --optimize shop`
- Keep the copy of the crashed data directory until you're sure nothing is missing.
- Set up regular backups (`mysqldump` from cron, or Percona XtraBackup), and test restoring them now and then.
- Consider converting MyISAM tables to InnoDB (`ALTER TABLE t ENGINE=InnoDB`). MyISAM tables are much more easily damaged by a crash.
