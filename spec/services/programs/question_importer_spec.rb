require "rails_helper"

RSpec.describe Programs::QuestionImporter do
  let(:program) { create(:program) }
  let(:exam) { create(:exam, program: program, title: "اختبار تجريبي") }
  let(:other_exam) { create(:exam, program: program, title: "اختبار آخر") }
  let(:dir) { Dir.mktmpdir("questions", Rails.root.join("tmp")) }
  let(:out) { StringIO.new }

  after { FileUtils.remove_entry(dir) }

  def single_choice(body = "سؤال اختيار؟", correct: 1)
    { "kind" => "single_choice", "body" => body, "lesson" => 2,
      "source" => { "file" => "x.txt", "page" => 3, "quote" => "نص" },
      "choices" => %w[أ ب ج].each_with_index.map { |c, i| { "body" => c, "correct" => i == correct } } }
  end

  def true_false(body = "عبارة صحيحة", answer: "صح")
    { "kind" => "true_false", "body" => body,
      "choices" => %w[صح خطأ].map { { "body" => _1, "correct" => _1 == answer } } }
  end

  def write(name, exam_record, questions, title: exam_record.title)
    path = File.join(dir, name)
    File.write(path, { "exam_id" => exam_record.id, "title" => title, "questions" => questions }.to_yaml)
    path
  end

  def import(paths, **options) = described_class.new(paths, out: out, **options).call

  it "creates the questions and choices in file order" do
    import([ write("a.yml", exam, [ single_choice("الأول؟", correct: 2), true_false("الثاني", answer: "خطأ") ]) ])

    questions = exam.questions.reload.includes(:choices)
    expect(questions.map { [ _1.position, _1.kind, _1.body ] })
      .to eq([ [ 1, "single_choice", "الأول؟" ], [ 2, "true_false", "الثاني" ] ])
    expect(questions.first.choices.map { [ _1.position, _1.body, _1.correct ] })
      .to eq([ [ 1, "أ", false ], [ 2, "ب", false ], [ 3, "ج", true ] ])
    expect(questions.second.correct_choice.body).to eq("خطأ")
    expect(out.string).to include("1 single_choice, 1 true_false")
  end

  it "writes nothing on a dry run" do
    expect { import([ write("a.yml", exam, [ single_choice ]) ], dry_run: true) }.not_to change(Question, :count)
    expect(out.string).to include("dry run")
  end

  it "refuses an exam that already has attempts" do
    create(:exam_attempt, exam: exam, enrollment: create(:enrollment, cohort: create(:cohort, program: program)))

    expect { import([ write("a.yml", exam, [ single_choice ]) ], replace: true) }
      .to raise_error(described_class::Invalid, /already has attempts/)
  end

  it "refuses an exam with questions unless replacing, then replaces them" do
    create(:question, exam: exam, position: 1, body: "قديم").tap do |q|
      create(:choice, question: q, position: 1, correct: true)
      create(:choice, question: q, position: 2, correct: false)
    end
    path = write("a.yml", exam, [ single_choice("جديد؟") ])

    expect { import([ path ]) }.to raise_error(described_class::Invalid, /REPLACE=1/)
    import([ path ], replace: true)

    expect(exam.questions.reload.map(&:body)).to eq([ "جديد؟" ])
    expect(out.string).to include("replacing 1")
  end

  describe "REPLACE once the exam has opened" do
    let(:cohort) { create(:cohort, program: program) }
    let(:zone) { Time.find_zone(cohort.time_zone) }
    let(:now) { zone.local(2026, 1, 10, 12) }
    let(:path) { write("a.yml", exam, [ single_choice("جديد؟") ]) }

    before do
      create(:question, exam: exam, position: 1, body: "قديم").tap do |q|
        create(:choice, question: q, position: 1, correct: true)
        create(:choice, question: q, position: 2, correct: false)
      end
    end

    def slot(available_on, opens_at)
      create(:cohort_slot, cohort: cohort, program_item: create(:program_item, :exam, program: program, exam: exam),
                           available_on: available_on, opens_at: opens_at, closes_at: opens_at + 3.days)
    end

    it "refuses when a cohort slot has opened" do
      slot(Date.new(2026, 1, 12), now - 1.minute)

      expect { import([ path ], replace: true, at: now) }.to raise_error(described_class::Invalid, /has opened/)
      expect(exam.questions.reload.map(&:body)).to eq([ "قديم" ])
    end

    it "refuses when the slot is available today in the cohort zone, before opens_at" do
      slot(Date.new(2026, 1, 10), now + 1.hour)

      expect { import([ path ], replace: true, at: now) }.to raise_error(described_class::Invalid, /has opened/)
    end

    it "replaces before the exam opens" do
      slot(Date.new(2026, 1, 11), zone.local(2026, 1, 11))

      import([ path ], replace: true, at: now)
      expect(exam.questions.reload.map(&:body)).to eq([ "جديد؟" ])
    end
  end

  it "refuses a title that does not match the exam" do
    expect { import([ write("a.yml", exam, [ single_choice ], title: "عنوان خطأ") ]) }
      .to raise_error(described_class::Invalid, /does not match/)
  end

  it "refuses an unknown exam id" do
    path = File.join(dir, "a.yml")
    File.write(path, { "exam_id" => 0, "title" => "x", "questions" => [ single_choice ] }.to_yaml)

    expect { import([ path ]) }.to raise_error(described_class::Invalid, /exam 0 not found/)
  end

  {
    "no correct choice" => -> { single_choice(correct: nil) },
    "two correct choices" => -> { single_choice.tap { _1["choices"][0]["correct"] = true } },
    "a choice without correct: true/false" => -> { single_choice.tap { _1["choices"][0]["correct"] = "yes" } },
    "a blank body" => -> { single_choice("  ") },
    "an unknown kind" => -> { single_choice.merge("kind" => "essay") },
    "no choices" => -> { single_choice.merge("choices" => []) },
    "a single choice" => -> { single_choice.tap { _1["choices"] = [ { "body" => "أ", "correct" => true } ] } },
    "duplicate choice bodies" => -> { single_choice.tap { _1["choices"][1]["body"] = "أ" } },
    "true_false with other labels" => -> { true_false.tap { _1["choices"][0]["body"] = "نعم" } },
    "true_false with three choices" => -> { true_false.tap { _1["choices"] << { "body" => "ربما", "correct" => false } } }
  }.each do |name, question|
    it "refuses #{name}" do
      expect { import([ write("a.yml", exam, [ instance_exec(&question) ]) ]) }
        .to raise_error(described_class::Invalid, /question 1:/)
    end
  end

  it "refuses an empty question list" do
    expect { import([ write("a.yml", exam, []) ]) }.to raise_error(described_class::Invalid, /non-empty/)
  end

  it "writes nothing when any file is invalid" do
    good = write("a.yml", exam, [ single_choice ])
    bad = write("b.yml", other_exam, [ single_choice(correct: nil) ])

    expect { import([ good, bad ]) }.to raise_error(described_class::Invalid, /b\.yml/)
    expect(Question.count).to eq(0)
  end

  it "refuses two files for the same exam" do
    paths = [ write("a.yml", exam, [ single_choice ]), write("b.yml", exam, [ single_choice ]) ]

    expect { import(paths) }.to raise_error(described_class::Invalid, /appears in/)
  end

  it "refuses YAML with Ruby objects" do
    path = File.join(dir, "a.yml")
    File.write(path, "--- !ruby/object:OpenStruct\ntable: {}\n")

    expect { import([ path ]) }.to raise_error(described_class::Invalid, /a\.yml/)
  end

  it "rolls back every exam when one gets an attempt after validation" do
    paths = [ write("a.yml", exam, [ single_choice ]), write("b.yml", other_exam, [ single_choice ]) ]
    allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, &block|
      create(:exam_attempt, exam: other_exam, enrollment: create(:enrollment, cohort: create(:cohort, program: program)))
      original.call(*args, &block)
    end

    expect { import(paths) }.to raise_error(described_class::Invalid, /got attempts during the import/)
    expect(Question.count).to eq(0)
  end

  it "keeps the old questions of a replaced exam when another exam fails" do
    create(:question, exam: exam, position: 1, body: "قديم").tap do |q|
      create(:choice, question: q, position: 1, correct: true)
      create(:choice, question: q, position: 2, correct: false)
    end
    paths = [ write("a.yml", exam, [ single_choice("جديد؟") ]), write("b.yml", other_exam, [ single_choice ]) ]
    allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, &block|
      create(:exam_attempt, exam: other_exam, enrollment: create(:enrollment, cohort: create(:cohort, program: program)))
      original.call(*args, &block)
    end

    expect { import(paths, replace: true) }.to raise_error(described_class::Invalid)
    expect(exam.questions.reload.map(&:body)).to eq([ "قديم" ])
  end

  it "refuses a non-integer exam id" do
    path = File.join(dir, "a.yml")
    File.write(path, { "exam_id" => "#{exam.id}abc", "title" => exam.title, "questions" => [ single_choice ] }.to_yaml)

    expect { import([ path ]) }.to raise_error(described_class::Invalid, /not found/)
  end

  describe "rake programs:import_questions" do
    before(:all) do
      Rake.application.rake_require "tasks/programs"
      Rake::Task.define_task(:environment)
    end

    let(:task) { Rake::Task["programs:import_questions"] }

    before { task.reenable }

    it "imports every questions.yml under a directory" do
      FileUtils.mkdir_p(File.join(dir, "01"))
      File.rename(write("x.yml", exam, [ single_choice, true_false ]), File.join(dir, "01", "questions.yml"))

      expect { task.invoke(dir) }.to output(/imported 2 questions into 1 exams/).to_stdout
      expect(exam.questions.count).to eq(2)
    end

    it "refuses a missing path" do
      expect { task.invoke(File.join(dir, "missing.yml")) }.to raise_error(SystemExit).and output(/No such file/).to_stderr
    end

    def with_env(name, value)
      original = ENV.fetch(name, nil)
      ENV[name] = value
      yield
    ensure
      ENV[name] = original
    end

    %w[1 true yes TRUE y].each do |value|
      it "treats DRY_RUN=#{value} as a dry run" do
        path = write("a.yml", exam, [ single_choice ])

        with_env("DRY_RUN", value) { expect { task.invoke(path) }.to output(/dry run/).to_stdout }
        expect(Question.count).to eq(0)
      end
    end

    %w[0 false no].each do |value|
      it "writes with DRY_RUN=#{value}" do
        path = write("a.yml", exam, [ single_choice ])

        with_env("DRY_RUN", value) { expect { task.invoke(path) }.to output(/imported 1 questions/).to_stdout }
        expect(Question.count).to eq(1)
      end
    end

    it "aborts without writing on invalid input" do
      path = write("a.yml", exam, [ single_choice(correct: nil) ])

      expect { task.invoke(path) }.to raise_error(SystemExit).and output(/refused, nothing written/).to_stderr
      expect(Question.count).to eq(0)
    end
  end
end
