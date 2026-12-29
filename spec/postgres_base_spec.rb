require "spec_helper"
require "socket"
require "tmpdir"
require "sequel/adapters/nodedb/migrator_support"

# Behaviour that comes from the Sequel::Postgres base classes.
RSpec.describe "Sequel NodeDB on the postgres base classes", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "seq_pg_#{SecureRandom.hex(4)}" }
  let(:ds) { db[name.to_sym] }
  # For specs that freeze, break or reconfigure a Database.
  let(:solo) { Sequel.connect(NodedbSequelHelper::NODEDB_URL, max_connections: 1) }
  let(:solos) { [] }

  after do
    solos.each(&:disconnect)
    next unless NODEDB_AVAILABLE

    # A plain DROP keeps KV memory on the daemon.
    if db.collections.include?(name)
      db.run("DROP COLLECTION #{name} PURGE")
    end
  end

  def solo_db = solo.tap { |d| solos << d }

  def raw(sql) = db.query_rows(sql)

  def make(engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "n INTEGER", "label TEXT"])
    db.create_collection(name, engine: engine, columns: columns)
  end

  def model_on(dataset) = Class.new(Sequel::Model(dataset)).tap(&:unrestrict_primary_key)

  # Time.local follows ENV["TZ"]. A UTC process hides an offset.
  def in_zone(zone = "Etc/GMT-8")
    was = ENV["TZ"]
    ENV["TZ"] = zone
    yield
  ensure
    ENV["TZ"] = was
  end

  def break_socket(database)
    database.synchronize do |conn|
      socket = Socket.for_fd(conn.socket)
      socket.autoclose = false
      socket.shutdown(:RDWR)
    end
  end

  describe "dead connections" do
    it "raises one disconnect error, then uses a new connection" do
      conn = solo_db
      conn.get(1)
      break_socket(conn)
      expect { conn["SELECT 1 AS x"].all }.to raise_error(Sequel::DatabaseDisconnectError)
      expect(conn["SELECT 1 AS x"].all).to eq([{x: 1}])
    end

    it "keeps casting after the connection breaks on the first typed read" do
      make(engine: :columnar, columns: ["id TEXT PRIMARY KEY", "emb VECTOR(2)"])
      db.run("INSERT INTO #{name} (id, emb) VALUES ('a', '[1,2]')")
      conn = solo_db
      conn.get(1)
      break_socket(conn)
      expect { conn[name.to_sym].all }.to raise_error(Sequel::DatabaseDisconnectError)
      expect(conn[name.to_sym].get(:emb)).to eq([1.0, 2.0])
    end
  end

  describe "error classes" do
    it "maps a duplicate key and other server errors" do
      make
      ds.insert(id: "a", n: 1)
      expect { ds.insert(id: "a", n: 2) }.to raise_error(Sequel::UniqueConstraintViolation)
      expect(ds.select_map(%i[id n])).to eq([["a", 1]])
      expect { db.run("SELEC 1") }.to raise_error(Sequel::DatabaseError)
    end

    it "answers table_exists? for a missing and a present collection" do
      expect(db.table_exists?(name.to_sym)).to eq(false)
      make
      expect(db.table_exists?(name.to_sym)).to eq(true)
    end

    it "ignores drop_vector_index for a missing index" do
      expect { db.drop_vector_index("idx_#{name}_none") }.not_to raise_error
    end

    it "keeps the transaction usable after drop_vector_index for a missing index" do
      make
      db.transaction do
        db.drop_vector_index("idx_#{name}_none")
        ds.insert(id: "a")
      end
      expect(ds.select_map(:id)).to eq(["a"])
    end

    it "removes an existing index with drop_vector_index" do
      make(columns: ["id TEXT PRIMARY KEY", "emb VECTOR(2)"])
      create = -> { db.create_vector_index("idx_#{name}", on: name, column: :emb, dim: 2) }
      create.call
      db.drop_vector_index("idx_#{name}")
      expect(&create).not_to raise_error
      db.drop_vector_index("idx_#{name}")
    end
  end

  %i[document_strict columnar].each do |engine|
    describe "values on #{engine}" do
      before do
        make(engine: engine, columns: ["id TEXT PRIMARY KEY", "ok BOOLEAN", "b BYTEA", "j JSON", "emb VECTOR(2)"])
      end

      it "round-trips booleans" do
        ds.insert(id: "a", ok: true)
        ds.insert(id: "b", ok: false)
        expect(ds.order(:id).select_map(:ok)).to eq([true, false])
        expect(ds.where(ok: false).select_map(:id)).to eq(["b"])
        ds.where(id: "a").update(ok: false)
        expect(ds.where(id: "a").get(:ok)).to eq(false)
      end

      it "round-trips all 256 byte values and an empty blob" do
        all = (0..255).to_a.pack("C*")
        ds.insert(id: "a", b: Sequel.blob(all))
        ds.insert(id: "e", b: Sequel.blob(""))
        got = ds.where(id: "a").get(:b)
        expect(got.bytes).to eq((0..255).to_a)
        expect(got.encoding).to eq(Encoding::BINARY)
        expect(ds.where(id: "e").get(:b).bytes).to eq([])
      end

      it "matches a blob in WHERE and updates it" do
        ds.insert(id: "a", b: Sequel.blob("\x00\x01'\\".b))
        ds.insert(id: "z", b: Sequel.blob("zz"))
        expect(ds.where(b: Sequel.blob("\x00\x01'\\".b)).select_map(:id)).to eq(["a"])
        ds.where(id: "a").update(b: Sequel.blob("\xff\x00".b))
        expect(ds.where(id: "a").get(:b).bytes).to eq([255, 0])
      end

      it "round-trips Hash, Array and Set values" do
        ds.insert(id: "a", j: {"k" => "it's \\"}, emb: [0.5, 1.5])
        ds.insert(id: "s", j: Set[1, 2])
        expect(JSON.parse(ds.where(id: "a").get(:j))).to eq("k" => "it's \\")
        expect(ds.where(id: "a").get(:emb)).to eq([0.5, 1.5])
        expect(JSON.parse(ds.where(id: "s").get(:j))).to eq([1, 2])
      end

      it "writes JSON text through insert_conflict update and excluded" do
        ds.insert(id: "a", j: {"k" => 1})
        ds.insert_conflict(target: :id, update: {j: {"k" => "v"}, emb: [2.0, 3.0]}).insert(id: "a")
        expect(JSON.parse(ds.get(:j))).to eq("k" => "v")
        expect(ds.get(:emb)).to eq([2.0, 3.0])
        ds.insert_conflict(target: :id, update: {j: Sequel[:excluded][:j]}).insert(id: "a", j: {"k" => "x"})
        expect(JSON.parse(ds.get(:j))).to eq("k" => "x")
      end

      it "writes JSON text through multi_insert and import" do
        ds.multi_insert([{id: "a", j: {"k" => 1}}, {id: "b", j: []}])
        ds.import([:id, :j], [["c", [1]]])
        expect(ds.order(:id).select_map(:j).map { |j| JSON.parse(j) }).to eq([{"k" => 1}, [], [1]])
      end

      it "binds Hash, Array, Set, false and blob values" do
        ds.call(:insert, {i: "a", j: {"k" => "v"}, e: [0.5, 1.5], ok: false, b: Sequel.blob("\x00\xff".b)},
          id: :$i, j: :$j, emb: :$e, ok: :$ok, b: :$b)
        expect(JSON.parse(ds.get(:j))).to eq("k" => "v")
        expect(ds.get(:emb)).to eq([0.5, 1.5])
        expect(ds.get(:ok)).to eq(false)
        expect(ds.get(:b).bytes).to eq([0, 255])

        ds.where(id: :$i).prepare(:update, :"u_#{name}", j: :$j).call(i: "a", j: Set[3])
        expect(JSON.parse(ds.get(:j))).to eq([3])
      end
    end
  end

  describe "timestamps" do
    let(:instant) { Time.utc(2026, 1, 2, 3, 4, 5, 123_456) }
    let(:columns) { ["id TEXT PRIMARY KEY", "at TIMESTAMP"] }

    before { make(columns: columns) }

    after do
      expect([Sequel.database_timezone, Sequel.application_timezone, Sequel.typecast_timezone]).to eq([nil, nil, nil])
    end

    it "stores a local Time as UTC and reads the same instant back" do
      ds.insert(id: "a", at: instant.getlocal("+08:00"))
      expect(raw("SELECT at FROM #{name}").first["at"]).to eq("2026-01-02 03:04:05.123456")
      got = ds.get(:at)
      expect(got.to_r).to eq(instant.to_r)
      expect(got.utc?).to eq(true)
    end

    it "reads a raw SQL write as UTC" do
      db.run("INSERT INTO #{name} (id, at) VALUES ('a', '2026-01-02 03:04:05.123456')")
      expect(ds.get(:at).to_r).to eq(instant.to_r)
      expect(db["SELECT at FROM #{name}"].get.to_r).to eq(instant.to_r)
    end

    it "filters by a local Time, literal and bound" do
      ds.insert(id: "a", at: instant.getlocal("+08:00"))
      expect(ds.where(at: instant.getlocal("+08:00")).select_map(:id)).to eq(["a"])
      expect(ds.where(at: :$at).call(:select, at: instant.getlocal("+08:00")).map { |r| r[:id] }).to eq(["a"])
    end

    it "binds a Time and a DateTime" do
      ds.call(:insert, {i: "a", at: instant.getlocal("+08:00")}, id: :$i, at: :$at)
      ds.call(:insert, {i: "b", at: DateTime.new(2026, 1, 2, 11, 4, 5, "+08:00")}, id: :$i, at: :$at)
      expect(ds.order(:id).select_map(:at).map(&:to_i)).to eq([instant.to_i, instant.to_i])
    end

    it "saves a Model timestamp assigned as a local String" do
      in_zone do
        model = model_on(ds)
        model.create(id: "a", at: instant.getlocal.strftime("%Y-%m-%d %H:%M:%S"))
        expect(model["a"].at.to_i).to eq(instant.to_i)
      end
    end

    # The README tells users to keep :utc for this reason.
    it "reads a TIMESTAMP back shifted when the Database timezone is :local" do
      in_zone do
        local = solo_db
        local.timezone = :local
        local[name.to_sym].insert(id: "a", at: instant)
        expect(local[name.to_sym].get(:at).to_i).to eq(instant.to_i - (8 * 3600))
      end
    end

    # The CHANGELOG gives this script for rows that the old adapter wrote.
    it "repairs rows that hold local wall time" do
      in_zone do
        wall = instant.getlocal.strftime("%Y-%m-%d %H:%M:%S.%6N")
        db.run("INSERT INTO #{name} (id, at) VALUES ('a', '#{wall}')")
        events = solo_db

        events.timezone = :local
        rows = events[name.to_sym].select(:id, :at).all
        events.timezone = :utc
        rows.each { |r| events[name.to_sym].where(id: r[:id]).update(at: r[:at]) }

        expect(ds.get(:at).to_r).to eq(instant.to_r)
      end
    end

    context "with a TIMESTAMPTZ column" do
      let(:columns) { ["id TEXT PRIMARY KEY", "at TIMESTAMPTZ"] }

      # The stored value carries +00, so the TIMESTAMP script cannot move it.
      it "repairs rows that hold local wall time" do
        in_zone do
          wall = instant.getlocal.strftime("%Y-%m-%d %H:%M:%S.%6N")
          db.run("INSERT INTO #{name} (id, at) VALUES ('a', '#{wall}')")

          rows = ds.exclude(at: nil).select(:id, :at).all
          rows.each do |r|
            t = r[:at]
            ds.where(id: r[:id]).update(at: Time.local(t.year, t.month, t.day, t.hour, t.min, t.sec, t.usec))
          end

          expect(ds.get(:at).to_r).to eq(instant.to_r)
        end
      end
    end
  end

  describe "insert_conflict" do
    before do
      make
      ds.insert(id: "a", n: 1, label: "old")
    end

    def stored = ds.where(id: "a").select(:n, :label).first

    it "DO NOTHING keeps the row" do
      ds.insert_conflict.insert(id: "a", n: 9)
      ds.insert_ignore.insert(id: "a", n: 8)
      expect(stored).to eq(n: 1, label: "old")
      expect(ds.select_map(:id)).to eq(["a"])
    end

    it "updates the row on a target, and inserts without a conflict" do
      ds.insert_conflict(target: :id, update: {label: "new"}).insert(id: "a", n: 9)
      expect(stored).to eq(n: 1, label: "new")
      ds.insert_conflict(target: :id, update: {n: 5}).insert(id: "b", n: 2)
      expect(ds.where(id: "b").get(:n)).to eq(2)
    end

    it "uses excluded values" do
      ds.insert_conflict(target: :id, update: {n: Sequel[:excluded][:n], label: Sequel[:excluded][:label]})
        .insert(id: "a", n: 9, label: "ex")
      expect(stored).to eq(n: 9, label: "ex")
    end

    it "raises for update_where and changes nothing" do
      expect {
        ds.insert_conflict(target: :id, update: {n: 5}, update_where: Sequel[name.to_sym][:n] < 0).insert(id: "a", n: 2)
      }.to raise_error(Sequel::DatabaseError, /WHERE is not supported/)
      expect(stored).to eq(n: 1, label: "old")
    end
  end

  describe "RETURNING" do
    {kv: "key", columnar: "id"}.each do |engine, key|
      it "inserts and creates a model in a transaction on #{engine}" do
        make(engine: engine, columns: ["#{key} TEXT PRIMARY KEY", "n INTEGER"])
        model = model_on(ds)
        returned = :unset
        db.transaction do
          returned = ds.insert(key.to_sym => "a", :n => 1)
          model.create(key.to_sym => "m", :n => 2)
        end
        expect(returned).to be_nil
        expect(ds.order(key.to_sym).select_map(:n)).to eq([1, 2])
      end

      it "sends no RETURNING from bound, prepared and import inserts on #{engine}" do
        make(engine: engine, columns: ["#{key} TEXT PRIMARY KEY", "n INTEGER"])
        k = key.to_sym
        model = model_on(ds)
        model.plugin :prepared_statements
        returned = []
        db.transaction do
          returned << ds.call(:insert, {i: "a"}, k => :$i, :n => 1)
          returned << ds.prepare(:insert, :"p_#{name}", k => :$i, :n => :$n).call(i: "b", n: 2)
          returned << ds.import([k, :n], [["c", 3], ["d", 4]], return: :primary_key)
          model.create(k => "e", :n => 5)
        end
        expect(returned).to eq([nil, nil, [nil, nil]])
        expect(ds.order(k).select_map([k, :n])).to eq([["a", 1], ["b", 2], ["c", 3], ["d", 4], ["e", 5]])
      end
    end

    it "still returns rows for an explicit returning" do
      make
      expect(ds.returning(:id, :n).insert(id: "a", n: 1)).to eq([{id: "a", n: 1}])
    end
  end

  describe "freeze" do
    it "freezes, then casts on the first typed read" do
      make(columns: ["id TEXT PRIMARY KEY", "emb VECTOR(2)", "n INTEGER"])
      ds.insert(id: "a", emb: [1.0, 2.0], n: 3)
      frozen = solo_db.freeze
      expect(frozen[name.to_sym].select(:emb, :n).first).to eq(emb: [1.0, 2.0], n: 3)
      expect(frozen.supports_prepared_transactions?).to eq(false)
    end
  end

  describe "cast cache" do
    # VECTOR text is cast only while DESCRIBE says VECTOR.
    def recreate_as_text
      yield
      db.create_collection(name, engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "v TEXT"])
      ds.insert(id: "b", v: "[3,4]")
    end

    before do
      make(columns: ["id TEXT PRIMARY KEY", "v VECTOR(2)"])
      ds.insert(id: "a", v: [1.0, 2.0])
      expect(ds.get(:v)).to eq([1.0, 2.0])
    end

    it "follows the new schema after drop_collection and create_collection" do
      recreate_as_text { db.drop_collection(name) }
      expect(db.schema(name.to_sym).to_h[:v][:db_type]).to eq("text")
      expect(ds.where(id: "b").get(:v)).to eq("[3,4]")
    end

    it "follows the new schema after Sequel's drop_table" do
      recreate_as_text { db.drop_table(name.to_sym) }
      expect(ds.where(id: "b").get(:v)).to eq("[3,4]")
    end
  end

  describe "casts by the FROM table" do
    let(:other) { :"#{name}_o" }

    before do
      make(columns: ["id TEXT PRIMARY KEY", "n INTEGER", "title TEXT", "emb VECTOR(2)"])
      db.create_collection(other, engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "n TEXT"])
      ds.insert(id: "3f2a-x", n: 1, title: "hello", emb: [1.0, 2.0])
      db[other].insert(id: "3f2a-x", n: "7up")
    end

    after { db.drop_collection(other, if_exists: true) }

    it "leaves a joined column as it arrives" do
      joined = ds.join(other, id: :id).select_all(other)
      expect(joined.all).to eq([{id: "3f2a-x", n: "7up"}])
    end

    it "leaves an aliased column as it arrives, in select and returning" do
      expect(ds.select(Sequel[:title].as(:n)).all).to eq([{n: "hello"}])
      expect(ds.select(Sequel[:title].as(:N)).all).to eq([{n: "hello"}])
      expect(ds.returning(Sequel[:title].as(:n)).where(id: "3f2a-x").update(title: "bye")).to eq([{n: "bye"}])
    end

    it "leaves the columns of a CTE with the FROM name as they arrive" do
      expect(ds.with(name.to_sym, db[other].select(:n)).select(:n).all).to eq([{n: "7up"}])
    end

    it "still casts a VECTOR column on a Model primary key lookup" do
      expect(model_on(ds)["3f2a-x"].emb).to eq([1.0, 2.0])
    end

    it "reads a joined or aliased VECTOR column as text" do
      expect(ds.join(other, id: :id).get(Sequel[name.to_sym][:emb])).to be_a(String)
      expect(ds.get(Sequel[:emb].as(:v))).to be_a(String)
    end
  end

  it "clears the cached schema for the folded name of a mixed-case collection" do
    mixed = "RW_#{SecureRandom.hex(4)}"
    folded = mixed.downcase.to_sym
    db.create_collection(mixed, engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "a TEXT"])
    expect(db.schema(folded).map(&:first)).to eq(%i[id a])
    db.drop_collection(mixed)
    db.create_collection(mixed, engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "b TEXT"])
    expect(db.schema(folded).map(&:first)).to eq(%i[id b])
  ensure
    db.drop_collection(mixed, if_exists: true)
  end

  describe "row locks" do
    # NodeDB 38d9d9f91 and newer refuse a row lock. Older builds ignore it.
    it "a NOWAIT inside a lock_style string takes no lock, or raises" do
      make
      ds.insert(id: "a")
      expect(ds.lock_style("FOR UPDATE NOWAIT").select_map(:id)).to eq(["a"])
    rescue Sequel::DatabaseError => e
      expect(e.message).to include("FOR UPDATE / FOR SHARE")
    end

    it "a plain FOR UPDATE takes no lock, or raises" do
      make
      ds.insert(id: "a")
      other = solo_db
      db.transaction do
        expect(ds.where(id: "a").for_update.select_map(:id)).to eq(["a"])
        seen = Thread.new { other.transaction { other[name.to_sym].where(id: "a").for_update.select_map(:id) } }
        expect(seen.join(5)&.value).to eq(["a"])
      end
    rescue Sequel::DatabaseError => e
      expect(e.message).to include("FOR UPDATE / FOR SHARE")
    end
  end

  describe "savepoints and failed transactions" do
    before { make }

    def ids = ds.order(:id).select_map(:id)

    it "rolls back only the inner block" do
      db.transaction do
        ds.insert(id: "a")
        db.transaction(savepoint: true) do
          ds.insert(id: "b")
          raise Sequel::Rollback
        end
        ds.insert(id: "c")
      end
      expect(ids).to eq(%w[a c])
    end

    it "continues after a failed savepoint" do
      db.transaction do
        ds.insert(id: "a")
        expect { db.transaction(savepoint: true) { ds.insert(id: "a") } }
          .to raise_error(Sequel::UniqueConstraintViolation)
        ds.insert(id: "c")
      end
      expect(ids).to eq(%w[a c])
    end

    it "rolls back the outer block" do
      db.transaction do
        ds.insert(id: "a")
        raise Sequel::Rollback
      end
      expect(ids).to eq([])
    end

    it "rejects statements in a failed transaction and stores nothing" do
      db.transaction do
        ds.insert(id: "a")
        expect { ds.insert(id: "a") }.to raise_error(Sequel::DatabaseError)
        expect { ds.insert(id: "c") }.to raise_error(Sequel::DatabaseError, /transaction is aborted/)
      end
      expect(ids).to eq([])
    end

    it "keeps the transaction usable after a CTE read and after db.tables" do
      ds.insert(id: "a")
      db.transaction do
        expect(db[:recent].with(:recent, ds.select(:id)).all).to eq([{id: "a"}])
        expect(db.tables).to include(name.to_sym)
        ds.insert(id: "b")
      end
      expect(ids).to eq(%w[a b])
    end
  end

  it "enforces read_only: and raises for synchronous: and deferrable:" do
    make
    expect { db.transaction(read_only: true) { ds.insert(id: "a") } }.to raise_error(Sequel::DatabaseError)
    expect(ds.all).to eq([])
    expect { db.transaction(synchronous: false) { 1 } }.to raise_error(Sequel::DatabaseError, /synchronous_commit/)
    expect { db.transaction(deferrable: true) { 1 } }.to raise_error(Sequel::DatabaseError, /DEFERRABLE/)
  end

  it "raises for the parent features that the README lists as unsupported" do
    make
    ds.insert(id: "a", label: "x")
    [
      -> { db.indexes(name.to_sym) },
      -> { db.foreign_key_list(name.to_sym) },
      -> { ds.where(label: /x/).all },
      -> { db.copy_table(name.to_sym) },
      -> { db.copy_into(name.to_sym, data: "a\n") }
    ].each { |call| expect(&call).to raise_error(Sequel::DatabaseError) }
  end

  it "logs SELECT and INSERT" do
    make
    log = []
    logger = Object.new
    %i[info warn error debug].each { |level| logger.define_singleton_method(level) { |message| log << message } }
    logged = solo_db
    logged.loggers << logger
    logged[name.to_sym].insert(id: "a")
    logged[name.to_sym].all
    expect(log.join).to include("INSERT INTO #{name}").and include("SELECT * FROM #{name}")
  end

  it "runs a migration without a transaction" do
    log = []
    logger = Object.new
    %i[info warn error debug].each { |level| logger.define_singleton_method(level) { |message| log << message } }
    logged = solo_db
    logged.loggers << logger
    ledger = :"#{name}_ledger"
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "20260101000000_make.rb"), <<~RUBY)
        Sequel.migration do
          up { create_collection(:#{name}, engine: :document_strict, columns: ["id TEXT PRIMARY KEY"]) }
        end
      RUBY
      Sequel::Adapters::NodeDB::TimestampMigrator.run(logged, dir, table: ledger)
    end
    expect(db.collections).to include(name)
    expect(log.grep(/BEGIN/)).to eq([])
  ensure
    db.drop_collection(ledger, if_exists: true)
  end

  it "reads the primary key from DESCRIBE" do
    make
    expect(db.primary_key(name.to_sym)).to eq(:id)
  end

  describe "value types" do
    it "keeps wire types and casts text in a declared column" do
      make(engine: :columnar, columns: ["id TEXT PRIMARY KEY", "emb VECTOR(2)", "n INTEGER"])
      db.run("INSERT INTO #{name} (id, emb, n) VALUES ('a', '[1,2]', 3)")
      expect(db["SELECT 1+1 AS r"].first).to eq(r: 2)
      expect(db["SELECT n FROM #{name}"].first).to eq(n: 3)
      expect(ds.select(:emb, :n).first).to eq(emb: [1.0, 2.0], n: 3)
    end
  end
end
