namespace :programs do
  desc "Load exam questions from YAML (a file, or a directory searched for */questions.yml). " \
       "Validates every file before writing; all exams are saved in one transaction. " \
       "ENV: DRY_RUN (summary only; any value except 0/false/no, unset writes), " \
       "REPLACE=1 (replace an exam's existing questions; refused once the exam has opened for any cohort)"
  task :import_questions, [ :path ] => :environment do |_, args|
    path = args[:path].presence || abort("usage: bin/rails 'programs:import_questions[path]'")
    paths = File.directory?(path) ? Dir.glob(File.join(path, "**", "questions.yml")).sort : [ path ]
    dry_run = ENV["DRY_RUN"].present? && !%w[0 false no].include?(ENV["DRY_RUN"].strip.downcase)
    Programs::QuestionImporter.new(paths, replace: ENV["REPLACE"] == "1", dry_run: dry_run).call
  rescue Programs::QuestionImporter::Invalid, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end
end
