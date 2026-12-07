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

RSpec.describe "lessons:unpublish", type: :task do
  let(:task) { Rake::Task["lessons:unpublish"] }
  let!(:lesson) { create(:lesson, published: true) }
  let!(:other) { create(:lesson, published: true) }

  before :all do
    Rake.application.rake_require "tasks/lessons_order"
    Rake::Task.define_task(:environment)
  end

  before { task.reenable }

  def run(dry_run:)
    previous = ENV.values_at("DRY_RUN", "IDS")
    ENV["DRY_RUN"] = dry_run
    ENV["IDS"] = lesson.id.to_s
    expect { task.invoke }.to output(/lesson #{lesson.id} .*published true → false.*1 lessons/m).to_stdout
  ensure
    ENV["DRY_RUN"], ENV["IDS"] = previous
  end

  it "only reports on a dry run" do
    run(dry_run: "1")

    expect(lesson.reload).to be_published
  end

  it "unpublishes only the given lessons" do
    run(dry_run: "0")

    expect(lesson.reload).not_to be_published
    expect(other.reload).to be_published
  end
end
