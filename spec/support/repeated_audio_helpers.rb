# frozen_string_literal: true

# Speech-like test audio: noise whose loudness rises and falls. Each seed gives
# a different recording, so two seeds back to back are not a repeat.
module RepeatedAudioHelpers
  def make_recording(path, seeds:, seconds: 12)
    inputs = seeds.flat_map do |seed|
      [ "-f", "lavfi", "-i",
        "anoisesrc=d=#{seconds}:c=pink:r=11025:seed=#{seed}:a=0.4,volume='0.15+0.85*abs(sin(t*#{1 + seed * 0.37}))':eval=frame" ]
    end
    concat = seeds.each_index.map { "[#{_1}:a]" }.join + "concat=n=#{seeds.size}:v=0:a=1[out]"
    system("ffmpeg", "-v", "error", "-y", *inputs, "-filter_complex", concat, "-map", "[out]",
           "-c:a", "libmp3lame", "-b:a", "32k", path.to_s, exception: true)
    path
  end
end

RSpec.configure { |config| config.include RepeatedAudioHelpers }
