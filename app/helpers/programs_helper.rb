module ProgramsHelper
  TRACK_ICONS = {
    "ashbal" => "face-smile",
    "aqeedah" => "sun",
    "fiqh" => "scale",
    "tafsir" => "book-open",
    "seerah" => "map",
    "tazkiyah" => "heart",
    "hadith" => "chat-bubble-left",
    "seasonal" => "calendar-days"
  }.freeze

  def programs_index_track_icon(track)
    TRACK_ICONS.fetch(track, "academic-cap")
  end

  # A track that is one plain program: it can share a row with the next one.
  def programs_index_single_track?(track, programs)
    track.present? && track != "ashbal" && programs.one? && programs.first.level.nil?
  end
end
