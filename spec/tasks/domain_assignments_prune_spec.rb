require "rails_helper"
require "rake"

RSpec.describe "domains:prune_orphan_assignments", type: :task do
  let(:task) { Rake::Task["domains:prune_orphan_assignments"] }
  let!(:domain) { create(:domain, host: "hub.example.test") }
  let!(:kept) { create(:fatwa, :without_domain) }
  let!(:gone) { create(:fatwa, :without_domain) }

  before :all do
    Rake.application.rake_require "tasks/domains"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    DomainAssignment.create!(domain: domain, assignable: kept)
    DomainAssignment.create!(domain: domain, assignable: gone)
    gone.delete
  end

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

  def orphan_rows = DomainAssignment.where(assignable_type: "Fatwa", assignable_id: gone.id)

  it "counts orphans per type and site and deletes nothing on a dry run" do
    output = run("DRY_RUN" => nil)

    expect(output).to match(/Fatwa\s+hub\.example\.test\s+1/)
    expect(output).to include("1 orphan assignments would be deleted", "Dry run")
    expect(orphan_rows).to exist
  end

  it "deletes only the rows whose record is gone with DRY_RUN=0" do
    run("DRY_RUN" => "0")

    expect(orphan_rows).not_to exist
    expect(DomainAssignment.where(assignable: kept, domain: domain)).to exist
  end

  it "leaves rows of a type that no longer loads alone" do
    DomainAssignment.insert_all!([ { domain_id: domain.id, assignable_type: "RemovedModel", assignable_id: 1, created_at: Time.current, updated_at: Time.current } ])

    output = run("DRY_RUN" => "0")

    expect(output).to include("RemovedModel: unknown type, 1 rows left alone")
    expect(DomainAssignment.where(assignable_type: "RemovedModel")).to exist
  end
end
