# frozen_string_literal: true

require "rails_helper"

RSpec.describe MediaMonitor::Run do
  include ActiveSupport::Testing::TimeHelpers
  let(:mp3) { File.binread(Rails.root.join("spec/files/audio.mp3")) }
  let(:published_at) { Time.zone.parse("2025-03-01 10:00") }

  def lesson_with_final_audio(**attributes)
    create(:lesson, :without_audio, published_at:, **attributes).tap do |lesson|
      lesson.final_audio.attach(io: StringIO.new(mp3), filename: "a.mp3", content_type: "audio/mpeg")
    end
  end

  def storage_answers(status, body: mp3)
    stub_request(:get, %r{\Ahttps://bucket\.3ilm\.org/}).to_return(status:, body:)
  end

  def oembed_answers(status)
    stub_request(:get, %r{\Ahttps://www\.youtube\.com/oembed}).to_return(status:, body: "{}")
  end

  # Strike two is due an hour after strike one.
  def run_twice(**options)
    described_class.new(**options).call
    travel(described_class::RECHECK_FAILING_AFTER + 1.minute) { described_class.new(**options).call }
  end

  describe "checks" do
    it "decodes a blob once, then only asks for its first byte" do
      lesson = lesson_with_final_audio
      storage_answers(206)

      described_class.new.call
      check = lesson.reload.media_check
      expect(check).to have_attributes(status: "ok", decoded_blob_id: lesson.final_audio.blob_id)
      expect(a_request(:get, /bucket/).with(headers: { "Range" => "bytes=0-262143" })).to have_been_made.once

      travel(1.day) { described_class.new.call }
      expect(a_request(:get, /bucket/).with(headers: { "Range" => "bytes=0-0" })).to have_been_made.once
    end

    it "records a missing audio file with what failed and since when" do
      lesson = lesson_with_final_audio
      storage_answers(404)

      described_class.new.call
      expect(lesson.reload.media_check).to have_attributes(
        status: "broken", failures: 1, first_failed_at: be_within(1.second).of(Time.current),
        problems: [ { "media" => "audio", "reason" => "HTTP 404" } ]
      )
    end

    it "calls a page with nothing to play and no text broken, and a lecture with only its text fine" do
      empty = create(:lesson, :without_audio, content: nil)
      text_only = create(:lecture, audio: nil, video: nil)

      described_class.new.call
      expect(empty.reload.media_check).to have_attributes(status: "broken", problems: [ hash_including("media" => "page") ])
      expect(text_only.reload.media_check.status).to eq("ok")
    end

    it "calls a dead YouTube embed above working audio partly broken" do
      lesson = lesson_with_final_audio(youtube_url: "https://www.youtube.com/watch?v=clHd_J_1pbQ")
      storage_answers(206)
      oembed_answers(403)

      described_class.new.call
      expect(lesson.reload.media_check).to have_attributes(status: "partial", problems: [ hash_including("media" => "youtube") ])
    end

    it "leaves the YouTube link of a record with an attached video alone, as the page does" do
      lesson = create(:lesson, :with_video, youtube_url: "https://www.youtube.com/watch?v=clHd_J_1pbQ")

      described_class.new.call
      expect(lesson.reload.media_check.status).to eq("ok")
      expect(a_request(:get, /youtube/)).not_to have_been_made
    end

    it "skips records unpublished by a human" do
      lesson = create(:lesson, :without_audio, content: nil, published: false)

      described_class.new.call
      expect(lesson.reload.media_check).to be_nil
    end

    it "keeps the state when the answer is inconclusive" do
      lesson = lesson_with_final_audio
      storage_answers(404)
      described_class.new.call
      storage_answers(503)

      travel(2.hours) { described_class.new.call }
      expect(lesson.reload.media_check).to have_attributes(status: "broken", failures: 1)
    end
  end

  describe "report-only (the default)" do
    it "never unpublishes" do
      lesson = lesson_with_final_audio
      storage_answers(404)

      run_twice
      expect(lesson.reload).to be_published
      expect(lesson.media_check).to have_attributes(failures: 2, hidden_at: nil)
    end
  end

  describe "auto-hide" do
    it "unpublishes after 2 failed checks in a row and republishes with the original date once it plays" do
      lesson = lesson_with_final_audio
      storage_answers(404)

      described_class.new(auto_hide: true).call
      expect(lesson.reload).to be_published

      travel(2.hours) { described_class.new(auto_hide: true).call }
      expect(lesson.reload).not_to be_published
      expect(lesson.media_check).to have_attributes(original_published_at: published_at)
      expect(lesson.media_check.hidden_at).to be_present

      storage_answers(206)
      travel(4.hours) { described_class.new(auto_hide: true).call }
      expect(lesson.reload).to be_published
      expect(lesson.published_at).to eq(published_at)
      expect(lesson.media_check).to have_attributes(status: "ok", hidden_at: nil)
    end

    it "refreshes the series in search when it hides a lesson" do
      lesson = lesson_with_final_audio
      storage_answers(404)
      described_class.new(auto_hide: true).call

      expect { travel(2.hours) { described_class.new(auto_hide: true).call } }
        .to have_enqueued_job(Typesense::TypesenseJob).with(lesson.series, "typesense_index!")
    end

    it "never republishes a record a human changed after the monitor hid it" do
      lesson = lesson_with_final_audio
      storage_answers(404)
      run_twice(auto_hide: true)
      expect(lesson.reload).not_to be_published

      lesson.update!(published: true)
      lesson.update!(published: false)
      expect(lesson.media_check.reload.hidden_at).to be_nil

      storage_answers(206)
      travel(4.hours) { described_class.new(auto_hide: true).call }
      expect(lesson.reload).not_to be_published
    end

    it "hides a dead YouTube embed after 2 checks and shows it again when the video is back, keeping the record published" do
      lesson = lesson_with_final_audio(youtube_url: "https://www.youtube.com/watch?v=clHd_J_1pbQ")
      storage_answers(206)
      oembed_answers(403)

      run_twice(auto_hide: true)
      expect(lesson.reload).to be_published
      expect(lesson.youtube_hidden_at).to be_present
      expect(lesson.shown_youtube_url).to be_nil

      oembed_answers(200)
      travel(4.hours) { described_class.new(auto_hide: true).call }
      expect(lesson.reload.youtube_hidden_at).to be_nil
    end

    it "stops on a suspected outage: records that worked and now fail are neither recorded nor hidden" do
      stub_const("#{described_class}::OUTAGE_THRESHOLD", 2)
      lessons = Array.new(3) { lesson_with_final_audio }
      storage_answers(206)
      described_class.new(auto_hide: true).call

      storage_answers(404)
      summary = nil
      2.times { |i| travel((i + 1) * 2.hours) { summary = described_class.new(auto_hide: true).call } }

      expect(summary.outage_count).to eq(3)
      expect(lessons.map { _1.reload.published? }).to all(be(true))
      expect(lessons.map { _1.media_check.status }).to all(eq("ok"))
    end
  end
end
