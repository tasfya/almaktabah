require "rails_helper"

# Hidden program books (lesson transcriptions, «تفريغ») sit between the lessons
# of a program. Nothing a learner can open may name them or link their file.
RSpec.describe "Hidden program books", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers
  include Rails.application.routes.url_helpers

  include_context "with tenant domain"

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:learner) { create(:learner) }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let(:turbo_stream) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def scheduled(kind, position:, **attributes)
    item = create(:program_item, kind, program: program, position: position, **attributes)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 8))
    item
  end

  let!(:matn) do
    book = create(:book, title: "متن كتاب التوحيد")
    book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "tawhid.pdf")
    [ 1, 3 ].each { create(:book_page, book: book, number: _1) }
    scheduled(:book, position: 1, book: book)
  end
  let!(:first_lesson) { scheduled(:lesson, position: 2, matn_item: matn, matn_page: 3) }
  let!(:transcript) do
    book = create(:book, title: "تفريغ شرح كتاب التوحيد ١")
    book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "tafrigh-tawhid-1.pdf")
    create(:book_page, book: book, number: 1)
    scheduled(:book, position: 3, hidden: true, book: book, title_override: "تفريغ الدرس الأول")
  end
  let!(:second_lesson) { scheduled(:lesson, position: 4, matn_item: matn) }
  let(:exam) { create(:exam, :with_questions, program: program) }
  let!(:exam_item) do
    create(:program_item, :exam, program: program, position: 5, exam: exam).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 19),
                           opens_at: riyadh.local(2025, 11, 19), closes_at: riyadh.local(2025, 11, 21, 22))
    end
  end

  around { |example| travel_to(riyadh.local(2025, 11, 20, 12)) { example.run } }

  before do
    [ first_lesson, second_lesson ].each { create(:lesson_completion, enrollment: enrollment, program_item: _1) }
    sign_in learner
  end

  # Every response a learner can get. Add new learner routes here.
  def learner_requests
    [
      [ :get, learner_dashboard_path, {} ],
      [ :get, learner_cohort_path(cohort), {} ],
      *[ first_lesson, second_lesson ].map { [ :get, learner_cohort_play_path(cohort, _1), turbo_stream ] },
      *[ first_lesson, second_lesson ].map { [ :get, learner_cohort_lesson_path(cohort, _1), {} ] },
      [ :delete, learner_cohort_completion_path(cohort, second_lesson.id), turbo_stream ],
      [ :post, learner_cohort_completions_path(cohort, program_item_id: second_lesson.id), turbo_stream ],
      [ :get, learner_cohort_exam_path(cohort, exam), {} ],
      *[ first_lesson, second_lesson ].map { [ :patch, learner_cohort_position_path(cohort, _1), {}, { seconds: 42 }, :no_content ] },
      [ :get, learner_account_path, {} ],
      [ :get, program_path(program), {} ]
    ]
  end

  it "keeps the hidden book's title and file out of every learner page" do
    book = transcript.book
    leaks = [ book.title, transcript.title_override, book.file.blob.key, book.file.filename.to_s,
              rails_blob_path(book.file, only_path: true), book.book_pages.first.image.blob.key,
              book.book_pages.first.image.blob.signed_id ]

    learner_requests.each do |verb, path, headers, params = {}, status = :ok|
      public_send(verb, path, headers: headers, params: params)

      expect(response).to have_http_status(status), "#{verb} #{path} answered #{response.status}"
      leaks.each { |leak| expect(response.body).not_to include(leak), "#{verb} #{path} shows #{leak}" }
    end
  end

  it "still shows the visible matn, so the check above can fail" do
    get learner_cohort_path(cohort)

    expect(response.body).to include("متن كتاب التوحيد")

    get learner_cohort_lesson_path(cohort, first_lesson)
    expect(response.body).to include(matn.book.book_pages.last.image.blob.signed_id)
  end
end
