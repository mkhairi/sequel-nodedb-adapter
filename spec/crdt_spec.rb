require "spec_helper"

RSpec.describe "CRDT collections" do
  refused = "ERROR:  write refused without applying, retry: "
  rolled_back = "#{refused}the committed redo record failed part way through its install and every write of it was rolled back: "

  describe "error classes (no daemon)" do
    def error_class(text, sqlstate: "40001")
      db = Sequel.connect(adapter: :nodedb, host: "127.0.0.1", port: 1, database: "default", test: false)
      result = Struct.new(:code) { def error_field(field) = (code if field == PG::PG_DIAG_SQLSTATE) }.new(sqlstate)
      db.send(:database_error_class, PG::Error.new(text, result: result), {})
    end

    it "maps a unique violation to UniqueConstraintViolation" do
      text = %(#{rolled_back}RejectedConstraint { constraint: "unique", detail: "value 'x'" }\n)

      expect(error_class(text)).to eq(Sequel::UniqueConstraintViolation)
      expect(error_class(text, sqlstate: "40P01")).to eq(Sequel::SerializationFailure)
    end

    it "keeps SerializationFailure for other text" do
      value = 'RejectedConstraint { constraint: "unique", detail: "x" }'
      [
        "#{refused}another transaction committed first",
        %(#{rolled_back}RejectedConstraint { constraint: "check", detail: "value 'x'" }),
        # A value that the user chose, in the detail text and in a document id.
        %(#{rolled_back}RejectedConstraint { constraint: "check", detail: "value '#{value}'" }),
        "#{refused}delta for notes/#{value} violates not_null, nothing was applied",
        "#{refused}delta for notes/\n#{rolled_back}#{value} violates not_null"
      ].each { |text| expect(error_class(text)).to eq(Sequel::SerializationFailure), text }
    end
  end

  context "with a live server", :integration do
    let(:db) { NodedbSequelHelper.db }
    let(:name) { "seq_spec_crdt_#{SecureRandom.hex(4)}" }
    let(:ds) { db[name.to_sym] }
    let(:model) { Class.new(Sequel::Model(ds)) { unrestrict_primary_key } }

    before do
      db.create_collection(name, engine: :document_strict,
        columns: ["id TEXT PRIMARY KEY", "title TEXT", "body TEXT"], engine_options: {crdt: true})
    end

    after { db.drop_collection(name, if_exists: true) if NODEDB_AVAILABLE }

    it "raises UniqueConstraintViolation for a unique violation, and rolls back the transaction" do
      db.run("CREATE UNIQUE INDEX #{name}_title ON #{name} (title)")
      ds.insert(id: "1", title: "taken")
      ds.insert(id: "2", title: "free")

      expect { model.create(id: "3", title: "taken") }.to raise_error(Sequel::UniqueConstraintViolation)
      expect { model["2"].update(title: "taken") }.to raise_error(Sequel::UniqueConstraintViolation)
      expect {
        db.transaction do
          ds.insert(id: "4", title: "other")
          ds.insert(id: "5", title: "taken")
        end
      }.to raise_error(Sequel::UniqueConstraintViolation)
      expect(ds.order(:id).select_map(%i[id title])).to eq([%w[1 taken], %w[2 free]])
    end
  end
end
