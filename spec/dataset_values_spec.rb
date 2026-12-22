require "spec_helper"

RSpec.describe "Dataset values and identifiers", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "seq_vals_#{SecureRandom.hex(4)}" }
  let(:ds) { db[name.to_sym] }

  after { db.drop_collection(name, if_exists: true) if NODEDB_AVAILABLE }

  def stored(id, column)
    db.execute("SELECT #{column} FROM #{name} WHERE id = '#{id}'").to_a.first&.fetch(column)
  end

  %i[document_strict columnar].each do |engine|
    it "round-trips Hash and Array values on #{engine}" do
      db.create_collection(name, engine: engine,
        columns: ["id TEXT PRIMARY KEY", "j JSON", "emb VECTOR(2)"])

      ds.insert(id: "a", j: {"k" => "it's \\"}, emb: [0.5, 1.5])
      ds.multi_insert([{id: "b", j: [1]}, {id: "c", j: []}])
      expect(JSON.parse(stored("a", "j"))).to eq("k" => "it's \\")
      expect(ds.where(id: "a").get(:emb)).to eq([0.5, 1.5])
      expect(JSON.parse(stored("b", "j"))).to eq([1])
      expect(JSON.parse(stored("c", "j"))).to eq([])

      ds.where(id: %w[a b]).update(j: {"z" => nil}, emb: [2.0, 3.0])
      expect(JSON.parse(stored("b", "j"))).to eq("z" => nil)
      expect(ds.where(id: "b").get(:emb)).to eq([2.0, 3.0])
      expect(JSON.parse(stored("c", "j"))).to eq([])
    end
  end

  it "saves Hash and Array attributes through a model" do
    db.create_collection(name, engine: :document_strict,
      columns: ["id TEXT PRIMARY KEY", "j JSON", "emb VECTOR(2)"])
    model = Class.new(Sequel::Model(ds)).tap(&:unrestrict_primary_key)
    model.create(id: "a", j: {"k" => "v"}, emb: [0.5, 1.5]).update(j: {"k" => "w"})
    expect(JSON.parse(stored("a", "j"))).to eq("k" => "w")
    expect(model["a"].emb).to eq([0.5, 1.5])
  end

  it "stores a Hash through kv_set" do
    db.create_collection(name, engine: :kv, columns: ["key TEXT PRIMARY KEY", "value TEXT"])
    db.kv_set(name, "a", {"k" => "v"})
    expect(JSON.parse(db.kv_get(name, "a"))).to eq("k" => "v")
  end

  it "does not run a second statement from an identifier" do
    db.create_collection(name, engine: :document_strict,
      columns: ["id TEXT PRIMARY KEY", "n INTEGER"])
    ds.insert(id: "a", n: 1)
    evil = ->(prefix) { :"#{prefix}; INSERT INTO #{name} (id) VALUES ('pwn') --" }

    [
      -> { ds.order(evil["n"]).all },
      -> { ds.select(evil["n"]).all },
      -> { ds.select(evil['n"']).all },
      -> { ds.where(evil["n"] => 1).all },
      -> { ds.where(id: "a").update(evil["n = 1"].to_s => 1) },
      -> { db[evil[name]].all },
      -> { db.schema(evil[name]) }
    ].each { |query| expect { query.call }.to raise_error(Sequel::Error, /not a plain identifier/) }
    expect(ds.select_map(:id)).to eq(["a"])
  end
end
