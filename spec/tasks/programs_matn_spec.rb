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

RSpec.describe "programs:render_matn_pages", type: :task do
  before :all do
    Rake.application.rake_require "tasks/programs_matn"
    Rake::Task.define_task(:environment)
  end

  let(:task) { Rake::Task["programs:render_matn_pages"] }
  let(:program) { create(:program) }
  let!(:matn) { create(:program_item, :book, program: program).book }
  let!(:transcript) { create(:program_item, :book, program: program, hidden: true).book }

  before { task.reenable }

  after { ENV.delete("DRY_RUN") }

  it "renders the program's matn and never a hidden book" do
    ENV["DRY_RUN"] = "0"
    output = capture_stdout { task.invoke(program.id.to_s) }

    expect(matn.page_count).to eq(1)
    expect(transcript.page_count).to eq(0)
    expect(output).to include("1 books, 1 pages rendered")
    expect(output).not_to include(transcript.title)
  end

  it "lists the matn without writing anything unless DRY_RUN=0" do
    output = capture_stdout { task.invoke(program.id.to_s) }

    expect(BookPage.count).to eq(0)
    expect(output).to include("#{matn.title}\tpdf pages: 1\trendered: 0")
    expect(output).not_to include(transcript.title)
  end

  def capture_stdout
    original_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original_stdout
  end
end

RSpec.describe "programs:name_matn", type: :task do
  let!(:scholar) { create(:scholar) }
  let(:manifest) { telegram_fixture_manifest(scholar: scholar) }
  let(:files_dir) { telegram_fixture_files(manifest) }
  let(:manifest_path) { files_dir.join("manifest.json").to_s }
  let(:source) { "t.me/fixture_channel" }
  let(:task) { Rake::Task["programs:name_matn"] }

  before :all do
    Rake.application.rake_require "tasks/programs_matn"
    Rake::Task.define_task(:environment)
  end

  before do
    TelegramImport::LibraryImporter.new(manifest: manifest, files_dir: files_dir, dry_run: false, io: StringIO.new).call
    TelegramImport::ProgramBuilder.new(manifest: manifest, dry_run: false, io: StringIO.new).call
    File.write(manifest_path, JSON.generate(manifest))
    program.program_items.update_all(title_override: nil)
    task.reenable
  end

  after { FileUtils.rm_rf(files_dir) }

  def program = TelegramImportRecord.lookup(source, "program")
  def matn_item(text) = TelegramImportRecord.lookup(source, "item:message:#{text['matn']['message_id']}")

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
    ProgramItem.order(:id).map { _1.attributes.except("title_override", "updated_at") }
  end

  it "names each matn item by its text's short title and changes nothing else" do
    before = other_attributes

    output = run

    manifest["texts"].each { expect(matn_item(_1).display_title).to eq(_1["title"]) }
    expect(program.program_items.where.not(title_override: nil).count).to eq(manifest["texts"].size)
    expect(other_attributes).to eq(before)
    expect(output).to include("named #{manifest['texts'].size} matn items")
  end

  it "keeps a title an admin already wrote" do
    text = manifest["texts"].first
    matn_item(text).update!(title_override: "عنوان المشرف")

    expect(run).to include("named #{manifest['texts'].size - 1} matn items")
    expect(matn_item(text).reload.title_override).to eq("عنوان المشرف")
  end

  it "writes nothing in a dry run" do
    output = run(dry_run: "1")

    expect(program.program_items.where.not(title_override: nil)).to be_empty
    expect(output).to include("DRY RUN", "named #{manifest['texts'].size} matn items")
  end
end
