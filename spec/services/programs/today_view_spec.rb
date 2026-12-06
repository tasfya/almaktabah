require "rails_helper"

RSpec.describe Programs::TodayView do
  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:program) { create(:program) }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let(:enrollment) { create(:enrollment, cohort: cohort) }

  # Saturday 8 to Tuesday 11 November 2025: one lesson a day, then an exam
  # open from Wednesday 12 to the next Tuesday 18 at 22:00, overlapping the
  # lessons of Saturday 15 and Sunday 16.
  def lesson(position, on:, **attributes)
    item = create(:program_item, :lesson, program: program, position: position, **attributes)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    item
  end

  def exam(position, opens_on:, closes_on:)
    item = create(:program_item, :exam, program: program, position: position, exam: create(:exam, :with_questions, program: program))
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: opens_on,
                         opens_at: riyadh.local(opens_on.year, opens_on.month, opens_on.day),
                         closes_at: riyadh.local(closes_on.year, closes_on.month, closes_on.day, 22))
    item
  end

  def tick(*items)
    items.each { create(:lesson_completion, enrollment: enrollment, program_item: _1) }
  end

  def view_at(year, month, day, hour = 10)
    described_class.new(Programs::Progress.new(enrollment, at: riyadh.local(year, month, day, hour)))
  end

  let!(:sat) { lesson(1, on: Date.new(2025, 11, 8)) }
  let!(:sun) { lesson(2, on: Date.new(2025, 11, 9)) }
  let!(:mon) { lesson(3, on: Date.new(2025, 11, 10)) }
  let!(:tue) { lesson(4, on: Date.new(2025, 11, 11)) }
  let!(:first_exam) { exam(5, opens_on: Date.new(2025, 11, 12), closes_on: Date.new(2025, 11, 18)) }
  let!(:next_sat) { lesson(6, on: Date.new(2025, 11, 15)) }
  let!(:next_sun) { lesson(7, on: Date.new(2025, 11, 16)) }

  describe "main card" do
    it "is today's lesson when it is due and not ticked" do
      tick(sat, sun)
      view = view_at(2025, 11, 10)

      expect(view.main_item).to eq(mon)
      expect(view.main_reason).to eq(:today)
    end

    it "is today's lesson even when older ones are unticked, which go to the catch-up list" do
      view = view_at(2025, 11, 10)

      expect(view.main_item).to eq(mon)
      expect(view.main_reason).to eq(:today)
      expect(view.catch_up_items).to eq([ sat, sun ])
    end

    it "is the oldest unticked lesson once today's is ticked" do
      tick(mon)
      view = view_at(2025, 11, 10)

      expect(view.main_item).to eq(sat)
      expect(view.main_reason).to eq(:catch_up)
      expect(view.catch_up_items).to eq([ sun ])
    end

    it "is empty once every released lesson is ticked, with the next lesson and its date" do
      tick(sat, sun, mon)
      view = view_at(2025, 11, 10)

      expect(view.main_item).to be_nil
      expect(view.main_reason).to be_nil
      expect(view.catch_up_items).to eq([])
      expect(view.next_lesson).to eq(item: tue, on: Date.new(2025, 11, 11))
      expect(view.lesson_day?).to be(true)
    end

    it "never shows a hidden lesson" do
      mon.update!(hidden: true)
      tick(sat, sun)
      view = view_at(2025, 11, 10)

      expect(view.main_item).to be_nil
      expect(view.lesson_day?).to be(false)
    end
  end

  describe "#lesson_day?" do
    it "is true on a day with a lesson slot, ticked or not, and false on an exam day" do
      tick(sat)
      expect(view_at(2025, 11, 8).lesson_day?).to be(true)
      expect(view_at(2025, 11, 12).lesson_day?).to be(false)
    end
  end

  describe "#next_lesson" do
    it "is the first lesson released after today" do
      expect(view_at(2025, 11, 12).next_lesson).to eq(item: next_sat, on: Date.new(2025, 11, 15))
    end

    it "is nil after the last lesson" do
      expect(view_at(2025, 11, 20).next_lesson).to be_nil
    end
  end

  describe "#exam_notice" do
    it "is :open with nothing left when every earlier lesson is ticked and the window is open" do
      tick(sat, sun, mon, tue)

      expect(view_at(2025, 11, 12).exam_notice).to eq(item: first_exam, state: :open, lessons_left: 0)
    end

    it "is nil while the exam is locked" do
      expect(view_at(2025, 11, 10).exam_notice).to be_nil
    end

    it "is nil once the exam is submitted" do
      tick(sat, sun, mon, tue)
      create(:exam_attempt, enrollment: enrollment, exam: first_exam.exam, submitted_at: riyadh.local(2025, 11, 12, 12), score_percent: 90)

      expect(view_at(2025, 11, 13).exam_notice).to be_nil
    end

    it "is :missed after the window closed, until the next exam's window opens" do
      second_exam = exam(8, opens_on: Date.new(2025, 11, 26), closes_on: Date.new(2025, 12, 2))

      expect(view_at(2025, 11, 20).exam_notice).to eq(item: first_exam, state: :missed, lessons_left: 4)
      expect(view_at(2025, 11, 26, 12).exam_notice).to eq(item: second_exam, state: :not_ready, lessons_left: 6)
    end

    it "keeps showing the last exam as :missed when no exam follows it" do
      expect(view_at(2025, 11, 30).exam_notice).to include(item: first_exam, state: :missed)
    end

    it "stops showing a missed exam once a later one opens, even if that one is locked for want of questions" do
      later = exam(8, opens_on: Date.new(2025, 11, 26), closes_on: Date.new(2025, 12, 2))
      later.exam.questions.destroy_all

      expect(view_at(2025, 11, 27).exam_notice).to be_nil
    end
  end

  describe "behind with exam window open" do
    it "keeps today's lesson as the main card, the older ones in catch-up, and the exam :not_ready with the count" do
      tick(sat)
      view = view_at(2025, 11, 15)

      expect(view.main_item).to eq(next_sat)
      expect(view.main_reason).to eq(:today)
      expect(view.catch_up_items).to eq([ sun, mon, tue ])
      expect(view.exam_notice).to eq(item: first_exam, state: :not_ready, lessons_left: 3)
    end
  end

  describe "#exam_covers" do
    it "is the visible lessons between the previous exam and this one, by position" do
      second_exam = exam(8, opens_on: Date.new(2025, 11, 26), closes_on: Date.new(2025, 12, 2))
      next_sun.update!(hidden: true)
      view = view_at(2025, 11, 10)

      expect(view.exam_covers(first_exam)).to eq([ sat, sun, mon, tue ])
      expect(view.exam_covers(second_exam)).to eq([ next_sat ])
    end
  end

  describe "#previous_exam_result" do
    let!(:second_exam) { exam(8, opens_on: Date.new(2025, 11, 26), closes_on: Date.new(2025, 12, 2)) }

    def submit(exam_item, correct:)
      attempt = create(:exam_attempt, enrollment: enrollment, exam: exam_item.exam, score_percent: correct * 100 / 3)
      exam_item.exam.questions.order(:position).each_with_index do |question, index|
        choice = question.choices.find_by(correct: index < correct)
        AttemptAnswer.create!(exam_attempt: attempt, question: question, choice: choice)
      end
    end

    it "is the submitted exam before this one, with the right answers out of its questions" do
      submit(first_exam, correct: 2)

      expect(view_at(2025, 11, 26).previous_exam_result(second_exam)).to eq(item: first_exam, correct: 2, total: 3)
    end

    it "is nil when the exam before was not submitted, or when there is none" do
      view = view_at(2025, 11, 26)

      expect(view.previous_exam_result(second_exam)).to be_nil
      expect(view.previous_exam_result(first_exam)).to be_nil
    end
  end

  describe "#week_items" do
    it "lists the current week's lessons and exams, from Saturday" do
      expect(view_at(2025, 11, 10).week_items).to eq([ sat, sun, mon, tue, first_exam ])
      expect(view_at(2025, 11, 15).week_items).to eq([ next_sat, next_sun ])
    end

    it "starts the week on the first lesson weekday, even when the cohort started on a Sunday" do
      cohort.update!(starts_on: Date.new(2025, 11, 9))

      expect(view_at(2025, 11, 11).week_items).to eq([ sat, sun, mon, tue, first_exam ])
      expect(view_at(2025, 11, 15).week_items).to eq([ next_sat, next_sun ])
    end
  end
end
