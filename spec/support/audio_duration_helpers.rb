# frozen_string_literal: true

module AudioDurationHelpers
  # 10 s of silence then 20 s of noise, VBR without a Xing header: ffprobe
  # estimates the duration from the first (silent, low-bitrate) frames, so the
  # header claims far more than the 30 s that play.
  def make_vbr_without_xing(path)
    system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono:d=10",
           "-f", "lavfi", "-i", "anoisesrc=duration=20:amplitude=0.5",
           "-filter_complex", "[0][1]concat=n=2:v=0:a=1", "-ac", "1",
           "-c:a", "libmp3lame", "-q:a", "0", "-write_xing", "0", path.to_s, exception: true)
    path
  end
end

RSpec.configure { |config| config.include AudioDurationHelpers }
