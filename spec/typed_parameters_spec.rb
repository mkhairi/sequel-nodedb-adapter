require "spec_helper"

# NodeDB reads an untyped parameter as text, and text never equals a number. A
# schemaless field has no column type to convert it, so each bound value carries
# its own.
RSpec.describe "typed bound variables", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { :"typed_params_#{SecureRandom.hex(4)}" }
  let(:ds) { db[name] }

  before do
    db.create_collection(name)
    ds.insert(id: "a", n: 5, f: 1.5, d: BigDecimal("2.5"), ok: true, label: "5")
    ds.insert(id: "b", n: 12, f: 3.5, d: BigDecimal("10.5"), ok: false, label: "12")
  end

  after { db.drop_collection(name, if_exists: true) }

  def ids(rows) = rows.map { |row| row[:id] }

  it "finds numbers and booleans with call" do
    expect(ids(ds.where(n: :$v).call(:select, v: 5))).to eq(["a"])
    expect(ids(ds.where(f: :$v).call(:select, v: 1.5))).to eq(["a"])
    expect(ids(ds.where(d: :$v).call(:select, v: BigDecimal("2.5")))).to eq(["a"])
    expect(ids(ds.where(ok: :$v).call(:select, v: true))).to eq(["a"])
    expect(ids(ds.where(ok: :$v).call(:select, v: false))).to eq(["b"])
    expect(ids(ds.where(label: :$v).call(:select, v: "5"))).to eq(["a"])
    expect(ids(ds.where { n > :$v }.call(:select, v: 10))).to eq(["b"])
  end

  it "stores a bound number as a number" do
    ds.call(:insert, {n: 7, ok: true}, id: "c", n: :$n, ok: :$ok)
    ds.prepare(:insert, :"ins_#{name}", id: "d", n: :$n).call(n: 7)

    expect(ds.where(n: 7).order(:id).select_map(:id)).to eq(%w[c d])
    expect(ds.where(ok: true).order(:id).select_map(:id)).to eq(%w[a c])
  end

  # The statement is prepared again when its parameter types change.
  it "finds them with a prepared statement, also when the type changes" do
    by_n = ds.where(n: :$v).prepare(:select, :"by_n_#{name}")

    expect(ids(by_n.call(v: 5))).to eq(["a"])
    expect(ids(by_n.call(v: 12))).to eq(["b"])
    expect(ids(by_n.call(v: 5.0))).to eq(["a"])
    by_n.call(v: "5") # the NodeDB build decides if text '5' equals 5
    expect(ids(by_n.call(v: 5))).to eq(["a"])
  end

  it "prepares again inside a transaction, and after a nil" do
    by_n = ds.where(n: :$v).prepare(:select, :"By-n_#{name}")

    db.transaction do
      expect(ids(by_n.call(v: 5))).to eq(["a"])
      expect(ids(by_n.call(v: nil))).to eq([])
      expect(ids(by_n.call(v: 12))).to eq(["b"])
    end
    expect(ids(by_n.call(v: 5))).to eq(["a"])
  end

  it "finds decimals and booleans with a prepared statement" do
    expect(ids(ds.where(d: :$v).prepare(:select, :"by_d_#{name}").call(v: BigDecimal("2.5")))).to eq(["a"])
    expect(ids(ds.where(ok: :$v).prepare(:select, :"by_ok_#{name}").call(v: false))).to eq(["b"])
  end

  it "refuses a bound integer for a TEXT column" do
    db.create_collection(:"#{name}_t", engine: :document_strict, columns: ["id TEXT PRIMARY KEY", "code TEXT"])
    db[:"#{name}_t"].insert(id: "1", code: "5")

    expect { db[:"#{name}_t"].where(code: :$v).call(:select, v: 5) }.to raise_error(Sequel::DatabaseError, /text = integer/)
    expect(ids(db[:"#{name}_t"].where(code: :$v).call(:select, v: "5"))).to eq(["1"])
  ensure
    db.drop_collection(:"#{name}_t", if_exists: true)
  end
end
