require "spec_helper"

RSpec.describe "Server-generated primary keys", :integration do
  let(:log) { [] }
  # One connection of its own, with a log.
  let(:db) do
    messages = log
    logger = Object.new
    %i[info warn error debug].each { |level| logger.define_singleton_method(level) { |m| messages << m } }
    Sequel.connect(NodedbSequelHelper::NODEDB_URL, max_connections: 1, loggers: [logger])
  end
  let(:name) { "seq_gen_#{SecureRandom.hex(4)}" }
  let(:ds) { db[name.to_sym] }
  let(:model) { Class.new(Sequel::Model(ds)) }

  after do
    next unless NODEDB_AVAILABLE

    # A plain DROP keeps KV memory on the daemon.
    db.run("DROP COLLECTION #{name} PURGE") if db.collections.include?(name)
    db.disconnect
  end

  def make(engine = :document_strict, key: "id BIGSERIAL PRIMARY KEY")
    db.create_collection(name, engine: engine, columns: [key, "a TEXT"])
  end

  def sequence_reads = log.grep(/nextval/).length

  %i[document_strict columnar kv].each do |engine|
    context "on #{engine}" do
      before { make(engine) }

      it "returns the stored id from insert" do
        ids = [ds.insert(a: "x"), ds.insert("a" => "y")]
        db.transaction { ids << ds.insert(a: "z") << ds.insert(a: "zz") }
        expect(ids).to all(be_an(Integer))
        expect(ds.order(:id).select_map(%i[id a])).to eq(ids.zip(%w[x y z zz]))
      end

      it "returns the stored id from insert with no values or a nil key" do
        ids = [ds.insert, ds.insert({}), ds.insert(id: nil, a: "n")]
        expect(ds.order(:id).select_map(%i[id a])).to eq(ids.zip([nil, nil, "n"]))
      end

      it "creates models without an id" do
        one = model.create(a: "x")
        two = db.transaction { model.create(a: "y") }
        expect(one.values).to eq(id: one.id, a: "x")
        expect(two.values).to eq(id: two.id, a: "y")
        expect(ds.order(:id).select_map(%i[id a])).to eq([[one.id, "x"], [two.id, "y"]])
        expect(one.id).not_to eq(two.id)
      end

      it "leaves no row after an outer rollback" do
        id = nil
        db.transaction do
          id = ds.insert(a: "x")
          model.create(a: "y")
          raise Sequel::Rollback
        end
        expect(id).to be_an(Integer)
        expect(ds.all).to eq([])
      end

      it "returns nil and reads no sequence when the key has a value" do
        expect([ds.insert(id: 50, a: "x"), ds.insert("id" => 51), ds.insert(ID: 52)]).to eq([nil, nil, nil])
        expect(ds.order(:id).select_map(:id)).to eq([50, 51, 52])
        expect(sequence_reads).to eq(0)
      end

      it "returns nil and reads no sequence for the other insert forms" do
        returned = [
          ds.insert([:a], ["array"]),
          ds.call(:insert, {a: "bound"}, a: :$a),
          ds.prepare(:insert, :"p_#{name}", a: :$a).call(a: "prepared"),
          ds.import([:a], [["import"]], return: :primary_key)
        ]
        ds.multi_insert([{a: "multi"}])
        ds.insert_conflict.insert(a: "conflict")
        expect(returned).to eq([nil, nil, nil, [nil]])
        expect(ds.select_map(:a)).to match_array(%w[array bound prepared import multi conflict])
        expect(sequence_reads).to eq(0)
      end

      it "still inserts for a role that cannot read the sequence" do
        password = "Pw-#{SecureRandom.hex(12)}"
        db.run("CREATE ROLE r_#{name}")
        db.run("CREATE USER u_#{name} WITH PASSWORD '#{password}' ROLE r_#{name}")
        db.run("GRANT WRITE ON #{name} TO r_#{name}")
        writer = Sequel.connect(NodedbSequelHelper::NODEDB_URL, user: "u_#{name}", password: password)
        expect(writer[name.to_sym].insert(a: "x")).to be_nil
        writer.transaction { 2.times { writer[name.to_sym].insert(a: "y") } }
        expect(ds.select_map(:a)).to match_array(%w[x y y])
      ensure
        writer&.disconnect
        db.run("DROP USER u_#{name}")
        db.run("DROP ROLE r_#{name}")
      end
    end
  end

  it "returns the stored id for a SERIAL key" do
    make(key: "id SERIAL PRIMARY KEY")
    id = ds.insert(a: "x")
    expect(id).to be_an(Integer)
    expect(ds.all).to eq([{id: id, a: "x"}])
  end

  it "returns nil for a TEXT key, also with a sequence default" do
    make(key: "id TEXT PRIMARY KEY")
    expect(ds.insert(id: "a", a: "x")).to be_nil
    expect { ds.insert(a: "x") }.to raise_error(Sequel::NotNullConstraintViolation)
    db.run("CREATE SEQUENCE s_#{name}")
    db.drop_collection(name)
    make(key: "id TEXT PRIMARY KEY DEFAULT nextval('s_#{name}')")
    log.clear
    expect(ds.insert(a: "y")).to be_nil
    expect(ds.select_map(:id)).to eq(["1"])
    expect(sequence_reads).to eq(0)
  ensure
    db.run("DROP COLLECTION #{name} PURGE")
    db.run("DROP SEQUENCE IF EXISTS s_#{name}")
  end

  it "returns the id for a mixed-case name, which NodeDB folds" do
    make
    mixed = db[name.upcase.to_sym]
    id = mixed.insert(a: "x")
    expect(id).to be_an(Integer)
    expect(ds.all).to eq([{id: id, a: "x"}])
  end

  it "follows a new schema after drop_collection and create_collection" do
    make
    ds.insert(a: "x")
    db.drop_collection(name)
    make(key: "id TEXT PRIMARY KEY")
    log.clear
    expect(ds.insert(id: "a")).to be_nil
    expect { ds.insert(a: "x") }.to raise_error(Sequel::NotNullConstraintViolation)
    expect(sequence_reads).to eq(0)
  end

  it "keeps the server's error for a missing collection" do
    missing = /collection "#{name}" does not exist/
    expect { ds.insert(a: "x") }.to raise_error(Sequel::DatabaseError, missing)
    expect { db.transaction { ds.insert(a: "x") } }.to raise_error(Sequel::DatabaseError, missing)
  end

  it "keeps the server's error in an aborted transaction, with and without a cached schema" do
    make
    2.times do
      db.transaction(rollback: :always) do
        expect { db.run("SELEC 1") }.to raise_error(Sequel::DatabaseError)
        expect { ds.insert(a: "x") }.to raise_error(Sequel::DatabaseError, /transaction is aborted/)
      end
      ds.insert(a: "cached")
    end
    expect(ds.select_map(:a)).to eq(%w[cached cached])
  end

  it "keeps the server's error in a read-only transaction" do
    make
    expect { db.transaction(read_only: true) { ds.insert(a: "x") } }
      .to raise_error(Sequel::DatabaseError, /read-only transaction/)
    expect(ds.all).to eq([])
  end
end
