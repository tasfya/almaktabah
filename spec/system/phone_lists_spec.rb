# frozen_string_literal: true

require "rails_helper"

# On phones the series and lesson pages give the lesson list the full screen
# width, and inside a series each row shows a short title and its duration.
RSpec.describe "Lesson lists on phones", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar, full_name: "محمد بن رمزان الهاجري") }
  let(:series) { create(:series, title: "كتاب النفس النفيسة ورسالة العبودية", scholar: scholar).tap { |s| s.update!(domains: [ domain ]) } }
  let!(:lessons) do
    Array.new(3) do |i|
      create(:lesson, series: series, position: i + 1, duration: 3725 + i,
                      title: "كتاب النفس النفيسة ورسالة العبودية | المجلس #{i + 1} | لفضيلة الشيخ.محمد الهاجري")
        .tap { |l| l.update!(domains: [ domain ]) }
    end
  end

  def viewport(width)
    page.driver.with_playwright_page { |pw| pw.viewport_size = { width: width, height: 800 } }
  end

  def measure(selector)
    page.evaluate_script("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); return [Math.round(r.left), Math.round(r.width)] })()")
  end

  [ :series, :lesson ].each do |kind|
    it "runs the #{kind} page list edge to edge with short titles and durations" do
      viewport(390)
      path = kind == :series ? series_path(scholar, series) : series_lesson_path(scholar, series, lessons[1])

      visit path

      expect(page).to have_css("[data-playlist-card] h3", text: /\Aالمجلس 1\z/)
      expect(page).to have_css("[data-playlist-card] [data-lesson-duration]", text: "1:02:05")
      expect(page).to have_no_css("[data-playlist-card] h3", text: "لفضيلة")
      expect(measure("[data-playlist-card]")).to eq([ 0, 390 ])
      title_column = page.evaluate_script("Math.round(document.querySelector('[data-playlist-card] h3').closest('.min-w-0').getBoundingClientRect().width)")
      expect(title_column).to be >= 330

      viewport(360)
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 360
    end
  end

  it "keeps the stored title for the page heading and the link" do
    visit series_lesson_path(scholar, series, lessons[0])

    expect(page).to have_css("article h1", text: lessons[0].title)
  end
end
