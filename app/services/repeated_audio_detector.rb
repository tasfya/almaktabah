# frozen_string_literal: true

require "open3"

# Finds recordings that play the whole lesson twice, back to back.
#
# 1. Locate: cross-correlate the file's loudness envelope with itself to find
#    the offset (split) where a second copy would start.
# 2. Verify: compare the waveform of short windows spread along the first
#    copy with the same windows one split later. Two decodes of the same audio
#    correlate at ~1.0; different speech correlates near 0. The envelope alone
#    is not enough: on quiet recordings it scores real repeats as low as 0.8.
class RepeatedAudioDetector
  class DecodeError < StandardError; end

  SAMPLE_RATE = 2000
  # Waveforms are compared at a higher rate: at 2 kHz a half-sample offset
  # alone costs enough correlation to hide a repeat.
  WAVE_RATE = 8000
  FRAME = 40 # samples per envelope frame: 20 ms
  FRAMES_PER_SECOND = SAMPLE_RATE / FRAME
  # Search levels, in envelope frames: 1 s, then 200 ms, then 20 ms.
  LEVELS = [ 50, 10, 1 ].freeze
  # The second copy starts between these fractions of the whole duration.
  MIN_SPLIT = 0.4
  MAX_SPLIT = 0.6
  # The second copy must run to (nearly) the end and match the first's length.
  MIN_COVERAGE = 0.97
  MAX_COVERAGE = 1.03
  MIN_DURATION = 8

  WINDOWS = 20
  WINDOW = WAVE_RATE / 2 # 0.5 s
  MAX_SHIFT = WAVE_RATE / 40 # ±25 ms around the envelope's split
  # The first voiced windows search the whole ±25 ms; the shift they agree on
  # (median) is where every window is then scored, give or take 0.5 ms.
  SHIFT_PROBES = 5
  NEAR_SHIFT = 4
  SILENCE_RMS = 30.0 # on the s16 scale; windows this quiet say nothing
  MIN_VOICED_WINDOWS = 5
  # Measured on production files: repeats score 0.7-1.0 (quiet, low-bitrate
  # recordings lowest), different speech scores below 0.1.
  MIN_MEDIAN_MATCH = 0.7
  MIN_MATCHING_SHARE = 0.8
  MATCH = 0.6

  # Scores no measured file reached, either way: such a file goes to review.
  REVIEW_WAVEFORM = 0.3
  REVIEW_ENVELOPE = 0.8

  Result = Data.define(:verdict, :duration, :split, :envelope_correlation, :waveform_median,
                       :matching_share, :voiced_windows, :coverage) do
    def repeated? = verdict == :repeated
    def to_h = super.transform_values { |v| v.is_a?(Float) ? v.round(3) : v }
  end

  def self.call(path) = new(path).call

  def initialize(path)
    @path = path.to_s
  end

  def call
    env = envelope
    duration = env.size.to_f / FRAMES_PER_SECOND
    return result(:single, duration) if duration < MIN_DURATION

    lag = best_lag(env)
    return result(:single, duration) unless lag

    envelope_correlation = overlap_correlation(env, lag)
    coverage = (env.size - lag).to_f / lag
    split_sample = lag * WAVE_RATE / FRAMES_PER_SECOND
    matches, shifts = waveform_matches(split_sample, (duration * WAVE_RATE).to_i)
    split_sample += median(shifts).round if shifts.any?

    voiced = matches.size
    median_match = voiced.zero? ? 0.0 : median(matches)
    share = voiced.zero? ? 0.0 : matches.count { |c| c >= MATCH }.fdiv(voiced)
    covered = coverage.between?(MIN_COVERAGE, MAX_COVERAGE)
    verdict =
      if covered && voiced >= MIN_VOICED_WINDOWS && median_match >= MIN_MEDIAN_MATCH && share >= MIN_MATCHING_SHARE
        :repeated
      elsif covered && (median_match >= REVIEW_WAVEFORM || envelope_correlation >= REVIEW_ENVELOPE)
        :review
      else
        :single
      end

    result(verdict, duration, split: split_sample.to_f / WAVE_RATE, envelope_correlation:,
           waveform_median: median_match, matching_share: share, voiced_windows: voiced, coverage:)
  end

  private

  def result(verdict, duration, **measures)
    Result.new(verdict:, duration:, split: nil, envelope_correlation: nil, waveform_median: nil,
               matching_share: nil, voiced_windows: 0, coverage: nil, **measures)
  end

  # Streams the decoded mono signal at the given rate, in s16 chunks.
  def each_chunk(rate, &block)
    Open3.popen3("ffmpeg", "-v", "error", "-nostdin", "-i", @path,
                 "-ac", "1", "-ar", rate.to_s, "-f", "s16le", "-") do |stdin, stdout, stderr, wait|
      stdin.close
      errors = Thread.new { stderr.read }
      stdout.binmode
      while (chunk = stdout.read(1 << 16))
        block.call(chunk.unpack("s<*"))
      end
      message = errors.value
      raise DecodeError, "ffmpeg failed on #{@path}: #{message.lines.first}" unless wait.value.success?
    end
  end

  # Log energy per 20 ms frame, at 2 kHz.
  def envelope
    env = []
    carry = []
    each_chunk(SAMPLE_RATE) do |samples|
      samples = carry + samples
      whole = samples.size / FRAME * FRAME
      0.step(whole - 1, FRAME) do |i|
        sum = 0
        i.upto(i + FRAME - 1) { |j| s = samples[j]; sum += s * s }
        env << Math.log(sum + 1.0)
      end
      carry = samples[whole..]
    end
    env
  end

  # Collects the 8 kHz samples of the given [start, length] ranges.
  def extract(ranges)
    ranges = ranges.sort_by(&:first)
    found = Hash.new { |h, k| h[k] = [] }
    offset = 0
    each_chunk(WAVE_RATE) do |samples|
      chunk_end = offset + samples.size
      ranges.each do |start, length|
        break if start >= chunk_end

        from = [ start, offset ].max
        to = [ start + length, chunk_end ].min
        found[[ start, length ]].concat(samples[(from - offset)...(to - offset)]) if to > from
      end
      offset = chunk_end
    end
    found
  end

  # Search the whole split range on a 1 s envelope, then refine the best lag
  # on 200 ms and 20 ms envelopes, a few steps either side.
  def best_lag(env)
    lag = nil
    LEVELS.each_with_index do |size, level|
      coarse = size == 1 ? env : env.each_slice(size).map { |s| s.sum / s.size }
      candidates =
        if lag.nil?
          (coarse.size * MIN_SPLIT).floor..(coarse.size * MAX_SPLIT).ceil
        else
          ratio = LEVELS[level - 1] / size
          center = lag * ratio
          (center - 2 * ratio)..(center + 2 * ratio)
        end
      lag = candidates.select { |l| l.positive? && l < coarse.size - 1 }.max_by { |l| overlap_correlation(coarse, l) }
      return unless lag
    end
    lag
  end

  def overlap_correlation(env, lag)
    n = env.size - lag
    return -1.0 if n < 2

    pearson(env[0, n], env[lag, n])
  end

  # For each voiced window of the first copy: the best normalised waveform
  # correlation with the second copy within ±10 ms, and the shift it needs.
  def waveform_matches(split, total)
    span = total - split - WINDOW - 2 * MAX_SHIFT
    return [ [], [] ] if span <= MAX_SHIFT

    starts = Array.new(WINDOWS) { |k| MAX_SHIFT + span * k / WINDOWS }
    ranges = starts.flat_map { |s| [ [ s, WINDOW ], [ s + split - MAX_SHIFT, WINDOW + 2 * MAX_SHIFT ] ] }
    audio = extract(ranges)

    voiced = starts.filter_map do |start|
      a = audio[[ start, WINDOW ]]
      [ a, audio[[ start + split - MAX_SHIFT, WINDOW + 2 * MAX_SHIFT ]] ] if a.size == WINDOW && rms(a) >= SILENCE_RMS
    end
    return [ [], [] ] if voiced.empty?

    probes = voiced.first(SHIFT_PROBES).map { |a, b| best_shift(a, b, -MAX_SHIFT..MAX_SHIFT).last }
    around = near(median(probes).round)
    scored = voiced.map { |a, b| best_shift(a, b, around) }
    [ scored.map(&:first), scored.map(&:last) ]
  end

  def best_shift(a, b, shifts)
    shifts.map { |d| [ cosine(a, b[MAX_SHIFT + d, WINDOW]), d ] }.max_by(&:first)
  end

  def near(shift) = ([ shift - NEAR_SHIFT, -MAX_SHIFT ].max)..([ shift + NEAR_SHIFT, MAX_SHIFT ].min)

  def cosine(a, b)
    return 0.0 unless b && b.size == a.size

    dot = na = nb = 0.0
    a.size.times do |i|
      x = a[i]
      y = b[i]
      dot += x * y
      na += x * x
      nb += y * y
    end
    na.zero? || nb.zero? ? 0.0 : dot / Math.sqrt(na * nb)
  end

  def rms(a) = Math.sqrt(a.sum { |x| x * x }.fdiv(a.size))

  def median(values)
    sorted = values.sort
    mid = sorted.size / 2
    sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
  end

  def pearson(a, b)
    n = a.size
    return 0.0 if n < 2

    ma = a.sum / n
    mb = b.sum / n
    cov = va = vb = 0.0
    n.times do |i|
      da = a[i] - ma
      db = b[i] - mb
      cov += da * db
      va += da * da
      vb += db * db
    end
    return 0.0 if va.zero? || vb.zero?

    cov / Math.sqrt(va * vb)
  end
end
