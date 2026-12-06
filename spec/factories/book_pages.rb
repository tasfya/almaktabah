FactoryBot.define do
  factory :book_page do
    book
    sequence(:number)
    source_checksum { book.file.blob&.checksum || "unknown" }

    after(:build) do |page|
      page.image.attach(io: Rails.root.join("spec/files/thumbnail.jpg").open,
                        filename: "page.jpg", content_type: "image/jpeg")
    end
  end
end
