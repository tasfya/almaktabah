require "rails_helper"

RSpec.describe BookPage, type: :model do
  let(:book) { create(:book) }

  it "is unique per book and number" do
    create(:book_page, book: book, number: 1)
    duplicate = build(:book_page, book: book, number: 1)

    expect(duplicate).not_to be_valid
    expect(duplicate.errors).to include(:number)
  end

  it "numbers pages from 1" do
    expect(build(:book_page, book: book, number: 0)).not_to be_valid
    expect(build(:book_page, book: book, number: 1.5)).not_to be_valid
  end

  describe "on Book" do
    it "finds a rendered page by number and counts rendered pages" do
      page = create(:book_page, book: book, number: 2)
      create(:book_page, book: book, number: 1)
      create(:book_page, number: 1)

      expect(book.page(2)).to eq(page)
      expect(book.page(3)).to be_nil
      expect(book.page_count).to eq(2)
    end

    it "keeps the pages column, which records the printed page count" do
      book.update!(pages: 150)
      expect(book.reload.pages).to eq(150)
    end

    it "removes its rendered pages when the book is destroyed" do
      create(:book_page, book: book, number: 1)
      expect { book.destroy }.to change(BookPage, :count).by(-1)
    end
  end

  describe "Book#matn_of_visible_item?" do
    it "is true for a book that a visible program item points at" do
      create(:program_item, :book, book: book)
      expect(book.matn_of_visible_item?).to be true
    end

    it "is false for a book only a hidden item points at" do
      create(:program_item, :book, book: book, hidden: true)
      expect(book.matn_of_visible_item?).to be false
    end

    it "is false for a book that is hidden in any program, even if visible in another" do
      create(:program_item, :book, book: book)
      create(:program_item, :book, book: book, hidden: true)
      expect(book.matn_of_visible_item?).to be false
    end

    it "is false for a book in no program" do
      expect(book.matn_of_visible_item?).to be false
    end
  end
end
