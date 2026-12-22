require "sequel"
require "sequel/extensions/migration"

# Makes Sequel's TimestampMigrator work against NodeDB.
#
# Usage:
#   require "sequel/adapters/nodedb/migrator_support"
#   Sequel::Adapters::NodeDB::TimestampMigrator.run(db, "db/migrate")
#
# Only the TimestampMigrator (filename-based versions, e.g.
# 20260711120000_create_articles.rb) is supported. IntegerMigrator
# (schema_info, single-row UPDATE) is not — see the spike notes in the
# feat/migrator-version-tracking PR body for why it was left out.
module Sequel
  module Adapters
    module NodeDB
      # The stock Sequel::TimestampMigrator can run against this adapter, but
      # its ledger keeps the file name in `filename`. This class keeps the
      # ledger name and column that existing databases already hold.
      #
      # Ledger shape ports the activerecord-nodedb-adapter pattern
      # (lib/active_record/connection_adapters/nodedb/schema_migration.rb):
      # the version value (here, the migration filename) lives in the `id`
      # column.
      class TimestampMigrator < Sequel::TimestampMigrator
        # Deliberately not :schema_migrations — the
        # activerecord-nodedb-adapter's own SchemaMigration ledger already
        # uses that collection name against the same shared `nodedb`
        # database (per the workspace's live-daemon test convention).
        DEFAULT_TABLE = :sequel_schema_migrations

        private

        # AR-style: the version (migration filename) lives in `id`, not a
        # natural `filename` column.
        def default_schema_column
          :id
        end

        def default_schema_table
          DEFAULT_TABLE
        end

        # Overrides Sequel::TimestampMigrator#schema_dataset to create the
        # ledger as a document_strict collection. Uses Database#collections
        # for existence, as the AR adapter does.
        def schema_dataset
          c = column
          ds = db.from(table)
          if db.collections.include?(table.to_s)
            unless ds.columns.include?(c)
              raise(Sequel::Migrator::Error, "Migrator table #{table} does not contain column #{c}")
            end
          else
            db.create_collection(table.to_s, engine: :document_strict, columns: ["#{c} TEXT PRIMARY KEY"])
          end
          ds
        end
      end
    end
  end
end
