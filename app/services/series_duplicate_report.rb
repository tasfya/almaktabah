# Read-only report of series a visitor of one site may not tell apart: pairs by
# the same scholar whose titles are alike or whose lessons share recordings
# (same durations), and titles too vague to say what the series is. Nothing is
# merged or renamed; a person decides from the report.
class SeriesDuplicateReport
  VAGUE_WORDS = %w[دروس الدروس محاضرات المحاضرات متفرقات مترجم مترجمه منوعات كلمات].freeze
  IGNORED_WORDS = %w[شرح كتاب الشيخ للشيخ رحمه الله].freeze
  MIN_DURATION = 60
  MIN_MATCHED = 3
  AUDIO_OVERLAP = 0.3
  STRONG_OVERLAP = 0.5

  Pair = Struct.new(:a, :b, :reasons, :overlap, :strong, keyword_init: true)

  def self.normalize(title)
    title.to_s
         .gsub(/[ً-ٰٟـ]/, "")
         .tr("أإآ", "ااا").tr("ة", "ه").tr("ى", "ي")
         .gsub(/[[:punct:][:digit:]٠-٩]/, " ")
         .split
  end

  def initialize(out: $stdout)
    @out = out
  end

  def call
    Domain.order(:id).each { report_domain(_1) }
  end

  private

  def report_domain(domain)
    series = Series.published.for_domain_id(domain.id).distinct.includes(:scholar).to_a
    return if series.empty?

    durations = lesson_durations(series.map(&:id))
    pairs = series.group_by(&:scholar_id).values.flat_map { |list| list.combination(2).filter_map { pair(*_1, durations) } }
    vague = series.select { vague?(_1) }

    @out.puts "## #{domain.host} — #{series.size} published series"
    strong, possible = pairs.sort_by { [ -_1.overlap, _1.a.scholar.name, _1.a.title.to_s ] }.partition(&:strong)
    { "Likely duplicates" => strong, "Possible duplicates" => possible }.each do |heading, list|
      @out.puts "### #{heading} (#{list.size})"
      list.each { @out.puts "- #{line(_1.a, domain, durations)}\n  #{line(_1.b, domain, durations)}\n  why: #{_1.reasons.join("; ")}" }
    end
    @out.puts "### Vague titles (#{vague.size})"
    vague.each { @out.puts "- #{line(_1, domain, durations)}" }
    @out.puts
  end

  def pair(a, b, durations)
    reasons = []
    words_a = significant_words(a.title)
    words_b = significant_words(b.title)
    same_title = words_a == words_b
    related_title = !same_title && (contains?(words_a, words_b) || contains?(words_b, words_a))
    reasons << "same title" if same_title
    reasons << "one title contains the other" if related_title
    count_a = durations[a.id].size
    count_b = durations[b.id].size
    reasons << "same lesson count (#{count_a})" if reasons.any? && count_a == count_b && count_a.positive?
    matched, overlap, share_of_larger = audio_overlap(durations[a.id], durations[b.id])
    shares_audio = matched >= MIN_MATCHED && overlap >= AUDIO_OVERLAP
    overlap = 0.0 unless shares_audio
    reasons << "#{matched} lessons (#{(overlap * 100).round}% of the smaller series) have a lesson of the same length in the other" if shares_audio
    return if reasons.empty?

    # Lengths match by chance against a big series, so audio alone is strong
    # only when it also covers much of the larger one.
    strong_audio = overlap >= STRONG_OVERLAP && (related_title || share_of_larger >= STRONG_OVERLAP)
    Pair.new(a: a, b: b, reasons: reasons, overlap: overlap, strong: same_title || strong_audio)
  end

  def significant_words(title)
    self.class.normalize(title) - IGNORED_WORDS
  end

  def contains?(words, other)
    other.any? && words.each_cons(other.size).include?(other)
  end

  def vague?(series)
    words = significant_words(series.title)
    words.size <= 1 && (words.empty? || VAGUE_WORDS.include?(words.first))
  end

  # Durations, in seconds, of every published lesson of each series.
  def lesson_durations(series_ids)
    rows = Lesson.unscoped.where(series_id: series_ids, published: true).pluck(:series_id, :duration)
    rows.each_with_object(Hash.new { |h, k| h[k] = [] }) { |(id, duration), by_series| by_series[id] << duration.to_i }
  end

  # Lessons of the smaller series (longer than a minute) matched one to one by
  # a lesson of the other series within a second of the same length, and
  # their share of the smaller and of the larger series.
  def audio_overlap(a, b)
    small, large = [ a, b ].map { |list| list.select { _1 >= MIN_DURATION }.sort }.sort_by(&:size)
    return [ 0, 0.0, 0.0 ] if small.empty?

    remaining = large.tally
    matched = small.count do |duration|
      hit = [ duration, duration - 1, duration + 1 ].find { remaining[_1].to_i.positive? }
      remaining[hit] -= 1 if hit
    end
    [ matched, matched.fdiv(small.size), matched.fdiv(large.size) ]
  end

  def line(series, domain, durations)
    url = URI::DEFAULT_PARSER.unescape(Rails.application.routes.url_helpers.series_url(series.scholar, series, host: domain.host, protocol: "https"))
    "«#{series.title.to_s.strip}» — #{series.scholar.name}, #{durations[series.id].size} lessons — [##{series.id}](#{url})"
  end
end
