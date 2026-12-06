require "open3"

# Renders a matn's PDF pages to light greyscale WebP images for the learner reader.
# Pages are rasterized by pdftoppm in a subprocess: Active Storage blocks libvips's
# untrusted loaders (pdfload among them) process-wide, and that block stays in place.
module Books
  class RenderPagesJob < ApplicationJob
    queue_as :default

    WIDTH = 720
    QUALITY = 60

    def self.pdf_page_count(path)
      count = run("pdfinfo", path)[/^Pages:\s+(\d+)/, 1].to_i
      raise "pdfinfo reported no pages for #{path}" unless count.positive?
      count
    end

    def self.run(*command)
      output, error, status = Open3.capture3(*command)
      raise "#{command.first} failed (#{status.exitstatus}): #{error}" unless status.success?
      output
    end

    def perform(book)
      return unless book.matn_of_visible_item? && book.file.attached?

      # Pages rendered from an earlier upload of the PDF are stale.
      checksum = book.file.blob.checksum
      book.book_pages.where.not(source_checksum: checksum).destroy_all
      rendered = book.book_pages.joins(:image_attachment).pluck(:number)

      book.file.open do |pdf|
        missing = (1..self.class.pdf_page_count(pdf.path)).to_a - rendered
        missing.each { |number| render_page(book, pdf.path, number, checksum) }
      end
    end

    private

    def render_page(book, path, number, checksum)
      Dir.mktmpdir("book-page", Rails.root.join("tmp")) do |dir|
        prefix = File.join(dir, "page")
        # pdftoppm's -scale-to-x ignores a page's /Rotate, so render large and fit the width here.
        self.class.run("pdftoppm", "-f", number.to_s, "-l", number.to_s, "-singlefile", "-gray", "-png",
                       "-scale-to", (WIDTH * 2).to_s, path, prefix)
        image = Vips::Image.thumbnail("#{prefix}.png", WIDTH, height: 10 * WIDTH, size: :down)
        webp = image.colourspace(:b_w).webpsave_buffer(Q: QUALITY, strip: true)

        page = book.book_pages.find_or_initialize_by(number: number)
        page.source_checksum = checksum
        page.image.attach(io: StringIO.new(webp), filename: "#{book.id}-#{number}.webp", content_type: "image/webp")
        page.save!
      end
    end
  end
end
