# Changelog

All notable changes to `sequel-nodedb-adapter` are recorded here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Pre-`1.0` alpha line: APIs may change between alpha releases without
deprecation. Bump `N` in `0.1.0.alpha.N` for any user-visible change.

New NodeDB features land first in
`activerecord-nodedb-adapter` and mirror here.

## [Unreleased]

## [0.1.0.alpha.20] — 2027-01-02

Requires NodeDB 0.7.3 (`c2110d5d7`) or newer, `nodedb-ruby >= 0.1.0.alpha.23`
and Ruby 4.0 or later.

### Changed

- **Breaking:** the adapter requires NodeDB 0.7.3 or newer. It no longer works
  around the errors of older builds.
- **Breaking:** the rows of `search_vector` have no `"surrogate"` key. NodeDB does
  not return that value.
- `nowait` and `skip_locked` raise the `Sequel::DatabaseError` of NodeDB when the
  query runs. Before, the adapter raised `Sequel::Error` for them.

## [0.1.0.alpha.19] — 2027-01-02

Tracks NodeDB upstream `main` at `c2110d5d7`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.23` and Ruby
4.0 or later.

### Fixed

- Each integer, float, decimal and boolean in a bound variable or a prepared
  statement carries its type. Before, `call(:insert, ...)` stored them as text in a
  schemaless collection, and a bound `n > 10` compared text, so it matched 5. On
  NodeDB `c2110d5d7`, `call(:select, ...)` found no row whose field is a number.
  Plain `where` and `insert` were right.

  Rows that an older version wrote this way still hold text. A bound boolean no
  longer finds them, and on NodeDB `c2110d5d7` no number filter does. Convert each
  such field once, when you upgrade:
  `UPDATE readings SET n = CAST(n AS BIGINT), ok = CAST(ok AS BOOLEAN);`

  A bound integer against a TEXT column now raises
  `operator does not exist: text = integer`. Against a TEXT primary key it raises
  nothing, and on NodeDB `c2110d5d7` a `count` is 0. Pass a String.

### Documentation

- The README names `7c735b314` as the build where a sort by your own
  `vector_distance` with a filter by primary key returns only the rows that match.

## [0.1.0.alpha.18] — 2026-12-30

Tracks NodeDB upstream 0.7.2 at `38d9d9f91`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.23` and Ruby
4.0 or later.

### Fixed

- On NodeDB `38d9d9f91`, `search_vector` with a filter by primary key only no
  longer returns rows without a vector that do not match. A row without a vector
  is never in the result.

### Documentation

- The README tells that NodeDB `38d9d9f91` refuses row locks, that `surrogate` is
  nil there, and that a spatial distance is a Float there.
- The README tells that a sort by your own `vector_distance` needs
  `exclude(embedding: nil)` on NodeDB `38d9d9f91`.
- The README names `38d9d9f91` as the build that fixes a query around a join, a
  sorted join with an alias, and the extra values of a `vector_distance` sort.
- The README tells which queries on a join give nil without an error, and how to
  prevent it: a query around a join, and a sorted join with an aliased column.
- The README tells that `save` raises on a model sorted by your own
  `vector_distance`, and that `search_vector` leaves out a row without a
  vector.
- The README names the builds where a failed unique index leaves its migration
  recorded: before `79440ea82`, released 0.7.2 included.
- The README tells how to sort by a distance or a sparse score in either
  direction.
- The README tells how to select from a join with a dataset.
- The README names the builds of the limits on self-joins, on sorts by a distance
  or a sparse score, and on joins with a dataset: before `65122e5b6`, released
  0.7.2 included. On `65122e5b6`, `distinct` with such a sort raises.
- The README tells that NodeDB `65122e5b6` raises for an unknown
  `engine_options:` key. Older builds, released 0.7.2 included, ignore it.

## [0.1.0.alpha.17] — 2026-12-26

Tracks NodeDB upstream 0.7.2 at `9d7f4d910`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.23` and Ruby
4.0 or later.

### Added

- `graph_path(from:, to:, type:, max_depth:)` returns the node ids of the
  shortest path, or `[]` when no path fits inside `max_depth:`. A `weight` other
  than 1.0 on a crossed edge makes it a weighted search.
- `graph_traverse` takes `type:`, one edge type or an Array of them.
- The graph helpers take a model instance as a node id and use its primary key.

### Changed

- **Breaking**: the graph helpers raise `ArgumentError` for a nil or blank node
  id, and for an instance of a model of another table or with a composite
  primary key.
- **Breaking**: an edge type must be a non-blank String or Symbol.
- **Breaking**: `depth:` must be a non-negative Integer. `"2"` or `1.5` raises.
  Earlier versions sent its `to_i`.
- **Breaking**: a `BigDecimal` or `Rational` `weight` that is not finite as a
  Float raises `ArgumentError`.

### Fixed

- A `BigDecimal` or `Rational` `weight` goes out as a number. NodeDB reads the
  text form as 1.0, so a path search can pick the wrong path. Insert an edge
  again to store its weight as a number.

### Documentation

- The README lists the server limits on graph walks, and a known issue: a join of
  a collection to itself can return wrong values when the first side has no alias.

## [0.1.0.alpha.16] — 2026-12-25

Tracks NodeDB upstream 0.7.2 at `9d7f4d910`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.23` and Ruby
4.0 or later.

### Added

- `SECURITY.md` says which releases get security fixes and how to report a
  vulnerability in private.
- The README lists which calls work on a CRDT collection.
- The README shows how to use a spatial collection. It lists the `count` limit
  as a known issue.

### Fixed

- A unique violation in a transaction on a CRDT collection raises
  `Sequel::UniqueConstraintViolation`. It raised `Sequel::SerializationFailure`,
  which tells a caller to retry, and the retry fails again.
- The README called the ActiveRecord adapter production-ready. It is alpha.
- The README said that the vector, graph and timeseries plugins did not exist.
  They work.
- The timeseries example set `retention:`, which NodeDB ignores, so it kept
  every row. The README now shows `CREATE RETENTION POLICY` for expiring rows.

## [0.1.0.alpha.15] — 2026-12-25

Tracks NodeDB upstream 0.7.2 at `6dc90172e`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.23` and Ruby
4.0 or later.

### Security

- `fts_search` and `search_vector` on a model ignored the conditions of the
  model's dataset. `Sequel::Model(DB[:posts].where(tenant_id: 1))` returned rows
  of every tenant. A nullified dataset and a `single_table_inheritance` subclass
  were ignored too. The same is true for `kv_get`. `kv_delete` deleted rows
  outside the dataset, and `kv_set` overwrote them. All earlier releases that
  have the plugins are affected: `0.1.0.alpha.7` to `0.1.0.alpha.14` for
  `search_vector`, `0.1.0.alpha.8` to `0.1.0.alpha.14` for the others. The
  helpers now apply the dataset. Upgrade if a model's dataset limits which rows
  a user can see.
- **Breaking**: these helpers raise `ArgumentError` when the model's dataset has
  a limit, an offset, a join, a group, `having`, `distinct`, a compound such as
  `union`, a CTE, a lock, custom SQL or a custom `from`. `kv_set` raises on a
  dataset with conditions. Use `db.kv_set`, or `create` with the tenant column.

### Added

- `insert` with a Hash or no values returns the server-generated id of a
  `BIGSERIAL` or `SERIAL` primary key when the row gives no value for it. A `nil`
  key counts as no value. `Model.create` works without an id on such a
  collection, also in a transaction. The adapter reads the id from the key's
  sequence with one extra query before the insert, plus a savepoint in a
  transaction. All other inserts still return `nil`.

### Changed

- Requires `nodedb-ruby >= 0.1.0.alpha.23`.
- `fts_search` keeps the order of the model's dataset.

### Documentation

- The `graph_*` helpers work on the whole collection and ignore the conditions
  of the model's dataset.

## [0.1.0.alpha.14] — 2026-12-25

Tracks NodeDB upstream 0.7.2 at `6dc90172e`. Requires NodeDB upstream
`main` at `6dc90172e` or newer, `nodedb-ruby >= 0.1.0.alpha.22` and Ruby
4.0 or later.

### Changed

- On this build, a JSON column on `kv` reads back as written, and `SELECT *`
  after a recreate reports the new columns. Both changes come from the server.

### Fixed

- `drop_vector_index` of a missing index no longer aborts the surrounding
  transaction.

## [0.1.0.alpha.13] — 2026-12-24

Tracks NodeDB upstream 0.7.2 at `c813428a0`. Requires NodeDB upstream
`main` at `c813428a0` or newer, `nodedb-ruby >= 0.1.0.alpha.22` and Ruby
4.0 or later.

### Security

- `graph_algo` wrote option text into the SQL as it was, so text from user
  input was able to change the statement or add another one. The options are
  now quoted or checked, see Breaking. The versions
  `0.1.0.alpha.7` to `0.1.0.alpha.12` are affected. Older versions have no
  `graph_algo`.
  Upgrade if your app passes user input to `graph_algo`. This version requires
  `nodedb-ruby >= 0.1.0.alpha.22`, which holds the fix.

### Breaking

- `graph_algo` now quotes `from:`, `source:` and `edge_label:` itself. Pass the
  plain id or label, such as `from: "alice"`. A value that the caller quoted is
  quoted twice and matches no node, so remove the quotes.
- `personalization:` in `graph_algo` takes a Hash. A JSON String raises
  `ArgumentError`.
- Every other scalar option of `graph_algo` must be a number or a bare word:
  letters, digits, `_`, `.`, `+` and `-`, without `--`. Any other value raises
  `ArgumentError`.

## [0.1.0.alpha.12] — 2026-12-23

Tracks NodeDB upstream 0.7.2 at `8cd9ba422`. Requires NodeDB upstream
`main` at `8cd9ba422` or newer, `nodedb-ruby >= 0.1.0.alpha.17` and Ruby
4.0 or later.

### Breaking

- The adapter now builds on Sequel's postgres adapter. It requires `sequel`
  5.106 or newer, below 6.
- Timestamps are stored and read as UTC. Before, they were stored as the local
  wall time of the writing process. Old rows read back shifted by that offset.
  Run the step under "Stored timestamps" once.
- A timestamp reads back as a `Time` at offset zero, not a local one.
- Errors are `Sequel::DatabaseError` subclasses. A lost connection raises
  `Sequel::DatabaseDisconnectError`. `rescue NodeDB::QueryError` no longer
  matches.
- `Database#execute` without a block returns the affected row count, not a
  `PG::Result`. So do the DDL helpers, `kv_delete`,
  `graph_insert_edge` and `graph_delete_edge`.
- Raw SQL, join and computed values are typed by the wire. `SELECT 1+1` gives
  `2`, not `"2"`.
- `multi_insert` and `import` send one `INSERT` with a `VALUES` list, not one
  statement per row.
- `database_type` is `:postgres`. Postgres-specific Sequel plugins and
  extensions can apply.
- `read_only:` is enforced. `synchronous:` and `deferrable:` raise. Before,
  all three were ignored.
- Connecting goes through Sequel, not `NodeDB::Connection`. The connect
  timeout defaults to 20 seconds.

#### Stored timestamps

Skip this step if every writing process ran in UTC. For a `TIMESTAMP` column:

```ruby
# Run once, in the time zone of the process that wrote the rows.
DB.timezone = :local
rows = DB[:events].select(:id, :at).all
DB.timezone = :utc
rows.each { |r| DB[:events].where(id: r[:id]).update(at: r[:at]) }
```

A `TIMESTAMPTZ` column needs a different step. The script above can leave it
unchanged, because the stored value carries `+00`.

```ruby
# Run once, in the time zone of the process that wrote the rows.
DB[:events].exclude(at: nil).select(:id, :at).all.each do |r|
  t = r[:at]
  local = Time.local(t.year, t.month, t.day, t.hour, t.min, t.sec, t.usec)
  DB[:events].where(id: r[:id]).update(at: local)
end
```

Both steps move every row they read. A second run shifts the rows again.
Exclude rows written after the upgrade, and rows that already hold UTC. A wall
time that a daylight saving change repeats or skips has no single answer.

### Added

- Savepoints, `insert_conflict`, `insert_ignore`, bound variables and prepared
  statements.
- `db.primary_key`, `db.tables` and `DB.freeze` work with the new base class.

### Security

- A column or table name raises `Sequel::Error` unless it holds only letters,
  digits, `_` and `$`, and starts with a letter or `_`. A placeholder such as
  `:$id` is also accepted. Before, it went into the SQL as written. A symbol such
  as `params[:sort].to_sym` ended the statement and ran a second one.
  This covers datasets, `update` column names and `DB.schema`.
  `Dataset#with_quote_identifiers(false)` turns the check off. So does
  `quote_identifiers: false` with the `identifier_mangling` extension. A plain
  name that is an SQL keyword, such as `current_user`, is sent as written. Check
  caller-controlled names against a list of columns. Names given to
  `create_collection`, `drop_collection`, `create_vector_index`,
  `drop_vector_index`, `kv_*` and `search_*` are not checked. Do not build those
  from user input.
- `ssl_min_protocol_version`, `ssl_max_protocol_version`, `sslcertmode`,
  `sslsni` and `channel_binding` reach libpq, from the options hash or the URL
  query. Before, they were ignored.

### Fixed

- A lost connection leaves the pool. Before, every later query on it failed.
- Boolean and blob writes. Before, both raised.
- `table_exists?` returns false for a missing collection. Before, it raised.
- SELECT and INSERT statements are logged.
- `create_collection`, `drop_collection` and Sequel's schema methods clear the
  cached casts and schema.
- A joined column, an aliased column and a CTE column are no longer cast by the
  `FROM` table's schema. Before, a joined `TEXT` value `"3f2a-x"` read as `3`.
- `insert`, `multi_insert`, `import`, `update`, `Sequel::Model` and `kv_set`
  write a Hash, Array or Set as JSON text. Before, `{"k" => "v"}` was stored as
  `false`, `[1]` as `1` and `[]` as NULL, without an error. Rows written that
  way hold the wrong value and must be written again.

### Changed

- An SQL fragment given as a symbol, such as `:"count(*)"` or `:"docs.id"`, now
  raises. Use `Sequel.lit` or `Sequel[:docs][:id]`.
- A Hash or Array given as a value is no longer a condition or a value list.
  `update(flag: {a: 1})` stores JSON text. Use `Sequel.expr(a: 1)`.
- A one-element Array written to a scalar column is stored as JSON text. Before,
  its element was stored.
- Requires NodeDB upstream `main` at `8cd9ba422` (0.7.2) or newer. Until
  NodeDB 1.0, this gem supports only the latest NodeDB build.

### Known limits

- A written Hash, Array or Set can hold String, Symbol, Integer, Float, true,
  false, nil, Hash, Array and Set. Any other element raises
  `JSON::GeneratorError`, and so does a String subclass or a Hash key that is
  not a String or Symbol. Convert `Time`, `Date` and `BigDecimal` first.
- `inspect` on a dataset that holds a rejected name raises.
- `for_update` and `for_share` take no lock. `nowait` and `skip_locked` raise.
  A `lock_style` string with `NOWAIT` or `SKIP LOCKED` does not raise.
- A joined or aliased column is not cast from the schema, so a `VECTOR` column
  then reads as text. An alias inside `Sequel.lit` is not detected.
  An unaliased subquery column is not detected either.
- A Hash or Array inside an SQL expression, such as `Sequel.cast({...}, :json)`,
  is still a condition or a value list. Pass `value.to_json`.
- A failed statement aborts its transaction. Use a savepoint to continue.
- NodeDB stores the text of a `JSON` column on `kv` as a JSON string, so a Hash
  reads back double-encoded. Use `document_strict` or `columnar` for `JSON`
  columns, or parse the value twice.

## [0.1.0.alpha.11] — 2026-12-16

Tracks NodeDB upstream 0.7.1 at `7e636b3ff`. Requires NodeDB upstream
`main` at `7e636b3ff` or newer, `nodedb-ruby >= 0.1.0.alpha.17` and Ruby
4.0 or later.

### Fixed

- `create_vector_index` indexes the column in `column:`. Before, it left the
  column out of the SQL. NodeDB then indexed `embedding`, or the only
  declared `VECTOR` column. For another column, the result was one of these:
  - Schemaless collection: `search_vector` failed with `vector index ...
    does not exist`.
  - Two or more declared `VECTOR` columns: `search_vector` ignored `metric:`
    and returned squared L2 distances.

  Drop such an index and create it again.

## [0.1.0.alpha.10] — 2026-12-16

Tracks NodeDB upstream 0.7.1 at `7e636b3ff`. Requires NodeDB upstream
`main` at `7e636b3ff` or newer, `nodedb-ruby >= 0.1.0.alpha.17` and Ruby
4.0 or later.

### Changed

- Requires Ruby 4.0 or later. Breaking: Bundler refuses the gem on Ruby 3.x.
- Requires NodeDB upstream `main` at `7e636b3ff` (0.7.1) or newer. Until
  NodeDB 1.0, this gem supports only the latest NodeDB build.
- Requires `nodedb-ruby >= 0.1.0.alpha.17`. The entries marked (floor) come
  from it.
- `create_collection` with `engine: :fts` fails. Breaking: NodeDB has no
  `fts` engine. Use `engine: :document_strict` and
  `CREATE FULLTEXT INDEX`. (floor)

### Fixed

- `search_vector` with `filter:` works. Before, it failed with a parse
  error. (floor)
- `search_vector` with `filter:` returns the distance on a schemaless
  collection with no vector index. (floor)
- `schema` types a column whose DESCRIBE type carries constraints, such as
  `TIMESTAMP NOT NULL`. Before, it resolved to text. (floor)

## [0.1.0.alpha.9] — 2026-12-07

Tracks NodeDB upstream 0.7.0-dev at `c8d9071f0`. Requires
`nodedb-ruby >= 0.1.0.alpha.12`.

### Changed

- Requires `nodedb-ruby >= 0.1.0.alpha.12`. The entries marked (floor)
  come from it.
- `graph_traverse` with the default `:both` returns inbound neighbours
  too. Before, it walked outbound edges only. (floor)
- `graph_traverse` raises `ArgumentError` on an unknown direction.
  (floor)
- `search_vector` raises `ArgumentError` on a nil, non-numeric, NaN,
  infinite or empty embedding. (floor)

### Fixed

- `graph_traverse` with `direction: :inbound` or `:outbound` no longer
  fails with a parse error. (floor)
- `since` and `until_time` keep milliseconds. (floor)

- `kv_set(ttl:)` writes the TTL in the same `INSERT ... ON CONFLICT`.
  It used to send a second `UPDATE ... SET ttl`, which upstream rejects.
  A non-numeric TTL, or one of 0 or less, raises. (#41)
- `Sequel::Model#save` on an existing record and `#destroy` work. Before,
  both raised `Sequel::NoExistingObject` after the write had run.
  `Dataset#update` and `#delete` return an Integer row count.
  `Dataset#insert` returns nil, because NodeDB returns no generated id.
  (#39)

### Security

- `sslmode`, `sslrootcert`, `sslcert`, `sslkey`, `sslcrl`,
  `connect_timeout`, `application_name` and the `keepalives*` options
  reach libpq, from the options hash or the URL query. Before,
  `sslmode=verify-full` ran as libpq's default `prefer`, with no
  certificate check. (#40)
- `time_bucket` raises `ArgumentError` on an unsafe interval or `as:`.
  It no longer allows SQL injection. (floor)

## [0.1.0.alpha.8] — 2026-11-07

Tracks NodeDB upstream 0.7.0-dev at `4b7784861`. Requires
`nodedb-ruby >= 0.1.0.alpha.11`.

### Added

- Model plugins: `nodedb_kv` and `nodedb_fts`.
- Timestamp migrator version tracking on a `document_strict` ledger.

### Fixed

- `kv_set` overwrites an existing key through `INSERT ... ON CONFLICT`.
- `VECTOR` columns typecast from the `{0.1,0.2}` rendering.
- `GRAPH TRAVERSE` passes its collection. (#35)

### Tooling

- CI tests Ruby 4.0 and clones `nodedb-ruby` from its release tag.

## [0.1.0.alpha.7] — 2026-07-08

Tracks NodeDB upstream `main` at `8e84501a`. Requires
`nodedb-ruby >= 0.1.0.alpha.9`.

### Added

- Model plugins: `nodedb_vector` (`vector_column` +
  `Model.search_vector`), `nodedb_graph` (`graph_insert_edge` /
  `graph_traverse` / `graph_algo` / `graph_delete_edge` /
  `graph_stats`), `nodedb_timeseries` (`since` / `until_time` /
  `time_bucket`). (#20)

### Fixed

- `DB.transaction { }` works — Sequel sends BEGIN/COMMIT through
  `connection_execute_method`, which defaulted to `:execute`;
  PG::Connection spells it `exec`, so every transaction (and
  `Sequel::Model` creation) raised NoMethodError. (#20)
- `schema_parse_table` reports `primary_key` truthfully and shares
  DESCRIBE normalization with the ecosystem via
  `NodeDB::Schema.normalize`. (#21)

### Tooling

- Daemon-less GitHub Actions CI (Ruby 3.2 + 3.4; :integration
  skips). (#22)
- standardrb baseline, all offenses fixed, CI-gated. (#23)

## [0.1.0.alpha.6] — 2026-07-08

Tracks NodeDB upstream `main` at `8e84501a` (post-v0.3.0).

### Added

- Schema-driven result typecasting on plain single-table selects:
  integer / float / decimal / boolean / timestamp / date / json cast
  from the DESCRIBE schema (the wire declares every column text);
  `VECTOR(n)` columns cast to float arrays. Joins, raw-SQL datasets,
  and computed aliases pass through unchanged. (#18)

### Fixed

- `schema_parse_table` now populates `:type` (Sequel's
  `schema_column_type` was never applied, leaving it nil) and keeps
  the raw DESCRIBE type as `:nodedb_type`. (#18)

## [0.1.0.alpha.5] — 2026-07-04

Tracks NodeDB upstream `main` at `f8a4df44` (post-v0.3.0).

### Fixed

- `Database#search_vector` consumes the projected
  `id`/`_surrogate`/`distance` SEARCH columns (upstream removed the
  single `result` JSON-blob cell); result hashes now expose `"id"`
  (#13). Note: `id` is the document id only on vector-engine
  collections (a result ordinal on document collections with a vector
  index).

### Documentation

- README refreshed for the retest: BUG-018 pruned (native transport at
  result-shape parity), BUG-030 GROUP BY alias-drop caveat, stale
  status rows corrected (#13).

## [0.1.0.alpha.4] — 2026-07-03

### Added
- Database-level NodeDB DDL helpers: `create_collection` (engines,
  `engine_options:`, `bitemporal:`), `drop_collection(if_exists:)`,
  `collections`, `create_vector_index` / `drop_vector_index`.
- Database-level engine helpers: `search_vector` (surrogate + distance
  rows), `graph_stats` (scoped + tenant-wide).
- First automated test suite: 8 rspec integration examples against
  live NodeDB (URL connect, bare-identifier SQL, Dataset CRUD, schema
  dedupe, DDL round-trips, vector search, scoped graph stats).

### Notes
- Writing the suite isolated upstream BUG-029: `count(*)` materializes
  a row counter that DELETE never decrements. Assert cardinality via
  scans around deletes.

## [0.1.0.alpha.3] — 2026-07-03

### Fixed
- **The adapter works now.** The Dataset subclass was never registered
  (`dataset_class_default` missing), so every query on Sequel 5 crashed
  with `NoMethodError: fetch_rows`; `Database#execute` also ignored
  blocks, so results never reached `fetch_rows`.
- Sequel's SQL-standard `:upcase` identifier folding disabled
  (`Dataset#input_identifier`) and identifiers emitted bare — NodeDB
  stores identifiers as written and silently matches zero rows for
  table-qualified refs.
- `schema_parse_table` dedupes the duplicate built-in `id` row that
  `DESCRIBE` emits on `document_strict` collections.

### Changed
- README refreshed for the 2026-07-02 retest against upstream
  `3a06321e`: latest-upstream-only Known issues, Sequel-side
  conventions, working Dataset CRUD usage section.

Manually verified against live NodeDB `3a06321e` (pgwire):
insert / select / where / count / update / delete / schema round-trip.

## [0.1.0.alpha.2] — 2026-05-15

### Changed
- README and Known issues refreshed against the NodeDB v0.2.1 retest
  from the AR adapter. Mirrors the master bug log:
  - **Resolved upstream:** BUG-001, BUG-004, BUG-008, BUG-009, BUG-017.
  - **CHANGED:** BUG-011 — spatial `ST_GeomFromText` now hard-errors
    instead of silently storing literal text; spatial engine still
    unusable for real coordinates.
  - **PARTIAL:** BUG-014 — `pg_try_advisory_lock` parsed but returns
    empty rows; no boolean semantics yet.
  - Known issues now split into three buckets: Resolved upstream,
    Sequel-side workarounds, NodeDB-side open. ([#5])
- `CLAUDE.md` slimmed to defer to the workspace root for shared
  branch/PR/commit conventions. ([#4])

### Docs
- Installation snippets switched to Bundler `github:` shorthand. ([#3])
- Companion packages cross-link table added.

### Internal
- Relative path references corrected after the move into `./gems/`. ([#2])

### Dependencies
- Bump `nodedb-ruby` floor to `>= 0.1.0.alpha.2` so v0.2.1 doc/known-issues
  language stays consistent across the stack.

## [0.1.0.alpha.1] — 2026-05-09

Initial alpha. Sequel adapter for NodeDB; stub-level surface — the
Sequel-native DSL for vector / graph / timeseries is not wired in yet,
call `NodeDB::SQL::*` builders directly for those features.

### Added
- Adapter scheme registration (`set_adapter_scheme :nodedb`).
- `Sequel::Database#connect` delegating to `NodeDB::Connection`.
- `disconnect_connection` hook.
- `execute(sql)` with `PG::Error` → `NodeDB::QueryError` translation.
- `schema_parse_table` using NodeDB's `DESCRIBE`.
- Internal-column filter (drops `__storage` etc.).
- Bare-identifier `literal_identifier` (NodeDB rejects qualified refs).
- Pass-through `Dataset#fetch_rows`.

[0.1.0.alpha.2]: https://github.com/mkhairi/sequel-nodedb-adapter/compare/v0.1.0.alpha.1...v0.1.0.alpha.2
[0.1.0.alpha.1]: https://github.com/mkhairi/sequel-nodedb-adapter/releases/tag/v0.1.0.alpha.1

[#2]: https://github.com/mkhairi/sequel-nodedb-adapter/pull/2
[#3]: https://github.com/mkhairi/sequel-nodedb-adapter/pull/3
[#4]: https://github.com/mkhairi/sequel-nodedb-adapter/pull/4
[#5]: https://github.com/mkhairi/sequel-nodedb-adapter/pull/5
