# frozen_string_literal: true

require "rails_helper"

RSpec.describe TranscriptCutter do
  let(:lecture) { create(:lecture, :with_final_audio) }

  def trimmed(split)
    lecture.final_audio.blob.update!(metadata: { "duration" => split, "trimmed_from_blob_id" => 1, "analyzed" => true })
  end

  def transcribe(segments, **extra)
    lecture.update_columns(transcription_json: {
      text: segments.map { _1[2] }.join(" "),
      segments: segments.map { |start, finish, text| { start:, end: finish, text: } },
      duration: segments.last[1], language: "ar", **extra
    }.to_json)
  end

  def transcription = JSON.parse(lecture.reload.transcription_json)

  it "drops what follows the split, and the second copy's opening timed just before it" do
    trimmed(20.0)
    transcribe([ [ 0, 9.5, "بسم الله الرحمن الرحيم" ], [ 9.5, 19.6, "الحمد لله رب العالمين" ],
                 [ 19.6, 29.6, "بسم الله الرحمن الرحيم" ], [ 29.6, 40, "الحمد لله رب العالمين" ] ], provider: "cohere")

    expect(described_class.call(lecture, dry_run: false).status).to eq(:cut)
    expect(transcription).to include("text" => "بسم الله الرحمن الرحيم الحمد لله رب العالمين", "duration" => 20.0,
                                     "provider" => "cohere", "language" => "ar")
    expect(transcription["segments"].map { _1["end"] }).to eq([ 9.5, 19.6 ])
  end

  it "clips the end of a straddling segment that lies mostly before the split" do
    trimmed(20.0)
    transcribe([ [ 0, 10, "أما بعد فإن" ], [ 10, 21, "خير الحديث كتاب الله" ], [ 21, 30, "أما بعد فإن" ], [ 30, 41, "خير الحديث كتاب الله" ] ])

    described_class.call(lecture, dry_run: false)
    expect(transcription["segments"].last).to eq("start" => 10, "end" => 20.0, "text" => "خير الحديث كتاب الله")
  end

  it "keeps the first copy's last words when their end runs into the silence past the split" do
    trimmed(20.0)
    transcribe([ [ 0, 10, "أما بعد فإن" ], [ 10, 17, "خير الحديث كتاب الله" ], [ 17, 23.5, "والسلام عليكم" ],
                 [ 24, 30, "أما بعد فإن" ], [ 30, 37, "خير الحديث كتاب الله" ], [ 37, 40, "والسلام عليكم" ] ])

    described_class.call(lecture, dry_run: false)
    expect(transcription["text"]).to eq("أما بعد فإن خير الحديث كتاب الله والسلام عليكم")
    expect(transcription["segments"].last).to include("start" => 17, "end" => 20.0)
  end

  it "drops the second copy's opening spelled a little differently, and keeps the last words run together with it" do
    trimmed(20.0)
    transcribe([ [ 0, 9, "قال ابن حزم في كتابه" ], [ 9, 18.5, "الإحكام في أصول الأحكام" ], [ 18.5, 21.5, "رحمه الله قال ابن حزن" ],
                 [ 21.5, 30, "في كتابه" ], [ 30, 40, "الإحكام في أصول الأحكام" ] ])

    described_class.call(lecture, dry_run: false)
    expect(transcription["segments"].last).to eq("start" => 18.5, "end" => 20.0, "text" => "رحمه الله")
    expect(transcription["text"]).to eq("قال ابن حزم في كتابه الإحكام في أصول الأحكام رحمه الله")
  end

  it "keeps a closing formula, or a closing word, that resembles the opening" do
    trimmed(20.0)
    transcribe([ [ 0, 9, "السلام عليكم ورحمة الله" ], [ 9, 17, "أما بعد فإن خير الحديث" ], [ 17, 23, "والسلام عليكم ورحمة الله وبركاته" ],
                 [ 23, 30, "السلام عليكم ورحمة الله" ], [ 30, 40, "أما بعد فإن خير الحديث" ] ])
    described_class.call(lecture, dry_run: false)
    expect(transcription["segments"].last).to include("text" => "والسلام عليكم ورحمة الله وبركاته", "end" => 20.0)

    lecture.update_columns(transcription_json: nil)
    transcribe([ [ 0, 9, "الحمد لله رب العالمين" ], [ 9, 17, "أما بعد" ], [ 17, 23, "وهذا يحتاج إلى طول الأمد" ],
                 [ 23, 30, "الحمد لله رب العالمين" ], [ 30, 40, "أما بعد" ] ])
    described_class.call(lecture, dry_run: false)
    expect(transcription["segments"].last["text"]).to eq("وهذا يحتاج إلى طول الأمد")
  end

  it "changes nothing on a dry run, and skips a transcript already cut" do
    trimmed(20.0)
    transcribe([ [ 0, 10, "أما بعد فإن" ], [ 10, 20, "خير الحديث" ], [ 20, 30, "أما بعد فإن" ], [ 30, 40, "خير الحديث" ] ])

    expect { described_class.call(lecture) }.not_to(change { lecture.reload.transcription_json })
    described_class.call(lecture, dry_run: false)
    expect(described_class.call(lecture, dry_run: false).status).to eq(:skipped)
  end

  it "reindexes a lecture, whose transcript is searched" do
    trimmed(20.0)
    transcribe([ [ 0, 20, "أما بعد" ], [ 20, 40, "أما بعد" ] ])
    expect { described_class.call(lecture, dry_run: false) }.to have_enqueued_job(Typesense::TypesenseJob)
  end

  it "holds a transcript that covers neither one nor two copies" do
    trimmed(20.0)
    transcribe([ [ 0, 15, "أما بعد" ], [ 15, 26, "خير الحديث" ] ])
    expect(described_class.call(lecture, dry_run: false)).to have_attributes(status: :held, message: /not two copies/)
  end

  it "holds a cut that keeps much less text than it drops" do
    trimmed(20.0)
    transcribe([ [ 0, 20, "كلمة" ], [ 20, 40, "كلام طويل جدا لا يشبه النصف الأول في شيء أبدا" ] ])
    expect(described_class.call(lecture, dry_run: false)).to have_attributes(status: :held, message: /kept part too short/)
  end

  it "holds a transcript covering more than two copies, or with no segments" do
    trimmed(20.0)
    transcribe([ [ 0, 30, "أما بعد" ], [ 30, 60, "أما بعد" ] ])
    expect(described_class.call(lecture, dry_run: false)).to have_attributes(status: :held, message: /not two copies/)

    lecture.update_columns(transcription_json: { text: "أما بعد أما بعد", segments: [] }.to_json)
    expect(described_class.call(lecture, dry_run: false)).to have_attributes(status: :held, message: "no segments")
  end

  it "holds a cut transcript once the audio was trimmed again" do
    trimmed(20.0)
    transcribe([ [ 0, 20, "أما بعد" ], [ 20, 40, "أما بعد" ] ])
    described_class.call(lecture, dry_run: false)
    lecture.update!(final_audio: Rack::Test::UploadedFile.new(Rails.root.join("spec/files/audio.mp3"), "audio/mpeg"))
    trimmed(22.0)

    expect(described_class.call(lecture.reload, dry_run: false)).to have_attributes(status: :held, message: /audio has changed/)
  end

  it "cuts a transcript whose second copy was barely transcribed" do
    trimmed(20.0)
    transcribe([ [ 0, 19, "أما بعد فإن خير الحديث كتاب الله" ], [ 35, 40, "و" ] ])
    expect(described_class.call(lecture, dry_run: false).status).to eq(:cut)
    expect(transcription["text"]).to eq("أما بعد فإن خير الحديث كتاب الله")
  end

  it "skips audio that was never trimmed" do
    transcribe([ [ 0, 20, "أما بعد" ], [ 20, 40, "أما بعد" ] ])
    expect(described_class.call(lecture, dry_run: false)).to have_attributes(status: :skipped, message: "no trimmed audio")
  end
end
