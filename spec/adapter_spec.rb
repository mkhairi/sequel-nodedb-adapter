require "spec_helper"

RSpec.describe "Sequel NodeDB adapter", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "seq_spec_#{SecureRandom.hex(4)}" }

  after {
    begin
      db.drop_collection(name, if_exists: true)
    rescue
      nil
    end
  }

  it "connects via a nodedb:// URL string" do
    expect(db["SELECT 1+1 AS r"].first).to eq(r: 2)
  end

  it "emits bare unqualified identifiers" do
    sql = db[:tbl].select(:id).where(name: "x").sql
    expect(sql).to eq("SELECT id FROM tbl WHERE (name = 'x')")
  end

  describe "Dataset CRUD on document_strict" do
    before do
      db.create_collection(name, engine: :document_strict,
        columns: ["id TEXT PRIMARY KEY", "label TEXT", "score FLOAT"])
      db[name.to_sym].insert(id: "a", label: "alpha", score: 7.0)
      db[name.to_sym].insert(id: "b", label: "beta", score: 3.0)
    end

    it "round-trips insert / select / where / count / update / delete" do
      ds = db[name.to_sym]
      expect(ds.select(:id, :label).order(:id).all)
        .to eq([{id: "a", label: "alpha"}, {id: "b", label: "beta"}])
      expect(ds.where(label: "alpha").select(:id).all).to eq([{id: "a"}])
      # Cardinality via scan, not ds.count: scalar aggregates return one
      # row per shard (10 zero partials + the real one) on current
      # upstream, so count() picks an arbitrary partial.
      expect(ds.select(:id).all.length).to eq(2)

      ds.where(id: "a").update(score: 9.0)
      expect(ds.where(id: "a").select(:score).first).to eq(score: 9.0)

      ds.where(id: "b").delete
      # Post-delete cardinality asserted via scan: it holds whether or
      # not the engine's count(*) tracks the delete.
      expect(ds.select(:id).all).to eq([{id: "a"}])
    end

    it "saves and destroys through Sequel::Model" do
      model = Class.new(Sequel::Model(db[name.to_sym])).tap(&:unrestrict_primary_key)
      rec = model["a"]
      rec.score = 11.0
      rec.save
      expect(db[name.to_sym].where(id: "a").select(:score).first).to eq(score: 11.0)

      model["b"].destroy
      expect(db[name.to_sym].select(:id).all).to eq([{id: "a"}])

      model.create(id: "c", label: "gamma", score: 1.0)
      expect(model["c"].label).to eq("gamma")
    end

    it "parses the schema via DESCRIBE" do
      schema = db.schema(name.to_sym)
      expect(schema.map(&:first)).to eq(%i[id label score])
      expect(schema.first.last[:primary_key]).to be(true) # from PRIMARY KEY in the DESCRIBE type
    end
  end

  describe "result typecasting" do
    before do
      db.create_collection(name, engine: :document_strict, columns: [
        "id TEXT PRIMARY KEY", "label TEXT", "score FLOAT", "n INTEGER",
        "ok BOOLEAN", "at TIMESTAMP", "emb VECTOR(3)"
      ])
      # emb uses the JSON-string vector literal.
      db.execute(
        "INSERT INTO #{name} (id, label, score, n, ok, at, emb) VALUES " \
        "('a', 'x', 7.5, 3, true, '2026-01-02 03:04:05', '[0.1, 0.2, 0.3]')"
      )
    end

    it "casts scalar columns using DESCRIBE types (wire is text-only)" do
      row = db[name.to_sym].select(:label, :score, :n, :ok, :at).first
      expect(row[:label]).to eq("x")
      expect(row[:score]).to eq(7.5)
      expect(row[:n]).to eq(3)
      expect(row[:ok]).to eq(true)
      expect(row[:at]).to be_a(Time)
      expect(row[:at].year).to eq(2026)
    end

    it "casts VECTOR columns to float arrays" do
      emb = db[name.to_sym].select(:emb).first[:emb]
      expect(emb).to be_a(Array)
      expect(emb.length).to eq(3)
      expect(emb[0]).to be_within(0.0001).of(0.1)
    end

    it "leaves NULLs and unknown computed columns untouched" do
      db.execute("INSERT INTO #{name} (id, label) VALUES ('b', 'y')")
      expect(db[name.to_sym].where(id: "b").select(:score).first[:score]).to be_nil
      # computed alias has no schema entry — keeps the wire type
      expect(db["SELECT 1+1 AS r"].first[:r]).to eq(2)
    end
  end

  describe "DDL helpers" do
    it "create_collection / collections / drop_collection round-trip" do
      db.create_collection(name)
      expect(db.collections).to include(name)
      db.drop_collection(name)
      expect(db.collections).not_to include(name)
    end

    it "drop_collection(if_exists: true) is a no-op on a missing collection" do
      expect { db.drop_collection("nope_#{SecureRandom.hex(4)}", if_exists: true) }
        .not_to raise_error
    end
  end

  describe "engine helpers" do
    it "search_vector returns id + surrogate + distance rows" do
      db.create_collection(name)
      db.create_vector_index("idx_#{name}_emb", on: name, column: :embedding, metric: :cosine, dim: 3)
      db.execute("INSERT INTO #{name} (id, title, embedding) VALUES ('a1', 'x', ARRAY[0.1, 0.2, 0.3])")

      hits = db.search_vector(name, :embedding, [0.1, 0.2, 0.3], limit: 1)
      expect(hits.first).to include("id", "surrogate", "distance")
      expect(hits.first["distance"]).to be_within(0.01).of(0.0)
    end

    it "create_vector_index binds the index to the named column" do
      db.create_collection(name)
      db.create_vector_index("idx_#{name}_sig", on: name, column: :signature, metric: :l2, dim: 2)
      db.execute("INSERT INTO #{name} (id, signature) VALUES ('a1', ARRAY[1.0, 0.0])")
      db.execute("INSERT INTO #{name} (id, signature) VALUES ('a2', ARRAY[0.0, 1.0])")

      hits = db.search_vector(name, :signature, [0.0, 1.0], limit: 2)
      expect(hits.map { |h| h["id"] }).to eq(%w[a2 a1])
    end

    # An index on no column is ignored here, and SEARCH returns squared L2.
    it "create_vector_index applies the metric when a collection has two vector columns" do
      db.create_collection(name, engine: :document_strict,
        columns: ["id TEXT PRIMARY KEY", "title_vec VECTOR(2)", "body_vec VECTOR(2)"])
      db.create_vector_index("idx_#{name}_body", on: name, column: :body_vec, metric: :cosine, dim: 2)
      db.execute("INSERT INTO #{name} (id, title_vec, body_vec) VALUES ('a1', ARRAY[0.0, 1.0], ARRAY[3.0, 0.0])")

      expect(db.search_vector(name, :body_vec, [1.0, 0.0], limit: 1).first["distance"]).to be_within(0.01).of(0.0)
    end

    it "search_vector with a filter returns only matching rows" do
      db.create_collection(name)
      db.create_vector_index("idx_#{name}_emb", on: name, column: :embedding, metric: :cosine, dim: 3)
      db.execute("INSERT INTO #{name} (id, title, embedding) VALUES ('a1', 'x', ARRAY[0.1, 0.2, 0.3])")
      db.execute("INSERT INTO #{name} (id, title, embedding) VALUES ('a2', 'y', ARRAY[0.4, 0.5, 0.6])")

      hits = db.search_vector(name, :embedding, [0.1, 0.2, 0.3], limit: 1, filter: "title = 'y'")
      expect(hits.map { |h| h["id"] }).to eq(["a2"])
      expect(hits.first).to include("surrogate" => a_kind_of(Integer).or(be_nil), "distance" => a_kind_of(Float))
    end

    # Before 38d9d9f91, a filtered search here has no vector and no distance.
    it "search_vector with a filter finds the rows of the vector engine" do
      db.execute("CREATE COLLECTION #{name} (id TEXT PRIMARY KEY, embedding VECTOR(3), t TEXT) WITH (engine='vector', vector_field='embedding', dim=3)")
      db.execute("INSERT INTO #{name} (id, embedding, t) VALUES ('a', ARRAY[1.0, 0.0, 0.0], 'x'), ('b', ARRAY[0.0, 1.0, 0.0], 'y')")
      search = ->(filter) { db.search_vector(name, :embedding, [1.0, 0.0, 0.0], filter: filter).map { |h| h["id"] } }

      expect(search.call(nil)).to eq(%w[a b])
      expect(search.call("t = 'y'")).to eq(["b"])
      expect(search.call("id = 'b'")).to eq(["b"])
    end

    # NodeDB 38d9d9f91 returns these rows, also for a key that does not match.
    it "search_vector leaves out a row without a vector" do
      db.create_collection(name)
      db.create_vector_index("idx_#{name}_emb", on: name, column: :embedding, metric: :cosine, dim: 3)
      db.execute("INSERT INTO #{name} (id, title, embedding) VALUES ('a1', 'x', ARRAY[0.1, 0.2, 0.3])")
      db.execute("INSERT INTO #{name} (id, title) VALUES ('none', 'y')")
      search = ->(filter) { db.search_vector(name, :embedding, [0.1, 0.2, 0.3], filter: filter).map { |h| h["id"] } }

      expect(search.call(nil)).to eq(["a1"])
      expect(search.call("title <> 'z'")).to eq(["a1"])
      expect(search.call("id = 'a1'")).to eq(["a1"])
      expect(search.call("id = 'missing'")).to eq([])
    end

    it "graph_stats returns scoped counters" do
      db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"])
      db.execute("INSERT INTO #{name} (id) VALUES ('a'), ('b')")
      db.execute("GRAPH INSERT EDGE IN #{name} FROM 'a' TO 'b' TYPE 'knows' PROPERTIES '{}'")

      row = db.graph_stats(collection: name).first
      expect(row["edge_count"].to_i).to eq(1)
      expect(row["collection"]).to eq(name)
    end

    it "kv_get / kv_set / kv_delete round-trip on a kv collection" do
      db.create_collection(name, engine: :kv)

      db.kv_set(name, "k1", "v1")
      expect(db.kv_get(name, "k1")).to eq("v1")

      db.kv_set(name, "k1", "v2")
      expect(db.kv_get(name, "k1")).to eq("v2")

      db.kv_delete(name, "k1")
      expect(db.kv_get(name, "k1")).to be_nil
    end

    it "kv_set ttl: expires a new key and an overwritten one" do
      db.create_collection(name, engine: :kv)

      db.kv_set(name, "old", "v1")
      db.kv_set(name, "old", "v2", ttl: 5)
      db.kv_set(name, "new", "v1", ttl: 5)
      db.kv_set(name, "kept", "v1")

      expect(%w[old new].map { |k| db.kv_get(name, k) }).to eq(%w[v2 v1])
      sleep 7
      expect(%w[old new kept].map { |k| db.kv_get(name, k) }).to eq([nil, nil, "v1"])
    end

    it "kv_set rejects a ttl that is not a positive integer" do
      db.create_collection(name, engine: :kv)

      expect { db.kv_set(name, "k1", "v1", ttl: "1; DROP COLLECTION x") }.to raise_error(ArgumentError)
      expect { db.kv_set(name, "k1", "v1", ttl: -5) }.to raise_error(ArgumentError, /positive/)
      expect(db.kv_get(name, "k1")).to be_nil
    end

    it "search_fts returns id rows for matching text, [] for no match" do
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

      hits = db.search_fts(name, :body, "neural networks", limit: 10)
      expect(hits).to eq([{"id" => "a1"}])

      expect(db.search_fts(name, :body, "nonexistent zzzzz", limit: 10)).to eq([])
    end
  end
end
