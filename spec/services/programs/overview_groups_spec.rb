require "rails_helper"

RSpec.describe Programs::OverviewGroups do
  include ActiveSupport::Testing::TimeHelpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:program) { create(:program) }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let(:enrollment) { create(:enrollment, cohort: cohort) }
  let(:today) { riyadh.local(2025, 11, 16, 9) }

  def scheduled(kind, position:, on: Date.new(2025, 11, 8), **attributes)
    item = create(:program_item, kind, program: program, position: position, **attributes)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    item
  end

  def scheduled_exam(position:, opens: Date.new(2025, 11, 12))
    item = create(:program_item, :exam, program: program, position: position, exam: create(:exam, :with_questions, program: program))
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: opens,
                         opens_at: riyadh.local(opens.year, opens.month, opens.day), closes_at: riyadh.local(2025, 11, 18, 22))
    item
  end

  def tick(*items)
    items.each { create(:lesson_completion, enrollment: enrollment, program_item: _1) }
  end

  def groups(at: today)
    described_class.new(Programs::Progress.new(enrollment, at: at)).groups
  end

  let!(:matn_a) { scheduled(:book, position: 1) }
  let!(:a1) { scheduled(:lesson, position: 2, matn_item: matn_a) }
  let!(:transcript) { scheduled(:book, position: 3, hidden: true) }
  let!(:a2) { scheduled(:lesson, position: 4, matn_item: matn_a, on: Date.new(2025, 11, 9)) }
  let!(:exam) { scheduled_exam(position: 5) }
  let!(:matn_b) { scheduled(:book, position: 6, on: Date.new(2025, 11, 15)) }
  let!(:b1) { scheduled(:lesson, position: 7, matn_item: matn_b, on: Date.new(2025, 11, 15)) }
  let!(:b2) { scheduled(:lesson, position: 8, matn_item: matn_b, on: Date.new(2025, 11, 22)) }
  let!(:matn_c) { scheduled(:book, position: 9, on: Date.new(2025, 11, 29)) }
  let!(:c1) { scheduled(:lesson, position: 10, matn_item: matn_c, on: Date.new(2025, 11, 29)) }

  it "groups the items by matn in program order; the matn opens its group and exams sit where they fall" do
    expect(groups.map { _1[:matn] }).to eq([ matn_a, matn_b, matn_c ])
    expect(groups.map { _1[:items] }).to eq([ [ matn_a, a1, a2, exam ], [ matn_b, b1, b2 ], [ matn_c, c1 ] ])
  end

  it "never lists a hidden item" do
    expect(groups.flat_map { _1[:items] }).not_to include(transcript)
  end

  it "counts ticked lessons over the group's lessons" do
    tick(a1, b1)

    expect(groups.map { _1.slice(:done, :total) }).to eq([ { done: 1, total: 2 }, { done: 1, total: 2 }, { done: 0, total: 1 } ])
  end

  it "marks finished groups done, the one in progress current and the ones not released yet future" do
    tick(a1, a2)
    create(:exam_attempt, enrollment: enrollment, exam: exam.exam, submitted_at: today)

    expect(groups.map { _1[:state] }).to eq(%i[done current future])
  end

  it "keeps a group current while its exam can still be taken, even with every lesson ticked" do
    tick(a1, a2)

    expect(groups.map { _1[:state] }).to eq(%i[current current future])
  end

  it "keeps every group with an unticked released lesson open, so a learner behind sees both" do
    expect(groups(at: riyadh.local(2025, 11, 22, 9)).map { _1[:state] }).to eq(%i[current current future])
  end

  it "puts lessons with no matn in a group of their own instead of the previous matn's" do
    stray = scheduled(:lesson, position: 11, on: Date.new(2025, 11, 29))

    expect(groups.last).to include(matn: nil, items: [ stray ])
  end

  it "treats a matn hidden after linking as no matn, so its title never heads a group" do
    matn_c.update_column(:hidden, true)

    expect(groups.map { _1[:matn] }).to eq([ matn_a, matn_b, nil ])
    expect(groups.last[:items]).to eq([ c1 ])
  end

  it "gives an unlinked program a single group, as a plain list" do
    ProgramItem.update_all(matn_item_id: nil)

    expect(groups.size).to eq(1)
    expect(groups.first).to include(matn: nil, items: [ matn_a, a1, a2, exam, matn_b, b1, b2, matn_c, c1 ])
  end

  it "attaches books and exams that come before any lesson to the first group" do
    intro = scheduled(:book, position: 0)

    expect(groups.first[:items].first).to eq(intro)
    expect(groups.first[:matn]).to be_nil
  end

  it "numbers weeks from the cohort's start date" do
    overview = described_class.new(Programs::Progress.new(enrollment, at: today))

    expect([ a1, a2, b1, b2 ].map { overview.week_number(_1) }).to eq([ 1, 1, 2, 3 ])
  end
end
