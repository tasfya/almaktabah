# frozen_string_literal: true

require "open3"

# How long an audio file plays. A path or a URL works.
#
# The header duration is right when the file states it (Xing/Info header,
# or a container's own). Without one, ffprobe estimates it from the bitrate,
# which is far off on VBR files and on files carrying a large cover image, so
# the file is decoded instead.
module AudioDuration
  class Error < StandardError; end

  Header = Data.define(:seconds, :estimated)

  module_function

  def measure(source)
    header = header(source)
    header.estimated || header.seconds.nil? ? decoded(source) : header.seconds
  end

  def header(source)
    out, err, status = Open3.capture3("ffprobe", "-v", "warning", *network_options(source),
                                      "-show_entries", "format=duration", "-of", "csv=p=0", source.to_s)
    raise Error, "Could not probe #{source}: #{err.strip}" unless status.success?

    seconds = Float(out.strip, exception: false)
    Header.new(seconds:, estimated: err.include?("Estimating duration from bitrate"))
  end

  # A local file, not a URL: over HTTP a dropped connection ends the decode
  # early with a success status and a short duration.
  def decoded(source)
    out, err, status = Open3.capture3("ffmpeg", "-nostdin", "-v", "error", "-i", source.to_s,
                                      "-map", "0:a:0", "-f", "null", "-progress", "pipe:1", "-")
    micros = out.scan(/^out_time_us=(\d+)$/).last&.first
    raise Error, "Could not measure the duration of #{source}: #{err.strip}" unless status.success? && micros

    micros.to_i / 1_000_000.0
  end

  def network_options(source)
    source.to_s.match?(%r{\Ahttps?://}) ? [ "-rw_timeout", "30000000" ] : []
  end
end
