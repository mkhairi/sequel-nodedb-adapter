require "spec_helper"

RSpec.describe "postgres base classes (no daemon)" do
  # test: false, so nothing connects.
  # Port 1 has no server, so a missed stub cannot reach a daemon.
  let(:db) { Sequel.connect(adapter: :nodedb, host: "127.0.0.1", port: 1, database: "default", test: false) }
  let(:ds) { db[:docs] }

  it "subclasses the Sequel postgres adapter under the nodedb scheme" do
    expect(db).to be_a(Sequel::Postgres::Database)
    expect(db.adapter_scheme).to eq(:nodedb)
    expect(ds).to be_a(Sequel::Postgres::Dataset)
  end

  describe "connect params" do
    let(:captured) { [] }

    before do
      allow(Sequel::Postgres::Adapter).to receive(:connect) do |params|
        captured << params
        double("pg conn", finish: nil, execute: 0)
      end
    end

    def params_for(target)
      Sequel.connect(target, test: false).synchronize { nil }
      captured.last
    end

    # Reads the options without a connection, so that no missed stub can
    # reach a daemon on the default port.
    it "defaults to localhost and port 6432" do
      [{adapter: :nodedb, database: "d"}, "nodedb:///d"].each do |target|
        opts = Sequel.connect(target, test: false).send(:server_opts, :default)
        expect(opts).to include(host: "localhost", port: 6432)
      end
    end

    it "accepts the dbname: and username: aliases" do
      expect(params_for({adapter: :nodedb, port: 1, dbname: "d", username: "u"})).to include(dbname: "d", user: "u")
    end

    it "forwards every key in PG_CONNECT_OPTIONS" do
      keys = Sequel::Adapters::NodeDB::Database::PG_CONNECT_OPTIONS
      opts = keys.to_h { |k| [k, "v_#{k}"] }
      expect(params_for({adapter: :nodedb, port: 1, **opts})).to include(opts)
    end

    it "forwards the TLS protocol and channel binding options" do
      opts = %i[ssl_min_protocol_version ssl_max_protocol_version sslcertmode sslsni channel_binding]
        .to_h { |k| [k, "v_#{k}"] }
      expect(params_for({adapter: :nodedb, port: 1, **opts})).to include(opts)
    end

    # Not forwarded. An encrypted sslkey then fails at connect.
    it "does not forward sslpassword" do
      expect(params_for({adapter: :nodedb, port: 1, sslpassword: "dummy"})).not_to have_key(:sslpassword)
    end

    it "keeps unknown keys away from libpq" do
      params = params_for({adapter: :nodedb, port: 1, foo: "bar", driver_options: {baz: 1}, conn_str: "host=elsewhere"})
      expect(params).to be_a(Hash)
      expect(params.keys).to contain_exactly(:host, :port, :connect_timeout)
    end
  end

  it "keeps the password out of inspect and out of a connect error" do
    secret = "dummy-pw-for-spec"
    url = "nodedb://u:#{secret}@127.0.0.1:1/default"
    expect(Sequel.connect(url, test: false).inspect).not_to include(secret)
    expect { Sequel.connect(url) }.to raise_error(Sequel::DatabaseConnectionError) do |e|
      expect(e.message).not_to include(secret)
      expect(e.full_message).not_to include(secret)
    end
  end

  it "turns off the parent features that NodeDB rejects" do
    expect(db.server_version).to eq(90500)
    expect(db.supports_prepared_transactions?).to eq(false)
    expect(db.supports_index_parsing?).to eq(false)
    expect(db.supports_foreign_key_parsing?).to eq(false)
    expect(db.supports_transactional_ddl?).to eq(false)
  end

  it "sets UTC on the Database, not on Sequel" do
    expect(db.timezone).to eq(:utc)
    expect(Sequel.database_timezone).to be_nil
  end

  it "builds literals without a connection" do
    expect(ds.where(label: "it's \\").sql).to eq(%q[SELECT * FROM docs WHERE (label = 'it''s \')])
    expect(ds.insert_sql(b: Sequel.blob("\x00\xff'".b))).to eq("INSERT INTO docs (b) VALUES (X'00ff27')")
    expect(db.pool.size).to eq(0)
  end

  it "writes Hash and Array values as JSON text in ON CONFLICT and multi_insert" do
    expect(ds.insert_conflict(target: :id, update: {j: {"k" => "v"}, e: [1], x: Sequel[:excluded][:x]}).insert_sql(id: "a"))
      .to eq(%q[INSERT INTO docs (id) VALUES ('a') ON CONFLICT (id) DO UPDATE SET j = '{"k":"v"}', e = '[1]', x = excluded.x])
    expect(ds.multi_insert_sql([:id, :j], [["a", {"k" => 1}], ["b", []]]))
      .to eq([%q[INSERT INTO docs (id, j) VALUES ('a', '{"k":1}'), ('b', '[]')]])
  end

  # NodeDB rejects this SQL today, so the spec reads the casts.
  it "casts no column of a compound that has no subquery" do
    allow(db).to receive(:typecast_procs).and_return({n: :to_i.to_proc})
    union = ds.select(:n).union(db[:other].select(:n), from_self: false)
    expect(union.send(:result_typecast_procs)).to eq({})
  end

  it "refuses NOWAIT and SKIP LOCKED, not a plain FOR UPDATE" do
    expect { ds.for_update.nowait.sql }.to raise_error(Sequel::Error, /NOWAIT/)
    expect { ds.for_update.skip_locked.sql }.to raise_error(Sequel::Error, /SKIP LOCKED/)
    expect(ds.for_update.sql).to eq("SELECT * FROM docs FOR UPDATE")
  end
end
