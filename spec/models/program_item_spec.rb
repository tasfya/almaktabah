require "rails_helper"

RSpec.describe ProgramItem, type: :model do
  it "requires exactly the reference matching its kind" do
    lesson_item = build(:program_item, :lesson)
    expect(lesson_item).to be_valid

    lesson_item.book = create(:book)
    expect(lesson_item).not_to be_valid
    expect(lesson_item.errors).to be_of_kind(:book_id, :present)

    expect(build(:program_item, kind: :lesson, lesson: nil)).not_to be_valid
    expect(build(:program_item, :book, kind: :lesson)).not_to be_valid
  end

  it "rejects two references at the DB level" do
    item = create(:program_item, :lesson)
    expect { item.update_columns(book_id: create(:book).id) }.to raise_error(ActiveRecord::StatementInvalid)
  end

  it "rejects a missing reference at the DB level" do
    item = create(:program_item, :lesson)
    expect { item.update_columns(lesson_id: nil) }.to raise_error(ActiveRecord::StatementInvalid)
  end

  it "keeps positions unique within a program" do
    item = create(:program_item)
    duplicate = build(:program_item, program: item.program, position: item.position)
    expect(duplicate).not_to be_valid
  end

  it "is visible by default" do
    expect(ProgramItem.new.hidden).to be(false)
  end

  describe "#display_title" do
    it "uses title_override first" do
      expect(build(:program_item, :lesson, title_override: "Override").display_title).to eq("Override")
    end

    it "falls back to the lesson title" do
      item = build(:program_item, :lesson)
      expect(item.display_title).to eq(item.lesson.title)
    end

    it "falls back to the book title" do
      item = build(:program_item, :book)
      expect(item.display_title).to eq(item.book.title)
    end

    it "falls back to the exam title" do
      item = build(:program_item, :exam)
      expect(item.display_title).to eq(item.exam.title)
    end
  end

  it "rejects an exam of another program" do
    item = build(:program_item, :exam)
    item.exam = create(:exam)
    expect(item).not_to be_valid
  end

  it "keeps a referenced lesson or book from being deleted" do
    lesson_item = create(:program_item, :lesson)
    book_item = create(:program_item, :book)
    expect(lesson_item.lesson.destroy).to be(false)
    expect(book_item.book.destroy).to be(false)
    expect(ProgramItem.count).to eq(2)
  end

  describe "matn link" do
    let(:program) { create(:program) }
    let(:matn) { create(:program_item, :book, program: program) }
    let(:lesson_item) { build(:program_item, :lesson, program: program) }

    it "links a lesson to a visible book item of its program" do
      lesson_item.matn_item = matn
      lesson_item.matn_page = 12

      expect(lesson_item).to be_valid
      expect(lesson_item.matn_book).to eq(matn.book)
    end

    it "rejects a hidden book item" do
      lesson_item.matn_item = create(:program_item, :book, program: program, hidden: true)

      expect(lesson_item).not_to be_valid
      expect(lesson_item.errors).to be_of_kind(:matn_item, :invalid)
    end

    it "rejects a book item of another program" do
      lesson_item.matn_item = create(:program_item, :book)

      expect(lesson_item).not_to be_valid
      expect(lesson_item.errors).to be_of_kind(:matn_item, :invalid)
    end

    it "rejects an item that is not a book" do
      lesson_item.matn_item = create(:program_item, :lesson, program: program)

      expect(lesson_item).not_to be_valid
      expect(lesson_item.errors).to be_of_kind(:matn_item, :invalid)
    end

    it "lets only lesson items have a matn" do
      book_item = build(:program_item, :book, program: program, matn_item: matn)

      expect(book_item).not_to be_valid
      expect(book_item.errors).to be_of_kind(:matn_item, :present)
    end

    it "requires a matn for a page" do
      lesson_item.matn_page = 3

      expect(lesson_item).not_to be_valid
      expect(lesson_item.errors).to be_of_kind(:matn_page, :present)
    end

    it "requires the page to be a whole number from 1" do
      lesson_item.matn_item = matn
      [ 0, -1, 1.5 ].each do |page|
        lesson_item.matn_page = page
        expect(lesson_item).not_to be_valid
        expect(lesson_item.errors).to include(:matn_page)
      end
    end

    it "has no matn book without a link" do
      expect(lesson_item.matn_book).to be_nil
    end

    it "offers no matn book once the linked item is hidden" do
      lesson_item.update!(matn_item: matn)
      matn.update!(hidden: true)

      expect(lesson_item.reload.matn_book).to be_nil
    end

    it "unlinks its lessons when the matn item is deleted" do
      lesson_item.update!(matn_item: matn, matn_page: 4)

      matn.destroy!

      expect(lesson_item.reload).to have_attributes(matn_item_id: nil, matn_page: nil)
    end
  end
end
