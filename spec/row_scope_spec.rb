require "spec_helper"

# The model helpers read or delete rows, so they must stay inside the dataset
# the model is built on.
RSpec.describe "row helpers on a filtered model", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "plugin_spec_#{SecureRandom.hex(4)}" }
  let(:rows) { db[name.to_sym] }

  after { db.drop_collection(name, if_exists: true) }

  def model_of(dataset)
    Sequel::Model(dataset).tap do |model|
      %i[nodedb_fts nodedb_vector nodedb_kv].each { |plugin| model.plugin plugin }
      model.fts_column :body
    end
  end

  def ids(hits) = hits.map { |hit| hit["id"] }

  describe "fts_search and search_vector" do
    let(:query) { [1.0, 0.0, 0.0] }

    # "a" is the nearest row, and it is outside the tenant.
    before do
      db.create_collection(name, engine: :document_strict,
        columns: ["id TEXT PRIMARY KEY", "tenant TEXT", "body TEXT", "embedding VECTOR(3)"])
      db.execute(NodeDB::SQL::FTS.create_index(name: "idx_#{name}_body", collection: name, column: "body"))
      db.execute("INSERT INTO #{name} (id, tenant, body, embedding) VALUES " \
                 "('a', 't1', 'solar power', ARRAY[1.0, 0.0, 0.0]), " \
                 "('b', 't2', 'solar panel', ARRAY[0.9, 0.1, 0.0]), " \
                 "('c', 't2', 'solar wind', ARRAY[0.0, 1.0, 0.0])")
    end

    it "fts_search returns only the rows of the dataset" do
      expect(ids(model_of(rows.where(tenant: "t2")).fts_search("solar"))).to contain_exactly("b", "c")
      expect(ids(model_of(rows.where(tenant: "t1").or(id: "c")).fts_search("solar"))).to contain_exactly("a", "c")
      expect(model_of(rows.where(false)).fts_search("solar")).to eq([])
      expect(model_of(rows).fts_search("solar")).to contain_exactly({"id" => "a"}, {"id" => "b"}, {"id" => "c"})
    end

    it "fts_search keeps the order of the dataset and its own select list" do
      model = model_of(rows.where(tenant: "t2").select(:body).reverse(:id))
      expect(model.fts_search("solar", limit: 2)).to eq([{"id" => "c"}, {"id" => "b"}])
      expect(model.fts_search("solar", limit: 0)).to eq([])
    end

    it "search_vector returns only the rows of the dataset, nearest first" do
      expect(ids(model_of(rows.where(tenant: "t2")).search_vector(:embedding, query, limit: 1))).to eq(["b"])
      expect(model_of(rows.where(false)).search_vector(:embedding, query)).to eq([])
      expect(ids(model_of(rows).search_vector(:embedding, query, limit: 1))).to eq(["a"])
    end

    it "fts_search and search_vector return nothing on a nullified dataset" do
      model = model_of(rows.extension(:null_dataset).nullify)

      expect(model.fts_search("solar")).to eq([])
      expect(model.search_vector(:embedding, query)).to eq([])
    end

    it "keeps a literal OR in the dataset apart from the search and from filter:" do
      # Sequel puts a literal in parentheses, but not a delayed one.
      literal = Sequel.lit("id = 'a' OR tenant = 't2'")
      [literal, Sequel.delay { literal }].each do |condition|
        model = model_of(rows.where(condition))

        expect(ids(model.fts_search("wind"))).to eq(["c"])
        expect(ids(model.search_vector(:embedding, query, filter: "id = 'c'"))).to eq(["c"])
        expect(ids(model.search_vector(:embedding, query, filter: "id = 'b' OR id = 'c'"))).to eq(%w[b c])
      end
    end

    it "search_vector joins filter: to the dataset with AND" do
      model = model_of(rows.where(tenant: "t2"))

      expect(ids(model.search_vector(:embedding, query, filter: "id = 'a' OR id = 'c'"))).to eq(["c"])
      ["id <> 'zz' --", ""].each do |filter|
        expect { model.search_vector(:embedding, query, filter: filter) }.to raise_error(Sequel::DatabaseError)
      end
    end

    it "search_vector sends SEARCH only without conditions" do
      sent = []
      allow(db).to receive(:query_rows).and_wrap_original { |original, sql| original.call(sql.tap { sent << sql }) }
      model_of(rows.order(:id)).search_vector(:embedding, query, limit: 3)
      model_of(rows.where(tenant: "t2")).search_vector(:embedding, query)

      expect(sent.grep(/VECTOR|vector_distance/))
        .to match(["SEARCH #{name} USING VECTOR(embedding, ARRAY[1.0, 0.0, 0.0], 3)", /\ASELECT .* WHERE /])
    end

    it "a single_table_inheritance subclass finds only its own rows" do
      parent = model_of(rows)
      parent.plugin :single_table_inheritance, :tenant, key_map: ->(_model) { "t2" }, model_map: ->(_key) { parent }
      child = Class.new(parent)

      expect(ids(child.fts_search("solar", column: :body))).to contain_exactly("b", "c")
      expect(ids(child.search_vector(:embedding, query, limit: 1))).to eq(["b"])
    end
  end

  describe "the kv helpers" do
    let(:model) { model_of(rows) }
    # Each of these models excludes "b".
    let(:scoped) do
      literal = Sequel.lit("tenant = 't1' OR tenant = 't3'")
      [{tenant: "t1"}, false, literal, Sequel.delay { literal }].map { |condition| model_of(rows.where(condition)) }
    end

    def stored = rows.select_order_map([:key, :value])

    before do
      db.create_collection(name, engine: :kv, columns: ["key TEXT PRIMARY KEY", "value TEXT", "tenant TEXT"])
      db.execute("INSERT INTO #{name} (key, value, tenant) VALUES ('a', '1', 't1'), ('b', '2', 't2')")
    end

    it "kv_get does not see a key outside the dataset" do
      expect(scoped.map { |m| m.kv_get("b") }).to eq([nil, nil, nil, nil])
      expect(scoped.map { |m| m.kv_get("a") }).to eq(["1", nil, "1", "1"])
      expect(model.kv_get("b")).to eq("2")
    end

    it "kv_delete does not delete a key outside the dataset" do
      expect(scoped.map { |m| m.kv_delete("b") }).to eq([0, 0, 0, 0])
      expect(stored).to eq([%w[a 1], %w[b 2]])
      expect([scoped.first.kv_delete("a"), model.kv_delete("b")]).to eq([1, 1])
      expect(stored).to eq([])
    end

    it "reads and deletes nothing on a nullified dataset" do
      nullified = model_of(rows.extension(:null_dataset).nullify)

      expect([nullified.kv_get("a"), nullified.kv_delete("a")]).to eq([nil, 0])
      expect { nullified.kv_set("a", "9") }.to raise_error(ArgumentError, /kv_set/)
      expect(stored).to eq([%w[a 1], %w[b 2]])
    end

    it "kv_set raises on a filtered dataset and writes nothing" do
      scoped.each do |m|
        expect { m.kv_set("b", "stolen") }.to raise_error(ArgumentError, /kv_set.*db\.kv_set.*create/)
      end
      expect(stored).to eq([%w[a 1], %w[b 2]])

      model.kv_set("b", "3")
      expect(stored).to eq([%w[a 1], %w[b 3]])
    end
  end

  describe "a dataset that a helper cannot apply" do
    before { db.create_collection(name, engine: :kv) }

    calls = {
      fts_search: ->(m) { m.fts_search("x") },
      search_vector: ->(m) { m.search_vector(:v, [1.0]) },
      kv_get: ->(m) { m.kv_get("a") },
      kv_set: ->(m) { m.kv_set("a", "1") },
      kv_delete: ->(m) { m.kv_delete("a") }
    }
    clauses = {
      "limit" => ->(ds) { ds.limit(1) },
      "offset" => ->(ds) { ds.offset(1) },
      "join" => ->(ds) { ds.cross_join(:other) },
      "group" => ->(ds) { ds.group(:value) },
      "having" => ->(ds) { ds.having(value: "1") },
      "distinct" => ->(ds) { ds.distinct },
      "compound" => ->(ds) { ds.union(ds, from_self: false) },
      "CTE" => ->(ds) { ds.with(:other, ds) },
      "lock" => ->(ds) { ds.for_update },
      "custom SQL" => ->(ds) { ds.with_sql("SELECT 1") },
      "custom from" => ->(ds) { ds.from_self }
    }

    calls.each do |helper, call|
      it "#{helper} raises before it sends SQL" do
        model = model_of(rows)
        scopes = clauses.transform_values { |build| build.call(rows) }
        sent = []
        %i[execute execute_dui].each do |method|
          allow(db).to receive(method).and_wrap_original { |original, sql, *args, &block|
            sent << sql
            original.call(sql, *args, &block)
          }
        end

        scopes.each do |clause, scope|
          allow(model).to receive(:dataset).and_return(scope)
          expect { call.call(model) }.to raise_error(ArgumentError, /\A#{helper} .*#{clause}/), clause
        end
        expect(sent).to eq([])
      end
    end
  end
end
