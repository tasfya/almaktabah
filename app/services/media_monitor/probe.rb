# frozen_string_literal: true

require "net/http"
require "open3"

module MediaMonitor
  # One request against what a visitor's browser would fetch. Each answer is
  # ok, broken (the file or video is not there) or inconclusive (the server
  # or the network failed us; says nothing about the file).
  module Probe
    Answer = Data.define(:outcome, :reason) do
      def ok? = outcome == :ok
      def broken? = outcome == :broken
    end

    OK = Answer.new(outcome: :ok, reason: nil)

    # A missing object answers 404 on R2 (bucket.3ilm.org) and 403 on Hetzner;
    # 400 is a link the storage can't read (a raw "%" in the key).
    GONE = [ 400, 403, 404, 410 ].freeze
    # oEmbed: 403 private, 401 embedding disabled, 404 deleted, 400 no such id.
    YOUTUBE_GONE = [ 400, 401, 403, 404 ].freeze
    TIMEOUT = 15
    # Enough of the file for ffprobe to find the audio stream.
    SAMPLE_BYTES = 256 * 1024
    # Containers whose index may sit at the end of the file.
    TAIL_INDEXED = %w[audio/mp4 audio/x-m4a audio/aac video/mp4 video/quicktime].freeze

    module_function

    # Requests the first byte, or the first SAMPLE_BYTES with sample: true.
    # Returns the answer and the bytes it got.
    def fetch(url, sample: false)
      uri = browser_uri(url)
      range = sample ? "bytes=0-#{SAMPLE_BYTES - 1}" : "bytes=0-0"
      response = get(uri, "Range" => range)
      code = response.code.to_i
      return [ Answer.new(outcome: :broken, reason: "HTTP #{code}"), nil ] if code.in?(GONE)
      return [ Answer.new(outcome: :inconclusive, reason: "HTTP #{code}"), nil ] unless code.in?([ 200, 206 ])

      [ OK, response.body.to_s.b.byteslice(0, SAMPLE_BYTES) ]
    rescue URI::InvalidURIError => e
      [ Answer.new(outcome: :broken, reason: "invalid URL (#{e.message.truncate(80)})"), nil ]
    rescue StandardError => e
      [ Answer.new(outcome: :inconclusive, reason: "#{e.class}: #{e.message.truncate(80)}"), nil ]
    end

    # Whether the first bytes hold a decodable audio stream.
    def decodable(bytes, url:, content_type:)
      return Answer.new(outcome: :broken, reason: "empty file") if bytes.blank?

      Tempfile.create([ "media-monitor", ".bin" ], binmode: true) do |file|
        file.write(bytes)
        file.flush
        return OK if audio_stream?(file.path)
      end
      return OK if content_type.in?(TAIL_INDEXED) && audio_stream?(browser_uri(url).to_s, network: true)

      Answer.new(outcome: :broken, reason: "not decodable audio (#{content_type})")
    end

    def youtube(video_id)
      return Answer.new(outcome: :broken, reason: "not a YouTube video link") if video_id.blank?

      uri = URI("https://www.youtube.com/oembed?#{{ url: "https://www.youtube.com/watch?v=#{video_id}", format: "json" }.to_query}")
      code = get(uri).code.to_i
      return OK if code == 200
      return Answer.new(outcome: :broken, reason: "YouTube oEmbed #{code} (private, deleted or not embeddable)") if code.in?(YOUTUBE_GONE)

      Answer.new(outcome: :inconclusive, reason: "YouTube oEmbed #{code}")
    rescue StandardError => e
      Answer.new(outcome: :inconclusive, reason: "#{e.class}: #{e.message.truncate(80)}")
    end

    # The URL as a browser requests it from a link: everything after a raw
    # "#" is a fragment and a raw "?" starts the query, while spaces and
    # non-ASCII letters are escaped.
    def browser_uri(url)
      without_fragment = url.to_s.split("#", 2).first
      path, query = without_fragment.split("?", 2)
      escaped = escape(path)
      escaped += "?#{escape(query)}" if query
      URI.parse(escaped)
    end

    def escape(part)
      part.gsub(%r{[^A-Za-z0-9\-._~!$&'()*+,;=:@/%]}) { |char| char.bytes.map { |b| format("%%%02X", b) }.join }
    end

    def get(uri, headers = {})
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                      open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
        http.request(Net::HTTP::Get.new(uri, headers))
      end
    end

    def audio_stream?(source, network: false)
      args = [ "ffprobe", "-v", "error" ]
      args += [ "-rw_timeout", (TIMEOUT * 1_000_000).to_s ] if network
      args += [ "-select_streams", "a:0", "-show_entries", "stream=codec_name", "-of", "csv=p=0", source ]
      out, _err, status = Open3.capture3(*args)
      status.success? && out.strip.present?
    end
  end
end
