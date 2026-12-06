# Prints, as TSV, the matn PDF and every lesson audio of an imported program,
# resolved through TelegramImportRecord (the keys the program builder uses):
#
#   M  <text_key>  <book_id>    <pdf_url>
#   L  <text_key>  <n>  <lesson_id>  <audio_url>  <title>
#
# Transcript books («تفريغ») are never looked up.
#
# usage: bin/rails runner script/matn_pages/sources.rb <manifest.json>
# Contains no single quotes, so it can be passed through `kamal app exec "bin/rails runner ..."`.
include ApplicationHelper

manifest = JSON.parse(File.read(ARGV.fetch(0)))
source = manifest.fetch("source")
lookup = ->(message_id) { TelegramImportRecord.lookup(source, "message:#{message_id}") }

manifest.fetch("texts").each do |text|
  key = text.fetch("key")
  book = lookup.(text.dig("matn", "message_id"))
  puts [ "M", key, book&.id, book&.file&.attached? ? direct_download_url(book.file) : "" ].join("\t")
  text.fetch("lessons").each do |lesson_entry|
    lesson = lookup.(lesson_entry.fetch("message_id"))
    url = lesson&.has_any_audio? ? direct_download_url(lesson.best_audio) : ""
    puts [ "L", key, lesson_entry.fetch("n"), lesson&.id, url, lesson_entry.fetch("title") ].join("\t")
  end
end
