require "rails_helper"
require "rake"

RSpec.describe "programs:link_matn", type: :task do
  let!(:scholar) { create(:scholar) }
  let(:manifest) { telegram_fixture_manifest(scholar: scholar) }
  let(:files_dir) { telegram_fixture_files(manifest) }
  let(:manifest_path) { files_dir.join("manifest.json").to_s }
  let(:source) { "t.me/fixture_channel" }
  let(:task) { Rake::Task["programs:link_matn"] }

  before :all do
    Rake.application.rake_require "tasks/programs_matn"
    Rake::Task.define_task(:environment)
  end

  before do
    TelegramImport::LibraryImporter.new(manifest: manifest, files_dir: files_dir, dry_run: false, io: StringIO.new).call
    TelegramImport::ProgramBuilder.new(manifest: manifest, dry_run: false, io: StringIO.new).call
    File.write(manifest_path, JSON.generate(manifest))
    program.program_items.update_all(matn_item_id: nil)
    task.reenable
  end

  after { FileUtils.rm_rf(files_dir) }

  def program = TelegramImportRecord.lookup(source, "program")
  def item(message_id) = TelegramImportRecord.lookup(source, "item:message:#{message_id}")

  def run(dry_run: "0")
    output = StringIO.new
    original = $stdout
    $stdout = output
    previous = ENV["DRY_RUN"]
    ENV["DRY_RUN"] = dry_run
    task.invoke(manifest_path)
    output.string
  ensure
    $stdout = original
    ENV["DRY_RUN"] = previous
  end

  def other_attributes
    ProgramItem.order(:id).map { _1.attributes.except("matn_item_id", "updated_at") }
  end

  def matn_of_each_lesson
    manifest["texts"].flat_map do |text|
      text["lessons"].map { [ item(_1["message_id"]).id, item(text["matn"]["message_id"]).id ] }
    end.to_h
  end

  it "links each lesson to its text's matn and changes nothing else" do
    create(:lesson_completion, program_item: program.program_items.lesson.first,
                               enrollment: create(:enrollment, cohort: program.cohorts.first))
    before = other_attributes
    completions = LessonCompletion.count

    output = run

    expect(program.program_items.lesson.pluck(:id, :matn_item_id).to_h).to eq(matn_of_each_lesson)
    expect(program.program_items.lesson.map(&:matn_item)).to all(have_attributes(kind: "book", hidden: false))
    expect(other_attributes).to eq(before)
    expect(LessonCompletion.count).to eq(completions)
    expect(output).to include("usul_sitta: linked 3", "linked 7 lesson items")
  end

  it "is idempotent" do
    run
    task.reenable

    expect { expect(run).to include("linked 0 lesson items") }.not_to(change { ProgramItem.pluck(:id, :matn_item_id, :updated_at) })
  end

  it "keeps a link an admin already set" do
    lesson = program.program_items.lesson.first
    other_matn = program.program_items.book.where(hidden: false).where.not(id: matn_of_each_lesson[lesson.id]).first
    lesson.update!(matn_item: other_matn)

    run

    expect(lesson.reload.matn_item).to eq(other_matn)
  end

  it "writes nothing in a dry run and reports the counts" do
    output = run(dry_run: "1")

    expect(program.program_items.where.not(matn_item_id: nil)).to be_empty
    expect(output).to include("DRY RUN", "linked 7 lesson items")
  end

  it "reports a lesson that has no program item" do
    TelegramImportRecord.find_by(source: source, external_id: "item:message:#{manifest['texts'].last['lessons'].last['message_id']}").destroy!

    expect(run).to include("usul_sitta: linked 2, already linked 0, not found 1")
  end
end
