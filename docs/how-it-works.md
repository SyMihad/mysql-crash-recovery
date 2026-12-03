# How it works

## Why the files can't just be copied back

In MySQL 8, table definitions live in a central **data dictionary** (`mysql.ibd`), not next to the table files. When a server crashes badly, the data dictionary and the InnoDB system files (`ibdata1`, redo logs) are often what's damaged. The table files themselves may be perfectly fine.

A fresh server doesn't know about those tables. Copying a `.ibd` file into its data directory does nothing: the server ignores files it has no dictionary entry for. So recovery has two parts:

1. **Define the table** on the new server, using the exact original `CREATE TABLE`
2. **Attach the old data file** to that definition

## InnoDB tables

With `innodb_file_per_table` (the default since MySQL 5.6), each InnoDB table is a single `table.ibd` file that holds both its data and its indexes.

```sql
SET FOREIGN_KEY_CHECKS = 0;
ALTER TABLE orders DISCARD TABLESPACE;   -- deletes the new, empty orders.ibd
-- copy the old orders.ibd into the data directory, owned by mysql:mysql
ALTER TABLE orders IMPORT TABLESPACE;    -- attaches the old file to the definition
```

During the import, InnoDB checks that the file matches the table definition: the same columns in the same order, the same types, the same row format and the same indexes. If anything differs, the import stops with `Schema mismatch`.

Normally a `.cfg` file, made with `FLUSH TABLES ... FOR EXPORT` on the old server, tells InnoDB the exact file layout. After a crash there is no `.cfg`, so MySQL shows a warning and imports anyway. If a `.cfg` file happens to exist in the backup, the script uses it.

Foreign key checks must be off in the same session, otherwise MySQL refuses to discard the tablespace of a table that other tables reference. The script sends `SET FOREIGN_KEY_CHECKS=0` together with each statement for this reason.

## MyISAM tables

A MyISAM table is three files:

| File | Contents |
|---|---|
| `table.MYD` | data |
| `table.MYI` | indexes |
| `table_NNN.sdi` | the table definition as JSON (MySQL 8+, replaces the old `.frm` file) |

MyISAM has no discard/import. Instead, MySQL 8 has `IMPORT TABLE`, which creates the table from its `.sdi` file and uses the `.MYD`/`.MYI` files already in the data directory:

```sql
DROP TABLE settings;                      -- removes the new, empty table
-- copy settings.MYD and settings.MYI into the data directory
-- copy the .sdi file into the secure_file_priv folder
IMPORT TABLE FROM '/var/lib/mysql-files/shop/settings.sdi';
```

The `.sdi` file must be inside the folder named by `secure_file_priv`, and the server must be able to read it.

### .sdi file names

The `.sdi` file isn't simply named after the table. MySQL uses **the first 16 characters of the table name**, an underscore, and an internal id:

| Table | .sdi file |
|---|---|
| `users` | `users_101.sdi` |
| `notification_logs` | `notification_log_205.sdi` |
| `product_view_statistics` | `product_view_sta_310.sdi` |
| `product_view_stats_daily` | `product_view_sta_311.sdi` |

The script looks for `<first 16 characters>_<digits>.sdi`. When two tables share the first 16 characters, as in the last two rows, it reads each candidate file and picks the one whose JSON contains the table's name.

## What the script does, in order

1. **Checks:** sudo access, the backup folder, the MySQL connection, the server's data directory and `secure_file_priv`, the version of the crashed server compared with this one, and that the target database is empty
2. **Shows the plan** and waits for you to type the database name
3. **Creates the database** and loads your schema file
4. **Reads every table and its engine** from `information_schema`
5. **For each table:**
   - InnoDB → discard, copy `.ibd` (and `.cfg` if present), fix ownership, import
   - MyISAM → find the `.sdi`, copy it to the import folder, drop the table, copy `.MYD`/`.MYI`, fix ownership, `IMPORT TABLE`
   - anything else → skipped and reported
   - if the file is missing from the backup → nothing is changed and the table is reported
6. **Optionally runs `CHECK TABLE`** on every restored table (`--check`)
7. **Prints a summary** and exits with `2` if any table failed

The backup folder is only read. All changes happen on the new server.

## What can be lost

InnoDB doesn't write every change straight into the `.ibd` file. Changes first go to the **redo log**, and are copied into the table files a little later. After a clean shutdown everything is in the `.ibd` files. After a crash, the latest changes may still be only in the redo log.

File-level recovery uses only the `.ibd` files, so:

- changes from the last moments before the crash may be missing
- a table can occasionally contain a page that was half written. `CHECK TABLE` (the `--check` option) finds this.

That's why the [emergency guide](emergency-guide.md) asks you to try `innodb_force_recovery` first. When the old server can still start, its redo log gets applied.

MyISAM has no redo log. Whatever was in the files at the moment of the crash is what you get. MyISAM files are also more often left marked as "crashed"; `REPAIR TABLE` usually fixes that.
