require "rails_helper"
require "rake"

RSpec.describe "domains:light_logo", type: :task do
  let(:task) { Rake::Task["domains:light_logo"] }
  let!(:domain) { create(:domain, host: "fawzan.example.test") }

  before :all do
    Rake.application.rake_require "tasks/domains"
    Rake::Task.define_task(:environment)
  end

  before { task.reenable }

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

  it "changes nothing on a dry run" do
    output = run("HOST" => domain.host, "DRY_RUN" => nil)

    expect(output).to include("light_logo false -> true", "Dry run")
    expect(domain.reload.light_logo).to be(false)
  end

  it "turns the light logo on with DRY_RUN=0, and off with LIGHT=0" do
    run("HOST" => domain.host, "DRY_RUN" => "0")
    expect(domain.reload.light_logo).to be(true)

    task.reenable
    run("HOST" => domain.host, "DRY_RUN" => "0", "LIGHT" => "0")
    expect(domain.reload.light_logo).to be(false)
  end

  it "fails on an unknown host" do
    expect { run("HOST" => "nowhere.example.test", "DRY_RUN" => "0") }.to raise_error(ActiveRecord::RecordNotFound)
  end
end
