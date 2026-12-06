require "rails_helper"

RSpec.describe LessonPosition do
  let(:enrollment) { create(:enrollment) }
  let(:item) { create(:program_item, :lesson, program: enrollment.cohort.program) }

  it "keeps one position per enrollment and lesson" do
    described_class.create!(enrollment: enrollment, program_item: item, seconds: 5)

    duplicate = described_class.new(enrollment: enrollment, program_item: item, seconds: 9)
    expect(duplicate).not_to be_valid
  end

  it "accepts whole, non-negative seconds only" do
    expect(described_class.new(enrollment: enrollment, program_item: item, seconds: 0)).to be_valid
    [ -1, 1.5, nil, LessonPosition::MAX_SECONDS + 1 ].each do |seconds|
      expect(described_class.new(enrollment: enrollment, program_item: item, seconds: seconds)).not_to be_valid, seconds.inspect
    end
  end
end
