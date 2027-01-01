require "sequel"
require "sequel/adapters/postgres"
require "json"
require "nodedb"
require_relative "nodedb/row_scope"

# Sequel adapter for NodeDB.
#
# Usage in database.yml / connection string:
#   DB = Sequel.connect("nodedb://nodedb:password@localhost:6432/mydb")
#
# Or explicitly:
#   DB = Sequel.connect(
#     adapter:  :nodedb,
#     host:     "localhost",
#     port:     6432,
#     database: "mydb",
#     user:     "nodedb",
#     password: "secret"
#   )
#
# NodeDB-specific SQL builders are available via NodeDB::SQL::*.
# Type mapping is available via NodeDB::TypeMap.resolve(nodedb_type).
#
# Dataset CRUD, schema introspection, NodeDB DDL helpers
# (create_collection / create_vector_index), engine helpers
# (search_vector / graph_stats), schema-driven result typecasting, and
# model plugins (nodedb_vector / nodedb_graph / nodedb_timeseries) work.
module Sequel
  module Adapters
    module NodeDB
      # Sequel::Postgres::Database subclass for NodeDB (pgwire, port 6432).
      class Database < Sequel::Postgres::Database
        set_adapter_scheme :nodedb

        # libpq options passed through from the URL query or options hash.
        # Without them, sslmode=verify-full silently fell back to libpq's
        # default (prefer: no certificate check).
        PG_CONNECT_OPTIONS = %i[
          sslmode sslrootcert sslcert sslkey sslcrl connect_timeout
          application_name keepalives keepalives_idle keepalives_interval
          keepalives_count ssl_min_protocol_version ssl_max_protocol_version
          sslcertmode sslsni channel_binding
        ].freeze

        # NodeDB rejects Sequel's version query, which casts current_setting().
        # Sequel then reads version 0. 90500 is the lowest version that emits
        # ON CONFLICT.
        def server_version(server = nil)
          90500
        end

        # NodeDB rejects SHOW max_prepared_transactions, which freeze sends.
        def supports_prepared_transactions?
          false
        end

        # NodeDB rejects the parent's pg_index query.
        def supports_index_parsing?
          false
        end

        # NodeDB rejects the parent's pg_constraint query.
        def supports_foreign_key_parsing?
          false
        end

        # Migrations run without a transaction. In one, NodeDB refuses to create
        # a collection whose name was dropped and not purged yet, so a migration
        # fails when it runs again after a rollback.
        def supports_transactional_ddl?
          false
        end

        # NodeDB rejects the parent's pg_class join. DESCRIBE marks the key.
        def primary_key(table, _opts = OPTS)
          schema(table).find { |_, info| info[:primary_key] }&.first
        end

        # NodeDB rejects the quotes Sequel puts around a time parameter.
        # A Hash, Array or Set is sent as JSON text, as in a literal write.
        # NodeDB reads an untyped parameter as text. Without a type, a
        # schemaless field stores 5 as '5', and a filter on a stored number
        # finds no row.
        def bound_variable_arg(arg, conn)
          case arg
          when Integer then (arg.bit_length > 63) ? arg.to_s : {value: arg.to_s, type: 20, format: 0}
          when Float then {value: arg.to_s, type: 701, format: 0}
          when BigDecimal then {value: arg.to_s("F"), type: 1700, format: 0}
          when true, false then {value: arg ? "t" : "f", type: 16, format: 0}
          when Time, DateTime then @default_dataset.literal_date_or_time(arg, true)
          when Hash, Array, Set then write_value(arg)
          else super
          end
        end

        # A prepared statement takes its parameter types when it is prepared,
        # and Sequel passes none. New types need a new statement.
        private def execute_prepared_statement(conn, name, opts = OPTS, &block)
          conn.extend(TypedPrepare) unless conn.is_a?(TypedPrepare)
          conn.use_parameter_types(name.to_s, Array(opts[:arguments]).map do |arg|
            value = bound_variable_arg(arg, conn)
            value.is_a?(Hash) ? value.fetch(:type, 0) : 0
          end)
          super
        end

        module TypedPrepare # :nodoc:
          def use_parameter_types(name, oids)
            @parameter_types ||= {}
            if prepared_statements.include?(name) && @parameter_types[name] != oids
              execute(%(DEALLOCATE "#{name.gsub('"', '""')}"))
              prepared_statements.delete(name)
            end
            @parameter_types[name] = oids
          end

          def prepare(name, sql, types = @parameter_types.fetch(name, [])) = super
        end
        private_constant :TypedPrepare

        # Sequel adds RETURNING to every INSERT. NodeDB rejects it inside a
        # transaction on kv, columnar, spatial, timeseries and vector.
        # Dataset#insert reads a generated id from the key's sequence instead.
        def dataset
          super.disable_insert_returning
        end

        # NodeDB uses DESCRIBE instead of information_schema.columns.
        # NodeDB::Schema.normalize hides the internal rows and keeps the
        # raw type as `:nodedb_type` for casts TypeMap has no pg
        # equivalent for (VECTOR(n)).
        def schema_parse_table(table_name, _opts = {})
          name = literal(Sequel.identifier(table_name.to_s))
          rows = query_rows(::NodeDB::SQL::Collection.describe(name))
          ::NodeDB::Schema.normalize(rows).map do |col|
            [col.name.to_sym, {db_type: col.pg_type, nodedb_type: col.type,
                               type: schema_column_type(col.pg_type),
                               allow_null: col.nullable, primary_key: col.primary_key,
                               default: nil}]
          end
        end

        # NodeDB rejects these COPY forms. Sequel 5.106 lets the PG::Error out.
        def copy_table(table, opts = OPTS)
          check_database_errors { super }
        end

        # Same reason as copy_table: a server error must be a Sequel error.
        def copy_into(table, opts = OPTS)
          check_database_errors { super }
        end

        # ---- Result typecasting -------------------------------------
        #
        # For values the wire type leaves as a String. Cast from the
        # DESCRIBE schema, which also types vectors.
        # Returns { column_sym => proc } for one table.
        SCALAR_CASTS = {
          integer: ->(db, v) { v.to_i },
          float: ->(db, v) { v.to_f },
          decimal: ->(db, v) { BigDecimal(v) },
          boolean: ->(db, v) { v == "t" || v == "true" },
          datetime: ->(db, v) { db.to_application_timestamp(v) },
          date: ->(db, v) { Date.parse(v) },
          json: ->(db, v) {
            begin
              JSON.parse(v)
            rescue
              v
            end
          }
        }.freeze
        VECTOR_CAST = ->(db, v) {
          begin
            # NodeDB renders a vector as JSON or as {0.1,0.2}, by query shape.
            JSON.parse(v.tr("{}", "[]")).map(&:to_f)
          rescue
            v
          end
        }

        # An error is not cached: a lost connection or a failed transaction
        # must not turn casting off for good. The savepoint stops a failed
        # DESCRIBE, such as of a CTE name, from aborting the caller's
        # transaction.
        def typecast_procs(table)
          @typecast_procs[table] ||= transaction(savepoint: :only) { schema(table) }.each_with_object({}) do |(col, info), h|
            cast = if info[:nodedb_type].to_s.upcase.start_with?("VECTOR")
              VECTOR_CAST
            else
              SCALAR_CASTS[info[:type]]
            end
            h[col] = cast if cast
          end
        rescue Sequel::DatabaseDisconnectError
          raise # the query must report the lost connection once
        rescue Sequel::Error
          {}
        end

        # [key column, sequence name] for a table whose one primary key is an
        # integer from a sequence, such as BIGSERIAL. [] for any other table. A
        # TEXT key stores the number as text, so it is not included. Errors are
        # handled as in typecast_procs. Public for Dataset. Not a supported API.
        def generated_key(table)
          @generated_keys[table] ||= begin
            keys = transaction(savepoint: :only) { schema(table) }.select { |_, info| info[:primary_key] }
            column, info = keys.first if keys.length == 1
            sequence = info[:nodedb_type].to_s[/DEFAULT nextval\('(.+)'\)\z/i, 1] if info && info[:type] == :integer
            sequence ? [column, sequence.gsub("''", "'")] : []
          end
        rescue Sequel::DatabaseDisconnectError
          raise
        rescue Sequel::Error
          []
        end

        # The next value of a sequence, or nil when the server refuses. A role
        # with only the WRITE grant can insert but cannot call nextval. The
        # savepoint keeps the caller's transaction usable. Public for Dataset.
        # Not a supported API.
        def next_sequence_value(sequence, server)
          transaction(savepoint: :only, server: server) do
            dataset.server(server || :default).get(Sequel.function(:nextval, sequence))
          end
        rescue Sequel::DatabaseDisconnectError
          raise
        rescue Sequel::DatabaseError
          nil
        end

        # Rows as String-keyed Hashes of wire text. Sequel's execute clears
        # the PG::Result when it returns.
        def query_rows(sql)
          execute(sql) { |result| result.to_a }
        end

        # A Hash or Array to store, as JSON text. Sequel literalizes a Hash
        # as a comparison and an Array as a value list, so NodeDB stored
        # `false` or NULL. NodeDB parses JSON text for JSON and VECTOR columns.
        # strict: a Time, BigDecimal or SQL expression inside raises. Its #to_s
        # text is not the value. Public for Dataset. Not a supported API.
        def write_value(value)
          case value
          when Hash, Array, Set then JSON.generate(plain_json(value), strict: true)
          else value
          end
        end

        # strict rejects a Set and every Hash or Array subclass, such as
        # HashWithIndifferentAccess. Copy them into plain containers.
        private def plain_json(value)
          case value
          when Hash then value.each_with_object({}) { |(k, v), h| h[k] = plain_json(v) }
          when Array, Set then value.map { |v| plain_json(v) }.to_a
          else value
          end
        end

        # ---- NodeDB DDL helpers -------------------------------------

        # Create a NodeDB collection.
        #
        #   DB.create_collection(:articles)                      # schemaless document
        #   DB.create_collection(:metrics, engine: :timeseries,
        #     engine_options: { partition_by: "1h" })
        #   DB.create_collection(:audit, engine: :document_strict,
        #     columns: ["id TEXT PRIMARY KEY", "actor TEXT"],
        #     bitemporal: true)
        def create_collection(name, engine: nil, columns: [], engine_options: {}, bitemporal: false)
          execute(::NodeDB::SQL::Collection.create(
            name.to_s, engine: engine, columns: columns,
            engine_options: engine_options,
            flags: bitemporal ? [:bitemporal] : []
          )).tap { forget_schema(name) }
        end

        def drop_collection(name, if_exists: false)
          sql = if if_exists
            ::NodeDB::SQL::Collection.drop_if_exists(name.to_s)
          else
            ::NodeDB::SQL::Collection.drop(name.to_s)
          end
          execute(sql).tap { forget_schema(name) }
        end

        # Collection names as an Array of Strings.
        def collections
          query_rows(::NodeDB::SQL::Collection.show).map { |r| r["name"] }
        end

        def create_vector_index(index_name, on:, column:, dim:, metric: :cosine)
          execute("CREATE VECTOR INDEX #{index_name} ON #{on} (#{column}) " \
                  "METRIC #{metric.to_s.upcase} DIM #{dim.to_i}")
        end

        def drop_vector_index(index_name)
          execute("DROP VECTOR INDEX IF EXISTS #{index_name}")
        end

        # ---- NodeDB engine helpers ----------------------------------

        # Nearest-neighbour search. Returns Array of
        # { "id" => ..., "surrogate" => ..., "distance" => ... } hashes.
        # `id` is the document id. `surrogate` is NodeDB's `_surrogate` column,
        # and nil on `38d9d9f91` and newer, which do not return that column.
        # A row without a vector is left out. NodeDB `38d9d9f91` and newer return
        # it last, without a distance. `38d9d9f91` does so even when it does not
        # match a filter by primary key.
        def search_vector(table, column, embedding, limit: 10, filter: nil)
          result = query_rows(::NodeDB::SQL::Vector.search(
            table: table.to_s, column: column.to_s,
            embedding: embedding, limit: limit, filter: filter
          ))
          # NodeDB folds the unquoted name. A result where no row has a vector can
          # lack the column, so the distance counts too. Builds that send
          # `_surrogate` also give no distance to a filtered search on the vector
          # engine, where each row has a vector, so there it does not count.
          vector = column.to_s.downcase
          result.filter_map do |row|
            next if row.key?(vector) && row[vector].nil?
            next if row.key?("distance") && !row.key?("_surrogate") && [nil, "NaN"].include?(row["distance"]&.to_s)

            {
              "id" => row["id"],
              "surrogate" => row["_surrogate"] && Integer(row["_surrogate"]),
              "distance" => row["distance"]&.to_f
            }
          end
        end

        # Persistent O(1) graph edge-store counters. Pass the bare
        # collection name; omit for the tenant-wide form.
        def graph_stats(collection: nil, verbose: false, as_of: nil)
          scoped = collection && "'#{collection.to_s.gsub("'", "''")}'"
          query_rows(::NodeDB::SQL::Graph.stats(
            collection: scoped, verbose: verbose, as_of: as_of
          ))
        end

        # KV collections use `key` as PK and `value` as payload.
        def kv_get(table, key)
          rows = query_rows(
            "SELECT key, value FROM #{table} WHERE key = #{literal(key)} LIMIT 1"
          )
          rows.first&.fetch("value")
        end

        # NodeDB sets a TTL only at write time. A ttl in VALUES also applies
        # when the key exists; SET ttl is rejected on a (key, value) collection.
        # A write without ttl: clears an existing TTL. NodeDB stores a ttl of 0
        # or less as no expiry, so it is rejected here.
        def kv_set(table, key, value, ttl: nil)
          if ttl
            ttl = Integer(ttl)
            raise ArgumentError, "ttl must be a positive number of seconds, got #{ttl}" unless ttl.positive?
          end
          value_sql = literal(write_value(value))
          ttl_column, ttl_value = ttl ? [", ttl", ", #{ttl}"] : ["", ""]
          execute(
            "INSERT INTO #{table} (key, value#{ttl_column}) " \
            "VALUES (#{literal(key)}, #{value_sql}#{ttl_value}) " \
            "ON CONFLICT (key) DO UPDATE SET value = #{value_sql}"
          )
          value
        end

        def kv_delete(table, key)
          execute("DELETE FROM #{table} WHERE key = #{literal(key)}")
        end

        def kv_exists?(table, key)
          query_rows(
            "SELECT key FROM #{table} WHERE key = #{literal(key)} LIMIT 1"
          ).any?
        end

        # Full-text search. Bare column identifier; text_match() filters
        # rows server-side. Returns Array of { "id" => ... } hashes.
        def search_fts(table, column, query, limit: 20, fuzzy: false)
          query_rows(::NodeDB::SQL::FTS.search(
            table: table.to_s, column: column.to_s,
            query: literal(query), limit: limit, fuzzy: fuzzy
          )).map { |row| {"id" => row["id"]} }
        end

        # NodeDB reports a unique violation at the COMMIT of a write to a CRDT
        # collection as a serialization failure. The text is matched from its
        # start, because a message can hold a value that the user chose.
        UNIQUE_VIOLATION_AT_COMMIT = Regexp.new(
          "\\AERROR: +write refused without applying, retry: " \
          "the committed redo record failed part way through its install and every write of it was rolled back: " \
          'RejectedConstraint \{ constraint: "unique",'
        )
        private_constant :UNIQUE_VIOLATION_AT_COMMIT

        private

        def database_specific_error_class(exception, opts)
          if database_exception_sqlstate(exception, opts) == "40001" &&
              UNIQUE_VIOLATION_AT_COMMIT.match?(exception.message)
            return Sequel::UniqueConstraintViolation
          end

          super
        end

        # The parent returns its own Dataset class, without our overrides.
        def dataset_class_default
          Dataset
        end

        # NodeDB stores a timestamp as UTC. Its text has no offset, or +00.
        # The caches are created here because a frozen Database cannot assign
        # them later.
        def adapter_initialize
          super
          self.timezone = :utc
          @typecast_procs = {}
          @generated_keys = {}
        end

        # The parent's connect defaults to a unix socket and port 5432, and
        # takes other libpq keys from :driver_options only. Only the keys in
        # PG_CONNECT_OPTIONS reach libpq.
        def server_opts(server)
          opts = super
          opts.merge(
            host: opts[:host].to_s.empty? ? "localhost" : opts[:host],
            port: opts[:port] || ::NodeDB::Connection::DEFAULT_PORT,
            database: opts[:database] || opts[:dbname],
            user: opts[:user] || opts[:username],
            driver_options: opts.slice(*PG_CONNECT_OPTIONS).compact,
            conn_str: nil
          )
        end

        # Sequel calls this after its own DDL, such as drop_table.
        def remove_cached_schema(table)
          @typecast_procs.clear
          @generated_keys.clear
          super
        end

        # A name that is not plain cannot be in a dataset, so it has no cache.
        # NodeDB folds the name, so the lower-case name can be cached too.
        def forget_schema(name)
          name = name.to_s
          return unless Dataset::PLAIN_IDENTIFIER.match?(name)

          [name, name.downcase].uniq.each { |n| remove_cached_schema(n) }
        end
      end

      # Sequel casts by wire type. NodeDB reports some JSON and VECTOR values
      # as text, so a String in a declared column is also cast by DESCRIBE.
      class Dataset < Sequel::Postgres::Dataset
        # NodeDB sends some declared values as text, which the parent keeps.
        def fetch_rows(sql)
          procs = result_typecast_procs
          super do |row|
            procs.each { |key, cast| row[key] = cast.call(db, row[key]) if row[key].is_a?(String) }
            yield row
          end
        end

        # A plain name, a placeholder such as :$id, or :*.
        PLAIN_IDENTIFIER = /\A(?:\*|\$\w+|[\p{Alpha}_][\p{Alpha}0-9_$]*)\z/

        # NodeDB rejects quoted identifiers in several engine clauses, so names
        # are emitted bare. Any other name raises. Bare, it can start a second
        # statement. Quoted, NodeDB can read a wrong name as NULL: on a
        # schemaless collection, or when the name differs only in letter case.
        def quoted_identifier_append(sql, name)
          unless PLAIN_IDENTIFIER.match?(name.to_s)
            raise Sequel::Error, "#{name.to_s.inspect} is not a plain identifier. " \
                                 "Use Sequel.lit for SQL that you trust"
          end
          sql << name.to_s
        end

        # Returns the id that the server generates for a BIGSERIAL or SERIAL
        # primary key. NodeDB rejects RETURNING inside a transaction on kv,
        # columnar, spatial, timeseries and vector, so the id comes from the
        # key's sequence first.
        # Any other insert returns nil, or rows with an explicit returning.
        def insert(*values)
          row, column, sequence = generated_key_insert(values)
          return super unless sequence

          db.synchronize(@opts[:server]) do
            id = db.next_sequence_value(sequence, @opts[:server])
            # Without an id, the server generates one or raises its own error.
            id ? super(row.merge(column => id)) : super(*values)
            id
          end
        end

        # Only values are converted. An Array in a filter stays an IN list.
        def insert_sql(*values)
          case values
          in [Hash => row] then super(row.transform_values { |v| db.write_value(v) })
          in [Array => row] then super(row.map { |v| db.write_value(v) })
          in [Array => columns, Array => row] then super(columns, row.map { |v| db.write_value(v) })
          in [Array, Sequel::Dataset | LiteralString] then super
          else super(*values.map { |v| db.write_value(v) })
          end
        end

        # The postgres adapter builds one VALUES list, which reaches
        # insert_sql as SQL text. Convert the rows first.
        def multi_insert_sql(columns, values)
          super(columns, values.map { |r| r.is_a?(Array) ? r.map { |v| db.write_value(v) } : r })
        end

        protected

        # The parent turns a bound or prepared insert into one with RETURNING,
        # which NodeDB rejects inside a transaction on kv and columnar.
        def to_prepared_statement(type, *args)
          return super unless type == :insert && !@opts.has_key?(:returning)

          ::Sequel::Dataset.instance_method(:to_prepared_statement).bind_call(self, type, *args)
        end

        # The parent adds RETURNING for return: :primary_key. Send a plain
        # insert, and give nil for each row, as insert does.
        def _import(columns, values, opts)
          return super if @opts.has_key?(:returning) || opts[:return] != :primary_key

          super(columns, values, opts.merge(return: nil))
          Array.new(values.length)
        end

        private

        # [row without the key, key column, sequence name], or nil when insert
        # must not generate the id. A bound or prepared insert also calls insert.
        # NodeDB folds a column name and rejects a nil key, so ID is the key
        # and nil is no value.
        def generated_key_insert(values)
          return if %i[returning sql insert_conflict prepared_type join].any? { |opt| @opts.has_key?(opt) }

          from = @opts[:from]
          return unless from && from.length == 1 && from.first.is_a?(Symbol)

          row = values.empty? ? {} : values.first
          return unless values.length < 2 && row.is_a?(Hash)
          return unless row.each_key.all? { |k| k.is_a?(Symbol) || k.instance_of?(String) }

          column, sequence = db.generated_key(from.first)
          return unless sequence

          given, rest = row.partition { |k, _| k.to_s.casecmp?(column.to_s) }
          [rest.to_h, column, sequence] if given.all? { |_, v| v.nil? }
        end

        # A bound insert gets its arguments through execute_dui only.
        def execute_insert(sql, opts = OPTS, &block)
          execute_dui(sql, opts, &block)
        end

        # UPDATE and ON CONFLICT DO UPDATE both build SET here.
        def update_sql_values_hash(sql, values)
          super(sql, values.transform_values { |v| db.write_value(v) })
        end

        # Builds before `38d9d9f91`, released 0.7.2 included, accept NOWAIT and
        # SKIP LOCKED, then ignore them. Newer builds refuse every row lock.
        def select_lock_sql(sql)
          raise Sequel::Error, "NodeDB takes no row lock, so NOWAIT and SKIP LOCKED do not apply" if @opts[:nowait] || @opts[:skip_locked]

          super
        end

        # NodeDB stores Sequel's bytea escape literal as text.
        def literal_blob_append(sql, v)
          sql << "X'" << v.unpack1("H*") << "'"
        end

        # The parent asks a live connection to escape. Quote doubling is
        # enough with standard_conforming_strings, and needs no connection.
        def literal_string_append(sql, v)
          sql << "'" << v.gsub("'", "''") << "'"
        end

        # The FROM table's schema types a result column only when the column is
        # from that table. A join, a compound such as UNION, or a CTE with the
        # table's name gets no casts. An aliased column gets none. An alias inside Sequel.lit is not
        # detected. with_sql keeps the casts: Model[pk] uses it.
        def result_typecast_procs
          from = @opts[:from]
          return {} unless from && from.length == 1 && from.first.is_a?(Symbol)

          table = from.first
          return {} if @opts[:join] || @opts[:compounds] || @opts[:with]&.any? { |cte| quote_identifier(cte[:name]).casecmp?(table.to_s) }

          aliases = [*@opts[:select], *@opts[:returning]].grep(Sequel::SQL::AliasedExpression)
            .map { |e| quote_identifier(e.alias) }
          db.typecast_procs(table).reject { |column, _| aliases.any? { |a| a.casecmp?(column.to_s) } }
        end
      end
    end
  end
end
