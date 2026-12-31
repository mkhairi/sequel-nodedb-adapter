# sequel-nodedb-adapter

> ## ⚠️ ALPHA — DO NOT USE IN PRODUCTION
>
> Version: **`0.1.0.alpha.18`**. Requires NodeDB **0.7.2**,
> upstream `main` at `6dc90172e` or newer.
>
> This adapter is **experimental, incomplete, and unaudited**. It has
> **never been used or tested in any production environment**. Dataset
> CRUD, the DDL helpers and the model plugins for vector, graph,
> timeseries, KV and full-text search work. Spatial queries go through
> the `NodeDB::SQL::Spatial` builders. APIs may
> change without notice between alpha releases.
>
> Run it on disposable data only. Do not point it at customer data,
> billing systems, anything regulated, or any system you cannot
> trivially rebuild from scratch.

[Sequel](https://sequel.jeremyevans.net/) adapter for [NodeDB](https://nodedb.dev) —
a distributed multi-model database that exposes vector, graph, document,
columnar, timeseries, spatial, KV, and FTS engines through a single
PostgreSQL-wire binary on port 6432.

Builds on Sequel's postgres adapter. [`nodedb-ruby`](../nodedb-ruby)
supplies type mapping, schema parsing and SQL builders.

## Companion packages

| Repo | Role |
| ---- | ---- |
| [`mkhairi/nodedb-ruby`](https://github.com/mkhairi/nodedb-ruby) | core — pgwire connection, type map, SQL builders |
| [`mkhairi/activerecord-nodedb-adapter`](https://github.com/mkhairi/activerecord-nodedb-adapter) | Rails ActiveRecord adapter (alpha, with the wider feature set) |
| [`mkhairi/sequel-nodedb-adapter`](https://github.com/mkhairi/sequel-nodedb-adapter) | **this gem** — Sequel adapter (experimental — Dataset CRUD + model plugins) |
| [`mkhairi/nodedb-on-rails`](https://github.com/mkhairi/nodedb-on-rails) | Rails 8 sample app exercising every NodeDB engine |

## Status

| Area              | State |
| ----------------- | ----- |
| Adapter scheme    | Working — registered as `:nodedb` |
| Connection        | Working — Sequel's postgres adapter. A lost connection raises `Sequel::DatabaseDisconnectError` once |
| Schema parsing    | Working — `DESCRIBE`-based, hides `__` internals |
| Dataset           | Working — insert / select / where / count / update / delete round-trip; plain identifiers emitted bare, any other name raises. Hash, Array and Set values are written as JSON text |
| Transactions      | Working — savepoints, `insert_conflict`, bound variables, prepared statements |
| Engine helpers    | `Database#search_vector` / `#graph_stats` / `#kv_get` / `#kv_set` / `#kv_delete` / `#search_fts`; other engines via `NodeDB::SQL::*` builders |
| Test suite        | `bundle exec rspec` — 202 examples, 0 failures, against a live daemon |
| NodeDB versions   | **0.7.2**, `main` at `6dc90172e` or newer (suite last run 2026-12-31 on `7c735b314`) |
| Stability         | **Experimental.** The AR adapter is alpha too, and has the wider feature set. |

## Requirements

- Ruby 4.0+
- `sequel` >= 5.106, < 6
- `nodedb-ruby` >= 0.1.0.alpha.23
- **NodeDB 0.7.2**, upstream `main` at `6dc90172e` or newer, pgwire on
  `localhost:6432` by default. Until NodeDB 1.0, this gem supports only
  the latest NodeDB build. NodeDB can change its on-disk format between
  builds, so start with a fresh data directory.

## Installation

Both this gem and `nodedb-ruby` are alpha and not yet on rubygems. Pull
from GitHub via Bundler's `github:` shorthand:

```ruby
gem "sequel"
gem "nodedb-ruby",           github: "mkhairi/nodedb-ruby",           branch: "main"
gem "sequel-nodedb-adapter", github: "mkhairi/sequel-nodedb-adapter", branch: "main"
```

For SSH-only setups: `bundle config github.https false` (one-time).

For monorepo development against local checkouts:

```ruby
gem "nodedb-ruby",           path: "../nodedb-ruby"
gem "sequel-nodedb-adapter", path: "../sequel-nodedb-adapter"
```

Once the gems ship to rubygems, the standard form will work:

```ruby
gem "sequel"
gem "sequel-nodedb-adapter"
```

## Usage

### Connect

```ruby
require "sequel-nodedb-adapter"

DB = Sequel.connect(
  adapter:  :nodedb,
  host:     "localhost",
  port:     6432,
  database: "myapp",
  user:     "nodedb",
  password: ENV["NODEDB_PASSWORD"]
)

DB["SELECT 1+1 AS r"].first  # => { r: 2 }
```

The database must exist before you connect. The daemon bootstraps a
database named `default`. Use it, or create your own first:

```bash
psql -h localhost -p 6432 -U nodedb -d default -c "CREATE DATABASE myapp"
```

URL-style works too:

```ruby
DB = Sequel.connect("nodedb://nodedb:#{ENV['NODEDB_PASSWORD']}@localhost:6432/myapp")
```

libpq options pass through from the options hash or the URL query:
`sslmode`, `sslrootcert`, `sslcert`, `sslkey`, `sslcrl`, `connect_timeout`,
`application_name`, the `keepalives*` settings, `ssl_min_protocol_version`,
`ssl_max_protocol_version`, `sslcertmode`, `sslsni` and `channel_binding`. For example
`nodedb://nodedb:...@db.example:6432/myapp?sslmode=verify-full`. No other
key reaches libpq. The host defaults to `localhost`, the port to 6432 and
`connect_timeout` to 20 seconds.

### Dataset CRUD

```ruby
DB.run(<<~SQL)
  CREATE COLLECTION items (id TEXT PRIMARY KEY, name TEXT, score FLOAT)
  WITH (engine='document_strict')
SQL

DB[:items].insert(id: "a", name: "alpha", score: 7.0)
DB[:items].where(name: "alpha").select(:id).all   # => [{id: "a"}]
DB[:items].count                                  # => 1
DB[:items].where(id: "a").update(score: 9.0)
DB[:items].where(id: "a").delete                  # autocommit — clean path
```

Values are cast by the type that the wire reports, so raw SQL, joins and
computed aliases return typed values too. A value that arrives as text in a
declared column of a single-table select is cast from the DESCRIBE schema.
This covers `VECTOR(n)` columns, which read as float arrays. A joined or
aliased column is not cast, so a `VECTOR` column then reads as text. An alias
inside `Sequel.lit` is not detected, and takes the cast of a column with that
name. `JSON` columns read as JSON text. The adapter emits plain names bare. Any
other name raises.

`insert` with a Hash or no values returns the new id when the collection has one
`BIGSERIAL` or `SERIAL` primary key and the row gives no value for it. A `nil`
key counts as no value.

```ruby
DB.create_collection(:notes, engine: :document_strict,
  columns: ["id BIGSERIAL PRIMARY KEY", "body TEXT"])
DB[:notes].insert(body: "hello")   # => 1
```

The adapter sends one extra query, `SELECT nextval(...)`, before each such
insert. In a transaction it also sends a savepoint and its release. The first
Hash insert into a table also sends one `DESCRIBE`. A role with only the `WRITE`
grant cannot call `nextval`. Its insert still works and returns `nil`.

Every other insert returns `nil`: a row with an explicit key, a `TEXT` key, an
Array of values, `insert_conflict`, and bound or prepared inserts.
`multi_insert` gives no ids, and `import(..., return: :primary_key)` gives `nil`
for each row. NodeDB rejects `RETURNING` inside a transaction on `kv`,
`columnar`, `spatial`, `timeseries` and `vector`. Use `returning(...)` outside a
transaction to get rows.

`Sequel::Model` writes work: `save` and `destroy` check the affected-row
count NodeDB reports. `create` without an id works for a `BIGSERIAL` or `SERIAL`
primary key. For a role that cannot call `nextval`, `create` raises
`Record not found`, or a permission error if the role has no `READ` grant on the
collection. For any other key, the model must set it before `create` (for
example `unrestrict_primary_key` plus an explicit `id:`, or a `before_create`
hook that assigns a UUID). The same applies to a model with Sequel's
`prepared_statements` plugin, because a prepared insert returns `nil`.

### Timestamps

The adapter sets `DB.timezone = :utc`. A `Time` is stored as UTC and reads
back in UTC. The `Sequel.*_timezone` settings stay unchanged. Keep `:utc`.
With `DB.timezone = :local`, a `TIMESTAMP` column reads back shifted.

### Schema introspection

```ruby
DB.schema(:articles)
# => [[:id, { db_type: "TEXT", allow_null: false, ... }],
#     [:title, { db_type: "TEXT", allow_null: true,  ... }], ...]
```

### NodeDB DDL helpers

```ruby
DB.create_collection(:articles)                       # schemaless document
DB.create_collection(:metrics, engine: :timeseries,
  engine_options: { partition_by: "1h" })
DB.create_collection(:audit, engine: :document_strict,
  columns: ["id TEXT PRIMARY KEY", "actor TEXT"],
  bitemporal: true)                                   # WITH (..., bitemporal=true)

DB.create_vector_index(:idx_articles_emb,
  on: :articles, column: :embedding, metric: :cosine, dim: 384)

DB.collections                       # => ["articles", "metrics", ...]
DB.drop_collection(:articles, if_exists: true)
```

These work inside `Sequel.migration` blocks. Built-in migrator version
tracking is supported for the TimestampMigrator — see below.

NodeDB raises for an `engine_options:` key that it does not know, and the error
lists the allowed keys. On a timeseries collection it raises for `retention:`
and `compression:` too. Builds before `65122e5b6`, released 0.7.2 included,
ignore these keys and raise no error, so check the spelling there. To expire
rows, run `CREATE RETENTION POLICY`:

```ruby
DB.run("CREATE RETENTION POLICY metrics_7d ON metrics (RAW RETAIN '7d') " \
       "WITH (EVAL_INTERVAL = '1h')")
```

### Spatial collections

`Sequel.lit` puts the `NodeDB::SQL::Spatial` builders into a dataset:

```ruby
DB.create_collection(:places, engine: :spatial,
  columns: ["id TEXT PRIMARY KEY", "geom GEOMETRY SPATIAL_INDEX", "name TEXT"])

DB[:places].insert(id: "near", geom: Sequel.lit("ST_Point(-73.98, 40.75)"))   # lon, lat
DB[:places].insert(id: "far", geom: '{"type":"Point","coordinates":[2.35,48.85]}')

spatial = NodeDB::SQL::Spatial
within = spatial.within_distance(column: "geom", lat: 40.75, lon: -73.98, meters: 1000)
DB[:places].where(Sequel.lit(within)).select_map(:id)   # => ["near"]

box = spatial.bbox_filter(column: "geom", min_lon: -75, min_lat: 40, max_lon: -73, max_lat: 41)
DB[:places].where(Sequel.lit(box)).select_map(:id)      # => ["near"]

distance = spatial.distance_expr(column: "geom", lat: 40.75, lon: -73.98)
DB[:places].select(:id, Sequel.lit(distance)).order(:distance).all
# => [{id: "near", distance: 0.0}, {id: "far", distance: 5848844.285037328}]
```

`distance` is in meters. It is a Float on NodeDB `38d9d9f91` and newer, and a
String on older builds. `geom` comes back as GeoJSON
text. The builders do not quote `column:`. Never build it from user input.

### CRDT collections

`engine_options: {crdt: true}` makes a document collection a CRDT collection.
The last write to a row wins. Sync with devices is outside this gem.

```ruby
DB.create_collection(:notes, engine: :document_strict,
  columns: ["id TEXT PRIMARY KEY", "title TEXT", "body TEXT"],
  engine_options: {crdt: true})

DB[:notes].insert(id: "a", title: "first", body: "text")
DB[:notes].insert(id: "a", title: "second")   # no error
DB[:notes].first(id: "a")                     # => {id: "a", title: "second", body: nil}
```

**Warning:** an insert with an id that exists replaces the whole row. Columns
that you do not give become NULL. Use a new id for each row.

- `insert_conflict` and `insert_ignore` raise.
- `update` and `delete` raise without a condition on the primary key.
- A write in a transaction that breaks a unique index raises
  `Sequel::UniqueConstraintViolation` at COMMIT. The whole transaction rolls
  back.

Do not create a unique index on a CRDT collection.

### Migrator version tracking

```ruby
require "sequel/adapters/nodedb/migrator_support"

Sequel::Adapters::NodeDB::TimestampMigrator.run(DB, "db/migrate")
Sequel::Adapters::NodeDB::TimestampMigrator.run(DB, "db/migrate", target: 0)   # roll back
Sequel::Adapters::NodeDB::TimestampMigrator.is_current?(DB, "db/migrate")
```

Only the **TimestampMigrator** (filename-based versions, e.g.
`20260711120000_create_articles.rb`) is supported — `Sequel::Migrator.run`
itself is not, since it always instantiates the stock `Sequel::TimestampMigrator`,
which keeps the version in a `filename` column (see Known issues). IntegerMigrator
(`schema_info`, single-row UPDATE) is not supported.

The ledger collection defaults to `sequel_schema_migrations` (a
`document_strict` collection; pass `table:` to override) and stores
the applied migration filename in NodeDB's mandatory `id` column
rather than a natural `filename` column — mirroring the
activerecord-nodedb-adapter's `SchemaMigration` ledger shape, for the
same reason (see `migrator_support.rb`'s comments).

### Engine helpers

```ruby
DB.search_vector(:articles, :embedding, [0.1, 0.2, 0.3], limit: 10)
# => [{ "id" => "a1", "surrogate" => 12, "distance" => 0.043 }, ...]
# "surrogate" is nil on NodeDB `38d9d9f91` and newer.
# A row without a vector is not in the result.

DB.graph_stats(collection: "social_nodes")   # scoped counters
DB.graph_stats                               # tenant-wide

DB.kv_set(:sessions, "sess_abc", "token-xyz")
DB.kv_get(:sessions, "sess_abc")             # => "token-xyz"
DB.kv_delete(:sessions, "sess_abc")

DB.search_fts(:posts, :body, "machine learning", limit: 20)
# => [{ "id" => "p1" }, ...]

# Anything else via the nodedb-ruby builders + raw fetch:
DB.fetch("SHOW MEMORY").all
```

### Model plugins

```ruby
class Article < Sequel::Model
  plugin :nodedb_vector
  vector_column :embedding, dim: 384
end
Article.search_vector(:embedding, query_vec, limit: 10)

class SocialNode < Sequel::Model
  plugin :nodedb_graph
end
SocialNode.graph_insert_edge(from: "alice", to: "bob", type: "knows")
SocialNode.graph_traverse(from: "alice", depth: 2)   # => ["bob", ...]
SocialNode.graph_traverse(from: "alice", type: ["knows", "likes"])
SocialNode.graph_path(from: "alice", to: "bob", type: "knows", max_depth: 6)
# => ["alice", "bob"], or [] when no path fits inside max_depth
SocialNode.graph_stats                                # scoped counters
SocialNode.graph_delete_edge(from: "alice", to: "bob", type: "knows")

class Metric < Sequel::Model
  plugin :nodedb_timeseries
end
Metric.since(Time.now - 3600).all
Metric.dataset.select(Metric.time_bucket("5 minutes")).group(:bucket)

class Session < Sequel::Model
  plugin :nodedb_kv
end
Session.kv_set("sess_abc", "token-xyz")
Session.kv_get("sess_abc")                 # => "token-xyz"
Session.kv_delete("sess_abc")

class Post < Sequel::Model
  plugin :nodedb_fts
  fts_column :body
end
Post.fts_search("machine learning", limit: 20)  # => [{ "id" => "p1" }, ...]
Post.fts_search("nural networks", fuzzy: true)
```

`fts_search`, `search_vector`, `kv_get` and `kv_delete` apply the conditions of
the model's dataset:

```ruby
class TenantPost < Sequel::Model(DB[:posts].where(tenant_id: 1))
  plugin :nodedb_fts
  fts_column :body
end
TenantPost.fts_search("machine learning")  # rows of tenant 1 only
```

- `fts_search` keeps the order of the dataset. `search_vector` orders by
  distance.
- `filter:` of `search_vector` is raw SQL. Never build it from user input. An
  unbalanced parenthesis in it can leave the scope.
- `kv_set` raises `ArgumentError` on a dataset with conditions, because the
  upsert cannot check that an existing key belongs to the dataset. Use
  `db.kv_set`, or `create` with the tenant column. `create` raises when the key
  exists.
- A dataset with a limit, an offset, a join, a group, `having`, `distinct`, a
  compound, a CTE, a lock, custom SQL or a custom `from` raises `ArgumentError`
  in all five helpers.
- The `graph_*` helpers work on the whole collection and ignore the conditions.
- The `Database` methods, such as `DB.search_fts(table, ...)`, take a table name
  and have no scope.

Graph helpers:

- A node id is a value with `#to_s`, or an instance of a model of the same
  table with a primary key value. A nil or blank id raises `ArgumentError`. So
  does an instance of another table, or of a model with a composite primary key.
- `type:` filters `graph_traverse` and `graph_path` by edge type. It takes a
  String, a Symbol, or an Array or Set of them. An empty list raises.
- `depth:` and `max_depth:` must be non-negative Integers.
- `graph_path` returns the shortest path that follows the edge direction from
  `from:` to `to:`. `[]` means that no path fits inside `max_depth:`. `[]` also
  means that `from:` and `to:` differ and one of them has no edge in the
  collection.
- A `weight` other than 1.0 on a crossed edge makes it a weighted search.
- A `BigDecimal` or `Rational` weight goes out as a Float. It must be finite.
- The server limits `depth:` and `max_depth:` with the tenant quota
  `max_graph_depth`, 10 on a fresh server. A larger value raises
  `Sequel::DatabaseError`.
- The server stops a walk at 100,000 nodes by default (`max_visited`).
  `graph_traverse` then returns the nodes it has, and `graph_path` returns `[]`.

Graph note: libpq prints harmless `could not interpret result from
server: INSERT EDGE / GRAPH ...` lines to stderr for NodeDB's custom
command tags — the statements succeed.

## Feature checklist

### Implemented
- [x] Adapter scheme registration (`set_adapter_scheme :nodedb`)
- [x] Subclass of `Sequel::Postgres::Database` and `Dataset`
- [x] Dead connections leave the pool (`Sequel::DatabaseDisconnectError`)
- [x] `Sequel::DatabaseError` subclasses, including `UniqueConstraintViolation`
- [x] Boolean, blob, Hash, Array and Set writes
- [x] Savepoints, `insert_conflict`, bound variables, prepared statements
- [x] `schema_parse_table` using NodeDB's `DESCRIBE`
- [x] Internal-column filter (drops `__storage` etc.)
- [x] Plain identifiers bare, any other name raises (`quoted_identifier_append`) — NodeDB folds a bare name to lower case
- [x] `db.primary_key` from `DESCRIBE`

- [x] NodeDB DDL helpers on `Database`: `create_collection` (engines,
      `engine_options:`, `bitemporal:`), `drop_collection(if_exists:)`,
      `collections`, `create_vector_index` / `drop_vector_index` —
      usable inside `Sequel.migration` blocks
- [x] Engine helpers on `Database`: `search_vector` (surrogate +
      distance rows), `graph_stats` (scoped + tenant-wide),
      `kv_get` / `kv_set` / `kv_delete`, `search_fts`
- [x] RSpec integration suite (`spec/`, against live NodeDB,
      includes `nodedb://` URL connection-string coverage)
- [x] CHANGELOG.md
- [x] Schema-driven casts for text values on single-table selects
      (scalars via `NodeDB::TypeMap` + Sequel's type resolution;
      `VECTOR(n)` → float arrays)

- [x] Sequel model plugins: `nodedb_vector` (`vector_column` +
      `Model.search_vector`), `nodedb_graph` (`graph_insert_edge` /
      `graph_traverse` / `graph_path` / `graph_algo` / `graph_delete_edge` /
      `graph_stats`), `nodedb_timeseries` (`since` / `until_time` /
      `time_bucket`), `nodedb_kv` (`kv_get` / `kv_set` / `kv_delete`),
      `nodedb_fts` (`fts_column` + `Model.fts_search`)
- [x] Built-in migrator version tracking —
      `Sequel::Adapters::NodeDB::TimestampMigrator` (`lib/sequel/adapters/nodedb/migrator_support.rb`),
      a subclass of Sequel's `TimestampMigrator` that keeps the ledger in
      the `id` column.
      IntegerMigrator is not supported.

### Pending
- [ ] gemspec push to RubyGems

## Known issues

Tracks the **latest upstream only** (resolved issues pruned; git
history keeps the record). Canonical per-bug records (reproductions,
workaround history, retests) live in the
[AR adapter issue tracker][ar-bugs]; the user-facing summary is
[KNOWN_ISSUES.md][ar-known]. The full suite last passed on
**2026-12-31** against upstream `main` at `7c735b314`. Of the known issues,
only the entry on other rows from your own `vector_distance` sort was retested on
that build. The entries on row locks, on a query around a join and on sorted
joins were last retested on `38d9d9f91`.

[ar-bugs]: https://github.com/mkhairi/activerecord-nodedb-adapter/issues?q=%22%5Bupstream%3ANodeDB%5D%22
[ar-known]: https://github.com/mkhairi/activerecord-nodedb-adapter/blob/main/docs/KNOWN_ISSUES.md

### Sequel-side conventions

- **Plain identifiers are emitted bare and unqualified. Any other name
  raises.** NodeDB folds a bare name to lower case. The adapter does not
  find a collection created with a quoted name that has upper-case letters.
  Use `Sequel.lit` for SQL that you trust. The suite covers only inner joins
  of two collections.
- **Undeclared fields of a schemaless collection come back as Strings.**
  DESCRIBE does not list them, so there is no type to cast to. Use
  `engine: :document_strict` for typed columns.
- **No `count` over a spatial filter.** `count` with `within_distance` or
  `bbox_filter` raises `Sequel::DatabaseError`. Use `select_map(:id).size`.
- **Self-joins need two aliases on older builds.** On NodeDB builds before
  `65122e5b6`, released 0.7.2 included, a join of a collection to itself can
  return wrong values without an error when the first side has no alias.
  `select_all(:t)` returns the columns of both sides, so a row holds the id of
  the other side. On builds before `9d7f4d910`, released 0.7.2 included,
  the rows can be wrong too. Give both sides an alias that is not the name of the
  collection. On `65122e5b6`, one alias is enough. A self-join without a
  `select` holds the id of the second side, so add `select_all` with the first
  side. To load an association of a model to itself, use `eager`. It sends no
  join.
- **A sort by `vector_distance` or `sparse_score` does not support `distinct`,
  and ignores its direction on older builds.** Measured on `document_strict`
  collections. On NodeDB builds before `65122e5b6`, released 0.7.2 included,
  NodeDB raises no error: `reverse` on a distance returns the nearest rows, and
  `distinct` keeps the duplicates. On `65122e5b6`, the direction applies, and
  `distinct` on one collection raises `Sequel::DatabaseError`. For a distance,
  compute the value first and sort outside it. This form works on
  `65122e5b6` and on released 0.7.2:

  ```ruby
  d = Sequel.lit("vector_distance(emb, ARRAY[0.0, 0.0])")
  scored = DB[:items].select(:id, :topic, d.as(:d)).from_self
  scored.reverse(:d).limit(10)
  scored.distinct.select(:topic, :d).order(:d)
  ```

  For a sparse score, sort the inner dataset by `sparse_score(...) DESC` and give
  it a limit that covers the rows, then call `from_self`. NodeDB refuses
  `sparse_score` in an inner dataset that has no sort. Without the limit, it
  holds at most 10 rows on builds before `65122e5b6`, released 0.7.2 included,
  without an error.
- **A join with a dataset or a CTE needs its columns by name.** Without a
  `select`, the row keys of a join with a CTE are `:"c.id"` and `:"orders.id"`.
  On NodeDB builds before `65122e5b6`, released 0.7.2 included, a join with a
  dataset has such keys too, and a plain `from_self` over it gives nil for each
  column.
  On `65122e5b6`, its keys are plain, and `:id` is the id of the second side. Use
  `select(Sequel[:orders][:id], Sequel[:c][:name])`. `association_join` joins a
  dataset too, with the association name as its alias. Use `eager` to load an
  association.
- **A query around a join needs the columns of the join by name.** Without them,
  `from_self` with a condition, an order or an aggregate reads nil, without an
  error. An aggregate after a `limit` does too, because Sequel puts the join in a
  subquery: `DB[:orders].join(:customers, id: :customer_id).limit(2).sum(:total)`
  is nil. Measured on released 0.7.2 and `65122e5b6`. `38d9d9f91` returns the
  values. On the older builds, add
  `select(Sequel[:orders][:id], Sequel[:orders][:total])` to the join.
- **A sorted join can lose its aliased columns.** NodeDB returns nil in a column
  with an alias, without an error, when the order names a column that is not
  selected under its own name. Measured on released 0.7.2 and `65122e5b6`.
  `38d9d9f91` returns the values. On the older builds, add
  a constant last sort key with `order_append(nil)`:

  ```ruby
  DB[:orders].join(:customers, id: :customer_id)
    .select(Sequel[:orders][:id], Sequel[:customers][:name].as(:customer))
    .order(Sequel[:orders][:total]).order_append(nil)
  ```

- **A sort by your own `vector_distance` can return other rows.** With a filter by
  primary key only, NodeDB `38d9d9f91` also returns the rows whose vector is NULL,
  when the key does not match them. A `delete` through a subquery then deletes
  them. `7c735b314` and newer return only the rows that match. On `38d9d9f91`, add
  `exclude(embedding: nil)`. `search_vector` leaves these rows out. Leave
  the condition out for the vector engine, as the next entry tells.
- **`where(embedding: nil)` on the vector engine matches every row**, so a
  `delete` or an `update` on it changes every row. `exclude(embedding: nil)`
  matches no row. Neither raises an error. Seen on released 0.7.2, `65122e5b6`,
  `38d9d9f91` and `7c735b314`, for the vector column only. Do not use these
  conditions: each row of this engine has a vector. `search_vector` is not affected.
- **A model sorted by your own `vector_distance` holds two extra values**,
  `:_surrogate` and `:distance`. `save` then raises `Sequel::DatabaseError`. Use
  `save_changes`, select the columns by name, or use `search_vector`. Measured on
  released 0.7.2 and `65122e5b6`. `38d9d9f91` returns no extra values.
- **No row locks.** NodeDB `38d9d9f91` and newer refuse `for_update`, `for_share`
  and `Model#lock!` with a `Sequel::DatabaseError`. Use a transaction and retry it
  on SQLSTATE 40001. On older builds, released 0.7.2 included, they take no lock
  and raise no error. `nowait` and `skip_locked` raise. A
  `lock_style` string with `NOWAIT` or `SKIP LOCKED` does not raise on those builds.
- **Migrations run without a transaction.** The changes made before an error
  stay. `UNDROP COLLECTION <name>` restores a dropped collection until the
  server purges it, or until that name is created again. `transaction` in the
  `Sequel.migration` block runs that migration in a transaction, so an error
  before COMMIT leaves no change. Three limits then apply:
  - NodeDB refuses to create a collection whose name was dropped and not
    purged yet. The migration fails when it runs again after a rollback.
  - Do not drop and create the same collection name in one migration.
  - On NodeDB builds before `79440ea82`, released 0.7.2 included, a unique index
    on duplicate values raises at COMMIT and creates no index,
    but the ledger records the migration as applied. A rerun does nothing.
    Add the index in a new migration. Released 0.7.2 still lists the index, but
    it checks no write: drop it first. On `79440ea82`, the `CREATE UNIQUE INDEX`
    itself raises and the whole migration rolls back. Remove the duplicates and
    run the migration again.
- **Cast and key cache.** `create_collection`, `drop_collection` and Sequel's schema
  methods clear it. After DDL sent with `DB.run`, or after a transaction that
  changed columns and rolled back, create a new `Database`.
- **Not supported.** `db.indexes`, `db.foreign_key_list`, Regexp filters,
  `copy_table`, `copy_into`, `insert_conflict(update_where:)`, and the
  `synchronous:` and `deferrable:` transaction options all raise. `listen` and
  `notify` are untested.
- **Migrator version tracking is TimestampMigrator-only.** Use
  `Sequel::Adapters::NodeDB::TimestampMigrator.run` (see Migrator version
  tracking above). The stock `Sequel::Migrator.run` keeps a different
  ledger. IntegerMigrator is unsupported.
- **Engine surfaces via model plugins or raw SQL.** Prefer the
  `nodedb_vector` / `nodedb_graph` / `nodedb_timeseries` /
  `nodedb_kv` / `nodedb_fts` plugins; anything else via
  `DB.fetch("SHOW MEMORY").all` and the `NodeDB::SQL::*` builders.

## License

Released under the **BSD 2-Clause License**. Full text: [LICENSE.md](LICENSE.md).

Independent third-party adapter. Not affiliated with, endorsed by, or
maintained by the NodeDB project. "NodeDB" is referenced solely to identify
the database this gem connects to.
