FactoryBot.define do
  factory :series do
    title { Faker::Book.title }
    description { Faker::Lorem.paragraph }
    category { Faker::Book.genre }
    scholar { association(:scholar) }
    published { true }


    trait :with_lessons do
      after(:create) { |series| create_list(:lesson, 5, series: series) }
    end

    transient do
      assign_domain { true }
    end

    after(:create) do |serie, evaluator|
      if evaluator.assign_domain
        serie.domains = [ Domain.find_or_create_by(host: "localhost") ]
      end
    end

    # Series#listed? needs a published lesson before the series is searchable.
    trait :with_published_lesson do
      after(:create) do |serie|
        create(:lesson, series: serie, published: true, published_at: 1.day.ago)
      end
    end

    trait :without_domain do
      assign_domain { false }
    end

    trait :with_explainable do
      after(:build) do |serie|
        serie.explainable.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "matn.pdf", content_type: "application/pdf")
      end
    end
  end
end
