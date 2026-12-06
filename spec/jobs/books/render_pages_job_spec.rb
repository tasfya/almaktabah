require "rails_helper"

RSpec.describe Books::RenderPagesJob, type: :job do
  let(:book) { create(:book) }

  before do
    book.file.attach(io: Rails.root.join("spec/files/three_pages.pdf").open,
                     filename: "three_pages.pdf", content_type: "application/pdf")
  end

  def image_of(page)
    page.image.blob.open { |file| Vips::Image.new_from_file(file.path) }
  end

  context "with a matn of a visible program item" do
    before { create(:program_item, :book, book: book) }

    it "renders each PDF page as a greyscale WebP about 720 px wide" do
      described_class.perform_now(book)

      pages = book.book_pages.order(:number)
      expect(pages.map(&:number)).to eq([ 1, 2, 3 ])
      pages.each do |page|
        expect(page.image.blob.content_type).to eq("image/webp")
        image = image_of(page)
        expect(image.width).to eq(720)
        expect([ (image[0] - image[1]).abs.max, (image[1] - image[2]).abs.max ].max).to be <= 4
      end
    end

    it "renders page N from PDF page N" do
      described_class.perform_now(book)

      portrait, landscape = [ 1, 2 ].map { |n| image_of(book.page(n)) }
      expect(portrait.height).to be > portrait.width
      expect(landscape.height).to be < landscape.width
    end

    it "creates nothing new when run again" do
      described_class.perform_now(book)
      blob_ids = book.book_pages.map { |page| page.image.blob.id }

      expect { described_class.perform_now(book) }.not_to change(BookPage, :count)
      expect(book.book_pages.reload.map { |page| page.image.blob.id }).to match_array(blob_ids)
    end

    it "renders only the pages that are missing" do
      described_class.perform_now(book)
      book.page(2).destroy

      expect { described_class.perform_now(book) }.to change(BookPage, :count).by(1)
      expect(book.reload.page(2).image).to be_attached
    end

    it "renders the pages again when the PDF is replaced" do
      described_class.perform_now(book)
      old_blob_ids = book.book_pages.map { |page| page.image.blob.id }

      book.file.attach(io: Rails.root.join("spec/files/sample.pdf").open,
                       filename: "sample.pdf", content_type: "application/pdf")
      described_class.perform_now(book.reload)

      pages = book.book_pages.reload
      expect(pages.map(&:number)).to eq([ 1 ])
      expect(pages.map(&:source_checksum)).to eq([ book.file.blob.checksum ])
      expect(old_blob_ids).not_to include(pages.first.image.blob.id)
    end

    it "renders nothing for a book without a file" do
      book.file.purge
      expect { described_class.perform_now(book.reload) }.not_to change(BookPage, :count)
    end
  end

  it "refuses a book that only a hidden item points at, such as a lesson transcript" do
    create(:program_item, :book, book: book, hidden: true)

    expect { described_class.perform_now(book) }.not_to change(BookPage, :count)
  end

  it "refuses a book that is hidden in one program even if visible in another" do
    create(:program_item, :book, book: book)
    create(:program_item, :book, book: book, hidden: true)

    expect { described_class.perform_now(book) }.not_to change(BookPage, :count)
  end

  it "refuses a book in no program" do
    expect { described_class.perform_now(book) }.not_to change(BookPage, :count)
  end
end
