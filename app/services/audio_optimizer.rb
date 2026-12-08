require "streamio-ffmpeg"
require "fileutils"
require "open3"

class AudioOptimizer
  def initialize(input_path, output_path = nil, bitrate: "32k")
    @input_path = input_path.to_s
    @bitrate = bitrate
    @output_path = (output_path || default_output_path).to_s
  end

  def optimize
    single_copy = single_copy_of_doubled_input
    movie = FFMPEG::Movie.new(single_copy&.path || @input_path)
    input_duration = decoded_duration(single_copy&.path || @input_path)
    check_header_duration(single_copy&.path || @input_path, movie.duration, input_duration)
    puts "Optimizing audio file: #{@input_path} to #{@output_path} as MP3 (speech-optimized)"
    puts "Input audio duration: #{input_duration.round(2)}s"

    options = {
      audio_codec: "libmp3lame",
      audio_bitrate: @bitrate,
      custom: %w[-y]
    }

    movie.transcode(@output_path, options)

    output_duration = decoded_duration(@output_path)
    duration_diff = (input_duration - output_duration).abs

    puts "Output audio duration: #{output_duration.round(2)}s (diff: #{duration_diff.round(2)}s)"

    if duration_diff > 2.0
      raise "Duration mismatch during optimization! Input: #{input_duration.round(2)}s, Output: #{output_duration.round(2)}s"
    end

    @output_path
  rescue => e
    puts "Error optimizing audio: #{e.message}"
    raise e
  ensure
    single_copy&.close!
  end

  private

  # A header that states the duration (Xing/Info, or a container's own) must
  # match what decodes, or the source itself is cut short. Only a bitrate
  # estimate is allowed to be off.
  def check_header_duration(path, header_duration, decoded)
    return if (header_duration.to_f - decoded).abs <= 2.0

    _out, err, _status = Open3.capture3("ffprobe", "-v", "warning", "-i", path)
    return if err.include?("Estimating duration from bitrate")

    raise "Duration mismatch in source! Header: #{header_duration.to_f.round(2)}s, decoded: #{decoded.round(2)}s"
  end

  # Telegram MP3s are often VBR without a Xing header, so the header duration
  # is a bitrate estimate that can be off by many seconds. Decoding measures
  # what actually plays, for the input and the output alike.
  def decoded_duration(path)
    out, err, status = Open3.capture3("ffmpeg", "-nostdin", "-v", "error", "-i", path,
                                      "-map", "0:a:0", "-f", "null", "-progress", "pipe:1", "-")
    micros = out.scan(/^out_time_us=(\d+)$/).last&.first
    raise "Could not measure the duration of #{path}: #{err.strip}" unless status.success? && micros

    micros.to_i / 1_000_000.0
  end

  # Some imported files are the same MP3 written twice back to back. The header
  # describes one copy, but decoding plays both, so transcode one copy only.
  def single_copy_of_doubled_input
    size = File.size(@input_path)
    return if size.zero? || size.odd?

    half = size / 2
    first = File.binread(@input_path, half, 0)
    return unless first == File.binread(@input_path, half, half)

    puts "Input is two identical copies of one file, optimizing a single copy"
    tempfile = Tempfile.new([ "single_copy", File.extname(@input_path) ], binmode: true)
    tempfile.write(first)
    tempfile.flush
    tempfile
  end

  def default_output_path
    dir = File.dirname(@input_path)
    base = File.basename(@input_path, ".*")
    File.join(dir, "#{base}_optimized.mp3")
  end
end
