require "spec_helper"

RSpec.describe "Spatial and schemaless collections", :integration do
  let(:db) { NodedbSequelHelper.db }
  let(:name) { "seq_spec_engines_#{SecureRandom.hex(4)}" }
  let(:ds) { db[name.to_sym] }

  after { db.drop_collection(name, if_exists: true) if NODEDB_AVAILABLE }

  context "with a spatial collection" do
    let(:spatial) { NodeDB::SQL::Spatial }
    let(:within) { Sequel.lit(spatial.within_distance(column: "geom", lat: 40.75, lon: -73.98, meters: 1000)) }
    let(:bbox) do
      Sequel.lit(spatial.bbox_filter(column: "geom", min_lon: -75, min_lat: 40, max_lon: -73, max_lat: 41))
    end

    before do
      db.create_collection(name, engine: :spatial,
        columns: ["id TEXT PRIMARY KEY", "geom GEOMETRY SPATIAL_INDEX", "name TEXT"])
      ds.insert(id: "far", geom: Sequel.lit("ST_Point(2.35, 48.85)"), name: "f")
      ds.insert(id: "near", geom: Sequel.lit("ST_Point(-73.98, 40.75)"), name: "n")
      ds.insert(id: "geojson", geom: '{"type":"Point","coordinates":[-73.981,40.751]}', name: "g")
    end

    it "reads points inserted with ST_Point and with GeoJSON text as GeoJSON text" do
      points = ds.select_hash(:id, :geom).transform_values { |geom| JSON.parse(geom) }

      expect(points).to eq(
        "far" => {"type" => "Point", "coordinates" => [2.35, 48.85]},
        "near" => {"type" => "Point", "coordinates" => [-73.98, 40.75]},
        "geojson" => {"type" => "Point", "coordinates" => [-73.981, 40.751]}
      )
    end

    it "filters with within_distance and bbox_filter" do
      expect(ds.where(within).select_map(:id)).to contain_exactly("near", "geojson")
      expect(ds.where(bbox).select_map(:id)).to contain_exactly("near", "geojson")
    end

    it "orders by distance_expr as a number" do
      # About 56 m away. As text, "55..." sorts after "139...".
      ds.insert(id: "nearer", geom: Sequel.lit("ST_Point(-73.98, 40.7505)"))
      distance = Sequel.lit(spatial.distance_expr(column: "geom", lat: 40.75, lon: -73.98))
      rows = ds.select(:id, distance).order(:distance).all

      expect(rows.map { |row| row[:id] }).to eq(%w[near nearer geojson far])
      # NodeDB 38d9d9f91 and newer give the column a number type.
      expect(rows.map { |row| row[:distance] }).to all(be_a(String)).or all(be_a(Float))
      expect(rows.map { |row| Float(row[:distance]) }).to match(
        [be_within(1).of(0), be_within(1).of(55.6), be_within(1).of(139.5), be_within(10_000).of(5_848_844)]
      )
    end

    it "refuses count over a spatial filter" do
      [within, bbox].each do |filter|
        expect { ds.where(filter).count }.to raise_error(Sequel::DatabaseError, /aggregation over a WHERE-clause/)
        expect(ds.where(filter).select_map(:id).size).to eq(2)
      end
    end
  end

  it "writes and reads a schemaless collection, with undeclared fields as Strings" do
    db.create_collection(name)
    ds.insert(id: "1", title: "x", tags: ["a"], n: 3)
    ds.insert(id: "2", title: "z")

    expect(ds.first(id: "1")).to eq(id: "1", title: "x", tags: '["a"]', n: "3")
    expect(ds.where(title: "x").update(title: "y")).to eq(1)
    expect(ds.where(title: "y").count).to eq(1)
    expect(ds.where(id: "1").delete).to eq(1)
    expect(ds.select_map(:id)).to eq(["2"])
  end
end
