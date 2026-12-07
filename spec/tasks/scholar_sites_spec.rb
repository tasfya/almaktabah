require "rails_helper"
require "rake"

RSpec.describe "scholar_sites:sync", type: :task do
  let(:task) { Rake::Task["scholar_sites:sync"] }
  let(:site_domain) { create(:domain, host: "ubayd.example.test") }
  let(:scholar) { create(:scholar) }
  let!(:own_fatwa) { create(:fatwa, scholar: scholar, published: true) }
  let!(:other_lecture) { create(:lecture, published: true).tap { |lecture| lecture.assign_to(site_domain) } }

  before :all do
    Rake.application.rake_require "tasks/scholar_sites"
    Rake::Task.define_task(:environment)
  end

  before { task.reenable }
  after { FileUtils.rm_f(Dir[Rails.root.join("storage", "scholar_sites_sync_*.json")]) }

  def run(env)
    previous = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| ENV[key] = value }
    output = StringIO.new
    original = $stdout
    $stdout = output
    task.invoke
    output.string
  ensure
    $stdout = original
    previous.each { |key, value| ENV[key] = value }
  end

  def assignments = site_domain.domain_assignments.pluck(:assignable_type, :assignable_id)

  it "changes and reindexes nothing on a dry run" do
    expect(Fatwa).not_to receive(:typesense_index_objects)
    expect(Lecture).not_to receive(:typesense_index_objects)

    output = run("LINKS" => "#{site_domain.host}=#{scholar.id}", "DRY_RUN" => nil)

    expect(output).to include("Fatwa", "Lecture", "Dry run")
    expect(scholar.reload.site_domain_id).to be_nil
    expect(assignments).to eq([ [ "Lecture", other_lecture.id ] ])
  end

  it "links the scholar, fixes the assignments and reindexes the changed records" do
    expect(Fatwa).to receive(:typesense_index_objects).with([ own_fatwa ])
    expect(Lecture).to receive(:typesense_index_objects).with([ other_lecture ])

    run("LINKS" => "#{site_domain.host}=#{scholar.id}", "DRY_RUN" => "0")

    expect(scholar.reload.site_domain_id).to eq(site_domain.id)
    expect(assignments).to eq([ [ "Fatwa", own_fatwa.id ] ])
  end

  it "reindexes only the records search can hold" do
    placeholder = create(:fatwa, title: "-", scholar: scholar, published: true)
    expect(placeholder.slug).to be_blank
    expect(Fatwa).to receive(:typesense_index_objects).with([ own_fatwa ])
    allow(Lecture).to receive(:typesense_index_objects)

    run("LINKS" => "#{site_domain.host}=#{scholar.id}", "DRY_RUN" => "0")

    expect(assignments).to include([ "Fatwa", placeholder.id ])
  end

  it "logs the changes and reindexes them again from the log" do
    allow(Fatwa).to receive(:typesense_index_objects)
    allow(Lecture).to receive(:typesense_index_objects)
    output = run("LINKS" => "#{site_domain.host}=#{scholar.id}", "DRY_RUN" => "0")
    log_path = output[/logged in (\S+)\./, 1]
    expect(JSON.parse(File.read(log_path)).last["changes"]["Lecture"]).to eq("add" => [], "remove" => [ other_lecture.id ])

    task.reenable
    expect(Lecture).to receive(:typesense_index_objects).with([ other_lecture ])
    run("REINDEX_FROM" => log_path)
  end
end

RSpec.describe "scholar_sites:check", type: :task do
  let(:task) { Rake::Task["scholar_sites:check"] }
  let(:site_domain) { create(:domain, host: "luhaidan.example.test") }
  let(:scholar) { create(:scholar, site_domain: site_domain) }

  before :all do
    Rake.application.rake_require "tasks/scholar_sites"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    create(:fatwa, scholar: scholar, published: true).update!(domains: [ site_domain ])
  end

  def stub_indexed_counts(counts)
    site = ScholarSite.new(site_domain)
    allow(site).to receive(:indexed_counts).and_return(counts)
    allow(ScholarSite).to receive(:all).and_return([ site ])
  end

  def run
    output = StringIO.new
    original = $stdout
    $stdout = output
    task.invoke
    output.string
  ensure
    $stdout = original
  end

  it "passes a site that lists only its scholar" do
    stub_indexed_counts(scholars: { scholar.id => 1 }, content_types: { "fatwa" => 1 })

    output = nil
    expect { output = run }.not_to raise_error
    expect(output).to include("ok   luhaidan.example.test", "fatwa=1")
  end

  it "fails and exits 1 when search lists another scholar" do
    stub_indexed_counts(scholars: { scholar.id => 1, 999 => 5 }, content_types: { "fatwa" => 6 })

    expect { run }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
  end
end
