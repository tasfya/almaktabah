# frozen_string_literal: true

require "rails_helper"

RSpec.describe "API", type: :request do
  let(:token) { "test-download-token" }
  let(:auth_headers) { { "Authorization" => "Bearer #{token}" } }
  let(:video_upload) { fixture_file_upload(Rails.root.join("spec/files/test_video.mp4"), "video/mp4") }
  let(:thumbnail_upload) { fixture_file_upload(Rails.root.join("spec/files/thumbnail.jpg"), "image/jpeg") }

  before do
    allow(Rails.application.credentials).to receive(:dig).and_call_original
    allow(Rails.application.credentials).to receive(:dig).with(:api, :download_token).and_return(token)
  end

  def json
    JSON.parse(response.body)
  end

  describe "authentication" do
    endpoints = {
      "GET /api/lectures/pending_downloads" => [ :get, "/api/lectures/pending_downloads" ],
      "POST /api/lectures/:id/upload_video" => [ :post, "/api/lectures/1/upload_video" ],
      "GET /api/lessons/pending_downloads" => [ :get, "/api/lessons/pending_downloads" ],
      "POST /api/lessons/:id/upload_video" => [ :post, "/api/lessons/1/upload_video" ],
      "GET /api/transcriptions/pending" => [ :get, "/api/transcriptions/pending" ],
      "POST /api/transcriptions/:type/:id/upload" => [ :post, "/api/transcriptions/lecture/1/upload" ]
    }

    endpoints.each do |name, (verb, path)|
      context name do
        it "rejects a request without a token" do
          send(verb, path)

          expect(response).to have_http_status(:unauthorized)
          expect(json).to eq("error" => "Unauthorized")
        end

        it "rejects a wrong bearer token" do
          send(verb, path, headers: { "Authorization" => "Bearer wrong" })

          expect(response).to have_http_status(:unauthorized)
        end
      end
    end

    it "rejects the token when it is sent without the Bearer prefix" do
      get "/api/lectures/pending_downloads", headers: { "Authorization" => "Token #{token}" }

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects every request when no token is configured" do
      allow(Rails.application.credentials).to receive(:dig).with(:api, :download_token).and_return(nil)
      stub_const("ENV", ENV.to_h.except("YOUTUBE_DOWNLOAD_API_TOKEN"))

      get "/api/lectures/pending_downloads", headers: { "Authorization" => "Bearer " }

      expect(response).to have_http_status(:unauthorized)
    end

    it "falls back to YOUTUBE_DOWNLOAD_API_TOKEN when credentials have no token" do
      allow(Rails.application.credentials).to receive(:dig).with(:api, :download_token).and_return(nil)
      stub_const("ENV", ENV.to_h.merge("YOUTUBE_DOWNLOAD_API_TOKEN" => "env-token"))

      get "/api/lectures/pending_downloads", headers: { "Authorization" => "Bearer env-token" }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "a contributor's own key" do
    let!(:key) { ApiKey.issue!("mohammed") }
    let(:headers) { { "Authorization" => "Bearer #{key}" } }
    let(:lecture) { create(:lecture) }
    let(:transcription) { { segments: [] }.to_json }

    it "lists and uploads transcriptions, and records when it was used" do
      get "/api/transcriptions/pending", headers: headers
      expect(response).to have_http_status(:ok)

      post "/api/transcriptions/lecture/#{lecture.id}/upload", params: { transcription_json: transcription }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(ApiKey.find_by(name: "mohammed").last_used_at).to be_present
    end

    it "cannot replace a transcript" do
      lecture.update_columns(transcription_json: { segments: [], provider: "elevenlabs" }.to_json)

      post "/api/transcriptions/lecture/#{lecture.id}/upload",
           params: { transcription_json: transcription, replace: "true" }, headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(lecture.reload.transcription_json).to include("elevenlabs")
    end

    it "opens no other endpoint" do
      get "/api/lectures/pending_downloads", headers: headers

      expect(response).to have_http_status(:unauthorized)
    end

    it "stops working once revoked, alone" do
      other = ApiKey.issue!("other")
      ApiKey.find_by(name: "mohammed").revoke!

      get "/api/transcriptions/pending", headers: headers
      expect(response).to have_http_status(:unauthorized)

      get "/api/transcriptions/pending", headers: { "Authorization" => "Bearer #{other}" }
      expect(response).to have_http_status(:ok)
    end

    it "is stored only as a digest" do
      expect(ApiKey.find_by(name: "mohammed").attributes.values).not_to include(key)
    end
  end

  describe "GET /api/lectures/pending_downloads" do
    let!(:pending) { create(:lecture, video: nil, youtube_url: "https://www.youtube.com/watch?v=aaaaaaaaaaa") }

    before do
      create(:lecture, youtube_url: "https://www.youtube.com/watch?v=bbbbbbbbbbb")
      create(:lecture, video: nil, youtube_url: nil)
    end

    it "lists lectures with a YouTube URL and no video" do
      get "/api/lectures/pending_downloads", headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(json).to eq(
        "lectures" => [ { "id" => pending.id, "title" => pending.title, "youtube_url" => pending.youtube_url } ],
        "count" => 1
      )
    end

    it "honours limit" do
      create(:lecture, video: nil, youtube_url: "https://www.youtube.com/watch?v=ccccccccccc")

      get "/api/lectures/pending_downloads", params: { limit: 1 }, headers: auth_headers

      expect(json["count"]).to eq(1)
      expect(json["lectures"].size).to eq(1)
    end
  end

  describe "POST /api/lectures/:id/upload_video" do
    let(:lecture) { create(:lecture, video: nil, youtube_url: "https://www.youtube.com/watch?v=aaaaaaaaaaa") }

    it "attaches the video and thumbnail" do
      post "/api/lectures/#{lecture.id}/upload_video",
           params: { video: video_upload, thumbnail: thumbnail_upload }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(json).to eq("success" => true, "lecture_id" => lecture.id, "video_attached" => true)
      lecture.reload
      expect(lecture.video.filename.to_s).to eq("test_video.mp4")
      expect(lecture.thumbnail.filename.to_s).to eq("thumbnail.jpg")
    end

    it "replaces an existing video" do
      lecture.video.attach(io: StringIO.new("old"), filename: "old.mp4", content_type: "video/mp4")

      post "/api/lectures/#{lecture.id}/upload_video", params: { video: video_upload }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(lecture.reload.video.filename.to_s).to eq("test_video.mp4")
    end

    it "removes the lecture from pending downloads" do
      post "/api/lectures/#{lecture.id}/upload_video", params: { video: video_upload }, headers: auth_headers
      get "/api/lectures/pending_downloads", headers: auth_headers

      expect(json["count"]).to eq(0)
    end

    it "rejects a request without a video" do
      post "/api/lectures/#{lecture.id}/upload_video", params: { thumbnail: thumbnail_upload }, headers: auth_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json).to eq("error" => "No video file provided")
      expect(lecture.reload.video).not_to be_attached
    end

    it "returns 404 for an unknown lecture" do
      post "/api/lectures/0/upload_video", params: { video: video_upload }, headers: auth_headers

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/lessons/pending_downloads" do
    let!(:pending) { create(:lesson, youtube_url: "https://www.youtube.com/watch?v=aaaaaaaaaaa") }

    before do
      create(:lesson, :with_video, youtube_url: "https://www.youtube.com/watch?v=bbbbbbbbbbb")
      create(:lesson)
    end

    it "lists lessons with a YouTube URL and no video" do
      get "/api/lessons/pending_downloads", headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(json).to eq(
        "lessons" => [ { "id" => pending.id, "title" => pending.title, "youtube_url" => pending.youtube_url } ],
        "count" => 1
      )
    end

    context "with lessons from a Telegram import" do
      let!(:imported) { create(:lesson, youtube_url: "https://www.youtube.com/watch?v=ddddddddddd") }

      before do
        TelegramImportRecord.create!(source: "t.me/x", external_id: "message:1", record: imported, outcome: "created")
        TelegramImportRecord.create!(source: "t.me/x", external_id: "message:2", record: pending, outcome: "linked")
      end

      it "leaves out lessons the import created, and keeps lessons it only linked" do
        get "/api/lessons/pending_downloads", headers: auth_headers

        expect(json["lessons"].map { _1["id"] }).to eq([ pending.id ])
      end

      it "lists them when TELEGRAM_IMPORT_VIDEO_DOWNLOADS is on" do
        allow(Rails.configuration.x).to receive(:telegram_import_video_downloads).and_return(true)

        get "/api/lessons/pending_downloads", headers: auth_headers

        expect(json["lessons"].map { _1["id"] }).to contain_exactly(pending.id, imported.id)
      end
    end

    it "honours limit" do
      create(:lesson, youtube_url: "https://www.youtube.com/watch?v=ccccccccccc")

      get "/api/lessons/pending_downloads", params: { limit: 1 }, headers: auth_headers

      expect(json["lessons"].size).to eq(1)
    end
  end

  describe "POST /api/lessons/:id/upload_video" do
    let(:lesson) { create(:lesson, youtube_url: "https://www.youtube.com/watch?v=aaaaaaaaaaa") }

    it "attaches the video and thumbnail" do
      post "/api/lessons/#{lesson.id}/upload_video",
           params: { video: video_upload, thumbnail: thumbnail_upload }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(json).to eq("success" => true, "lesson_id" => lesson.id, "video_attached" => true)
      expect(lesson.reload.video.filename.to_s).to eq("test_video.mp4")
    end

    it "rejects a request without a video" do
      post "/api/lessons/#{lesson.id}/upload_video", headers: auth_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json).to eq("error" => "No video file provided")
    end

    it "returns 404 for an unknown lesson" do
      post "/api/lessons/0/upload_video", params: { video: video_upload }, headers: auth_headers

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/transcriptions/pending" do
    let(:scholar) { create(:scholar) }
    let(:other_scholar) { create(:scholar) }
    let!(:lecture) { create(:lecture, :with_final_audio, scholar: scholar) }
    let!(:lesson) { create(:lesson, :with_final_audio, series: create(:series, scholar: other_scholar)) }
    let!(:fatwa) do
      create(:fatwa, scholar: scholar).tap do |f|
        f.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "audio.mp3")
      end
    end

    before do
      create(:lecture, :with_final_audio, transcription_json: { segments: [] }.to_json)
      create(:lecture)
    end

    def pending_ids
      json["pending"].map { |item| [ item["type"], item["id"] ] }
    end

    it "lists untranscribed records with final audio across all types" do
      get "/api/transcriptions/pending", headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(pending_ids).to contain_exactly([ "Lecture", lecture.id ], [ "Lesson", lesson.id ], [ "Fatwa", fatwa.id ])
      expect(json["count"]).to eq(3)
    end

    it "returns the public R2 audio URL" do
      get "/api/transcriptions/pending", params: { type: "lecture" }, headers: auth_headers

      expect(json["pending"].first).to eq(
        "id" => lecture.id, "type" => "Lecture", "title" => lecture.title,
        "audio_url" => "https://bucket.3ilm.org/#{lecture.final_audio.blob.key}"
      )
    end

    it "escapes the audio key once" do
      lecture.final_audio.blob.update!(key: "lectures/سؤال ?#.mp3")

      get "/api/transcriptions/pending", params: { type: "lecture" }, headers: auth_headers

      expect(json["pending"].first["audio_url"]).to eq("https://bucket.3ilm.org/lectures/%D8%B3%D8%A4%D8%A7%D9%84%20%3F%23.mp3")
    end

    it "filters by type" do
      get "/api/transcriptions/pending", params: { type: "fatwa" }, headers: auth_headers

      expect(pending_ids).to eq([ [ "Fatwa", fatwa.id ] ])
    end

    it "ignores an unknown type and queries every type" do
      get "/api/transcriptions/pending", params: { type: "book" }, headers: auth_headers

      expect(json["count"]).to eq(3)
    end

    it "filters by scholar, through the series for lessons" do
      get "/api/transcriptions/pending", params: { scholar_id: other_scholar.id }, headers: auth_headers

      expect(pending_ids).to eq([ [ "Lesson", lesson.id ] ])
    end

    it "stops at limit" do
      get "/api/transcriptions/pending", params: { limit: 2 }, headers: auth_headers

      expect(json["count"]).to eq(2)
    end

    it "pages lessons by id even where their position order differs" do
      series = lesson.series
      lesson.update_columns(position: 2)
      later = create(:lesson, :with_final_audio, series: series, position: 1)

      get "/api/transcriptions/pending", params: { type: "lesson", limit: 1 }, headers: auth_headers
      expect(pending_ids).to eq([ [ "Lesson", lesson.id ] ])

      get "/api/transcriptions/pending", params: { type: "lesson", after_id: lesson.id }, headers: auth_headers
      expect(pending_ids).to eq([ [ "Lesson", later.id ] ])
    end

    it "refuses after_id without a type" do
      get "/api/transcriptions/pending", params: { after_id: 1 }, headers: auth_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json).to eq("error" => "after_id needs a type")
    end

    it "skips unpublished records" do
      fatwa.update_columns(published: false)

      get "/api/transcriptions/pending", params: { type: "fatwa" }, headers: auth_headers

      expect(json["pending"]).to be_empty
    end

    it "lists in id order from after_id, so a worker never sees a record twice" do
      newer = create(:fatwa, scholar: scholar).tap do |f|
        f.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "audio.mp3")
      end

      get "/api/transcriptions/pending", params: { type: "fatwa" }, headers: auth_headers
      expect(pending_ids).to eq([ [ "Fatwa", fatwa.id ], [ "Fatwa", newer.id ] ])

      get "/api/transcriptions/pending", params: { type: "fatwa", after_id: fatwa.id }, headers: auth_headers
      expect(pending_ids).to eq([ [ "Fatwa", newer.id ] ])
    end
  end

  describe "GET /api/transcriptions/pending?order=priority" do
    let(:series) { create(:series) }

    def published(record, at)
      record.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "audio.mp3") unless record.final_audio.attached?
      # Raw SQL: production stores timestamps both with and without microseconds.
      record.class.connection.execute("UPDATE #{record.class.table_name} SET published_at = '#{at}' WHERE id = #{record.id}")
      [ record.class.name, record.id ]
    end

    def all_pages(limit:, **params)
      pages = []
      cursor = nil
      loop do
        get "/api/transcriptions/pending", params: { order: "priority", limit: limit, cursor: cursor, **params }.compact, headers: auth_headers
        expect(response).to have_http_status(:ok)
        pages << json["pending"].map { |item| [ item["type"], item["id"] ] }
        cursor = json["next_cursor"]
        break if cursor.nil? || pages.size > 20
      end
      pages
    end

    it "lists fatwas, lectures, then lessons, newest first, whatever the lessons' position" do
      old_lesson = published(create(:lesson, series: series, position: 1), "2024-01-01 00:00:00")
      new_lesson = published(create(:lesson, series: series, position: 2), "2026-01-01 00:00:00")
      lecture = published(create(:lecture), "2025-01-01 00:00:00")
      old_fatwa = published(create(:fatwa), "2020-01-01 00:00:00")
      new_fatwa = published(create(:fatwa), "2021-01-01 00:00:00")

      expected = [ new_fatwa, old_fatwa, lecture, new_lesson, old_lesson ]
      expect(all_pages(limit: 50)).to eq([ expected ])
      expect(all_pages(limit: 1).flatten(1)).to eq(expected)
      expect(all_pages(limit: 2).flatten(1)).to eq(expected)
      expect(all_pages(limit: 1, type: "lesson").flatten(1)).to eq([ new_lesson, old_lesson ])
    end

    it "pages through records sharing a timestamp, in both stored formats, without skipping or repeating any" do
      stamps = [ "2025-07-02 10:00:00" ] * 3 + [ "2025-07-02 10:00:00.000000" ] * 2 + [ "2025-07-02 10:00:00.123456" ]
      expected = stamps.map { |at| published(create(:lecture), at) }.reverse

      expect(all_pages(limit: 1).flatten(1)).to eq(expected)
      expect(all_pages(limit: 2).flatten(1)).to eq(expected)
    end

    it "keeps its place when the last record of a page is transcribed or unpublished meanwhile" do
      first, second, third = %w[2025-03-03 2025-02-02 2025-01-01].map { |day| published(create(:lecture), "#{day} 00:00:00") }
      get "/api/transcriptions/pending", params: { order: "priority", limit: 2 }, headers: auth_headers
      Lecture.find(first.last).update!(transcription_json: { segments: [] }.to_json)
      Lecture.find(second.last).update!(published: false)

      get "/api/transcriptions/pending", params: { order: "priority", limit: 2, cursor: json["next_cursor"] }, headers: auth_headers

      expect(json["pending"].map { _1["id"] }).to eq([ third.last ])
      expect(json["next_cursor"]).to be_nil
    end

    it "refuses a malformed cursor" do
      get "/api/transcriptions/pending", params: { order: "priority", cursor: "Book,2025-01-01,1" }, headers: auth_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json).to eq("error" => "Invalid cursor")

      get "/api/transcriptions/pending", params: { order: "priority", cursor: [ "x" ] }, headers: auth_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "POST /api/transcriptions/:type/:id/upload" do
    let(:lecture) { create(:lecture) }
    let(:transcription) { { segments: [ { start: 0, end: 1.5, text: "بسم الله" } ] }.to_json }

    it "stores the transcription" do
      post "/api/transcriptions/lecture/#{lecture.id}/upload",
           params: { transcription_json: transcription }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(json).to eq("success" => true, "id" => lecture.id, "type" => "Lecture")
      expect(lecture.reload.transcription_json).to eq(transcription)
    end

    it "accepts lessons and fatwas" do
      lesson = create(:lesson)
      fatwa = create(:fatwa)

      post "/api/transcriptions/lesson/#{lesson.id}/upload", params: { transcription_json: transcription }, headers: auth_headers
      post "/api/transcriptions/fatwa/#{fatwa.id}/upload", params: { transcription_json: transcription }, headers: auth_headers

      expect(lesson.reload.transcription_json).to eq(transcription)
      expect(fatwa.reload.transcription_json).to eq(transcription)
    end

    {
      "an unsupported type" => [ "book", { transcription_json: "{}" }, "Invalid type" ],
      "a missing payload" => [ "lecture", {}, "No transcription data provided" ],
      "malformed JSON" => [ "lecture", { transcription_json: "{not json" }, "Invalid JSON" ],
      "JSON without segments" => [ "lecture", { transcription_json: { text: "x" }.to_json }, "Invalid transcription format" ],
      "non-array segments" => [ "lecture", { transcription_json: { segments: "x" }.to_json }, "Invalid transcription format" ],
      "a JSON array" => [ "lecture", { transcription_json: "[]" }, "Invalid transcription format" ]
    }.each do |description, (type, params, error)|
      it "rejects #{description}" do
        post "/api/transcriptions/#{type}/#{lecture.id}/upload", params: params, headers: auth_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(json).to eq("error" => error)
        expect(lecture.reload.transcription_json).to be_blank
      end
    end

    it "refuses to overwrite an existing transcript" do
      lecture.update_columns(transcription_json: { segments: [], provider: "elevenlabs" }.to_json)

      post "/api/transcriptions/lecture/#{lecture.id}/upload", params: { transcription_json: transcription }, headers: auth_headers

      expect(response).to have_http_status(:conflict)
      expect(json).to eq("error" => "Already transcribed")
      expect(lecture.reload.transcription_json).to include("elevenlabs")
    end

    it "overwrites an existing transcript when replace is set" do
      lecture.update_columns(transcription_json: { segments: [] }.to_json)

      post "/api/transcriptions/lecture/#{lecture.id}/upload",
           params: { transcription_json: transcription, replace: "true" }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(lecture.reload.transcription_json).to eq(transcription)
    end

    it "reindexes the record so a lecture transcript becomes searchable" do
      expect {
        post "/api/transcriptions/lecture/#{lecture.id}/upload", params: { transcription_json: transcription }, headers: auth_headers
      }.to have_enqueued_job(Typesense::TypesenseJob).with(lecture, "typesense_index!")
    end

    it "stores the transcript even when the record fails its own validations" do
      lecture.update_columns(title: nil)

      post "/api/transcriptions/lecture/#{lecture.id}/upload", params: { transcription_json: transcription }, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(lecture.reload.transcription_json).to eq(transcription)
    end

    it "returns 404 for an unknown record" do
      post "/api/transcriptions/lecture/0/upload", params: { transcription_json: transcription }, headers: auth_headers

      expect(response).to have_http_status(:not_found)
    end
  end
end
