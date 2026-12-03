# mysql-crash-recovery

Recover MySQL 8 databases from the raw data files of a crashed server when there is no usable backup. It handles **InnoDB** (`.ibd`) and **MyISAM** (`.MYD` / `.MYI` / `.sdi`) tables, including databases that mix the two.

Use it when:

- MySQL won't start any more, but the data directory (`/var/lib/mysql`) is still there
- you reinstalled MySQL or moved to a new machine and only have a copy of the old data folder
- you get `Table 'x' doesn't exist in engine` after a crash or a broken upgrade

> [!WARNING]
> **Copy the crashed data directory before doing anything else**, and work only from the copy:
> `sudo cp -a /var/lib/mysql /backup/mysql-crashed`
> This script only reads from the backup folder, but other recovery steps may change files.

New to this? Start with the **[emergency guide](docs/emergency-guide.md)**. It walks through the whole recovery, including the easier option to try first.

## How it works

A fresh MySQL server can't simply load old data files. Each table has to be defined first, then its old data file is swapped in:

| Engine | Steps |
|---|---|
| InnoDB | `DISCARD TABLESPACE` → copy the old `table.ibd` → `IMPORT TABLESPACE` |
| MyISAM | `DROP TABLE` → copy the old `table.MYD` + `table.MYI` → `IMPORT TABLE FROM 'table.sdi'` |

`mysql-recover.sh` does this for every table in a database. It checks each table's engine, finds the right `.sdi` file even when MySQL has cut the name short, turns foreign key checks off where needed, and prints a per-table summary at the end. More detail: [How it works](docs/how-it-works.md).

## Try it first, safely

The demo runs everything in throwaway Docker containers. It builds a demo shop database with dummy data (4 InnoDB and 4 MyISAM tables), stops that server as if it had died, recovers the data on a fresh server, and checks that every table is identical:

```bash
git clone https://github.com/SyMihad/mysql-crash-recovery.git
cd mysql-crash-recovery
./examples/docker-demo.sh
```

```
### 6. Comparing old and recovered tables
  MATCH  customers                       8 rows
  MATCH  notification_logs            2000 rows
  MATCH  order_items                    10 rows
  ...
PASS: every table was recovered with identical data.
```

Your own MySQL isn't touched. See [examples/](examples/) for details.

## Requirements

- **MySQL 8.0 or newer** to recover into, ideally the **same version** as the crashed server
- The crashed server's data directory, or at least the folder of the database you want back
- A **structure-only `.sql` file** with the original `CREATE TABLE` statements (see [Getting the schema](docs/getting-the-schema.md))
- `sudo`, to copy files into the MySQL data directory
- Bash 4+

MariaDB: the InnoDB part may work. The MyISAM part needs `IMPORT TABLE`, which only exists in MySQL 8.

## Usage

```bash
./mysql-recover.sh -d DATABASE -b BACKUP_DATADIR -s SCHEMA.sql
```

Example: the old data directory was copied to `/backup/mysql-crashed`, and it contains the folder `shop`:

```bash
./mysql-recover.sh -d shop -b /backup/mysql-crashed -s shop-schema.sql --check
```

```
==> Recovery plan
  Server:        8.0.40 (data directory /var/lib/mysql)
  Restore into:  shop
  Data files:    /backup/mysql-crashed/shop
  Schema:        shop-schema.sql

Type the database name (shop) to continue: shop
==> Creating database and tables from shop-schema.sql
==> Restoring tables
  OK      customers (InnoDB)
  OK      orders (InnoDB)
  OK      settings (MyISAM)
  FAILED  invoices: import: ERROR 1808 (HY000): Schema mismatch (...)

==> Summary for shop
  Restored:        3
  Failed:          1
```

### Options

| Option | Meaning |
|---|---|
| `-d, --database NAME` | Database to restore into (created if missing) |
| `-b, --backup-dir DIR` | The crashed data directory, i.e. the folder with one sub-folder per database |
| `-s, --schema FILE` | Structure-only `.sql` file for this database |
| `--skip-schema` | The tables already exist in the database; don't load a schema |
| `-S, --source-db NAME` | Folder name in the backup, if it differs from `-d` (restore `old_shop` into `shop`) |
| `-u, --user USER` | MySQL user (default `root`) |
| `-t, --tables LIST` | Only restore these tables, e.g. `-t users,orders` |
| `--check` | Run `CHECK TABLE` on every restored table at the end |
| `-y, --yes` | Don't ask for confirmation |

**Password:** taken from `MYSQL_PWD` if set, otherwise the script asks for it. It is passed to `mysql` through a private temporary file and never appears in the process list. On Ubuntu, where `root` logs in with `auth_socket`, run the script with `sudo` and press Enter at the prompt.

**Exit code:** `0` when every table worked, `2` when some failed, `1` on a setup error.

### Many databases

One database per run. Loop over them:

```bash
for db in client_a client_b client_c; do
    ./mysql-recover.sh -y --check -d "$db" -b /backup/mysql-crashed -s app-schema.sql 2>&1 | tee "recover-$db.log"
done
```

When all databases come from the same application, they can share one schema file.

## Documentation

| | |
|---|---|
| [Emergency guide](docs/emergency-guide.md) | Step-by-step, from "MySQL won't start" to "data is back" |
| [How it works](docs/how-it-works.md) | Data files, data dictionary, `.sdi` names, what can be lost |
| [Getting the schema](docs/getting-the-schema.md) | Where to find the exact `CREATE TABLE` statements |
| [Troubleshooting](docs/troubleshooting.md) | Every common error and what to do about it |
| [Examples](examples/) | Demo database with dummy data and the Docker demo |

## Project structure

```
mysql-crash-recovery/
├── mysql-recover.sh          # the recovery script
├── docs/
│   ├── emergency-guide.md
│   ├── how-it-works.md
│   ├── getting-the-schema.md
│   └── troubleshooting.md
├── examples/
│   ├── README.md
│   ├── docker-demo.sh        # end-to-end demo in throwaway containers
│   └── demo_shop/
│       ├── schema.sql        # structure: 4 InnoDB + 4 MyISAM tables
│       └── data.sql          # dummy data
├── LICENSE
└── README.md
```

## Limitations

- Database and table names may only contain letters, digits and `_`. Other characters are stored under encoded file names, which aren't handled.
- Partitioned tables aren't handled.
- InnoDB and MyISAM only. Other engines are reported as skipped.
- MyISAM tables from MySQL 5.7 or older (`.frm`, no `.sdi`) need the manual steps in [Troubleshooting](docs/troubleshooting.md#no-matching-sdi-file-in-the-backup-myisam).
- Only intact files can be recovered. Changes still in the InnoDB redo log at the time of the crash are lost ([why](docs/how-it-works.md#what-can-be-lost)).

## License

[MIT](LICENSE)
