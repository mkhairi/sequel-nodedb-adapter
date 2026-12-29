module Sequel
  module Plugins
    # Vector-search sugar for models over collections with a vector index.
    #
    #   class Article < Sequel::Model
    #     plugin :nodedb_vector
    #     vector_column :embedding, dim: 384
    #   end
    #
    #   Article.search_vector(:embedding, query_vec, limit: 10)
    module NodedbVector
      module ClassMethods
        def vector_columns
          @vector_columns ||= {}
        end

        def vector_column(name, dim:, metric: :cosine)
          vector_columns[name.to_sym] = {dim: dim, metric: metric}
        end

        # Array of { "id" => ..., "surrogate" => ..., "distance" => ... }.
        # Delegates to Database#search_vector, which tells when "surrogate" is
        # nil. The search applies the
        # conditions of the model's dataset. The distance replaces its order.
        def search_vector(column, embedding, limit: 10, filter: nil)
          scope = Adapters::NodeDB::RowScope.check(dataset, :search_vector, limit_argument: true)
          if (conditions = scope.opts[:where])
            # The parentheses keep a literal OR in each part apart.
            filter = ["(#{scope.literal(conditions)})", filter && "((#{filter}))"].compact.join(" AND ")
          end
          db.search_vector(table_name, column, embedding, limit: limit, filter: filter)
        end
      end
    end
  end
end
