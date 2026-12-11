# frozen_string_literal: true

module JsonLdHelper
  def json_ld_tag(data)
    # Ruby's to_json escapes < and > as \u003c and \u003e, preventing XSS
    content_tag(:script, data.to_json.html_safe, type: "application/ld+json",
                nonce: content_security_policy_nonce)
  end

  def article_json_ld(article)
    data = {
      "@context": "https://schema.org",
      "@type": "Article",
      "headline": article.title,
      "datePublished": article.published_at&.iso8601,
      "dateModified": article.updated_at&.iso8601,
      "publisher": publisher_json_ld,
      "mainEntityOfPage": {
        "@type": "WebPage",
        "@id": canonical_url_for(article)
      }
    }
    if article.scholar.present?
      data[:author] = {
        "@type": "Person",
        "name": article.scholar.full_name
      }
    end
    data.compact
  end

  def book_json_ld(book)
    data = {
      "@context": "https://schema.org",
      "@type": "Book",
      "name": book.title,
      "description": book.description,
      "datePublished": book.published_at&.strftime("%Y"),
      "publisher": publisher_json_ld,
      "url": canonical_url_for(book)
    }
    if book.scholar.present?
      data[:author] = {
        "@type": "Person",
        "name": book.scholar.full_name
      }
    end
    data[:image] = safe_attachment_url(book.cover_image)
    data.compact
  end

  def lecture_json_ld(lecture)
    # A video whose file is gone isn't shown on the page (the player falls
    # back to the audio), so it isn't announced either.
    video = lecture.video if stored_file_available?(lecture.video)
    type = video ? "VideoObject" : "AudioObject"
    data = {
      "@context": "https://schema.org",
      "@type": type,
      "name": lecture.title,
      "description": lecture.description,
      "datePublished": lecture.published_at&.iso8601,
      "duration": lecture.duration.present? ? "PT#{lecture.duration}S" : nil,
      "publisher": publisher_json_ld,
      "url": canonical_url_for(lecture)
    }
    if lecture.scholar.present?
      data[:author] = {
        "@type": "Person",
        "name": lecture.scholar.full_name
      }
    end
    data[:thumbnailUrl] = safe_attachment_url(lecture.thumbnail)
    data[:contentUrl] = safe_attachment_url(video) || safe_attachment_url(lecture.audio)
    data.compact
  end

  def fatwa_json_ld(fatwa)
    question_text = fatwa.question.present? ? fatwa.question.to_plain_text : fatwa.title
    answer_text = fatwa.answer.present? ? fatwa.answer.to_plain_text : nil

    return nil unless answer_text.present?

    {
      "@context": "https://schema.org",
      "@type": "FAQPage",
      "mainEntity": [
        {
          "@type": "Question",
          "name": question_text.truncate(500),
          "acceptedAnswer": {
            "@type": "Answer",
            "text": answer_text.truncate(2000)
          }
        }
      ]
    }
  end

  def series_json_ld(series)
    data = {
      "@context": "https://schema.org",
      "@type": "Course",
      "name": series.title,
      "description": series.description,
      "url": canonical_url_for(series)
    }
    if series.scholar.present?
      data[:provider] = {
        "@type": "Person",
        "name": series.scholar.full_name
      }
    end
    data.compact
  end

  def news_json_ld(news)
    data = {
      "@context": "https://schema.org",
      "@type": "NewsArticle",
      "headline": news.title,
      "datePublished": news.published_at&.iso8601,
      "dateModified": news.updated_at&.iso8601,
      "description": news.description,
      "publisher": publisher_json_ld,
      "mainEntityOfPage": {
        "@type": "WebPage",
        "@id": canonical_url_for(news)
      }
    }
    data[:image] = safe_attachment_url(news.thumbnail)
    data[:author] = { "@type": "Person", "name": news.scholar&.full_name } if news.scholar.present?
    data.compact
  end

  private

  def safe_attachment_url(attachment)
    return nil unless attachment&.attached?
    url_for(attachment)
  rescue StandardError
    nil
  end

  def publisher_json_ld
    {
      "@type": "Organization",
      "name": @domain&.title.presence || request.host,
      "url": root_url(host: request.host)
    }
  end
end
