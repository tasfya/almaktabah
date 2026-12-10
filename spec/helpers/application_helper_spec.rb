require 'rails_helper'

RSpec.describe ApplicationHelper, type: :helper do
  describe "#content_type_path" do
    before do
      allow(helper).to receive(:books_path).and_return("/books")
      allow(helper).to receive(:lectures_path).and_return("/lectures")
      allow(helper).to receive(:root_path).and_return("/")
    end

    it "returns path for valid type" do
      expect(helper.content_type_path("book")).to eq("/books")
    end

    it "returns root_path for unknown type" do
      expect(helper.content_type_path("unknown")).to eq("/")
    end

    it "returns root_path for nil type" do
      expect(helper.content_type_path(nil)).to eq("/")
    end
  end

  describe "#content_type_nav_key" do
    it "returns nav key for valid type" do
      expect(helper.content_type_nav_key("book")).to eq("books")
      expect(helper.content_type_nav_key("series")).to eq("scientific_series")
    end

    it "returns type as string for unknown type" do
      expect(helper.content_type_nav_key("unknown")).to eq("unknown")
    end

    it "returns empty string for nil type" do
      expect(helper.content_type_nav_key(nil)).to eq("")
    end
  end

  describe "#available_content_types" do
    let(:domain) { create(:domain) }

    before do
      allow(helper).to receive(:instance_variable_get).with(:@domain).and_return(domain)
      helper.instance_variable_set(:@domain, domain)
    end

    it "delegates to DomainContentTypesService" do
      expect(DomainContentTypesService).to receive(:for_domain).with(domain.id).and_return([])
      helper.available_content_types
    end

    it "memoizes the result" do
      expect(DomainContentTypesService).to receive(:for_domain).once.and_return([])
      2.times { helper.available_content_types }
    end
  end

  describe "#format_date" do
    let(:date) { Date.new(2023, 12, 25) }

    context "when date is present" do
      it "formats date with default long format" do
        expect(helper).to receive(:l).with(date, format: :long)
        helper.format_date(date)
      end

      it "formats date with custom format" do
        expect(helper).to receive(:l).with(date, format: :short)
        helper.format_date(date, :short)
      end

      it "returns formatted date string" do
        allow(helper).to receive(:l).and_return("December 25, 2023")
        result = helper.format_date(date)
        expect(result).to eq("December 25, 2023")
      end
    end

    context "when date is not present" do
      it "returns nil for nil date" do
        result = helper.format_date(nil)
        expect(result).to be_nil
      end

      it "returns nil for empty string" do
        result = helper.format_date("")
        expect(result).to be_nil
      end

      it "returns nil for blank date" do
        result = helper.format_date("   ")
        expect(result).to be_nil
      end

      it "does not call l method when date is not present" do
        expect(helper).not_to receive(:l)
        helper.format_date(nil)
      end
    end
  end

  describe "#site_info" do
    it "returns the current domain's own social links" do
      @domain = build(:domain, youtube_url: "https://www.youtube.com/@bin-ramzan", x_url: "https://x.com/Moh1Rz2H3?ref")

      expect(helper.site_info).to include(
        support_email: "",
        twitter_url: "https://x.com/Moh1Rz2H3?ref",
        youtube_url: "https://www.youtube.com/@bin-ramzan"
      )
    end

    it "returns no social links for a domain that has none" do
      @domain = build(:domain, youtube_url: "", x_url: nil)

      expect(helper.site_info).to include(twitter_url: nil, youtube_url: nil)
    end
  end

  describe "#format_duration" do
    context "with valid seconds" do
      it "formats seconds correctly for less than a minute" do
        expect(helper.format_duration(45)).to eq("0:45")
      end

      it "formats seconds correctly for exactly one minute" do
        expect(helper.format_duration(60)).to eq("1:00")
      end

      it "formats seconds correctly for more than one minute" do
        expect(helper.format_duration(125)).to eq("2:05")
      end

      it "formats seconds correctly for hours" do
        expect(helper.format_duration(3661)).to eq("61:01")
      end

      it "formats seconds with leading zero for seconds" do
        expect(helper.format_duration(123)).to eq("2:03")
      end

      it "handles zero seconds" do
        expect(helper.format_duration(0)).to eq("0:00")
      end

      it "handles large durations" do
        expect(helper.format_duration(7265)).to eq("121:05")
      end
    end

    context "with invalid or edge case inputs" do
      it "returns '0:00' for nil" do
        expect(helper.format_duration(nil)).to eq("0:00")
      end

      it "returns '0:00' for negative seconds" do
        expect(helper.format_duration(-30)).to eq("0:00")
      end

      it "returns '0:00' for zero" do
        expect(helper.format_duration(0)).to eq("0:00")
      end
    end
  end

  describe "#youtube_embed_url" do
    context "with valid YouTube URLs" do
      it "extracts video ID from youtube.com watch URL" do
        url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "extracts video ID from youtu.be shortened URL" do
        url = "https://youtu.be/dQw4w9WgXcQ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "works with HTTP (not HTTPS) URLs" do
        url = "http://www.youtube.com/watch?v=dQw4w9WgXcQ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "works without www prefix" do
        url = "https://youtube.com/watch?v=dQw4w9WgXcQ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "works without protocol" do
        url = "youtube.com/watch?v=dQw4w9WgXcQ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "works with additional query parameters" do
        url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=30s&list=PLrAXtmRdnEQy"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "handles video IDs with underscores and hyphens" do
        url = "https://www.youtube.com/watch?v=abc_123-XYZ"
        result = helper.youtube_embed_url(url)
        expect(result).to eq("https://www.youtube.com/embed/abc_123-XYZ")
      end

      {
        "https://www.youtube.com/embed/clHd_J_1pbQ" => "clHd_J_1pbQ",
        "https://www.youtube.com/embed/clHd_J_1pbQ?start=10&rel=0" => "clHd_J_1pbQ",
        "https://www.youtube-nocookie.com/embed/clHd_J_1pbQ" => "clHd_J_1pbQ",
        "https://www.youtube.com/live/66NWQp8PPIQ?si=KAA3hLefYDjHgr8i" => "66NWQp8PPIQ",
        "https://www.youtube.com/shorts/dQw4w9WgXcQ" => "dQw4w9WgXcQ",
        "https://www.youtube.com/v/dQw4w9WgXcQ" => "dQw4w9WgXcQ",
        "https://youtu.be/dQw4w9WgXcQ?si=abc&t=42" => "dQw4w9WgXcQ",
        "https://m.youtube.com/watch?v=dQw4w9WgXcQ" => "dQw4w9WgXcQ",
        "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RD" => "dQw4w9WgXcQ",
        "https://www.youtube.com/watch?feature=share&v=dQw4w9WgXcQ" => "dQw4w9WgXcQ",
        " https://www.youtube.com/watch?v=dQw4w9WgXcQ " => "dQw4w9WgXcQ"
      }.each do |url, video_id|
        it "extracts the video ID from #{url.strip}" do
          expect(helper.youtube_embed_url(url)).to eq("https://www.youtube.com/embed/#{video_id}")
        end
      end
    end

    context "with js_api" do
      it "asks the embed to talk to this page" do
        result = helper.youtube_embed_url("https://youtu.be/dQw4w9WgXcQ", js_api: true)
        expect(result).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ?enablejsapi=1&origin=http%3A%2F%2Ftest.host")
      end
    end

    context "with invalid URLs" do
      it "returns nil for non-YouTube URLs" do
        url = "https://www.google.com"
        result = helper.youtube_embed_url(url)
        expect(result).to be_nil
      end

      it "returns nil for malformed YouTube URLs" do
        url = "https://www.youtube.com/somethingelse"
        result = helper.youtube_embed_url(url)
        expect(result).to be_nil
      end

      it "returns nil for empty string" do
        result = helper.youtube_embed_url("")
        expect(result).to be_nil
      end

      it "returns nil for nil input" do
        result = helper.youtube_embed_url(nil)
        expect(result).to be_nil
      end

      it "returns nil for blank string" do
        result = helper.youtube_embed_url("   ")
        expect(result).to be_nil
      end

      it "returns nil for YouTube URLs without video ID" do
        url = "https://www.youtube.com/watch"
        result = helper.youtube_embed_url(url)
        expect(result).to be_nil
      end

      [
        "https://www.youtube.com/embed/videoseries?list=PLrAXtmRdnEQy",
        "https://www.youtube.com/watch?v=dQw4w9WgXcQx",
        "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/@channel/live",
        "https://example.com/?u=youtube.com/watch?v=dQw4w9WgXcQ",
        "https://notyoutube.com/watch?v=dQw4w9WgXcQ"
      ].each do |url|
        it "returns nil for #{url}" do
          expect(helper.youtube_embed_url(url)).to be_nil
        end
      end
    end
  end

  describe "#slugify_arabic" do
    context "with valid Arabic text" do
      it "converts Arabic text to lowercase slug" do
        result = helper.slugify_arabic('النص العربي')
        expect(result).to eq('النص-العربي')
      end

      it "handles mixed Arabic and numbers" do
        result = helper.slugify_arabic('الدرس 123')
        expect(result).to eq('الدرس-123')
      end

      it "removes non-Arabic characters" do
        result = helper.slugify_arabic('النص! @#$%')
        expect(result).to eq('النص-') # The helper leaves a trailing hyphen
      end

      it "handles multiple spaces" do
        result = helper.slugify_arabic('النص   مع   مسافات')
        expect(result).to eq('النص-مع-مسافات')
      end
    end

    context "with invalid or edge cases" do
      it "returns nil for nil input" do
        result = helper.slugify_arabic(nil)
        expect(result).to be_nil
      end

      it "returns nil for empty string" do
        result = helper.slugify_arabic('')
        expect(result).to be_nil
      end

      it "returns nil for blank string" do
        result = helper.slugify_arabic('   ')
        expect(result).to be_nil
      end
    end
  end

  describe "#resource_share_url" do
    let(:scholar) { Scholar.new(id: 1, slug: "test-scholar", full_name: "Test Scholar") }

    it "returns lecture URL with kind" do
      lecture = Lecture.new(id: 2, slug: "test-lecture", scholar: scholar, title: "Test Lecture", kind: :sermon)
      expect(helper).to receive(:lecture_url).with(scholar, lecture, kind: lecture.kind_for_url).and_return("/lecture-url")
      expect(helper.resource_share_url(lecture)).to eq("/lecture-url")
    end

    it "returns article URL" do
      article = Article.new(id: 2, slug: "test-article", scholar: scholar, title: "Test")
      expect(helper).to receive(:article_url).with(scholar, article).and_return("/article-url")
      expect(helper.resource_share_url(article)).to eq("/article-url")
    end

    it "returns book URL" do
      book = Book.new(id: 2, slug: "test-book", scholar: scholar, title: "Test")
      expect(helper).to receive(:book_url).with(scholar, book).and_return("/book-url")
      expect(helper.resource_share_url(book)).to eq("/book-url")
    end

    it "returns series URL" do
      series = Series.new(id: 2, slug: "test-series", scholar: scholar, title: "Test")
      expect(helper).to receive(:series_url).with(scholar, series).and_return("/series-url")
      expect(helper.resource_share_url(series)).to eq("/series-url")
    end

    it "returns fatwa URL" do
      fatwa = Fatwa.new(id: 2, slug: "test-fatwa", scholar: scholar, title: "Test")
      expect(helper).to receive(:fatwa_url).with(scholar, fatwa).and_return("/fatwa-url")
      expect(helper.resource_share_url(fatwa)).to eq("/fatwa-url")
    end

    it "returns news URL" do
      news = News.new(id: 2, slug: "test-news", scholar: scholar, title: "Test")
      expect(helper).to receive(:news_url).with(scholar, news).and_return("/news-url")
      expect(helper.resource_share_url(news)).to eq("/news-url")
    end

    it "falls back to polymorphic_url for unknown types" do
      resource = double("Resource")
      expect(helper).to receive(:polymorphic_url).with(resource).and_return("/fallback")
      expect(helper.resource_share_url(resource)).to eq("/fallback")
    end
  end

  describe "#resource_path_for" do
    let(:scholar) { Scholar.new(id: 1, slug: "test-scholar", full_name: "Test Scholar") }

    it "returns lecture path with kind" do
      lecture = Lecture.new(id: 2, slug: "test-lecture", scholar: scholar, title: "Test", kind: :sermon)
      expect(helper).to receive(:lecture_path).with(scholar, lecture, kind: lecture.kind_for_url).and_return("/lecture-path")
      expect(helper.resource_path_for(lecture)).to eq("/lecture-path")
    end

    it "returns article path" do
      article = Article.new(id: 2, slug: "test-article", scholar: scholar, title: "Test")
      expect(helper).to receive(:article_path).with(scholar, article).and_return("/article-path")
      expect(helper.resource_path_for(article)).to eq("/article-path")
    end

    it "returns book path" do
      book = Book.new(id: 2, slug: "test-book", scholar: scholar, title: "Test")
      expect(helper).to receive(:book_path).with(scholar, book).and_return("/book-path")
      expect(helper.resource_path_for(book)).to eq("/book-path")
    end

    it "returns series path" do
      series = Series.new(id: 2, slug: "test-series", scholar: scholar, title: "Test")
      expect(helper).to receive(:series_path).with(scholar, series).and_return("/series-path")
      expect(helper.resource_path_for(series)).to eq("/series-path")
    end

    it "returns fatwa path" do
      fatwa = Fatwa.new(id: 2, slug: "test-fatwa", scholar: scholar, title: "Test")
      expect(helper).to receive(:fatwa_path).with(scholar, fatwa).and_return("/fatwa-path")
      expect(helper.resource_path_for(fatwa)).to eq("/fatwa-path")
    end

    it "returns news path" do
      news = News.new(id: 2, slug: "test-news", scholar: scholar, title: "Test")
      expect(helper).to receive(:news_path).with(scholar, news).and_return("/news-path")
      expect(helper.resource_path_for(news)).to eq("/news-path")
    end

    it "falls back to polymorphic_path for unknown types" do
      resource = double("Resource")
      expect(helper).to receive(:polymorphic_path).with(resource).and_return("/fallback")
      expect(helper.resource_path_for(resource)).to eq("/fallback")
    end
  end

  describe "#plain_excerpt" do
    def rendered_text(html)
      Nokogiri::HTML5.fragment(html.to_s).text
    end

    it "shows quotes and ampersands as typed when the text is cut" do
      excerpt = helper.plain_excerpt(%(<p>He said "hi" & it's</p>) + ("x" * 200), length: 40)

      expect(rendered_text(excerpt)).to start_with(%(He said "hi" & it's))
      expect(rendered_text(excerpt)).to end_with("...")
      expect(rendered_text(excerpt).length).to eq(40)
    end

    it "shows quotes and ampersands as typed when the text fits" do
      expect(rendered_text(helper.plain_excerpt(%(<b>"a" & 'b'</b>), length: 40))).to eq(%("a" & 'b'))
    end

    it "keeps markup in the source as escaped text, never as tags" do
      excerpt = helper.plain_excerpt("&lt;script&gt;alert(1)&lt;/script&gt;", length: 100)

      expect(excerpt).not_to include("<script")
      expect(rendered_text(excerpt)).to eq("<script>alert(1)</script>")
    end

    it "returns an empty string for nil" do
      expect(helper.plain_excerpt(nil, length: 10)).to eq("")
    end
  end

  describe "#direct_download_url" do
    it "links a public media file under its escaped key" do
      lesson = create(:lesson)
      lesson.final_audio.attach(io: Rails.root.join("spec/files/audio.mp3").open, filename: "audio.mp3",
                                content_type: "audio/mpeg", key: "lessons/الدرس #3?.mp3")

      expect(helper.direct_download_url(lesson.final_audio))
        .to eq("https://bucket.3ilm.org/lessons/%D8%A7%D9%84%D8%AF%D8%B1%D8%B3%20%233%3F.mp3")
    end
  end
end
