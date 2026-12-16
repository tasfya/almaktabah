require "rails_helper"

RSpec.describe ElevenLabsCreditSpendJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:now) { Time.zone.parse("2026-12-16 12:00") }
  let(:resets_at) { now + 8.hours }
  let(:credits_used) { 1_000 }
  let(:credit_limit) { 100_000 }
  let(:stt_url) { "https://api.elevenlabs.io/v1/speech-to-text" }
  let(:stt_response) do
    {
      "language_code" => "ara", "text" => "الحمد لله.", "audio_duration_secs" => 60.0,
      "transcription_id" => "t1",
      "words" => [ { "text" => "الحمد", "start" => 0.0, "end" => 0.5, "type" => "word" },
                   { "text" => "لله.", "start" => 0.6, "end" => 1.0, "type" => "word" } ]
    }
  end

  before do
    stub_const("ENV", ENV.to_h.merge("ELEVENLABS_API_KEY" => "test-key"))
    stub_request(:get, "https://api.elevenlabs.io/v1/user/subscription")
      .with(headers: { "xi-api-key" => "test-key" })
      .to_return { json({ character_count: credits_used, character_limit: credit_limit,
                         next_character_count_reset_unix: resets_at.to_i }) }
  end

  def json(body, status: 200)
    { status: status, body: body.to_json, headers: { "Content-Type" => "application/json" } }
  end

  def with_final_audio(record, duration: nil)
    record.update_column(:duration, duration) if duration && record.has_attribute?(:duration)
    record.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")),
                              filename: "سؤال عن الصلاة.mp3", content_type: "audio/mpeg",
                              key: "#{record.class.name.downcase}/#{record.id}/سؤال ?#.mp3")
    record.final_audio.blob.update!(metadata: { "duration" => duration }) if duration
    record
  end

  def run
    travel_to(now) { described_class.perform_now }
  end

  it "only reads the subscription before the last 10 hours" do
    with_final_audio(create(:fatwa))
    travel_to(resets_at - 11.hours) { described_class.perform_now }

    expect(a_request(:post, stt_url)).not_to have_been_made
  end

  it "does nothing without an API key" do
    stub_const("ENV", ENV.to_h.except("ELEVENLABS_API_KEY"))

    run

    expect(a_request(:any, /elevenlabs/)).not_to have_been_made
  end

  it "takes the newest lessons first, whatever their position in the series" do
    series = create(:series)
    old = with_final_audio(create(:lesson, series: series, position: 1, published_at: 2.years.ago))
    recent = with_final_audio(create(:lesson, series: series, position: 2, published_at: 1.day.ago))

    expect(described_class.candidates(Lesson)).to eq([ recent, old ])
  end

  context "inside the window" do
    it "transcribes untranscribed published records, fatwas before lectures, and stores segments" do
      lecture = with_final_audio(create(:lecture, published: true), duration: 600)
      fatwa = with_final_audio(create(:fatwa), duration: 120)
      with_final_audio(create(:fatwa, published: false), duration: 120)
      done = with_final_audio(create(:fatwa), duration: 120)
      done.update!(transcription_json: { segments: [] }.to_json)

      urls = []
      stub_request(:post, stt_url).to_return do |request|
        urls << request.body[/name="cloud_storage_url"\r\n\r\n(\S+)\r\n/, 1]
        json(stt_response)
      end

      run

      expect(urls.size).to eq(2)
      expect(urls.first).to eq("https://bucket.3ilm.org/fatwa/#{fatwa.id}/%D8%B3%D8%A4%D8%A7%D9%84%20%3F%23.mp3")
      expect(urls.first).to be_ascii_only
      expect(JSON.parse(fatwa.reload.transcription_json)).to include("provider" => "elevenlabs",
        "segments" => [ { "start" => 0.0, "end" => 1.0, "text" => "الحمد لله." } ])
      expect(lecture.reload.transcription_json).to be_present
    end

    it "stops at the reset instead of spending the next period's credits" do
      first = with_final_audio(create(:fatwa, published_at: 1.day.ago), duration: 60)
      second = with_final_audio(create(:fatwa, published_at: 2.days.ago), duration: 60)
      stub_request(:post, stt_url).to_return do
        travel_to(resets_at + 1.minute)
        json(stt_response)
      end

      travel_to(resets_at - 4.minutes) { described_class.perform_now }

      expect(first.reload.transcription_json).to be_present
      expect(second.reload.transcription_json).to be_blank
    end

    it "queues a search reindex so the transcript becomes searchable" do
      fatwa = with_final_audio(create(:fatwa), duration: 120)
      stub_request(:post, stt_url).to_return(json(stt_response))

      expect { run }.to have_enqueued_job(Typesense::TypesenseJob).with(fatwa, "typesense_index!")
    end

    context "with few credits left" do
      let(:credits_used) { credit_limit - 1_000 }

      it "skips records that would not fit in the credits left" do
        long_lecture = with_final_audio(create(:lecture, published: true), duration: 4 * 3600)
        fatwa = with_final_audio(create(:fatwa), duration: 120)
        stub_request(:post, stt_url).to_return(json(stt_response))

        run

        expect(fatwa.reload.transcription_json).to be_present
        expect(long_lecture.reload.transcription_json).to be_blank
      end
    end

    it "stops cleanly when ElevenLabs reports the quota is used up" do
      first = with_final_audio(create(:fatwa, published_at: 1.day.ago), duration: 60)
      second = with_final_audio(create(:fatwa, published_at: 2.days.ago), duration: 60)
      stub_request(:post, stt_url).to_return(
        json({ detail: { status: "quota_exceeded", message: "no credits" } }, status: 401)
      )
      stub_request(:get, "https://api.elevenlabs.io/v1/user/subscription")
        .to_return(json({ character_count: 1_000, character_limit: 100_000,
                          next_character_count_reset_unix: resets_at.to_i }))
        .then.to_return(json({ character_count: 100_000, character_limit: 100_000,
                               next_character_count_reset_unix: resets_at.to_i }))

      expect { run }.not_to raise_error

      expect(a_request(:post, stt_url)).to have_been_made.once
      expect([ first, second ].map { _1.reload.transcription_json }).to all(be_blank)
    end

    it "moves on to other files when one is refused for lack of credits" do
      refused = with_final_audio(create(:fatwa, published_at: 1.day.ago), duration: 60)
      fitting = with_final_audio(create(:fatwa, published_at: 2.days.ago), duration: 60)
      stub_request(:post, stt_url)
        .to_return(json({ detail: { status: "quota_exceeded" } }, status: 401))
        .then.to_return(json(stt_response))

      run

      expect(a_request(:post, stt_url)).to have_been_made.twice
      expect(refused.reload.transcription_json).to be_blank
      expect(fitting.reload.transcription_json).to be_present
    end

    it "estimates a zero duration from the file size instead of as free" do
      lecture = with_final_audio(create(:lecture), duration: 0)
      lecture.final_audio.blob.update!(metadata: {}, byte_size: 40_000_000)

      expect(described_class.estimated_credits(lecture.reload)).to eq((10_000 * 0.31).ceil)
    end

    it "does not retry a failing file in the next hourly run" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      broken = with_final_audio(create(:fatwa, published_at: 1.day.ago), duration: 60)
      stub_request(:post, stt_url)
        .to_return(json({ detail: { status: "invalid_audio" } }, status: 422))
        .then.to_return(json(stt_response))

      run
      expect(a_request(:post, stt_url)).to have_been_made.once

      ok = with_final_audio(create(:fatwa, published_at: 2.days.ago), duration: 60)
      run

      expect(a_request(:post, stt_url)).to have_been_made.twice
      expect(broken.reload.transcription_json).to be_blank
      expect(ok.reload.transcription_json).to be_present
    end

    it "keeps a paid-for transcript even when the record fails validation" do
      fatwa = with_final_audio(create(:fatwa), duration: 60)
      fatwa.update_column(:title, "")
      stub_request(:post, stt_url).to_return(json(stt_response))

      run

      expect(fatwa.reload.transcription_json).to be_present
    end

    it "moves past a record that fails and keeps going" do
      newest = with_final_audio(create(:fatwa, published_at: 1.day.ago), duration: 60)
      older = with_final_audio(create(:fatwa, published_at: 2.days.ago), duration: 60)
      stub_request(:post, stt_url)
        .to_return(json({ detail: { status: "invalid_audio" } }, status: 422))
        .then.to_return(json(stt_response))

      run

      expect(newest.reload.transcription_json).to be_blank
      expect(older.reload.transcription_json).to be_present
    end

    it "gives up for this run after repeated failures" do
      7.times { |i| with_final_audio(create(:fatwa, published_at: i.days.ago), duration: 60) }
      stub_request(:post, stt_url).to_return(json({ detail: { status: "unexpected" } }, status: 500))

      run

      expect(a_request(:post, stt_url)).to have_been_made.times(described_class::MAX_FAILURES_IN_A_ROW)
    end
  end
end
