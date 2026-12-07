require "rails_helper"
require "rake"

RSpec.describe "lessons:clear_placeholder_descriptions", type: :task do
  let(:task) { Rake::Task["lessons:clear_placeholder_descriptions"] }
  let!(:placeholder) { create(:lesson).tap { _1.update_column(:description, "444444444444444") } }
  let!(:real) { create(:lesson, description: "شرح باب الإقسام على الله") }

  before :all do
    Rake.application.rake_require "tasks/lessons_order"
    Rake::Task.define_task(:environment)
  end

  before { task.reenable }

  def run(dry_run:)
    previous = ENV["DRY_RUN"]
    ENV["DRY_RUN"] = dry_run
    expect { task.invoke }.to output(/1 lessons/).to_stdout
  ensure
    ENV["DRY_RUN"] = previous
  end

  it "only reports on a dry run" do
    run(dry_run: "1")

    expect(placeholder.reload.description).to eq("444444444444444")
  end

  it "clears placeholder descriptions and keeps real ones" do
    run(dry_run: "0")

    expect(placeholder.reload.description).to be_nil
    expect(real.reload.description).to eq("شرح باب الإقسام على الله")
  end
end
