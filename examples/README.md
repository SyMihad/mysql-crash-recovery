# Examples

## demo_shop: a dummy database

[`demo_shop/`](demo_shop/) is a small, made-up online shop for trying the recovery. It isn't real data.

| Table | Engine | Rows | Why it's there |
|---|---|---|---|
| `customers` | InnoDB | 8 | referenced by a foreign key |
| `products` | InnoDB | 6 | referenced by a foreign key |
| `orders` | InnoDB | 6 | has a foreign key to `customers` |
| `order_items` | InnoDB | 10 | has foreign keys to `orders` and `products` |
| `settings` | MyISAM | 4 | short name |
| `notification_logs` | MyISAM | 2000 | name longer than 16 characters (`.sdi` file is `notification_log_NNN.sdi`) |
| `product_view_statistics` | MyISAM | 6 | shares its first 16 characters with the next table |
| `product_view_stats_daily` | MyISAM | 180 | both `.sdi` files start with `product_view_sta_` |

- [`schema.sql`](demo_shop/schema.sql): structure only. This is the kind of file you pass to `-s`.
- [`data.sql`](demo_shop/data.sql): the dummy rows.

## docker-demo.sh: the whole recovery, end to end

```bash
./examples/docker-demo.sh
```

It needs only Docker, and it doesn't touch any MySQL on your machine:

1. Starts MySQL 8 in a container (the "old server") and loads `demo_shop`
2. Records a row count and `CHECKSUM TABLE` for every table
3. Stops the old server. Its data directory stays in a Docker volume, like the data folder of a dead server.
4. Starts a fresh MySQL 8 container with that old data directory mounted read-only at `/crashed`
5. Runs `mysql-recover.sh -y --check -d demo_shop -b /crashed -s examples/demo_shop/schema.sql`
6. Compares the checksums and prints `PASS` when every table is identical

Options:

```bash
./examples/docker-demo.sh --keep              # leave the containers running to look around
./examples/docker-demo.sh --image mysql:8.4   # use another MySQL version
```

The first run downloads the MySQL image (about 600 MB). After that it takes around a minute.

## Trying it by hand on a test server

On a MySQL 8 server **that holds nothing important**:

```bash
# 1. Create the "old" database
mysql -u root -p -e "CREATE DATABASE demo_shop"
mysql -u root -p demo_shop < examples/demo_shop/schema.sql
mysql -u root -p demo_shop < examples/demo_shop/data.sql

# 2. Stop MySQL and keep a copy of its data directory, as if it had crashed
sudo systemctl stop mysql
sudo cp -a /var/lib/mysql /tmp/mysql-crashed
sudo systemctl start mysql

# 3. Remove the database, so it has to be recovered
mysql -u root -p -e "DROP DATABASE demo_shop"

# 4. Recover it from the copy
./mysql-recover.sh -d demo_shop -b /tmp/mysql-crashed -s examples/demo_shop/schema.sql --check
```
