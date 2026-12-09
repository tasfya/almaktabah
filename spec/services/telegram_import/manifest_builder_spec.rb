require "rails_helper"

RSpec.describe TelegramImport::ManifestBuilder do
  let(:config_path) { file_fixture("telegram_import/config.yml").to_s }
  let(:manifest) do
    described_class.new(export_path: file_fixture("telegram_import/export_sample.json").to_s,
                        schedule_path: file_fixture("telegram_import/schedule_sample.txt").to_s,
                        config_path: config_path).call
  end
  let(:texts) { manifest["texts"].index_by { _1["key"] } }
  let(:exams) { manifest["schedule"].select { _1["kind"] == "exam" } }

  it "takes the current-cycle triplet and falls back to the previous cycle for a missing lesson" do
    expect(texts["qawaid"]["lessons"].map { _1["message_id"] }).to eq([ 107, 110, 113 ])
    expect(texts["usul_sitta"]["lessons"].map { _1["message_id"] }).to eq([ 118, 121, 63 ])
  end

  it "records each lesson's audio message, cleaned title and video id" do
    expect(texts["usul_sitta"]["lessons"].first).to include(
      "n" => 1, "audio_message_id" => 119, "audio_file" => "001.mp3",
      "video_id" => "BBBBBBBBBB1", "title" => "شرح الأصول الستة (1)", "posted_on" => "2025-11-15"
    )
  end

  it "normalises every YouTube form to a video id" do
    expect(texts["qawaid"]["lessons"].map { _1["video_id"] }).to eq(%w[AAAAAAAAAA1 AAAAAAAAAA2 AAAAAAAAAA3])
  end

  it "picks the matn and the transcripts with their lesson ranges" do
    expect(texts["qawaid"]["matn"]).to eq("message_id" => 106, "file" => "متن القواعد الأربع.pdf", "title" => "متن القواعد الأربع")
    expect(texts["qawaid"]["transcripts"]).to eq([
      { "message_id" => 116, "file" => "شرح القواعد الأربع.pdf", "title" => "تفريغ شرح القواعد الأربع", "from" => 1, "to" => 3 }
    ])
  end

  it "fills uncovered transcript ranges from the previous cycle, applying title overrides" do
    expect(texts["usul_sitta"]["transcripts"].map { _1.slice("message_id", "title", "from", "to") }).to eq([
      { "message_id" => 125, "title" => "تفريغ شرح الأصول الستة من الدرس 1 إلى 2", "from" => 1, "to" => 2 },
      { "message_id" => 66, "title" => "تفريغ شرح الأصول الستة الدرس 3", "from" => 3, "to" => 3 }
    ])
  end

  it "uses the announced exam window and keeps the PDF's for reference" do
    expect(exams.first).to include(
      "index" => 1, "title" => "اختبار واجبنا نحو ما أمرنا الله به، القواعد الأربع، الأصول الستة",
      "after" => { "text_key" => "usul_sitta", "n" => 3 }, "window_source" => "announced",
      "opens_at" => "2025-11-19T12:03:00+03:00", "closes_at" => "2025-11-25T22:00:00+03:00",
      "pdf_opens_on" => "2025-11-19", "pdf_closes_on" => "2025-11-21", "announcement_message_id" => 124
    )
  end

  it "falls back to the PDF window, 00:00 → 22:00 Riyadh, for an exam not announced yet" do
    expect(exams.last).to include("window_source" => "pdf", "title" => "اختبار الأصول الستة: من الدرس 1 إلى 3",
                                  "opens_at" => "2026-01-05T00:00:00+03:00", "closes_at" => "2026-01-08T22:00:00+03:00")
  end

  it "never puts a form link in the manifest" do
    expect(JSON.dump(manifest)).not_to include("docs.google.com")
  end

  it "drops a schedule row without a recording and warns" do
    expect(manifest["schedule"]).not_to include(a_hash_including("text_key" => "qawaid", "n" => 4))
    expect(manifest["warnings"]).to eq([ "schedule row qawaid 4 (2026-01-03) has no recording; dropped" ])
  end

  context "with an edited export" do
    let(:export) { JSON.parse(file_fixture("telegram_import/export_sample.json").read) }
    let(:export_path) { Rails.root.join("tmp/telegram_import_export_#{Process.pid}.json").to_s }
    let(:manifest) do
      File.write(export_path, JSON.dump(export))
      described_class.new(export_path: export_path, schedule_path: file_fixture("telegram_import/schedule_sample.txt").to_s,
                          config_path: config_path).call
    end

    after { FileUtils.rm_f(export_path) }

    it "never gives a caption without files the next lesson's audio and link" do
      export["messages"].reject! { [ 111, 112 ].include?(_1["id"]) }
      export["messages"].each { _1["id"] -= 2 if (113..115).cover?(_1["id"]) }

      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: qawaid 2")
    end

    it "reads «العاشرة ليلا» in an exam post as closing at 22:00" do
      post = export["messages"].find { _1["id"] == 124 }
      post["text"] = post["text"].sub("العاشرة مساء", "العاشرة ليلا")

      expect(exams.first).to include("window_source" => "announced", "closes_at" => "2025-11-25T22:00:00+03:00")
    end

    it "raises when an exam post closes at another hour" do
      post = export["messages"].find { _1["id"] == 124 }
      post["text"] = post["text"].sub("العاشرة مساء", "التاسعة مساء")

      expect { manifest }.to raise_error(described_class::Error, /exam post 124 does not close at 22:00/)
    end

    it "raises when an exam post does not open on the PDF's date" do
      export["messages"].find { _1["id"] == 124 }["date"] = Time.new(2025, 11, 26, 12, 0, 0, "+03:00").to_i

      expect { manifest }.to raise_error(described_class::Error, /exam 1: .* from 2025-11-19 but post 124 .* on 2025-11-26/)
    end
  end

  context "with a channel's own config switches" do
    let(:export) { JSON.parse(file_fixture("telegram_import/export_sample.json").read) }
    let(:config) { YAML.load_file(file_fixture("telegram_import/config.yml")) }
    let(:export_path) { Rails.root.join("tmp/telegram_import_export_#{Process.pid}.json").to_s }
    let(:config_path) { Rails.root.join("tmp/telegram_import_config_#{Process.pid}_#{SecureRandom.hex(4)}.yml").to_s }
    let(:manifest) do
      File.write(export_path, JSON.dump(export))
      File.write(config_path, config.to_yaml)
      described_class.new(export_path: export_path, schedule_path: file_fixture("telegram_import/schedule_sample.txt").to_s,
                          config_path: config_path).call
    end

    def message(id) = export["messages"].find { _1["id"] == id }

    after { FileUtils.rm_f([ export_path, config_path ]) }

    it "reads lesson captions matching lesson_caption" do
      message(107)["text"] = "تفسير القواعد الأربع ( 1 )"
      expect { manifest }.to raise_error(described_class::Error, /qawaid 1/)

      config["lesson_caption"] = '\A(شرح|تفسير)'
      expect(texts["qawaid"]["lessons"].first).to include("message_id" => 107, "title" => "تفسير القواعد الأربع ( 1 )")
    end

    it "tightens «( 1 )» to «(1)» only with tight_lesson_numbers" do
      message(107)["text"] = "شرح القواعد الأربع ( 1 )"
      config["tight_lesson_numbers"] = true

      expect(texts["qawaid"]["lessons"].first["title"]).to eq("شرح القواعد الأربع (1)")
    end

    it "numbers a lesson by its parenthesised number and joins a two-line caption into one title" do
      message(107)["text"] = "شرح القواعد الأربع (1)\nمن قوله: الأولى 21-12-1435"

      expect(texts["qawaid"]["lessons"].first).to include("n" => 1, "title" => "شرح القواعد الأربع (1) من قوله: الأولى 21-12-1435")
    end

    it "takes a lesson's MP3 and video id from lesson_overrides when they are posted out of order" do
      message(110).merge!("text" => "", "file" => "002.mp3")
      message(111).merge!("text" => "شرح القواعد الأربع (2)", "file" => "")
      message(112)["text"] = "انتهى الدرس"
      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: qawaid 2")

      config["lesson_overrides"] = { 111 => { "audio_message_id" => 110, "video_id" => "AAAAAAAAAA9" } }
      expect(texts["qawaid"]["lessons"].second).to include(
        "n" => 2, "message_id" => 111, "audio_message_id" => 110, "audio_file" => "002.mp3", "video_id" => "AAAAAAAAAA9"
      )
    end

    it "reads an MP3 that carries its own lesson caption when lesson_overrides names it as its own audio" do
      message(110).merge!("text" => "شرح القواعد الأربع (2)", "file" => "002.mp3")
      message(111).merge!("text" => "", "file" => "")
      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: qawaid 2")

      config["lesson_overrides"] = { 110 => { "audio_message_id" => 110 } }
      expect(texts["qawaid"]["lessons"].second).to include(
        "n" => 2, "message_id" => 110, "audio_message_id" => 110, "audio_file" => "002.mp3", "video_id" => "AAAAAAAAAA2"
      )
    end

    it "reads a caption of 150 characters or more only when lesson_overrides names it" do
      message(110)["text"] = "شرح القواعد الأربع (2)\n#{'من قوله ' * 20}"
      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: qawaid 2")

      config["lesson_overrides"] = { 110 => {} }
      expect(texts["qawaid"]["lessons"].second).to include("n" => 2, "message_id" => 110, "audio_message_id" => 111)
    end

    it "leaves the channel out of the manifest when the config names none" do
      expect(manifest).not_to have_key("channel")
    end

    it "carries the channel into the manifest beside its own source" do
      config.merge!("source" => "t.me/fixture_channel#seasonal", "channel" => "t.me/fixture_channel")
      expect(manifest).to include("source" => "t.me/fixture_channel#seasonal", "channel" => "t.me/fixture_channel")
    end

    it "raises when a lesson_overrides key is not a lesson caption" do
      config["lesson_overrides"] = { 108 => { "video_id" => "AAAAAAAAAA9" } }

      expect { manifest }.to raise_error(described_class::Error, "lesson_overrides 108: not a lesson caption")
    end

    it "raises when a lesson_overrides audio is not an MP3" do
      config["lesson_overrides"] = { 110 => { "audio_message_id" => 112 } }

      expect { manifest }.to raise_error(described_class::Error, "lesson_overrides audio 112 is not an MP3")
    end

    it "takes a captionless matn named by matn_message_id, and none for matn: false" do
      message(106).merge!("text" => "", "file" => "القواعد الأربع.pdf")
      config["texts"][1]["matn_message_id"] = 106
      config["texts"][0]["matn"] = false

      expect(texts["qawaid"]["matn"]).to eq("message_id" => 106, "file" => "القواعد الأربع.pdf", "title" => "القواعد الأربع")
      expect(texts["wajibuna"]["matn"]).to be_nil
    end

    it "gives the PDFs named in existing_books their library Book id" do
      config["existing_books"] = { 106 => 92, 116 => 93 }

      expect(texts["qawaid"]["matn"]).to include("message_id" => 106, "book_id" => 92)
      expect(texts["qawaid"]["transcripts"].first).to include("message_id" => 116, "book_id" => 93)
      expect(texts["usul_sitta"]["matn"]).not_to have_key("book_id")
    end

    it "raises when an existing_books key is not a matn or transcript of the manifest" do
      config["existing_books"] = { 101 => 92 }

      expect { manifest }.to raise_error(described_class::Error, "existing_books 101: not a matn or transcript of the manifest")
    end

    it "ignores the PDFs in skip_messages" do
      config["skip_messages"] = [ 116 ]

      expect(texts["qawaid"]["transcripts"]).to eq([])
    end

    it "keeps messages after cycle_end_message_id out of the current cycle" do
      config["cycle_end_message_id"] = 116

      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: usul_sitta 1, usul_sitta 2")
    end

    it "accepts an exam post up to exam_date_tolerance_days from the PDF's date" do
      message(124)["date"] += 1.day.to_i
      config["exam_date_tolerance_days"] = 1

      expect(exams.first).to include("opens_at" => "2025-11-20T12:03:00+03:00")
    end

    it "ignores a PDF named neither «تفريغ» nor «شرح» by default" do
      message(116).merge!("text" => "تعليق على القواعد الأربع", "file" => "تعليق على القواعد الأربع.pdf")

      expect(texts["qawaid"]["transcripts"]).to eq([])
    end

    it "classes a PDF as a transcript when its caption or name matches transcript_caption" do
      message(116).merge!("text" => "تعليق على القواعد الأربع", "file" => "تعليق على القواعد الأربع.pdf")
      config["transcript_caption"] = 'تفريغ|\Aتعليق على'

      expect(texts["qawaid"]["transcripts"].map { _1.slice("message_id", "title") })
        .to eq([ { "message_id" => 116, "title" => "تفريغ تعليق على القواعد الأربع" } ])
    end

    it "matches an anchored transcript_caption on the file name of a PDF without a caption" do
      message(116).merge!("text" => "", "file" => "تعليق على القواعد الأربع.pdf")
      config["transcript_caption"] = '\Aتعليق على'

      expect(texts["qawaid"]["transcripts"].map { _1["message_id"] }).to eq([ 116 ])
    end

    it "pairs later exam posts with their own rows past the missing_exam_posts" do
      message(124).merge!("text" => message(124)["text"].sub(/\A.*$/, "اختبار الأصول الستة من الدرس 1 إلى 3:"),
                          "date" => Time.new(2026, 1, 5, 12, 0, 0, "+03:00").to_i)
      expect { manifest }.to raise_error(described_class::Error, /exam 1: /)

      config["missing_exam_posts"] = [ 1 ]
      expect(exams.map { _1.slice("index", "window_source", "announcement_message_id") }).to eq([
        { "index" => 1, "window_source" => "pdf", "announcement_message_id" => nil },
        { "index" => 2, "window_source" => "announced", "announcement_message_id" => 124 }
      ])
    end

    it "passes per-text matn authors through" do
      config["texts"][1]["matn_author_id"] = 117
      config["texts"][2]["matn_author_name"] = "مؤلف آخر"

      expect(texts["qawaid"]).to include("matn_author_id" => 117)
      expect(texts["usul_sitta"]).to include("matn_author_name" => "مؤلف آخر")
    end
  end

  context "when a text has fewer recordings than expected" do
    let(:config_path) do
      config = YAML.load_file(file_fixture("telegram_import/config.yml"))
      config["texts"][1]["expected_lessons"] = 5
      Rails.root.join("tmp/telegram_import_config_#{Process.pid}_#{SecureRandom.hex(4)}.yml").tap { File.write(_1, config.to_yaml) }.to_s
    end

    after { FileUtils.rm_f(config_path) }

    it "raises and names the missing lessons" do
      expect { manifest }.to raise_error(described_class::Error, "no complete recording for: qawaid 4, qawaid 5")
    end
  end
end
