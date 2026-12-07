# frozen_string_literal: true

require "rails_helper"

RSpec.describe TypesenseSearch::Rebuild, :typesense do
  subject(:rebuild) { described_class.new(client: client, out: StringIO.new) }

  let(:client) { TypesenseSearch::Client.instance }
  let(:scholar) { create(:scholar) }

  def alias_target(name) = client.aliases[name].retrieve["collection_name"]

  def lecture(title) = create(:lecture, title: title, audio: nil, video: nil, thumbnail: nil, scholar: scholar)

  it "builds next to the live collections, swaps every alias, rolls back and cleans up" do
    kept = lecture("درس قديم")
    index_records(kept)
    old = alias_target("Lecture")

    names = rebuild.build
    expect(alias_target("Lecture")).to eq(old)

    changed = lecture("درس أضيف أثناء البناء")
    removed_id = kept.id.to_s
    kept.update!(published: false)

    rebuild.swap(names)
    live = alias_target("Lecture")
    expect(names).to include(live)
    ids = client.collections["Lecture"].documents.export(include_fields: "id").split("\n").map { |l| JSON.parse(l)["id"] }
    expect(ids).to eq([ changed.id.to_s ])
    expect(ids).not_to include(removed_id)
    expect(TypesenseSearch::Schema.current?).to be(true)

    rebuild.rollback
    expect(alias_target("Lecture")).to eq(old)

    rebuild.swap(names)
    rebuild.cleanup
    expect(client.collections.retrieve.map { |c| c["name"] }).not_to include(old)
    expect { rebuild.rollback }.to raise_error(described_class::Error, /no previous collection/)
  end

  it "unpublishes from the live collection in a process that cached the old one" do
    published = lecture("درس منشور")
    index_records(published)
    old = alias_target("Lecture")
    stale_cache = Lecture.instance_variable_get(:@typesense_indexes).transform_values(&:dup)

    rebuild.swap(rebuild.build)
    Lecture.instance_variable_set(:@typesense_indexes, stale_cache)
    expect(stale_cache.values.first[:collection_name]).to eq(old)

    published.update!(published: false)
    Lecture.index!(published)

    expect(client.collections["Lecture"].retrieve["num_documents"]).to eq(0)
  end

  it "leaves out records without a slug, in the build and in the swap's count" do
    linked = lecture("شرح الأصول الثلاثة")
    placeholder = lecture("-")
    expect(placeholder.slug).to be_blank

    names = rebuild.build
    rebuild.swap(names)

    ids = client.collections["Lecture"].documents.export(include_fields: "id").split("\n").map { |l| JSON.parse(l)["id"] }
    expect(ids).to eq([ linked.id.to_s ])
  end

  it "fails the build and names the documents Typesense rejects" do
    rejected = lecture("درس مرفوض")
    lecture("درس مقبول")
    settings = Lecture.typesense_settings
    allow(settings).to receive(:get_attributes).and_wrap_original do |original, record|
      attributes = original.call(record)
      record.id == rejected.id ? attributes.merge("slug" => nil) : attributes
    end

    expect { rebuild.build }.to raise_error(described_class::Error, /Lecture_.*1 documents rejected \(ids #{rejected.id}\)/)
    expect(client.collections.retrieve.map { |c| c["name"] }.grep(/_v#{TypesenseSearch::Schema::VERSION}\z/)).to be_empty
  end

  it "refuses to swap when a build is missing" do
    expect { rebuild.swap([]) }.to raise_error(described_class::Error)
  end
end
