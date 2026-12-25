require "spec_helper"
require "bigdecimal"

RSpec.describe "Sequel NodeDB model plugins", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "plugin_spec_#{SecureRandom.hex(4)}" }

  after {
    begin
      db.drop_collection(name, if_exists: true)
    rescue
      nil
    end
  }

  describe "nodedb_vector" do
    it "search_vector returns nearest neighbours for the model's collection" do
      db.create_collection(name)
      db.create_vector_index("idx_#{name}_emb", on: name, column: :embedding, metric: :cosine, dim: 3)
      db.execute("INSERT INTO #{name} (id, title, embedding) VALUES " \
                 "('a1', 'x', ARRAY[0.1, 0.2, 0.3]), ('a2', 'y', ARRAY[0.9, 0.8, 0.7])")

      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_vector
      model.vector_column :embedding, dim: 3

      hits = model.search_vector(:embedding, [0.1, 0.2, 0.3], limit: 1)
      expect(hits.length).to eq(1)
      expect(hits.first["distance"]).to be_within(0.01).of(0.0)
      expect(model.vector_columns).to eq(embedding: {dim: 3, metric: :cosine})
    end
  end

  describe "nodedb_graph" do
    it "inserts edges, traverses, reads stats, deletes edges" do
      db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"])
      db.execute("INSERT INTO #{name} (id) VALUES ('alice'), ('bob'), ('carol')")

      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_graph

      model.graph_insert_edge(from: "alice", to: "bob", type: "knows")
      model.graph_insert_edge(from: "bob", to: "carol", type: "knows", properties: {since: 2020})

      expect(model.graph_traverse(from: "alice", depth: 2)).to include("bob", "carol")
      expect(model.graph_stats.first["edge_count"].to_i).to eq(2)

      model.graph_delete_edge(from: "alice", to: "bob", type: "knows")
      expect(model.graph_stats.first["edge_count"].to_i).to eq(1)
    end

    it "follows the edge direction" do
      db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"])
      # Unique ids, so edges left on a reused id cannot reach this example.
      a, b, c = %w[a b c].map { |p| "#{p}_#{SecureRandom.hex(4)}" }
      db.execute("INSERT INTO #{name} (id) VALUES ('#{a}'), ('#{b}'), ('#{c}')")

      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_graph
      model.graph_insert_edge(from: a, to: b, type: "knows")
      model.graph_insert_edge(from: b, to: c, type: "knows")

      expect(model.graph_traverse(from: b, direction: :outbound)).to contain_exactly(c)
      expect(model.graph_traverse(from: b, direction: :in)).to contain_exactly(a)
      expect(model.graph_traverse(from: b)).to contain_exactly(a, c)
    end

    it "rejects an unknown direction before querying" do
      db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"])
      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_graph

      allow(db).to receive(:execute).and_call_original
      expect { model.graph_traverse(from: "x", direction: :sideways) }
        .to raise_error(ArgumentError, /direction/)
      expect(db).not_to have_received(:execute)
    end
    context "with a graph collection" do
      let(:model) do
        db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"])
        Sequel::Model(db[name.to_sym]).tap { |m| m.plugin :nodedb_graph }
      end

      def edges(*list, type: "knows")
        list.each { |from, to| model.graph_insert_edge(from: from, to: to, type: type) }
      end

      def expect_no_query
        allow(db).to receive(:execute).and_call_original
        yield
        expect(db).not_to have_received(:execute)
      end

      it "takes the pk of a model instance as a node id" do
        db.execute("INSERT INTO #{model.table_name} (id) VALUES ('alice'), ('bob')")
        alice, bob = model["alice"], model["bob"]
        model.graph_insert_edge(from: alice, to: bob, type: "knows")

        expect(model.graph_traverse(from: alice)).to contain_exactly("bob")
        expect(model.graph_path(from: alice, to: bob)).to eq(%w[alice bob])

        model.graph_delete_edge(from: alice, to: bob, type: "knows")
        expect(model.graph_traverse(from: "alice")).to eq([])
      end

      it "rejects a nil, blank or foreign node id before querying" do
        other = Sequel::Model(db[:"other_#{name}"].with_extend { def columns = [:id] })
        foreign = other.load(id: "x")
        composite = Class.new(Sequel::Model(db[model.table_name])) { set_primary_key [:a, :b] }

        expect_no_query do
          [nil, "", "  ", foreign, model.new, composite.load(a: 1, b: 2)].each do |bad|
            expect { model.graph_insert_edge(from: bad, to: "b", type: "t") }.to raise_error(ArgumentError, /node/)
            expect { model.graph_insert_edge(from: "a", to: bad, type: "t") }.to raise_error(ArgumentError, /node/)
            expect { model.graph_delete_edge(from: bad, to: "b", type: "t") }.to raise_error(ArgumentError, /node/)
            expect { model.graph_traverse(from: bad) }.to raise_error(ArgumentError, /node/)
            expect { model.graph_path(from: "a", to: bad) }.to raise_error(ArgumentError, /node/)
          end
        end
      end

      it "rejects a nil or blank edge type before querying" do
        model
        expect_no_query do
          [nil, "", " "].each do |bad|
            expect { model.graph_insert_edge(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /type/)
            expect { model.graph_delete_edge(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /type/)
          end
        end
      end

      it "rejects a depth that is not a non-negative Integer" do
        model
        expect_no_query do
          [nil, -1, 1.5, "2"].each do |bad|
            expect { model.graph_traverse(from: "a", depth: bad) }.to raise_error(ArgumentError, /depth/)
            expect { model.graph_path(from: "a", to: "b", max_depth: bad) }.to raise_error(ArgumentError, /max_depth/)
          end
        end
      end

      it "rejects an edge type that is not a String or Symbol before querying" do
        model
        expect_no_query do
          [{knows: 1}, ["knows", ["likes"]], false, 1].each do |bad|
            expect { model.graph_insert_edge(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /edge type/)
            expect { model.graph_delete_edge(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /edge type/)
            expect { model.graph_traverse(from: "a", type: bad) }.to raise_error(ArgumentError, /edge type/)
            expect { model.graph_path(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /edge type/)
          end
        end
      end

      it "takes a Set of edge types" do
        edges(%w[a b])
        edges(%w[a d], type: "likes")
        edges(%w[a e], type: "blocks")

        expect(model.graph_traverse(from: "a", type: Set["knows", :likes])).to contain_exactly("b", "d")
      end

      it "returns [] for depth 0" do
        edges(%w[a b])

        expect(model.graph_traverse(from: "a", depth: 0)).to eq([])
      end

      {"BigDecimal" => ->(n) { BigDecimal(n) }, "Rational" => ->(n) { Rational(n) }}.each do |klass, cast|
        it "sends a #{klass} weight as a number" do
          heavy = {"weight" => cast.call("1.5")}
          model.graph_insert_edge(from: "a", to: "d", type: "r", properties: heavy)
          model.graph_insert_edge(from: "a", to: "m", type: "r", properties: {weight: cast.call("0.6")})
          model.graph_insert_edge(from: "m", to: "d", type: "r", properties: {weight: cast.call("0.6")})

          expect(model.graph_path(from: "a", to: "d")).to eq(%w[a m d])
          expect(heavy["weight"]).to be_a(cast.call("1.5").class)
        end
      end

      it "rejects a weight that is not a finite number before querying" do
        model
        expect_no_query do
          [BigDecimal("NaN"), BigDecimal("Infinity"), BigDecimal("1e400"), Rational(10**400)].each do |bad|
            expect { model.graph_insert_edge(from: "a", to: "b", type: "r", properties: {weight: bad}) }
              .to raise_error(ArgumentError, /weight must be finite/)
          end
        end
      end

      it "filters traverse by edge type" do
        edges(%w[a b], %w[b c])
        edges(%w[a d], type: "likes")
        edges(%w[a e], type: "blocks")

        expect(model.graph_traverse(from: "a", depth: 3, type: "knows")).to contain_exactly("b", "c")
        expect(model.graph_traverse(from: "a", depth: 3, type: :likes)).to contain_exactly("d")
        expect(model.graph_traverse(from: "a", depth: 3, type: ["knows", :likes])).to contain_exactly("b", "c", "d")
      end

      it "rejects an empty or blank type filter before querying" do
        model
        expect_no_query do
          [[], "", ["knows", nil]].each do |bad|
            expect { model.graph_traverse(from: "a", type: bad) }.to raise_error(ArgumentError, /type/)
            expect { model.graph_path(from: "a", to: "b", type: bad) }.to raise_error(ArgumentError, /type/)
          end
        end
      end

      it "returns the path as node ids, or [] when there is none" do
        edges(%w[a b], %w[b d])
        edges(%w[a c], %w[c d], type: "likes")
        edges(%w[a x], type: "blocks")

        expect(model.graph_path(from: "a", to: "d", type: "knows")).to eq(%w[a b d])
        expect(model.graph_path(from: "a", to: "d", type: :likes)).to eq(%w[a c d])
        expect(model.graph_path(from: "a", to: "d", type: %w[knows likes]).length).to eq(3)
        expect(model.graph_path(from: "a", to: "d", max_depth: 1)).to eq([])
        expect(model.graph_path(from: "a", to: "x", type: "knows")).to eq([])
        expect(model.graph_path(from: "d", to: "a")).to eq([])
      end
    end
  end

  describe "nodedb_kv" do
    it "set / get / delete round-trip via the model" do
      db.create_collection(name, engine: :kv)
      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_kv

      model.kv_set("k1", "v1")
      expect(model.kv_get("k1")).to eq("v1")

      model.kv_set("k1", "v2")
      expect(model.kv_get("k1")).to eq("v2")

      model.kv_delete("k1")
      expect(model.kv_get("k1")).to be_nil
    end

    it "kv_get returns nil for a missing key" do
      db.create_collection(name, engine: :kv)
      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_kv

      expect(model.kv_get("missing")).to be_nil
    end
  end

  describe "nodedb_fts" do
    it "fts_column registers and fts_search returns matching ids" do
      db.create_collection(name, engine: :document_strict,
        columns: ["id TEXT PRIMARY KEY", "body TEXT"])
      db.execute(::NodeDB::SQL::FTS.create_index(
        name: "idx_#{name}_body", collection: name, column: "body"
      ))
      db.execute(
        "INSERT INTO #{name} (id, body) VALUES " \
        "('a1', 'neural networks and deep learning'), " \
        "('a2', 'totally unrelated gardening content')"
      )

      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_fts
      model.fts_column :body

      expect(model.fts_columns).to eq(body: {language: "english"})
      expect(model.fts_search("neural networks", limit: 10)).to eq([{"id" => "a1"}])
      expect(model.fts_search("nonexistent zzzzz", limit: 10)).to eq([])
    end
  end

  describe "nodedb_timeseries" do
    it "filters with since/until_time and buckets with time_bucket" do
      db.create_collection(name, engine: :timeseries,
        columns: ["timestamp TIMESTAMP TIME_KEY", "host TEXT", "value FLOAT"])
      now_ms = Time.now.to_i * 1000
      db.execute("INSERT INTO #{name} (timestamp, host, value) VALUES " \
                 "(#{now_ms - 7_200_000}, 'web1', 1.0), (#{now_ms}, 'web1', 2.0)")

      model = Sequel::Model(db[name.to_sym])
      model.plugin :nodedb_timeseries

      recent = model.since(Time.now - 3600).all
      expect(recent.length).to eq(1)

      old = model.until_time(Time.now - 3600).all
      expect(old.length).to eq(1)

      expect(model.time_bucket("5 minutes").to_s)
        .to eq("time_bucket('5 minutes', timestamp) AS bucket")
    end
  end
end
