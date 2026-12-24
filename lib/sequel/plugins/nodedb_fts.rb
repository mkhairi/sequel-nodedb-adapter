module Sequel
  module Plugins
    # Full-text search sugar for models over collections with a fulltext
    # index.
    #
    #   class Post < Sequel::Model
    #     plugin :nodedb_fts
    #     fts_column :body, language: "english"
    #   end
    #
    #   Post.fts_search("machine learning", limit: 20)
    #   Post.fts_search("nural networks", fuzzy: true)
    #
    # Returns an Array of Hashes with key "id". text_match() filters rows
    # server-side; look up the full record separately if you need it.
    #
    # The search applies the conditions and the order of the model's dataset.
    module NodedbFts
      module ClassMethods
        def fts_columns
          @fts_columns ||= {}
        end

        def fts_column(name, language: "english")
          fts_columns[name.to_sym] = {language: language}
        end

        # Array of { "id" => ... } hashes.
        def fts_search(query, column: fts_columns.keys.first, limit: 20, fuzzy: false)
          scope = Adapters::NodeDB::RowScope.check(dataset, :fts_search, limit_argument: true)
          match = Sequel.lit("text_match(#{column}, #{db.literal(query)}#{", fuzzy => true" if fuzzy})")
          # clone, because Dataset#limit rejects 0.
          hits = scope.where(match).select(:id).clone(limit: limit.to_i)
          db.query_rows(hits.sql).map { |row| {"id" => row["id"]} }
        end
      end
    end
  end
end
