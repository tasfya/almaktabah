require "rails_helper"
require "rake"
require "csv"

RSpec.describe "fatwas tasks", type: :task do
  before :all do
    Rake.application.rake_require "tasks/fatwas"
    Rake::Task.define_task(:environment)
  end

  def with_env(vars)
    previous = vars.keys.index_with { ENV[_1] }
    vars.each { ENV[_1] = _2 }
    yield
  ensure
    previous.each { ENV[_1] = _2 }
  end

  describe "fatwas:apply_titles" do
    let(:task) { Rake::Task["fatwas:apply_titles"] }
    let!(:untitled) { create(:fatwa, published: false).tap { _1.update_columns(title: nil, slug: nil) } }
    let!(:dash) { create(:fatwa, published: true).tap { _1.update_columns(title: "-", slug: nil) } }
    let(:csv_path) { Rails.root.join("tmp", "fatwa_titles_spec.csv") }

    before do
      task.reenable
      CSV.open(csv_path, "w") do |csv|
        csv << %w[fatwa_id current_title new_title]
        csv << [ untitled.id, nil, "حكم صلاة الجماعة" ]
        csv << [ dash.id, "-", "حكم الصيام في السفر" ]
      end
    end

    after { FileUtils.rm_f(csv_path) }

    it "writes nothing on a dry run" do
      with_env("DRY_RUN" => "1") do
        expect { task.invoke(csv_path.to_s) }.to output(/2 fatwas \(dry run/).to_stdout
      end

      expect(untitled.reload.title).to be_nil
      expect(dash.reload.slug).to be_nil
    end

    it "sets the titles, gives each a slug and leaves publication alone" do
      with_env("DRY_RUN" => "0") do
        expect { task.invoke(csv_path.to_s) }.to output(/2 fatwas\n/).to_stdout
      end

      expect(untitled.reload).to have_attributes(title: "حكم صلاة الجماعة", published: false)
      expect(untitled.slug).to be_present
      expect(dash.reload).to have_attributes(title: "حكم الصيام في السفر", published: true)
      expect(dash).to be_linkable
    end

    it "refuses the whole file when a title changed since the CSV was written" do
      dash.update_columns(title: "عنوان جديد")

      with_env("DRY_RUN" => "0") do
        expect { task.invoke(csv_path.to_s) }.to raise_error(SystemExit).and output(/changed since/).to_stderr
      end

      expect(untitled.reload.title).to be_nil
    end

    it "publishes the rows marked publish=1" do
      CSV.open(csv_path, "w") do |csv|
        csv << %w[fatwa_id current_title new_title publish]
        csv << [ untitled.id, nil, "حكم صلاة الجماعة", "1" ]
        csv << [ dash.id, "-", "حكم الصيام في السفر", nil ]
      end

      with_env("DRY_RUN" => "0") do
        expect { task.invoke(csv_path.to_s) }.to output(/fatwa #{untitled.id} \(now published\)/).to_stdout
      end

      expect(untitled.reload).to have_attributes(published: true, title: "حكم صلاة الجماعة")
      expect(untitled.published_at).to be_present
      expect(dash.reload).to be_published
    end

    it "refuses a title that gives no slug" do
      CSV.open(csv_path, "w") do |csv|
        csv << %w[fatwa_id current_title new_title]
        csv << [ dash.id, "-", "--" ]
      end

      with_env("DRY_RUN" => "0") do
        expect { task.invoke(csv_path.to_s) }.to raise_error(SystemExit).and output(/gives no slug/).to_stderr
      end

      expect(dash.reload.title).to eq("-")
    end
  end

  describe "fatwas:transcribe_untitled" do
    let(:task) { Rake::Task["fatwas:transcribe_untitled"] }
    let!(:untitled) do
      create(:fatwa, published: false).tap do |fatwa|
        fatwa.update_columns(title: nil, slug: nil)
        fatwa.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "a.mp3")
      end
    end
    let!(:titled) do
      create(:fatwa).tap { _1.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "b.mp3") }
    end
    let(:client) { instance_double(ElevenLabs::Client) }
    let(:response) do
      { "text" => "السؤال عن صلاة الجماعة", "language_code" => "ara", "audio_duration_secs" => 3.0, "transcription_id" => "t1",
        "words" => [ { "type" => "word", "text" => "السؤال", "start" => 0.0, "end" => 1.0 } ] }
    end

    before do
      task.reenable
      allow(ElevenLabs::Client).to receive(:new).and_return(client)
      allow(ElevenLabsCreditSpendJob).to receive(:audio_url).and_return("https://media.example/a.mp3")
    end

    it "only lists the fatwas without a slug on a dry run" do
      expect(client).not_to receive(:transcribe)

      with_env("DRY_RUN" => "1", "IDS" => nil) do
        expect { task.invoke }.to output(/1 records to transcribe.*fatwa #{untitled.id}:/m).to_stdout
      end
    end

    it "stores the transcript of each untranscribed fatwa without a slug" do
      allow(client).to receive(:transcribe).and_return(response)

      with_env("DRY_RUN" => "0", "IDS" => nil) do
        expect { task.invoke }.to output(/done, 0 failed/).to_stdout
      end

      expect(JSON.parse(untitled.reload.transcription_json)).to include("text" => "السؤال عن صلاة الجماعة", "provider" => "elevenlabs")
      expect(titled.reload.transcription_json).to be_blank
      expect(client).to have_received(:transcribe).once
    end
  end
end
