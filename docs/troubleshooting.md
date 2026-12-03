# Troubleshooting

## Rerunning a single table

Every fix below ends the same way. A failed table is left **empty**: an InnoDB table without its tablespace, or a MyISAM table that has been dropped. Your backup files are never changed, so you can always try again:

```sql
-- in the restored database
SET FOREIGN_KEY_CHECKS = 0;   -- needed if other tables reference this one
DROP TABLE IF EXISTS orders;
-- the corrected CREATE TABLE orders (...);
```

```bash
./mysql-recover.sh -d shop -b /backup/mysql-crashed --skip-schema -t orders
```

## Errors during the run

### `Schema mismatch (...)`

The `CREATE TABLE` doesn't match the old `.ibd` file. The text in brackets says what differs:

| Message contains | Fix |
|---|---|
| `Table has ROW_TYPE_DYNAMIC row format, .ibd file has ROW_TYPE_COMPACT` | Add `ROW_FORMAT=COMPACT` to the `CREATE TABLE` (or whichever format the message names) |
| `Number of columns don't match` | A column was added or removed since your schema was made. Compare with `ibd2sdi` output |
| `Column x precise type mismatch` | Type or length differs, e.g. `INT` vs `BIGINT`, `VARCHAR(100)` vs `VARCHAR(191)`, or the charset |
| `Index x not found in tablespace meta-data file` | An index differs or is missing |

See [Getting the schema](getting-the-schema.md) for reading the real definition from the `.ibd` file.

### `Tablespace is missing for table` / `Table 'x' doesn't exist in engine`

The `.ibd` file isn't where MySQL expects it, or it's damaged. Check that the file is in the backup and isn't 0 bytes.

### `Internal error: Cannot reset LSNs` / `Tablespace for table exists`

Usually a leftover `.ibd` file in the new server's data directory. Look in `/var/lib/mysql/<db>/` for a stray `table.ibd` with no matching table, remove it, and rerun the table.

### `secure_file_priv is NULL` (MyISAM)

`IMPORT TABLE` is disabled. Set a folder in the MySQL config and restart:

```ini
[mysqld]
secure_file_priv = /var/lib/mysql-files
```

```bash
sudo mkdir -p /var/lib/mysql-files && sudo chown mysql:mysql /var/lib/mysql-files
sudo systemctl restart mysql
```

### `no matching .sdi file in the backup` (MyISAM)

The `.sdi` file only exists for MyISAM tables created or upgraded by MySQL 8. Older servers (5.7 and earlier) stored the definition in `table.frm` instead, and `IMPORT TABLE` can't read those. For those tables:

1. Create the table on the new server from your schema
2. Stop MySQL, copy the old `.MYD` and `.MYI` over the new ones, `chown mysql:mysql`, and start MySQL
3. Run `REPAIR TABLE t` and `CHECK TABLE t`

### `Permission denied` / `Can't get stat of '...sdi' (OS errno 13)`

- The copied files must be owned by `mysql:mysql`. The script does this, but check if you copied anything by hand.
- **AppArmor** (Ubuntu) and **SELinux** (Fedora/RHEL) only let MySQL read certain folders. Keep the `.sdi` files in the `secure_file_priv` folder (the script does that). On SELinux you may need `sudo restorecon -Rv /var/lib/mysql /var/lib/mysql-files`.

### `Could not connect to MySQL`

- Is the new server running? `systemctl status mysql`
- On Ubuntu, `root` often uses `auth_socket`: run the script with `sudo` and press Enter at the password prompt.
- Otherwise use `-u` with an account that has full privileges.

### `Database 'x' already has N tables`

The script won't load a schema over existing tables. Use an empty database: `DROP DATABASE x;` if it's yours to drop, or restore into a new name and point `-S` at the old folder:

```bash
./mysql-recover.sh -d shop_recovered -S shop -b /backup/mysql-crashed -s shop-schema.sql
```

If the tables in it *are* the recreated tables, use `--skip-schema`.

## After the run

### `CHECK TABLE` reports problems

- **MyISAM:** `REPAIR TABLE t;` usually fixes it. If not, stop MySQL and run `myisamchk -r /var/lib/mysql/<db>/t.MYI`.
- **InnoDB:** export what's still readable and reload it:
  ```bash
  mysqldump shop orders > orders.sql   # may stop at the damaged page
  ```
  If even that fails, start the new server with `innodb_force_recovery = 1` (up to `3`), dump the table, then remove the setting.

### Data from just before the crash is missing

This is expected with file-level recovery: the newest changes were still in the InnoDB redo log. See [What can be lost](how-it-works.md#what-can-be-lost).

### `AUTO_INCREMENT` starts from 1 again

With no `.cfg` file, the counter may not be recovered. Set it past the largest id:

```sql
SELECT MAX(id) FROM orders;
ALTER TABLE orders AUTO_INCREMENT = 100001;   -- any number above MAX(id)
```

## Version differences

The import works most reliably when the new server runs **exactly** the version of the crashed one. The script warns when they differ. If imports fail with odd errors on a different version, run the exact old version in Docker, recover there, then dump and move the data to your real server:

```bash
docker run -d --name recover -e MYSQL_ROOT_PASSWORD=secret \
    -v /backup/mysql-crashed:/crashed:ro -v "$PWD":/work:ro mysql:8.0.36
docker exec -it -e MYSQL_PWD=secret recover \
    bash /work/mysql-recover.sh -d shop -b /crashed -s /work/shop-schema.sql
docker exec -e MYSQL_PWD=secret recover mysqldump -uroot shop > shop.sql
```
