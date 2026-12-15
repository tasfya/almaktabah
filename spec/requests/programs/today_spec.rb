require "rails_helper"

RSpec.describe "Learner Today screen", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  include_context "with tenant domain"

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:learner) { create(:learner) }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, name: "دفعة ١٤٤٨", starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let(:turbo_stream) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def scheduled(kind, position:, on:, **attributes)
    item = create(:program_item, kind, program: program, position: position, **attributes)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    item
  end

  def lesson_titled(title)
    create(:lesson, title: title).tap do |lesson|
      lesson.audio.attach(io: StringIO.new("audio"), filename: "lesson.mp3", content_type: "audio/mpeg")
    end
  end

  def html = Nokogiri::HTML(response.body)

  let(:matn_book) do
    create(:book, title: "متن الأصول الثلاثة").tap do |book|
      book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "usul.pdf")
    end
  end
  let!(:matn) { scheduled(:book, position: 1, on: Date.new(2025, 11, 8), book: matn_book) }
  let!(:sat) { scheduled(:lesson, position: 2, on: Date.new(2025, 11, 8), matn_item: matn, lesson: lesson_titled("شرح الأصول ١")) }
  let!(:sun) { scheduled(:lesson, position: 3, on: Date.new(2025, 11, 9), matn_item: matn, lesson: lesson_titled("شرح الأصول ٢")) }
  let!(:mon) { scheduled(:lesson, position: 4, on: Date.new(2025, 11, 10), matn_item: matn, matn_page: 2, lesson: lesson_titled("شرح الأصول ٣")) }
  let!(:tue) { scheduled(:lesson, position: 5, on: Date.new(2025, 11, 11), matn_item: matn, lesson: lesson_titled("شرح الأصول ٤")) }
  let(:exam) { create(:exam, :with_questions, program: program, title: "اختبار الأصول الثلاثة") }
  let!(:exam_item) do
    create(:program_item, :exam, program: program, position: 6, exam: exam).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 12),
                           opens_at: riyadh.local(2025, 11, 12), closes_at: riyadh.local(2025, 11, 18, 22))
    end
  end
  let!(:next_sat) { scheduled(:lesson, position: 7, on: Date.new(2025, 11, 15), lesson: lesson_titled("شرح كشف الشبهات ١")) }

  def tick(*items)
    items.each { create(:lesson_completion, enrollment: enrollment, program_item: _1) }
  end

  def at(day, hour = 10, &) = travel_to(riyadh.local(2025, 11, day, hour), &)

  before { sign_in learner }

  describe "/my on a lesson day" do
    it "opens on today's lesson, with a play button, the tick and what comes next" do
      tick(sat, sun)
      at(10) { get learner_dashboard_path }

      card = html.at_css(".today_screen")
      expect(card.text).to include("درس اليوم", "متن الأصول الثلاثة · الدرس 3", "الدرس 3 من 5", "سمعتُ الدرس",
                                   "التالي: الدرس 4 · غدًا")
      expect(card.at_css("form[action='#{learner_cohort_play_path(cohort, mon.id)}']")).to be_present
      expect(card.at_css("form[action='#{learner_cohort_completions_path(cohort, program_item_id: mon.id)}']")).to be_present
      expect(card.at_css(".today_waiting")).to be_nil
    end

    it "shows the oldest unticked lesson instead of today's, with how many wait after it" do
      at(10) { get learner_dashboard_path }

      screen = html.at_css(".today_screen")
      expect(screen.text).to include("فاتك: الدرس 1", "متن الأصول الثلاثة · الدرس 1")
      expect(screen.text).not_to include("درس اليوم", "متأخر")
      expect(screen.at_css("form[action='#{learner_cohort_completions_path(cohort, program_item_id: mon.id)}']")).to be_nil
      expect(screen.at_css(".today_waiting").text.squish).to eq("في انتظارك أيضًا: درسان")
    end

    it "shows the oldest unticked lesson once today's is heard, under a short done line" do
      tick(mon)
      at(10) { get learner_dashboard_path }

      expect(html.at_css(".today_screen").text).to include("سمعتَ درس اليوم", "فاتك: الدرس 1", "متن الأصول الثلاثة · الدرس 1")
    end

    it "shows the done state with the next lesson and the week once everything released is heard" do
      tick(sat, sun, mon)
      at(10) { get learner_dashboard_path }

      screen = html.at_css(".today_screen")
      expect(screen.text).to include("سمعتَ درس اليوم", "الدرس التالي: الدرس 4 · غدًا")
      expect(screen.css(".today_week li").size).to eq(5)
      expect(screen.at_css("form[action^='#{learner_cohort_completions_path(cohort)}']")).to be_nil
    end
  end

  describe "the matn preview" do
    it "shows the lesson's page and its number" do
      create(:book_page, book: matn_book, number: 1)
      page = create(:book_page, book: matn_book, number: 2)
      tick(sat, sun)
      at(10) { get learner_dashboard_path }

      preview = html.at_css(".today_matn")
      expect(preview.text).to include("المتن · من ص 2")
      expect(preview.at_css("img")["src"]).to include(page.image.blob.key).or include(page.image.blob.signed_id)
    end

    it "falls back to page 1 without a page number when the lesson has none" do
      first = create(:book_page, book: matn_book, number: 1)
      at(8) { get learner_dashboard_path }

      preview = html.at_css(".today_matn")
      expect(preview.text).to include("المتن")
      expect(preview.text).not_to include("من ص")
      expect(preview.at_css("img")["src"]).to include(first.image.blob.key).or include(first.image.blob.signed_id)
    end

    it "shows only a link to the PDF when no page is rendered" do
      at(8) { get learner_dashboard_path }

      preview = html.at_css(".today_matn")
      expect(preview.at_css("img")).to be_nil
      expect(preview.at_css("a").text).to include("المتن")
      expect(html.at_css(".matn_reader")).to be_nil
    end

    def reader = html.at_css("[data-controller~='matn-reader']")
    def reader_pages = JSON.parse(reader["data-matn-reader-pages-value"])

    it "gives the reader every rendered page in order, opening at the lesson's page" do
      pages = [ 3, 1, 2 ].map { create(:book_page, book: matn_book, number: _1) }.sort_by(&:number)
      tick(sat, sun)
      at(10) { get learner_dashboard_path }

      expect(reader_pages.size).to eq(3)
      reader_pages.zip(pages).each { |url, page| expect(url).to include(page.image.blob.key).or include(page.image.blob.signed_id) }
      expect(JSON.parse(reader["data-matn-reader-numbers-value"])).to eq([ 1, 2, 3 ])
      expect(reader["data-matn-reader-start-page-value"]).to eq("2")
      expect(reader["data-matn-reader-lesson-page-value"]).to eq("2")
      expect(html.at_css("dialog.matn_reader")).to be_present
    end

    it "opens the reader at page 1 when the lesson has no page, or its page is not rendered" do
      [ 1, 3 ].each { create(:book_page, book: matn_book, number: _1) }

      at(8) { get learner_dashboard_path }
      expect(reader["data-matn-reader-start-page-value"]).to eq("1")
      expect(reader["data-matn-reader-lesson-page-value"]).to eq("0")

      tick(sat, sun)
      at(10) { get learner_dashboard_path }
      expect(html.at_css(".today_matn").text).not_to include("من ص")
      expect(reader["data-matn-reader-start-page-value"]).to eq("1")
      expect(reader["data-matn-reader-lesson-page-value"]).to eq("0")
    end

    it "shows nothing for a lesson without a matn" do
      tick(sat, sun, mon, tue)
      at(15) { get learner_dashboard_path }

      expect(html.at_css(".today_matn")).to be_nil
      expect(html.at_css(".today_screen").text).to include("شرح كشف الشبهات ١")
    end
  end

  describe "exams" do
    it "puts an open exam in a strip on a lesson day" do
      tick(sat, sun, mon, tue)
      at(15) { get learner_dashboard_path }

      strip = html.at_css(".today_exam")
      expect(strip.text).to include("اختبار الأصول الثلاثة", "يُغلق")
      expect(strip.at_css("a[href='#{learner_cohort_exam_path(cohort, exam)}']")).to be_present
    end

    it "says how many lessons are left, links the oldest, and has no start button when the exam is not ready" do
      tick(sat)
      at(15) { get learner_dashboard_path }

      strip = html.at_css(".today_exam")
      expect(strip.text).to include("أكمل 3 دروس ليُفتح الاختبار")
      expect(strip.at_css("a[href='#{learner_cohort_lesson_path(cohort, sun.id)}']")).to be_present
      expect(strip.at_css("a[href='#{learner_cohort_exam_path(cohort, exam)}']")).to be_nil
    end

    it "makes the open exam the main card on a day without a lesson, with the lessons it covers" do
      tick(sat, sun, mon, tue)
      at(13) { get learner_dashboard_path }

      screen = html.at_css(".today_screen")
      expect(screen.text).to include("لا درس اليوم", "الدرس التالي السبت", "الاختبار 1 من 1", "3 أسئلة")
      expect(screen.at_css("a.btn[href='#{learner_cohort_exam_path(cohort, exam)}']")).to be_present
      expect(screen.css(".today_exam_covers li").size).to eq(4)
      expect(screen.at_css(".today_exam_covers").text).to include("ص 2")
    end

    it "states the previous exam's result under the open exam card" do
      earlier = create(:exam, :with_questions, program: program, title: "اختبار الأصول الستة")
      earlier_item = create(:program_item, :exam, program: program, position: 0, exam: earlier)
      create(:cohort_slot, cohort: cohort, program_item: earlier_item, available_on: Date.new(2025, 11, 1),
                           opens_at: riyadh.local(2025, 11, 1), closes_at: riyadh.local(2025, 11, 4, 22))
      attempt = create(:exam_attempt, enrollment: enrollment, exam: earlier, score_percent: 66)
      earlier.questions.order(:position).each_with_index do |question, index|
        AttemptAnswer.create!(exam_attempt: attempt, question: question, choice: question.choices.find_by(correct: index < 2))
      end
      tick(sat, sun, mon, tue)

      at(13) { get learner_dashboard_path }

      expect(html.at_css(".today_previous_exam").text.squish).to eq("الاختبار السابق: اختبار الأصول الستة: 2 من 3")
      expect(html.at_css(".today_screen").text).to include("الاختبار 2 من 2")
    end

    it "says a missed exam closed, without a start button" do
      at(20) { get learner_dashboard_path }

      strip = html.at_css(".today_exam")
      expect(strip.text).to include("أُغلق اختبار الأصول الثلاثة ولم تقدّمه")
      expect(strip.at_css("a[href='#{learner_cohort_exam_path(cohort, exam)}']")).to be_nil
    end
  end

  describe "/my landing states" do
    it "keeps the empty state without an enrollment" do
      enrollment.destroy!
      get learner_dashboard_path

      expect(response.body).to include("لم تلتحق بأي برنامج بعد.")
      expect(html.at_css(".today_screen")).to be_nil
    end

    it "shows the start date and countdown before the cohort starts" do
      travel_to(riyadh.local(2025, 11, 1, 10)) { get learner_dashboard_path }

      expect(response.body).to include("تبدأ الدفعة يوم السبت 8 نوفمبر (بعد 7 أيام)")
      expect(html.at_css(".today_screen")).to be_nil
    end

    it "says the schedule is pending" do
      cohort.cohort_slots.delete_all
      at(10) { get learner_dashboard_path }

      expect(response.body).to include(I18n.t("programs.cohort.schedule_pending"))
      expect(html.at_css(".today_screen")).to be_nil
    end

    it "shows the certificate card, issuing it on /my when it is due" do
      tick(sat, sun, mon, tue, next_sat)
      create(:exam_attempt, enrollment: enrollment, exam: exam, score_percent: 90)

      expect { at(20) { get learner_dashboard_path } }.to change(Certificate, :count).by(1)
      expect(response.body).to include("مبارك! أتممت البرنامج")
      expect(html.at_css(".today_screen")).to be_nil
    end

    it "says a revoked certificate is revoked" do
      create(:certificate, enrollment: enrollment, revoked_at: Time.current)
      at(10) { get learner_dashboard_path }

      expect(response.body).to include("أُلغيت شهادتك رقم")
      expect(html.at_css(".today_screen")).to be_nil
    end

    it "shows the started, unfinished enrollment and lists the others" do
      finished_program = create(:program, title: "برنامج منتهٍ", published: true).tap { |p| p.update!(domains: [ domain ]) }
      finished_cohort = create(:cohort, program: finished_program, name: "دفعة سابقة", starts_on: Date.new(2025, 1, 1))
      finished = create(:enrollment, learner: learner, cohort: finished_cohort, domain: domain, enrolled_at: 1.minute.from_now)
      create(:certificate, enrollment: finished)

      at(10) { get learner_dashboard_path }

      expect(html.css(".today_screen").size).to eq(1)
      expect(html.at_css(".today_screen").text).to include("متن الأصول الثلاثة · الدرس 1")
      others = html.at_css("#other_enrollments")
      expect(others.text).to include("برنامج منتهٍ", "دفعة سابقة")
      expect(others.at_css("a[href='#{learner_cohort_path(finished_cohort)}']")).to be_present
    end
  end

  describe "/my with several programs being followed" do
    let(:other_program) { create(:program, title: "برنامج الفقه", published: true).tap { |p| p.update!(domains: [ domain ]) } }
    let(:other_cohort) { create(:cohort, program: other_program, starts_on: Date.new(2025, 11, 8)) }
    let!(:other_enrollment) { create(:enrollment, learner: learner, cohort: other_cohort, domain: domain, enrolled_at: 1.minute.from_now) }
    let!(:other_lesson) do
      create(:program_item, :lesson, program: other_program, position: 1).tap do |item|
        create(:cohort_slot, cohort: other_cohort, program_item: item, available_on: Date.new(2025, 11, 9))
      end
    end

    def repeated_ids = html.css(".today_screen [id]").map { _1["id"] }.tally.select { |_, count| count > 1 }
    def screen_cohorts = html.css(".today_screen").map { _1["data-today-cohort"].to_i }

    it "shows each program's oldest unticked lesson, the longest-waiting first" do
      at(10) { get learner_dashboard_path }

      expect(screen_cohorts).to eq([ cohort.id, other_cohort.id ])
      expect(html.css(".today_lesson").size).to eq(2)
      expect(html.at_css("#other_enrollments")).to be_nil

      tick(sat, sun)
      at(10) { get learner_dashboard_path }

      expect(screen_cohorts).to eq([ other_cohort.id, cohort.id ])
      expect(html.css(".today_screen").last.text).to include("درس اليوم", "متن الأصول الثلاثة · الدرس 3")
    end

    it "puts a program with nothing left to do now last, after one with an open exam" do
      create(:lesson_completion, enrollment: other_enrollment, program_item: other_lesson)
      create(:program_item, :lesson, program: other_program, position: 2).tap do |item|
        create(:cohort_slot, cohort: other_cohort, program_item: item, available_on: Date.new(2025, 11, 20))
      end
      tick(sat, sun, mon, tue)
      at(13) { get learner_dashboard_path }

      expect(screen_cohorts).to eq([ cohort.id, other_cohort.id ])
    end

    it "repeats no element id" do
      create(:book_page, book: matn_book, number: 1)
      other_matn = create(:program_item, :book, program: other_program, position: 0, book: matn_book)
      create(:cohort_slot, cohort: other_cohort, program_item: other_matn, available_on: Date.new(2025, 11, 8))
      other_lesson.update!(matn_item: other_matn)
      at(10) { get learner_dashboard_path }

      expect(html.css("dialog.matn_reader").size).to eq(2)
      expect(repeated_ids).to be_empty

      upcoming = create(:program_item, :lesson, program: other_program, position: 2)
      create(:cohort_slot, cohort: other_cohort, program_item: upcoming, available_on: Date.new(2025, 11, 10))
      tick(sun)
      create(:lesson_completion, enrollment: other_enrollment, program_item: other_lesson)
      at(9) { get learner_dashboard_path }

      expect(html.css(".today_done").size).to eq(2)
      expect(repeated_ids).to be_empty
    end
  end

  describe "/my/cohorts/:id/lessons/:item" do
    it "links back to /my when other lessons wait" do
      at(10) { get learner_cohort_lesson_path(cohort, sat) }

      expect(html.at_css(".today_waiting a[href='#{learner_dashboard_path}']").text).to include("درسان")
    end

    it "shows any available lesson with the same template" do
      at(10) { get learner_cohort_lesson_path(cohort, sat) }

      expect(response).to have_http_status(:ok)
      screen = html.at_css(".today_screen")
      expect(screen.text).to include("متن الأصول الثلاثة · الدرس 1", "سمعتُ الدرس")
      expect(screen.text).not_to include("درس اليوم")
      expect(screen.at_css(".today_lesson").text).not_to include("شرح الأصول ١")
    end

    it "keeps a lesson title that says more than the matn's name under the heading" do
      sat.lesson.update!(title: "باب فضل التوحيد")
      at(10) { get learner_cohort_lesson_path(cohort, sat) }

      expect(html.at_css(".today_lesson").text).to include("متن الأصول الثلاثة · الدرس 1", "باب فضل التوحيد")
    end

    it "numbers the heading within the lesson's matn and keeps the program-wide number under it" do
      transcript = scheduled(:book, position: 8, on: Date.new(2025, 11, 8), book: create(:book, title: "تفريغ"), hidden: true)
      second_matn = scheduled(:book, position: 9, on: Date.new(2025, 11, 8), book: create(:book, title: "القواعد الأربع"))
      next_sat.update!(matn_item: second_matn)

      at(15) { get learner_cohort_lesson_path(cohort, next_sat) }

      card = html.at_css(".today_lesson").text
      expect(card).to include("القواعد الأربع · الدرس 1", "الدرس 5 من 5")
      expect(card).not_to include("القواعد الأربع · الدرس 5", transcript.book.title)
    end

    it "is not found for a released lesson of another learner's cohort, an unreleased or hidden item, or a book" do
      other_cohort = create(:cohort, program: program)
      create(:enrollment, cohort: other_cohort, domain: domain)
      hidden = scheduled(:lesson, position: 20, on: Date.new(2025, 11, 8), hidden: true)

      at(10) do
        [ learner_cohort_lesson_path(other_cohort, sat), learner_cohort_lesson_path(cohort, next_sat),
          learner_cohort_lesson_path(cohort, hidden), learner_cohort_lesson_path(cohort, matn) ].each do |path|
          get path
          expect(response).to have_http_status(:not_found), path
        end
      end
    end

    it "requires a signed-in learner" do
      sign_out learner
      get learner_cohort_lesson_path(cohort, sat)

      expect(response).to redirect_to(new_learner_session_path)
    end
  end

  describe "ticking from the screen" do
    it "creates the completion and re-renders the screen in its done state" do
      tick(sat, sun)

      at(10) do
        expect { post learner_cohort_completions_path(cohort, program_item_id: mon.id), headers: turbo_stream }
          .to change(LessonCompletion, :count).by(1)
      end

      stream = html.at_css("turbo-stream[action='replace'][targets$=':not([data-today-item])']")
      expect(stream["targets"]).to include("[data-today-cohort='#{cohort.id}']")
      expect(stream.inner_html).to include("سمعتَ درس اليوم")
    end

    it "keeps the lesson page on the lesson it shows, marked heard" do
      at(10) { get learner_cohort_lesson_path(cohort, sat) }
      expect(html.at_css(".today_screen")["data-today-item"]).to eq(sat.id.to_s)

      at(10) { post learner_cohort_completions_path(cohort, program_item_id: sat.id), headers: turbo_stream }

      stream = html.at_css("turbo-stream[action='replace'][targets$=\"[data-today-item='#{sat.id}']\"]")
      expect(stream.inner_html).to include("شرح الأصول ١", "سمعتَ هذا الدرس")
    end

    it "only targets the screens of the cohort the ticked lesson belongs to" do
      other_program = create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) }
      other_cohort = create(:cohort, program: other_program, starts_on: Date.new(2025, 11, 8))
      create(:enrollment, learner: learner, cohort: other_cohort, domain: domain)
      other_lesson = create(:program_item, :lesson, program: other_program, position: 1)
      create(:cohort_slot, cohort: other_cohort, program_item: other_lesson, available_on: Date.new(2025, 11, 8))

      at(10) { post learner_cohort_completions_path(other_cohort, program_item_id: other_lesson.id), headers: turbo_stream }

      targets = html.css("turbo-stream[targets]").map { _1["targets"] }.grep(/today_screen/)
      expect(targets.size).to eq(2)
      expect(targets).to all(include("[data-today-cohort='#{other_cohort.id}']"))
    end
  end
end
