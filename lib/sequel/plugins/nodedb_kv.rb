module Sequel
  module Plugins
    # KV sugar for models over KV collections. KV collections use `key`
    # as the primary key and `value` as the payload.
    #
    #   class Session < Sequel::Model
    #     plugin :nodedb_kv
    #   end
    #
    #   Session.kv_set("sess_abc", "token-xyz", ttl: 3600)
    #   Session.kv_get("sess_abc")
    #   Session.kv_delete("sess_abc")
    #
    # `kv_get` and `kv_delete` apply the conditions of the model's dataset.
    # `kv_set` raises on a filtered dataset.
    module NodedbKv
      module ClassMethods
        # Returns the value for `key`, or nil if not found.
        def kv_get(key)
          scope = Adapters::NodeDB::RowScope.check(dataset, :kv_get)
          row = scope.where(Sequel.lit("key = ?", key)).select(:key, :value).unordered.limit(1)
          db.query_rows(row.sql).first&.fetch("value")
        end

        # Inserts or updates `key` => `value`, with an optional TTL in
        # seconds. Returns `value`. Delegates to Database#kv_set. The upsert
        # cannot check that an existing key belongs to the dataset, so a
        # filtered dataset raises.
        def kv_set(key, value, ttl: nil)
          if Adapters::NodeDB::RowScope.check(dataset, :kv_set).opts[:where]
            raise ArgumentError, "kv_set cannot apply the conditions of the model's dataset, and can " \
              "overwrite a key outside it. Use db.kv_set, or create with the column that the dataset filters on"
          end

          db.kv_set(table_name, key, value, ttl: ttl)
        end

        # Deletes the row for `key`. Returns the number of deleted rows.
        def kv_delete(key)
          Adapters::NodeDB::RowScope.check(dataset, :kv_delete).where(Sequel.lit("key = ?", key)).delete
        end
      end
    end
  end
end
