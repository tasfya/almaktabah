# frozen_string_literal: true

require "rails_helper"

RSpec.describe SitemapService do
  let!(:domain) { create(:domain, host: "localhost") }
  let!(:scholar) { create(:scholar) }
  let(:service) { described_class.new(domain) }

  describe "#content_type_pages" do
    it "excludes empty content types" do
      pages = service.content_type_pages
      types = pages.map { |p| p[:type] }.uniq
      expect(types).to include(:listings, :static)
      expect(types).not_to include(:articles)
    end

    it "includes content types with records" do
      article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
      article.domains << domain
      fresh_service = described_class.new(domain)
      types = fresh_service.content_type_pages.map { |p| p[:type] }.uniq
      expect(types).to include(:articles)
    end

    it "returns page numbers starting at 1" do
      pages = service.content_type_pages
      expect(pages.all? { |p| p[:page] >= 1 }).to be true
    end
  end

  describe "#urls_for" do
    context "with static type" do
      it "returns root and about URLs" do
        urls = service.urls_for(:static)
        expect(urls.map { |u| u[:loc] }).to contain_exactly(:root, :about)
      end
    end

    context "with articles" do
      let!(:article) do
        article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
        article.domains << domain
        article
      end

      it "returns published articles for domain" do
        urls = service.urls_for(:articles)
        expect(urls).to include(article)
      end

      it "excludes unpublished articles" do
        unpublished = create(:article, scholar: scholar, published: false)
        unpublished.domains << domain
        urls = service.urls_for(:articles)
        expect(urls).not_to include(unpublished)
      end

      it "excludes articles from other domains" do
        other_domain = create(:domain, host: "other.com")
        other_article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
        other_article.domains = [ other_domain ]
        urls = service.urls_for(:articles)
        expect(urls).not_to include(other_article)
      end
    end

    context "with lessons" do
      let!(:series) { create(:series, scholar: scholar, published: true, published_at: 1.day.ago) }
      let!(:lesson) do
        lesson = create(:lesson, series: series, published: true, published_at: 1.day.ago)
        lesson.domains << domain
        lesson
      end

      it "returns published lessons for domain" do
        urls = service.urls_for(:lessons)
        expect(urls).to include(lesson)
      end
    end

    context "with canonical URLs on another site" do
      let!(:ilm) { create(:domain, host: "ilm.example.com", name: Domain::ILM_NAME) }
      let(:ilm_service) { described_class.new(ilm) }

      def book_on(*domains)
        create(:book, scholar: scholar, published: true, published_at: 1.day.ago).tap { |book| book.update!(domains: domains) }
      end

      it "lists a record served on both sites only in its canonical site's sitemap" do
        book = book_on(domain, ilm)

        expect(service.urls_for(:books)).not_to include(book)
        expect(ilm_service.urls_for(:books)).to include(book)
      end

      it "lists a record its canonical site does not serve in the serving site's sitemap" do
        book = book_on(domain)

        expect(service.urls_for(:books)).to include(book)
        expect(ilm_service.urls_for(:books)).not_to include(book)
      end

      it "follows the scholar's default domain the same way" do
        scholar_site = create(:domain, host: "scholar.example.com")
        scholar.update!(default_domain: scholar_site)
        served_there = book_on(domain, scholar_site)
        here_only = book_on(domain)
        here_only.update_columns(updated_at: 1.minute.ago)
        DomainAssignment.where(assignable: here_only, domain: scholar_site).delete_all

        expect(service.urls_for(:books)).to include(here_only)
        expect(service.urls_for(:books)).not_to include(served_there)
      end

      {
        articles: :article, books: :book, lectures: :lecture, series: :series, fatwas: :fatwa, news: :news
      }.each do |type, factory|
        it "moves an unserved #{type} record to the serving site's sitemap and keeps a served one on its canonical site" do
          served_there = create(factory, scholar: scholar, published: true, published_at: 1.day.ago).tap { |r| r.update!(domains: [ domain, ilm ]) }
          here_only = create(factory, scholar: scholar, published: true, published_at: 1.day.ago).tap { |r| r.update!(domains: [ domain ]) }
          [ served_there, here_only ].each { |s| create(:lesson, series: s, published: true, published_at: 1.day.ago) } if type == :series

          expect(described_class.new(domain).urls_for(type)).to include(here_only)
          expect(described_class.new(domain).urls_for(type)).not_to include(served_there)
          expect(ilm_service.urls_for(type)).to include(served_there)
          expect(ilm_service.urls_for(type)).not_to include(here_only)
        end
      end

      it "leaves out a series with no published lesson" do
        empty = create(:series, scholar: scholar, published: true, published_at: 1.day.ago).tap { |s| s.update!(domains: [ domain ]) }
        create(:lesson, series: empty, published: false)
        listed = create(:series, scholar: scholar, published: true, published_at: 1.day.ago).tap { |s| s.update!(domains: [ domain ]) }
        create(:lesson, series: listed, published: true, published_at: 1.day.ago)

        expect(described_class.new(domain).urls_for(:series)).to include(listed)
        expect(described_class.new(domain).urls_for(:series)).not_to include(empty)
      end

      it "lists a lesson whose series is not served on the canonical site in the serving site's sitemap" do
        series = create(:series, scholar: scholar, published: true, published_at: 1.day.ago).tap { |s| s.update!(domains: [ domain ]) }
        lesson = create(:lesson, series: series, published: true, published_at: 1.day.ago).tap { |l| l.update!(domains: [ domain, ilm ]) }

        expect(service.urls_for(:lessons)).to include(lesson)

        series.assign_to(ilm)
        expect(described_class.new(domain).urls_for(:lessons)).not_to include(lesson)
      end
    end

    context "with a scholar default domain and no ilm site" do
      it "lists a record the default domain does not serve in the serving site's sitemap" do
        scholar.update!(default_domain: create(:domain, host: "scholar.example.com"))
        book = create(:book, scholar: scholar, published: true, published_at: 1.day.ago)
        book.domains << domain
        DomainAssignment.where(assignable: book, domain: scholar.default_domain).delete_all

        expect(service.urls_for(:books)).to include(book)
      end
    end

    context "with listings type" do
      it "only includes content types with published content on domain" do
        article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
        article.domains << domain
        urls = service.urls_for(:listings)
        expect(urls.map { |u| u[:loc] }).to eq([ :articles ])
      end

      it "returns empty when domain has no content" do
        expect(service.urls_for(:listings)).to be_empty
      end
    end

    context "with pagination" do
      it "respects page parameter" do
        urls_page1 = service.urls_for(:articles, page: 1)
        urls_page2 = service.urls_for(:articles, page: 2)
        expect(urls_page1).to be_an(ActiveRecord::Relation)
        expect(urls_page2).to be_an(ActiveRecord::Relation)
      end
    end
  end

  describe "#page_count" do
    it "returns 1 for static type" do
      expect(service.page_count(:static)).to eq(1)
    end

    it "returns 1 for listings type" do
      expect(service.page_count(:listings)).to eq(1)
    end

    it "returns 0 for empty content types" do
      expect(service.page_count(:articles)).to eq(0)
    end

    it "returns at least 1 for content types with records" do
      article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
      article.domains << domain
      fresh_service = described_class.new(domain)
      expect(fresh_service.page_count(:articles)).to be >= 1
    end

    it "returns 0 for unknown type" do
      expect(service.page_count(:unknown)).to eq(0)
    end
  end

  describe "#latest_updated_at" do
    it "returns current time for static type" do
      result = service.latest_updated_at(:static)
      expect(result).to be_within(1.second).of(Time.current)
    end

    it "returns domain updated_at for listings type" do
      expect(service.latest_updated_at(:listings)).to be_within(1.second).of(domain.updated_at)
    end

    it "returns nil when no records exist" do
      expect(service.latest_updated_at(:articles)).to be_nil
    end

    context "with records" do
      let!(:article) do
        article = create(:article, scholar: scholar, published: true, published_at: 1.day.ago)
        article.domains << domain
        article
      end

      it "returns the latest updated_at" do
        expect(service.latest_updated_at(:articles)).to be_within(1.second).of(article.updated_at)
      end
    end
  end
end
