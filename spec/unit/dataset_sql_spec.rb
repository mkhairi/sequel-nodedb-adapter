require "spec_helper"

RSpec.describe "Dataset SQL (no daemon)" do
  # The daemon is never contacted: these examples only build SQL.
  let(:db) { Sequel.connect(adapter: :nodedb, host: "127.0.0.1", database: "default", test: false) }
  let(:ds) { db[:docs] }

  describe "Hash and Array values" do
    it "writes them as JSON text in every insert form" do
      expect(ds.insert_sql(id: "a", j: {"k" => "v"}))
        .to eq(%q[INSERT INTO docs (id, j) VALUES ('a', '{"k":"v"}')])
      expect(ds.insert_sql([:id, :emb], ["a", [0.5]]))
        .to eq("INSERT INTO docs (id, emb) VALUES ('a', '[0.5]')")
      expect(ds.insert_sql(["a", []])).to eq("INSERT INTO docs VALUES ('a', '[]')")
      expect(ds.insert_sql(tags: Set[1])).to eq("INSERT INTO docs (tags) VALUES ('[1]')")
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

    it "quotes any other name, so it cannot start a second statement" do
      evil = :'n"; DROP COLLECTION docs --'
      quoted = '"n""; DROP COLLECTION docs --"'
      expect(ds.order(evil).sql).to eq("SELECT * FROM docs ORDER BY #{quoted}")
      expect(ds.select(Sequel[:docs][evil]).sql).to eq("SELECT docs.#{quoted} FROM docs")
      expect(ds.select(Sequel.as(1, evil)).sql).to eq("SELECT 1 AS #{quoted} FROM docs")
      expect(db[evil].sql).to eq("SELECT * FROM #{quoted}")
      expect(ds.update_sql(evil.to_s => 1)).to eq("UPDATE docs SET #{quoted} = 1")
      expect(ds.order(:"n\nx").sql).to eq("SELECT * FROM docs ORDER BY \"n\nx\"")
    end

    it "quotes the name in DESCRIBE" do
      sent = []
      allow(db).to receive(:execute) { |sql| sent << sql && [] }
      db.schema_parse_table("docs")
      db.schema_parse_table("docs; DROP COLLECTION docs")
      expect(sent).to eq(["DESCRIBE docs", 'DESCRIBE "docs; DROP COLLECTION docs"'])
    end
  end

  it "writes a Hash as JSON text in kv_set" do
    sent = []
    allow(db).to receive(:execute) { |sql| sent << sql }
    db.kv_set(:cache, "a", {"k" => "v"})
    expect(sent.first).to include(%q[VALUES ('a', '{"k":"v"}')]).and end_with(%q(SET value = '{"k":"v"}'))
  end
end
