require 'spec_helper'

describe 'MMatrixPlotter' do
  before(:context) do
    require 'matrix'
  rescue LoadError
    # gnuplot requires it, but Ruby 3.1 only bundles the gem and the Gemfile omits it
    $LOADED_FEATURES << 'matrix.rb'
  ensure
    require "#{LKP_SRC}/lib/plot"
  end

  let(:calls) { [] }

  let(:recorder) do
    log = calls
    Class.new do
      define_method(:method_missing) { |name, *args| log << [name, args] }
      define_method(:respond_to_missing?) { |_name, _all| true }
    end.new
  end

  let(:matrix) do
    {
      'run' => %w[a b c],
      'bw.min' => [8, 9, 10],
      'bw.max' => [12, 11, 14]
    }
  end

  let(:title) { 'bandwidth' }

  let(:plotter) do
    MMatrixPlotter.new
                  .set_lines([[matrix, 'bw.min', 'min'], [matrix, 'bw.max', 'max']])
                  .set_x_stat_key('run')
                  .set_title(title)
  end

  before do
    allow(Gnuplot).to receive(:open).and_yield(instance_double(IO))
    allow(Gnuplot::Plot).to receive(:new) { |*, &block| block.call(recorder) }
  end

  def call_args(name)
    calls.select { |call| call.first == name }.map(&:last)
  end

  describe '#plot_error_bars' do
    it 'does nothing when every line is zero' do
      matrix['bw.min'] = [0, 0, 0]
      matrix['bw.max'] = [0, 0, 0]

      expect(plotter.plot_error_bars).to be_nil
      expect(calls).to be_empty
    end

    it 'sets the titles, tics and ranges relative to the next to last sample' do
      plotter.plot_error_bars

      expect(call_args(:title)).to eq [["'bandwidth' noenhanced font ',24'"]]
      expect(call_args(:ytics)).to eq [['nomirror font ",24"']]
      expect(call_args(:y2tics)).to eq [['nomirror font ",24"']]
      expect(call_args(:xtics)).to eq [["(\"a\" 1, \"b\" 2, \"c\" 3) font ',24' offset 0,-0.5"]]
      expect(call_args(:xrange)).to eq [['[0.9:3.1]']]
      expect(call_args(:yrange)).to eq [['[75:145]']]
      expect(call_args(:y2range)).to eq [['[75:145]']]
    end

    it 'plots the middle, the error and the reference lines in percent of the base' do
      plotter.plot_error_bars

      data = call_args(:data=).first.first
      expect(data.map(&:with)).to eq ['errorb', 'linespoints', "lines lt '-'"]
      expect(data[0].instance_variable_get(:@data)).to eq [[1, 2, 3], [100.0, 100.0, 120.0], [20.0, 10.0, 20.0]]
      expect(data[1].instance_variable_get(:@data)).to eq [[1, 2, 3], [100.0, 100.0, 120.0]]
      expect(data[2].instance_variable_get(:@data)).to eq [[1, 2, 3], [100, 100, 100]]
    end

    context 'with two samples' do
      let(:matrix) { { 'run' => %w[a b], 'bw.min' => [8, 10], 'bw.max' => [12, 14] } }

      it 'takes the first sample as the base' do
        plotter.plot_error_bars

        data = call_args(:data=).first.first
        expect(data[0].instance_variable_get(:@data)).to eq [[1, 2], [100.0, 120.0], [20.0, 20.0]]
        expect(call_args(:yrange)).to eq [['[75:145]']]
      end
    end

    context 'without a title' do
      let(:title) { nil }

      it 'omits the title' do
        plotter.plot_error_bars

        expect(call_args(:title)).to be_empty
      end
    end
  end
end
