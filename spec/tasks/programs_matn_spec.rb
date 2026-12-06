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

RSpec.describe "programs:apply_matn_pages", type: :task do
  before :all do
    Rake.application.rake_require "tasks/programs_matn"
    Rake::Task.define_task(:environment)
  end

  let(:task) { Rake::Task["programs:apply_matn_pages"] }
  let(:source) { "t.me/example" }
  let(:program) { create(:program) }
  let(:dir) { Pathname(Dir.mktmpdir("matn_pages", Rails.root.join("tmp"))) }
  let(:csv_path) { dir.join("matn_pages.csv").to_s }

  let!(:matn) { create(:program_item, :book, program: program, position: 1) }
  let!(:other_matn) { create(:program_item, :book, program: program, position: 10) }
  let!(:lesson1) { create(:program_item, program: program, position: 2, matn_item_id: matn.id) }
  let!(:transcript) { create(:program_item, :book, program: program, position: 3, hidden: true) }
  let!(:lesson2) { create(:program_item, program: program, position: 4, matn_item_id: matn.id) }
  let!(:lesson3) { create(:program_item, program: program, position: 5, matn_item_id: matn.id, matn_page: 7) }
  let!(:other_lesson) { create(:program_item, program: program, position: 11, matn_item_id: other_matn.id) }

  before do
    task.reenable
    { 100 => matn, 101 => lesson1, 102 => transcript, 103 => lesson2, 104 => lesson3, 200 => other_matn, 201 => other_lesson }
      .each { |message_id, item| TelegramImportRecord.create!(source: source, external_id: "item:message:#{message_id}", record: item, outcome: "created") }
    dir.join("manifest.json").write({
      "source" => source,
      "texts" => [
        { "key" => "one", "matn" => { "message_id" => 100 },
          "lessons" => [ { "n" => 1, "message_id" => 101 }, { "n" => 2, "message_id" => 103 }, { "n" => 3, "message_id" => 104 } ],
          "transcripts" => [ { "message_id" => 102 } ] },
        { "key" => "two", "matn" => { "message_id" => 200 }, "lessons" => [ { "n" => 1, "message_id" => 201 } ], "transcripts" => [] }
      ]
    }.to_json)
    write_csv([ "one", 1, 9, "yes" ], [ "one", 2, 13, "yes" ], [ "one", 3, 15, "yes" ], [ "two", 1, 4, "yes" ])
  end

  after { FileUtils.rm_rf(dir) }

  def write_csv(*rows)
    File.write(csv_path, ([ "text_key,n,page,verified" ] + rows.map { _1.join(",") }).join("\n") + "\n")
  end

  def run_task(env = {})
    env = { "DRY_RUN" => "0" }.merge(env)
    saved = env.keys.index_with { ENV[_1] }
    ENV.update(env)
    out = StringIO.new
    $stdout = out
    task.invoke(csv_path)
    out.string
  ensure
    $stdout = STDOUT
    ENV.update(saved)
    task.reenable
  end

  def snapshot
    ProgramItem.order(:id).map { _1.attributes.except("matn_page", "updated_at") }
  end

  it "sets matn_page on lesson items that have none and leaves existing pages alone" do
    before = snapshot
    completions = LessonCompletion.count

    output = run_task

    expect([ lesson1, lesson2, lesson3, other_lesson ].map { _1.reload.matn_page }).to eq([ 9, 13, 7, 4 ])
    expect([ matn, other_matn, transcript ].map { _1.reload.matn_page }).to all(be_nil)
    expect(snapshot).to eq(before)
    expect(LessonCompletion.count).to eq(completions)
    expect(output).to include("one: 2 set, 1 kept").and include("two: 1 set")
  end

  it "overwrites existing pages with FORCE=1" do
    run_task("FORCE" => "1")

    expect(lesson3.reload.matn_page).to eq(15)
  end

  it "is idempotent" do
    run_task
    expect { run_task }.not_to(change { ProgramItem.order(:id).map(&:attributes) })
  end

  it "writes nothing unless DRY_RUN=0 but prints the counts" do
    output = run_task("DRY_RUN" => nil)

    expect(lesson1.reload.matn_page).to be_nil
    expect(output).to include("one: 2 set, 1 kept").and include("dry run")
  end

  it "skips rows not marked verified" do
    write_csv([ "one", 1, 9, "no" ], [ "one", 2, 13, "" ])

    output = run_task

    expect([ lesson1, lesson2 ].map { _1.reload.matn_page }).to eq([ nil, nil ])
    expect(output).to include("2 unverified")
  end

  it "skips a lesson whose matn link is not the text's matn" do
    lesson1.update_columns(matn_item_id: other_matn.id)

    output = run_task

    expect(lesson1.reload.matn_page).to be_nil
    expect(output).to include("1 not linked to its matn")
  end

  it "refuses, writing nothing, when a row names an unknown lesson" do
    write_csv([ "one", 1, 9, "yes" ], [ "one", 99, 13, "yes" ])

    expect { expect { run_task }.to raise_error(SystemExit) }.to output(/no lesson 99/).to_stderr
    expect(lesson1.reload.matn_page).to be_nil
  end

  it "refuses, writing nothing, when a page is not a number" do
    write_csv([ "one", 1, 9, "yes" ], [ "one", 2, "", "yes" ])

    expect { expect { run_task }.to raise_error(SystemExit) }.to output(/page nil is not a number/).to_stderr
    expect(lesson1.reload.matn_page).to be_nil
  end
end
