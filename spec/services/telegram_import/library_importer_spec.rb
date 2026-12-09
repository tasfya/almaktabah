require "rails_helper"

RSpec.describe TelegramImport::LibraryImporter do
  include ActiveJob::TestHelper

  let!(:scholar) { create(:scholar, full_name: "عبد الرزاق البدر") }
  let(:manifest) { telegram_fixture_manifest(scholar: scholar) }
  let(:files_dir) { telegram_fixture_files(manifest) }
  let(:io) { StringIO.new }

  after { FileUtils.rm_rf(files_dir) }

  def import(dry_run: false, only: nil, dir: files_dir)
    described_class.new(manifest: manifest, files_dir: dir, only: only, dry_run: dry_run, io: io).call
  end

  def counts
    [ Lesson, Series, Book, Scholar, TelegramImportRecord, ActiveStorage::Blob, DomainAssignment ]
      .to_h { [ _1.name, _1.unscoped.count ] }
  end

  def created(klass)
    TelegramImportRecord.created_records.where(record_type: klass.name).map(&:record)
  end

  it "creates unpublished series, lessons and books, each with a mapping row" do
    report = import

    expect(report.created).to eq("Series" => 3, "Lesson" => 7, "Book" => 6, "Scholar" => 1)
    expect(created(Series).map(&:title)).to contain_exactly(
      "شرح رسالة واجبنا — برنامج", "شرح القواعد الأربع — برنامج", "شرح الأصول الستة — برنامج"
    )
    expect(created(Series) + created(Lesson) + created(Book) + created(Scholar)).to all(have_attributes(published: false))
    expect(TelegramImportRecord.count).to eq(17)

    lesson = TelegramImportRecord.lookup("t.me/fixture_channel", "message:110")
    expect(lesson).to have_attributes(title: "شرح القواعد الأربع (2)", position: 2,
                                      youtube_url: "https://www.youtube.com/watch?v=AAAAAAAAAA2",
                                      source_url: "https://t.me/fixture_channel/110")
    expect(lesson.series.title).to eq("شرح القواعد الأربع — برنامج")
  end

  it "keys records by source and links lessons to the channel when the manifest names one" do
    manifest.merge!("source" => "t.me/fixture_channel#seasonal", "channel" => "t.me/fixture_channel")
    import

    lesson = TelegramImportRecord.lookup("t.me/fixture_channel#seasonal", "message:110")
    expect(lesson.source_url).to eq("https://t.me/fixture_channel/110")
    expect(TelegramImportRecord.where(source: "t.me/fixture_channel")).to be_empty
  end

  it "attaches audio and the PDFs and enqueues the audio optimization" do
    expect { import }.to have_enqueued_job(AudioOptimizationJob).exactly(7).times

    expect(created(Lesson).map { _1.audio.filename.to_s }).to include("001.mp3", "003.mp3")
    expect(created(Book)).to all(satisfy { _1.file.attached? })
  end

  it "gives matn books the new unpublished matn author and transcripts the scholar" do
    import

    author = TelegramImportRecord.lookup("t.me/fixture_channel", "scholar:matn_author")
    expect(author).to have_attributes(full_name: "محمد بن عبد الوهاب", published: false)
    expect(Book.find_by(title: "متن القواعد الأربع").scholar).to eq(author)
    expect(Book.find_by(title: "تفريغ شرح القواعد الأربع").scholar).to eq(scholar)
  end

  context "when texts name their own matn authors or have no matn" do
    let!(:existing_author) { create(:scholar, full_name: "مؤلف موجود") }
    let(:manifest) do
      telegram_fixture_manifest(scholar: scholar).tap do |manifest|
        manifest["texts"][0]["matn"] = nil
        manifest["texts"][1]["matn_author_id"] = existing_author.id
        manifest["texts"][2]["matn_author_name"] = "مؤلف جديد"
      end
    end

    it "uses the existing author, creates the named one once, and imports no matn for the text without one" do
      report = import

      expect(report.created).to include("Book" => 5, "Scholar" => 1)
      expect(Book.find_by(title: "متن القواعد الأربع").scholar).to eq(existing_author)
      created_author = TelegramImportRecord.lookup("t.me/fixture_channel", "scholar:matn_author:مؤلف جديد")
      expect(created_author).to have_attributes(full_name: "مؤلف جديد", published: false)
      expect(Book.find_by(title: "متن الأصول الستة").scholar).to eq(created_author)
      expect(import.created.values.sum).to eq(0)
    end

    it "refuses a text with a matn but no author before writing" do
      manifest.delete("matn_author_name")
      manifest["texts"][2].delete("matn_author_name")

      expect { import }.to raise_error(TelegramImport::PreflightError, /usul_sitta has a matn but no matn author/)
      expect(Lesson.count).to eq(0)
    end

    it "refuses an unknown matn author id before writing" do
      manifest["texts"][1]["matn_author_id"] = 0

      expect { import }.to raise_error(TelegramImport::PreflightError, /matn author 0 of qawaid not found/)
      expect(Lesson.count).to eq(0)
    end
  end

  it "creates nothing on a second run" do
    import
    before = counts

    report = import

    expect(report.created.values.sum).to eq(0)
    expect(report.skipped).to eq("Lesson" => 7, "Book" => 6)
    expect(counts).to eq(before)
  end

  context "when a lesson with the same video already exists in another URL form" do
    let!(:existing) { create(:lesson, youtube_url: "https://www.youtube.com/live/w2c1tFJKqVg?si=x") }

    it "links it, leaves it unchanged and creates no series for its text" do
      attributes = existing.reload.attributes

      report = import

      expect(report.linked).to eq("Lesson" => 1)
      expect(existing.reload.attributes).to eq(attributes)
      expect(TelegramImportRecord.find_by(external_id: "message:103")).to have_attributes(record: existing, outcome: "linked")
      expect(Series.where(title: "شرح رسالة واجبنا — برنامج")).to be_empty
      expect(Lesson.unscoped.where("youtube_url LIKE ?", "%w2c1tFJKqVg%").count).to eq(1)
    end
  end

  context "when manifest entries name existing books by book_id" do
    let!(:existing_matn) { create(:book, title: "متن القواعد الأربع", published: true) }
    let!(:existing_transcript) { create(:book, title: "تفريغ شرح القواعد الأربع", published: false) }
    let(:files_dir) { telegram_fixture_files(manifest, skip: [ 106, 116 ]) }

    before do
      qawaid = manifest["texts"][1]
      qawaid["matn"]["book_id"] = existing_matn.id
      qawaid["transcripts"].first["book_id"] = existing_transcript.id
    end

    it "links them without a file, leaves them unchanged and creates nothing on a second run" do
      attributes = [ existing_matn, existing_transcript ].map { _1.reload.attributes }

      report = import

      expect(report.linked).to eq("Book" => 2)
      expect(report.created).to include("Book" => 4)
      expect(TelegramImportRecord.find_by(external_id: "message:106")).to have_attributes(record: existing_matn, outcome: "linked")
      expect(TelegramImportRecord.find_by(external_id: "message:116")).to have_attributes(record: existing_transcript, outcome: "linked")
      expect([ existing_matn, existing_transcript ].map { _1.reload.attributes }).to eq(attributes)
      expect(import.created.values.sum).to eq(0)
    end

    it "needs no matn author for a linked matn and creates none" do
      manifest["matn_author_name"] = nil
      manifest["texts"].each { _1["matn"] = nil unless _1["key"] == "qawaid" }

      report = import

      expect(report.linked).to eq("Book" => 2)
      expect(report.created).not_to have_key("Scholar")
    end

    it "refuses a book_id that does not exist before writing" do
      manifest["texts"][1]["matn"]["book_id"] = Book.maximum(:id) + 1
      before = counts

      expect { import }.to raise_error(TelegramImport::PreflightError, /existing book \d+ for message:106 not found/)
      expect(counts).to eq(before)
    end
  end

  context "when the existing lesson's video id contains an underscore" do
    let!(:existing) { create(:lesson, youtube_url: "https://www.youtube.com/live/AA_AAAAAAA1") }

    before { manifest["texts"][1]["lessons"][0]["video_id"] = "AA_AAAAAAA1" }

    it "links it instead of creating a duplicate" do
      report = import

      expect(report.linked).to eq("Lesson" => 1)
      expect(TelegramImportRecord.find_by(external_id: "message:107").record).to eq(existing)
    end
  end

  it "stores each file on the service its attachment is configured for" do
    import

    expect(created(Lesson).map { _1.audio.blob.service_name }.uniq)
      .to eq([ Lesson.attachment_reflections["audio"].options[:service_name].to_s ])
    expect(created(Book).map { _1.file.blob.service_name }.uniq)
      .to eq([ Book.attachment_reflections["file"].options[:service_name].to_s ])
  end

  it "skips a lesson whose original audio was purged after final_audio was made" do
    import
    lesson = TelegramImportRecord.lookup("t.me/fixture_channel", "message:107")
    lesson.final_audio.attach(io: Rails.root.join("spec/files/audio.mp3").open, filename: "1.mp3")
    lesson.audio.purge
    blobs = ActiveStorage::Blob.count

    report = import

    expect(report.completed).to eq({})
    expect(lesson.reload.audio).not_to be_attached
    expect(ActiveStorage::Blob.count).to eq(blobs)
  end

  it "does not re-upload the original when only final_audio's object is missing" do
    import
    lesson = TelegramImportRecord.lookup("t.me/fixture_channel", "message:107")
    lesson.final_audio.attach(io: Rails.root.join("spec/files/audio.mp3").open, filename: "1.mp3")
    lesson.final_audio.blob.service.delete(lesson.final_audio.blob.key)
    original = lesson.audio.blob

    report = import

    expect(report.completed).to eq({})
    expect(lesson.reload.audio.blob).to eq(original)
  end

  it "has the audio stored before the optimization job can be enqueued" do
    stored_when_enqueued = []
    allow(AudioOptimizationJob).to receive(:perform_later) do |lesson|
      stored_when_enqueued << lesson.audio.blob.service.exist?(lesson.audio.blob.key)
    end

    import

    expect(stored_when_enqueued).to eq([ true ] * 7)
  end

  it "re-uploads a file whose attachment exists but whose object is missing" do
    import
    book = TelegramImportRecord.lookup("t.me/fixture_channel", "message:106")
    book.file.blob.service.delete(book.file.blob.key)

    report = import

    expect(report.completed).to eq("Book" => 1)
    expect(book.reload.file.blob.service.exist?(book.file.blob.key)).to be(true)
  end

  it "reports a mapping whose lesson or book was deleted, and skips it" do
    import
    TelegramImportRecord.lookup("t.me/fixture_channel", "message:113").destroy!

    report = import

    expect(report.warnings).to include("message:113 maps to a deleted Lesson; skipped")
    expect(report.created.values.sum).to eq(0)
  end

  it "refuses to run when a mapped series was deleted" do
    import
    series = TelegramImportRecord.lookup("t.me/fixture_channel", "series:qawaid")
    series.lessons.each(&:destroy!)
    series.destroy!

    expect { import }.to raise_error(TelegramImport::PreflightError, /series:qawaid maps to a deleted record/)
  end

  it "never changes a record it did not create" do
    untouched = [ scholar, create(:book), create(:lesson) ].map(&:reload)
    snapshot = untouched.map(&:attributes)

    import

    expect(untouched.map { _1.reload.attributes }).to eq(snapshot)
  end

  it "aborts before any write when a series title is already used by the scholar" do
    create(:series, scholar: scholar, title: "شرح القواعد الأربع — برنامج")
    before = counts

    expect { import }.to raise_error(TelegramImport::PreflightError, /series title already used by this scholar: شرح القواعد الأربع — برنامج/)
    expect(counts).to eq(before)
  end

  it "aborts before any write when a book title already exists" do
    create(:book, title: "متن الأصول الستة")
    before = counts

    expect { import }.to raise_error(TelegramImport::PreflightError, /book title already exists: متن الأصول الستة/)
    expect(counts).to eq(before)
  end

  it "aborts before any write when a file is missing" do
    dir = telegram_fixture_files(manifest, skip: [ 111 ])
    before = counts

    expect { import(dir: dir) }.to raise_error(TelegramImport::PreflightError, /file missing: 111_002\.mp3/)
    expect(counts).to eq(before)
  ensure
    FileUtils.rm_rf(dir)
  end

  it "attaches the missing audio of a lesson it created in an interrupted run" do
    import
    lesson = TelegramImportRecord.lookup("t.me/fixture_channel", "message:107")
    lesson.audio.purge

    report = import

    expect(report.completed).to eq("Lesson" => 1)
    expect(lesson.reload.audio).to be_attached
    expect(report.created.values.sum).to eq(0)
  end

  it "aborts before any write when audio keys already exist under a new series title" do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new("x"), filename: "1.mp3",
                                           key: "all-audios/#{scholar.full_name}/series/شرح الأصول الستة — برنامج/1.mp3")
    before = counts

    expect { import }.to raise_error(TelegramImport::PreflightError, /audio keys already exist for series title: شرح الأصول الستة — برنامج/)
    expect(counts).to eq(before)
  end

  it "ignores a partial download whose name differs from the manifest's" do
    dir = telegram_fixture_files(manifest, skip: [ 111 ])
    FileUtils.cp(Rails.root.join("spec/files/audio.mp3"), dir.join("111_002.mp3.tmp"))

    expect { import(dir: dir) }.to raise_error(TelegramImport::PreflightError, /file missing: 111_002\.mp3/)
  ensure
    FileUtils.rm_rf(dir)
  end

  it "requires FILES_DIR for a real run" do
    expect { import(dir: nil) }.to raise_error(TelegramImport::PreflightError, /FILES_DIR is required/)
  end

  it "reports missing files in a dry run that has FILES_DIR, and writes nothing" do
    dir = telegram_fixture_files(manifest, skip: [ 106 ])
    before = counts

    expect { import(dry_run: true, dir: dir) }.to raise_error(TelegramImport::PreflightError, /file missing: 106_/)
    expect(counts).to eq(before)
  ensure
    FileUtils.rm_rf(dir)
  end

  it "attaches the missing file of a book it created in an interrupted run" do
    import
    book = TelegramImportRecord.lookup("t.me/fixture_channel", "message:106")
    book.file.purge

    report = import

    expect(report.completed).to eq("Book" => 1)
    expect(book.reload.file).to be_attached
  end

  it "writes, uploads and enqueues nothing in a dry run, and reports the same plan" do
    before = counts

    report = nil
    expect { report = import(dry_run: true, dir: nil) }.not_to have_enqueued_job
    expect(counts).to eq(before)
    expect(report.created).to eq("Series" => 3, "Lesson" => 7, "Book" => 6, "Scholar" => 1)
    expect(io.string).to start_with("DRY RUN")
  end

  it "imports only the selected texts" do
    report = import(only: %w[qawaid])

    expect(report.created).to eq("Series" => 1, "Lesson" => 3, "Book" => 2, "Scholar" => 1)
  end

  it "rejects an unknown text key" do
    expect { import(only: %w[nope]) }.to raise_error(TelegramImport::PreflightError, "unknown text keys: nope")
  end

  it "reports domains the after-save callback assigned" do
    create(:domain, is_default: true)

    report = import(only: %w[qawaid])

    expect(report.warnings).to include(a_string_matching(/Series \d+ was auto-assigned to domains/))
  end
end
