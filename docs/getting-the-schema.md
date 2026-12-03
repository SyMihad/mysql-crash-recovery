# Getting the schema

The recovery needs a `.sql` file with the `CREATE TABLE` statement of every table, exactly as the tables were on the crashed server. "Exactly" matters: the columns must be in the same order, with the same types, and with the same indexes and row format. A single difference makes the import fail with `Schema mismatch`.

The schema file must contain **structure only**. Rows from `INSERT` statements would be thrown away when the old files are imported, and loading a big file of inserts only costs time.

Pick the first option that's available to you.

## 1. An older dump of the same database

Any old dump works if the tables haven't changed since. If the dump also has data, make a structure-only copy by restoring it on any server and exporting it again:

```bash
mysql -u root -p -e "CREATE DATABASE tmp_schema"
mysql -u root -p tmp_schema < old-full-dump.sql
mysqldump -u root -p --no-data --routines tmp_schema > schema.sql
```

## 2. The application's migrations

Frameworks such as Laravel, Django or Rails can build the schema for you. Use the code version that ran on the crashed server, so the migrations match the database:

```bash
mysql -u root -p -e "CREATE DATABASE tmp_schema"
# point the app at tmp_schema, then e.g.:
php artisan migrate
mysqldump -u root -p --no-data tmp_schema > schema.sql
```

## 3. Another installation of the same application

If the same application runs elsewhere (another customer, staging, a teammate's laptop) on the same version, export the structure there:

```bash
mysqldump -u root -p --no-data app_db > schema.sql
```

## 4. From the crashed files themselves

### InnoDB: `ibd2sdi`

In MySQL 8, every `.ibd` file contains its own table definition. `ibd2sdi` ships with MySQL and prints it as JSON:

```bash
sudo ibd2sdi /backup/mysql-crashed/shop/orders.ibd > orders.json
```

The JSON lists every column (name, type, nullability, default), every index, and the row format. Use it to write the `CREATE TABLE` by hand, or to check a schema you already have.

### MyISAM: the `.sdi` file

The `.sdi` file next to a MyISAM table is the same kind of JSON and can be read directly:

```bash
sudo cat /backup/mysql-crashed/shop/settings_372.sdi | python3 -m json.tool | less
```

## Checking a schema before the real run

Load it into a throwaway database and compare it with what's in the `.sdi` JSON, especially:

- column order
- types and lengths: `INT` vs `BIGINT`, `VARCHAR(100)` vs `VARCHAR(150)`
- `ROW_FORMAT`. InnoDB defaults to `DYNAMIC`, but older tables are often `COMPACT`. Add `ROW_FORMAT=COMPACT` to the `CREATE TABLE` if the import complains about it.
- `CHARSET` and `COLLATE`
- columns that were added or removed in later migrations

You can also just run the recovery. A table with a wrong definition fails on its own, with an error that names the difference, and the other tables are still restored. Fix that one definition and rerun the table with `--skip-schema -t TABLE`.
