require "spec_helper"

RSpec.describe "Sequel::Model writes (no daemon)" do
  # The parts of PG::Result that the adapter reads. ftype 25 is text, which
  # Sequel does not convert.
  fake_result = Class.new do
    attr_reader :cmd_tuples

    def initialize(rows, cmd_tuples)
      @rows = rows
      @cmd_tuples = cmd_tuples
    end

    def to_a = @rows
    def nfields = fields.length
    def ntuples = @rows.length
    def fname(i) = fields[i]
    def ftype(_i) = 25
    def getvalue(row, col) = @rows[row][fields[col]]

    private

    def fields = @rows.first&.keys || []
  end

  let(:conn) do
    log = []
    double("pg conn", log: log, finish: nil, transaction_status: 0).tap do |c|
      allow(c).to receive(:execute) do |sql, _args = nil, &block|
        log << sql
        result = case sql
        when /\ADESCRIBE/
          # DESCRIBE repeats the key column with a PRIMARY KEY type.
          # NodeDB::Schema.normalize derives primary_key from that row.
          fake_result.new([
            {"field" => "id", "type" => "TEXT", "nullable" => "false"},
            {"field" => "id", "type" => "TEXT PRIMARY KEY", "nullable" => "false"},
            {"field" => "name", "type" => "TEXT", "nullable" => "true"}
          ], 0)
        when /\ASELECT .* WHERE/ then fake_result.new([{"id" => "a2", "name" => "n"}], 1)
        when /\A(UPDATE|DELETE|INSERT)/ then fake_result.new([], 1)
        else fake_result.new([], 0)
        end
        block ? block.call(result) : result.cmd_tuples
      end
    end
  end

  let(:db) do
    allow(Sequel::Postgres::Adapter).to receive(:connect).and_return(conn)
    Sequel.connect(adapter: :nodedb, host: "127.0.0.1", port: 1, database: "default", test: false)
  end

  let(:artist) do
    Class.new(Sequel::Model(db[:artists])).tap(&:unrestrict_primary_key)
  end

  it "returns the row count from Dataset#update" do
    expect(db[:artists].where(id: "a1").update(name: "z")).to eq(1)
  end

  it "returns the row count from Dataset#delete" do
    expect(db[:artists].where(id: "a1").delete).to eq(1)
  end

  it "saves an existing record through Model#save" do
    m = artist.load(id: "a1", name: "x")
    m.name = "y"
    expect { m.save }.not_to raise_error
    expect(conn.log.any? { |s| s.start_with?("UPDATE artists SET name = 'y'") }).to be(true)
  end

  it "destroys an existing record through Model#destroy" do
    expect { artist.load(id: "a1", name: "x").destroy }.not_to raise_error
  end

  it "creates a record with a client-set primary key" do
    rec = nil
    expect { rec = artist.create(id: "a2", name: "n") }.not_to raise_error
    expect(rec.id).to eq("a2")
  end
end
