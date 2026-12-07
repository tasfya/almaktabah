require "rails_helper"

RSpec.describe "Series listing", type: :model do
  include ActiveJob::TestHelper

  let(:series) { create(:series, published: true, published_at: 1.day.ago) }

  describe "Series#listed?" do
    it "is false until the series has a published lesson" do
      create(:lesson, series: series, published: false)
      expect(series.listed?).to be(false)

      create(:lesson, series: series, published: true, published_at: 1.day.ago)
      expect(series.listed?).to be(true)
    end

    it "is false for an unpublished series with lessons" do
      series.update!(published: false)
      create(:lesson, series: series, published: true, published_at: 1.day.ago)
      expect(series.listed?).to be(false)
    end
  end

  describe "Lesson changes" do
    def series_index_jobs
      enqueued_jobs.select { |job| job["job_class"] == "Typesense::TypesenseJob" && job["arguments"].last == "typesense_index!" && job["arguments"].first["_aj_globalid"]&.include?("Series/#{series.id}") }
    end

    it "reindexes the series when its first lesson is published and when its last is unpublished" do
      lesson = create(:lesson, series: series, published: false)
      clear_enqueued_jobs

      lesson.update!(published: true, published_at: 1.day.ago)
      expect(series_index_jobs.size).to eq(1)

      clear_enqueued_jobs
      lesson.update!(published: false)
      expect(series_index_jobs.size).to eq(1)
    end

    it "reindexes the series when a lesson is destroyed" do
      lesson = create(:lesson, series: series, published: true, published_at: 1.day.ago)
      clear_enqueued_jobs

      lesson.destroy!
      expect(series_index_jobs.size).to eq(1)
    end

    it "reindexes both series when a lesson moves" do
      lesson = create(:lesson, series: series, published: true, published_at: 1.day.ago)
      target = create(:series)
      clear_enqueued_jobs

      lesson.update!(series: target)
      ids = enqueued_jobs.map { |job| job["arguments"].first["_aj_globalid"] }
      expect(ids).to include(series.to_global_id.to_s, target.to_global_id.to_s)
    end

    it "leaves the series alone when a lesson changes without touching its publication" do
      lesson = create(:lesson, series: series, published: true, published_at: 1.day.ago)
      clear_enqueued_jobs

      lesson.update!(title: "Renamed")
      expect(series_index_jobs).to be_empty
    end
  end
end
