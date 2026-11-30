module Programs
  # Loads exam questions from YAML files (one exam per file, see
  # `.tmp/exams/FORMAT.md` in the exam-drafting workflow). Every file is
  # checked before anything is written, and all exams are saved in a single
  # transaction, so a bad file leaves the database untouched.
  class QuestionImporter
    class Invalid < StandardError; end

    KINDS = %w[single_choice true_false].freeze
    TRUE_FALSE_BODIES = %w[صح خطأ].freeze

    def initialize(paths, replace: false, dry_run: false, out: $stdout, at: Time.current)
      @paths = Array(paths)
      @at = at
      @replace = replace
      @dry_run = dry_run
      @out = out
    end

    def call
      raise Invalid, "no question files given" if @paths.empty?

      errors = []
      plans = @paths.filter_map { |path| plan(path, errors) }
      duplicated = plans.group_by { _1[:exam].id }.select { |_, group| group.size > 1 }
      duplicated.each { |id, group| errors << "exam #{id} appears in #{group.map { _1[:path] }.join(', ')}" }
      raise Invalid, errors.join("\n") if errors.any?

      plans.each { |plan| @out.puts summary(plan) }
      if @dry_run
        @out.puts "dry run: nothing written"
        return plans
      end

      ActiveRecord::Base.transaction { plans.each { save(_1) } }
      @out.puts "imported #{plans.sum { _1[:questions].size }} questions into #{plans.size} exams"
      plans
    end

    private

    def plan(path, errors)
      data = YAML.safe_load_file(path)
      exam = Exam.find_by(id: data["exam_id"]) if data.is_a?(Hash) && data["exam_id"].is_a?(Integer)
      file_errors =
        if !data.is_a?(Hash) then [ "not a mapping" ]
        elsif !exam then [ "exam #{data['exam_id'].inspect} not found" ]
        else exam_errors(exam, data) + questions_errors(data["questions"])
        end
      errors.concat(file_errors.map { "#{path}: #{_1}" })
      { path: path, exam: exam, questions: data["questions"] } if file_errors.empty?
    rescue Psych::Exception, SystemCallError => e
      errors << "#{path}: #{e.message}"
      nil
    end

    def exam_errors(exam, data)
      errors = []
      errors << "title #{data['title'].inspect} does not match exam #{exam.id} #{exam.title.inspect}" unless data["title"] == exam.title
      errors << "exam #{exam.id} already has attempts" if exam.exam_attempts.exists?
      if exam.questions.exists?
        errors << "exam #{exam.id} already has questions (set REPLACE=1 to replace them)" unless @replace
        errors << "exam #{exam.id} has opened for a cohort; its questions can no longer be replaced" if opened?(exam)
      end
      errors
    end

    # Replacing questions while learners may have the exam page open would drop
    # their answers (keyed to the old question ids), so REPLACE stops at opening.
    def opened?(exam)
      CohortSlot.joins(:program_item).where(program_items: { exam_id: exam.id }).includes(:cohort).any? do |slot|
        (slot.opens_at.present? && slot.opens_at <= @at) || slot.available_on <= slot.cohort.today(@at)
      end
    end

    def questions_errors(questions)
      return [ "questions must be a non-empty list" ] unless questions.is_a?(Array) && questions.any?

      questions.each_with_index.flat_map do |question, index|
        question_errors(question).map { "question #{index + 1}: #{_1}" }
      end
    end

    def question_errors(question)
      return [ "not a mapping" ] unless question.is_a?(Hash)

      errors = []
      errors << "kind must be one of #{KINDS.join(', ')}" unless KINDS.include?(question["kind"])
      errors << "body is blank" unless present_string?(question["body"])
      choices = question["choices"]
      return errors << "choices must be a list" unless choices.is_a?(Array)
      return errors << "every choice needs a body and correct: true/false" unless choices.all? { valid_choice?(_1) }

      bodies = choices.map { _1["body"].strip }
      errors << "exactly one choice must be correct" unless choices.count { _1["correct"] } == 1
      errors << "choice bodies must be unique" unless bodies.uniq.size == bodies.size
      if question["kind"] == "true_false"
        errors << "true_false needs exactly the choices #{TRUE_FALSE_BODIES.join(' / ')}" unless bodies.sort == TRUE_FALSE_BODIES.sort
      elsif choices.size < 2
        errors << "single_choice needs at least 2 choices"
      end
      errors
    end

    def valid_choice?(choice)
      choice.is_a?(Hash) && present_string?(choice["body"]) && [ true, false ].include?(choice["correct"])
    end

    def present_string?(value)
      value.is_a?(String) && value.strip.present?
    end

    def save(plan)
      exam = plan[:exam]
      raise Invalid, "exam #{exam.id} got attempts during the import" if exam.exam_attempts.exists?
      if exam.questions.exists?
        raise Invalid, "exam #{exam.id} got questions during the import" unless @replace
        raise Invalid, "exam #{exam.id} has opened for a cohort" if opened?(exam)
      end

      exam.questions.destroy_all
      plan[:questions].each.with_index(1) do |question, position|
        record = exam.questions.build(kind: question["kind"], body: question["body"].strip, position: position)
        question["choices"].each.with_index(1) do |choice, choice_position|
          record.choices.build(body: choice["body"].strip, correct: choice["correct"], position: choice_position)
        end
        record.save!
      end
    end

    def summary(plan)
      kinds = plan[:questions].map { _1["kind"] }.tally.map { |kind, count| "#{count} #{kind}" }.join(", ")
      replacing = plan[:exam].questions.count
      line = "exam #{plan[:exam].id} #{plan[:exam].title}: #{plan[:questions].size} questions (#{kinds})"
      replacing.positive? ? "#{line}, replacing #{replacing}" : line
    end
  end
end
