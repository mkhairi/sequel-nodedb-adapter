require "bigdecimal"
require "json"

module Sequel
  module Plugins
    # Graph operations for models over collections that also act as a
    # graph (nodes + edges share the collection).
    #
    #   class SocialNode < Sequel::Model
    #     plugin :nodedb_graph
    #   end
    #
    #   SocialNode.graph_insert_edge(from: "alice", to: "bob", type: "knows")
    #   SocialNode.graph_traverse(from: "alice", depth: 2, type: "knows")
    #   SocialNode.graph_path(from: "alice", to: "bob")
    #   SocialNode.graph_stats
    #
    # A node id is a value with #to_s, or a saved instance of a model of the
    # same table, which gives its primary key.
    #
    # The helpers work on the nodes and edges of the whole collection. They
    # ignore the conditions of the model's dataset.
    #
    # Note: libpq prints harmless "could not interpret result from
    # server: INSERT EDGE / GRAPH ..." lines to stderr for NodeDB's
    # custom command tags; the statements succeed regardless.
    module NodedbGraph
      module ClassMethods
        def graph_insert_edge(from:, to:, type:, properties: {})
          db.execute(::NodeDB::SQL::Graph.insert_edge(
            in_collection: table_name.to_s,
            from: db.literal(graph_node_id(from)),
            to: db.literal(graph_node_id(to)),
            type: db.literal(graph_type(type)),
            properties_json: db.literal(graph_properties(properties).to_json)
          ))
        end

        # Node ID strings reachable from `from` within `depth` hops,
        # excluding the starting node. Handles both traverse payload
        # shapes (flat ID array; {nodes:, edges:} object).
        #
        # type: an edge type, or an Array of them, to follow. nil follows all.
        def graph_traverse(from:, depth: 1, direction: :both, type: nil)
          start = graph_node_id(from)
          sql = ::NodeDB::SQL::Graph.traverse(
            in_collection: table_name.to_s,
            from: db.literal(start),
            depth: graph_depth(:depth, depth),
            direction: direction
          )
          rows = db.query_rows(sql + graph_label_clause(type))
          payload = JSON.parse(rows.first&.fetch("result", "[]") || "[]")

          ids =
            case payload
            when Array then payload
            when Hash then Array(payload["nodes"]).map { |n| n["id"] }.compact
            else []
            end

          ids - [start]
        end

        # Node ID strings on a path that follows the edge direction from
        # `from` to `to`, both included. [] when there is no path.
        # type: as in graph_traverse.
        #
        # A `weight` edge property makes this a weighted search.
        def graph_path(from:, to:, type: nil, max_depth: 6)
          rows = db.query_rows(
            "GRAPH PATH IN #{table_name} FROM #{db.literal(graph_node_id(from))} " \
            "TO #{db.literal(graph_node_id(to))} " \
            "MAX_DEPTH #{graph_depth(:max_depth, max_depth)}#{graph_label_clause(type)}"
          )
          JSON.parse(rows.first&.fetch("result", "[]") || "[]")
        end

        def graph_algo(algo, **options)
          db.query_rows(::NodeDB::SQL::Graph.algo(
            table: table_name.to_s, algo: algo, **options
          ))
        end

        def graph_delete_edge(from:, to:, type:)
          db.execute(::NodeDB::SQL::Graph.delete_edge(
            in_collection: table_name.to_s,
            from: db.literal(graph_node_id(from)),
            to: db.literal(graph_node_id(to)),
            type: db.literal(graph_type(type))
          ))
        end

        # Scoped SHOW GRAPH STATS rows for this model's collection.
        def graph_stats(verbose: false, as_of: nil)
          db.graph_stats(collection: table_name.to_s, verbose: verbose, as_of: as_of)
        end

        private def graph_node_id(node)
          id = node
          if node.is_a?(Sequel::Model)
            unless node.model.table_name == table_name
              raise ArgumentError, "node must be an instance of a model of #{table_name}, got #{node.model}"
            end
            id = node.pk
          end
          raise ArgumentError, "node id must not be nil or blank" if id.to_s.strip.empty?
          id.to_s
        end

        private def graph_type(type)
          raise ArgumentError, "edge type must not be nil or blank" if type.to_s.strip.empty?
          type.to_s
        end

        # BigDecimal and Rational become JSON text, and NodeDB reads a text
        # weight as 1.0.
        private def graph_properties(properties)
          return properties unless properties.is_a?(Hash)

          properties.to_h do |key, value|
            number = key.to_s == "weight" && (value.is_a?(BigDecimal) || value.is_a?(Rational))
            [key, number ? value.to_f : value]
          end
        end

        private def graph_label_clause(type)
          return "" if type.nil?
          types = Array(type)
          raise ArgumentError, "type: must name at least one edge type" if types.empty?
          " LABEL #{types.map { |t| db.literal(graph_type(t)) }.join(", ")}"
        end

        private def graph_depth(name, value)
          return value if value.is_a?(Integer) && value >= 0
          raise ArgumentError, "#{name}: must be a non-negative Integer, got #{value.inspect}"
        end
      end
    end
  end
end
