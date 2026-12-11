require 'rails_helper'

RSpec.describe AudioOptimizationJob, type: :job do
  let(:lecture) { create(:lecture) }

  describe '#perform' do
    context 'when item has audio attached' do
      let(:audio_file) { fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg') }

      before do
        lecture.audio.attach(audio_file)
      end

      it 'optimizes audio successfully' do
        expect(lecture.audio).to be_attached
        expect(lecture.final_audio).not_to be_attached

        described_class.perform_now(lecture)

        lecture.reload
        expect(lecture.final_audio).to be_attached
      end

      it 'stores the length of the optimized audio as the duration' do
        lecture.update_column(:duration, nil)

        described_class.perform_now(lecture)

        lecture.reload
        final_length = lecture.final_audio.open { |file| AudioDuration.decoded(file.path) }
        expect(lecture.duration).to be_positive
        expect(lecture.duration).to eq(final_length.round)
      end

      it 'logs successful optimization' do
        allow(Rails.logger).to receive(:info)

        described_class.perform_now(lecture)

        expect(Rails.logger).to have_received(:info)
          .with("Audio optimization completed for Lecture ID #{lecture.id}")
      end
    end

    context 'when the item has no duration column (fatwa)' do
      let(:fatwa) { create(:fatwa) }

      before { fatwa.audio.attach(fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg')) }

      it 'optimizes without trying to store a duration' do
        expect { described_class.perform_now(fatwa) }.not_to raise_error
        expect(fatwa.reload.final_audio).to be_attached
      end
    end

    # A trimmed record keeps its doubled original on the usual final key.
    context 'when the usual final key holds a kept doubled original' do
      before do
        lecture.audio.attach(fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg'))
        lecture.doubled_final_audio.attach(io: File.open(Rails.root.join('spec/files/audio.mp3')), filename: 'd.mp3',
                                           key: lecture.generate_final_audio_bucket_key, content_type: 'audio/mpeg')
      end

      it 'optimizes to another key and keeps the original' do
        original = lecture.doubled_final_audio.blob

        described_class.perform_now(lecture)

        lecture.reload
        expect(lecture.final_audio).to be_attached
        expect(lecture.final_audio.blob.key).not_to eq(original.key)
        expect(lecture.doubled_final_audio.blob).to eq(original)
      end
    end

    context 'when item has no audio' do
      let(:lecture_without_audio) { create(:lecture, :without_audio) }

      it 'returns early without processing' do
        expect(lecture_without_audio.audio).not_to be_attached
        expect { described_class.perform_now(lecture_without_audio) }.not_to raise_error
        expect(lecture_without_audio.final_audio).not_to be_attached
      end
    end

    context 'when optimized audio already exists' do
      let(:audio_file) { fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg') }
      let(:optimized_file) { fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg') }

      before do
        lecture.audio.attach(audio_file)
        lecture.final_audio.attach(optimized_file)
      end

      it 'returns early without processing' do
        expect(lecture.final_audio).to be_attached
        expect { described_class.perform_now(lecture) }.not_to raise_error
      end
    end

    context 'when optimization fails' do
      let(:audio_file) { fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg') }

      before do
        lecture.audio.attach(audio_file)
        allow(AudioOptimizer).to receive(:new).and_raise(StandardError.new("Optimization failed"))
      end

      it 'logs error and re-raises exception' do
        allow(Rails.logger).to receive(:error)

        expect { described_class.perform_now(lecture) }.to raise_error(StandardError, "Optimization failed")

        expect(Rails.logger).to have_received(:error)
          .with("Audio optimization failed for Lecture ID #{lecture.id}: Optimization failed")
      end
    end
  end

  describe 'private methods' do
    let(:job) { described_class.new }
    let(:audio_file) { fixture_file_upload('spec/files/audio.mp3', 'audio/mpeg') }

    before do
      lecture.audio.attach(audio_file)
    end

    describe '#create_input_tempfile' do
      it 'creates a tempfile with correct extension' do
        lecture.audio.open do |audio_file|
          tempfile = job.send(:create_input_tempfile, lecture, audio_file)

          expect(tempfile).to be_a(Tempfile)
          expect(tempfile.path).to end_with('.mp3')

          tempfile.close
          tempfile.unlink
        end
      end
    end

    describe '#optimize_audio_to_tempfile' do
      it 'creates optimized audio tempfile' do
        input_tempfile = Tempfile.new([ 'test_input', '.mp3' ])
        input_tempfile.write('test audio content')
        input_tempfile.rewind

        allow(AudioOptimizer).to receive(:new).and_return(double(optimize: true, output_duration: 12.4))

        output_tempfile, duration = job.send(:optimize_audio_to_tempfile, input_tempfile)

        expect(duration).to eq(12.4)
        expect(output_tempfile).to be_a(Tempfile)
        expect(output_tempfile.path).to end_with('.mp3')

        input_tempfile.close
        input_tempfile.unlink
        output_tempfile.close
        output_tempfile.unlink
      end
    end

    describe '#attach_final_audio' do
      it 'attaches optimized audio with correct attributes' do
        output_tempfile = Tempfile.new([ 'optimized', '.mp3' ])
        output_tempfile.write('optimized audio content')
        output_tempfile.rewind

        job.send(:attach_final_audio, lecture, output_tempfile)

        lecture.reload
        expect(lecture.final_audio).to be_attached
        expect(lecture.final_audio.content_type).to eq('audio/mpeg')

        output_tempfile.close
        output_tempfile.unlink
      end

      context 'when item responds to generate_final_audio_bucket_key' do
        it 'uses custom bucket key with _op prefix' do
          allow(lecture).to receive(:respond_to?).and_call_original
          allow(lecture).to receive(:respond_to?).with(:generate_final_audio_bucket_key).and_return(true)
          allow(lecture).to receive(:generate_final_audio_bucket_key).and_return('custom/bucket/key.mp3')

          output_tempfile = Tempfile.new([ 'optimized', '.mp3' ])
          output_tempfile.write('optimized audio content')
          output_tempfile.rewind

          job.send(:attach_final_audio, lecture, output_tempfile)
          lecture.reload
          expect(lecture.final_audio).to be_attached
          expect(lecture).to have_received(:generate_final_audio_bucket_key)

          output_tempfile.close
          output_tempfile.unlink
        end
      end
    end
  end
end
