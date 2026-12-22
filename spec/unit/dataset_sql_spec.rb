require "spec_helper"

RSpec.describe "Dataset SQL (no daemon)" do
  # The daemon is never contacted: these examples only build SQL.
  let(:db) { Sequel.connect(adapter: :nodedb, host: "127.0.0.1", port: 1, database: "default", test: false) }
  let(:ds) { db[:docs] }

  describe "Hash and Array values" do
    it "writes them as JSON text in every insert form" do
      expect(ds.insert_sql(id: "a", j: {"k" => "v"}))
        .to eq(%q[INSERT INTO docs (id, j) VALUES ('a', '{"k":"v"}')])
      expect(ds.insert_sql([:id, :emb], ["a", [0.5]]))
        .to eq("INSERT INTO docs (id, emb) VALUES ('a', '[0.5]')")
      expect(ds.insert_sql(["a", []])).to eq("INSERT INTO docs VALUES ('a', '[]')")
      expect(ds.insert_sql(tags: Set[1])).to eq("INSERT INTO docs (tags) VALUES ('[1]')")
      expect(ds.insert_sql(j: Class.new(Hash).new.merge!("k" => Class.new(Array).new([Set[1]]))))
        .to eq(%q[INSERT INTO docs (j) VALUES ('{"k":[[1]]}')])
      expect(ds.insert_sql("a", {})).to eq("INSERT INTO docs VALUES ('a', '{}')")
      expect(ds.multi_insert_sql([:id, :j], [["a", [[1, 2]]]]))
        .to eq(["INSERT INTO docs (id, j) VALUES ('a', '[[1,2]]')"])
    end

    it "writes them as JSON text in an update" do
      expect(ds.update_sql(j: {"k" => "it's"}, emb: [1]))
        .to eq(%q(UPDATE docs SET j = '{"k":"it''s"}', emb = '[1]'))
    end

    it "leaves expressions, scalars, and datasets alone" do
      expect(ds.insert_sql(n: Sequel.lit("1+1"), s: "x", z: nil))
        .to eq("INSERT INTO docs (n, s, z) VALUES (1+1, 'x', NULL)")
      expect(ds.insert_sql([:id], db[:other].select(:id)))
        .to eq("INSERT INTO docs (id) SELECT id FROM other")
      expect(ds.insert_sql(db[:other])).to eq("INSERT INTO docs SELECT * FROM other")
      expect(ds.insert_sql).to eq("INSERT INTO docs DEFAULT VALUES")
      expect(ds.insert_sql([:a], Sequel.lit("VALUES (1)"))).to eq("INSERT INTO docs (a) VALUES (1)")
      expect(ds.insert_sql(Sequel.lit("VALUES (1)"))).to eq("INSERT INTO docs VALUES (1)")
      expect(ds.update_sql(Sequel.lit("a = 1"))).to eq("UPDATE docs SET a = 1")
    end

    it "keeps an Array in a filter as an IN list" do
      expect(ds.where(id: %w[a b]).sql).to eq("SELECT * FROM docs WHERE (id IN ('a', 'b'))")
    end

    it "raises for a value JSON cannot hold" do
      [Float::NAN, BigDecimal("0.5"), Time.now, Sequel::CURRENT_TIMESTAMP].each do |v|
        expect { ds.insert_sql(emb: [v]) }.to raise_error(JSON::GeneratorError)
        expect { ds.update_sql(j: {"k" => v}) }.to raise_error(JSON::GeneratorError)
      end
    end
  end

  describe "identifiers" do
    it "keeps plain names bare" do
      expect(ds.select(:Label, Sequel[:docs][:_n1], Sequel.as(:n, :x)).order(:order).sql)
        .to eq("SELECT Label, docs._n1, n AS x FROM docs ORDER BY order")
      expect(ds.select(:Größe, :"a$b").sql).to eq("SELECT Größe, a$b FROM docs")
    end

    it "keeps a placeholder and :* bare" do
      expect(ds.select(:*).sql).to eq("SELECT * FROM docs")
      expect(ds.where(id: :$id).sql).to eq("SELECT * FROM docs WHERE (id = $id)")
    end

    it "raises for any other name in every position" do
      ['n"; DROP COLLECTION docs --', "n; x", "count(*)", "n DESC", "a.b", "a-b", "n\nx", "$a$", "1a", ""].each do |name|
        bad = name.to_sym
        [
          -> { ds.order(bad).sql },
          -> { ds.select(Sequel[:docs][bad]).sql },
          -> { ds.select(Sequel.as(1, bad)).sql },
          -> { ds.where(bad => 1).sql },
          -> { ds.insert_sql(name => 1) },
          -> { ds.update_sql(name => 1) },
          -> { db[bad].sql },
          -> { db.schema_parse_table(name) }
        ].each { |build| expect(&build).to raise_error(Sequel::Error, /not a plain identifier/) }
      end
    end
  end

  it "writes a Hash as JSON text in kv_set" do
    sent = []
    allow(db).to receive(:execute) { |sql| sent << sql }
    db.kv_set(:cache, "a", {"k" => "v"})
    expect(sent.first).to include(%q[VALUES ('a', '{"k":"v"}')]).and end_with(%q(SET value = '{"k":"v"}'))
  end
end
