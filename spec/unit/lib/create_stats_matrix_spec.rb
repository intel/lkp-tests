require 'spec_helper'
require 'json'
require 'tmpdir'
require 'zlib'
require "#{LKP_SRC}/lib/job"
require "#{LKP_SRC}/lib/matrix"
require "#{LKP_SRC}/lib/stats"
require "#{LKP_SRC}/lib/yaml"

describe 'create_stats_matrix' do
  let(:result_root) { Dir.mktmpdir }
  let(:job_yaml) { "suite: vmstat\n" }

  let(:vmstat) do
    {
      'vmstat.time' => [0, 1, 2, 3, 4, 5],
      'vmstat.cpu.user' => [10, 20, 30, 40, 50, 60],
      'cpuidle.POLL.time' => [100, 110, 120, 130, 140, 150],
      'perf-stat.total.instructions' => [1, 2, 3, 4, 5, 6],
      'vmstat.single' => [7]
    }
  end

  before do
    File.write("#{result_root}/job.yaml", job_yaml)
    File.write("#{result_root}/vmstat.json", JSON.generate(vmstat))
  end

  after { FileUtils.remove_entry(result_root) }

  def saved_matrix
    JSON.parse(Zlib::GzipReader.open("#{result_root}/matrix.json.gz", &:read))
  end

  context 'without a stats part' do
    it 'averages a sampled stat, subtracts an event counter and sums an independent one' do
      stats = create_stats_matrix(result_root)

      expect(stats).to eq('vmstat.cpu.user' => 35.0,
                          'cpuidle.POLL.time' => 50,
                          'perf-stat.total.instructions' => 21,
                          'vmstat.single' => 7)
    end

    it 'saves the stats and the whole matrix' do
      create_stats_matrix(result_root)

      expect(JSON.parse(File.read("#{result_root}/stats.json"))['vmstat.cpu.user']).to eq 35.0
      expect(saved_matrix).to eq vmstat
    end
  end

  context 'with stats_part_begin' do
    let(:job_yaml) { "stats_part_begin: 2\n" }

    it 'drops the samples before it and the single sample stat' do
      stats = create_stats_matrix(result_root)

      expect(stats).to eq('vmstat.cpu.user' => 45.0,
                          'cpuidle.POLL.time' => 30,
                          'perf-stat.total.instructions' => 21)
    end
  end

  context 'with stats_part_end' do
    let(:job_yaml) { "stats_part_end: 4\n" }

    it 'drops the samples from it on' do
      stats = create_stats_matrix(result_root)

      expect(stats['vmstat.cpu.user']).to eq 25.0
      expect(stats['cpuidle.POLL.time']).to eq 30
    end
  end

  context 'with both stats_part_begin and stats_part_end' do
    let(:job_yaml) { "stats_part_begin: 1\nstats_part_end: 4\n" }

    it 'keeps the samples between them' do
      stats = create_stats_matrix(result_root)

      expect(stats['vmstat.cpu.user']).to eq 30.0
      expect(stats['cpuidle.POLL.time']).to eq 20
    end
  end

  context 'with a time series that starts at an epoch' do
    let(:job_yaml) { "stats_part_begin: 2\n" }

    let(:vmstat) do
      super().merge('vmstat.time' => [100, 101, 102, 103, 104, 105])
    end

    it 'measures the part from the first sample' do
      stats = create_stats_matrix(result_root)

      expect(stats['vmstat.cpu.user']).to eq 45.0
    end
  end

  context 'with a latency stat' do
    before do
      File.write("#{result_root}/iostat.json", JSON.generate('iostat.sda.await' => [1, 5, 3]))
    end

    it 'adds its maximum' do
      stats = create_stats_matrix(result_root)

      expect(stats).to include('iostat.sda.await' => 3.0, 'iostat.sda.await.max' => 5)
    end
  end

  context 'with files that are not monitor results' do
    before do
      File.write("#{result_root}/unknown-monitor.json", JSON.generate('unknown-monitor.x' => [1, 2]))
      File.write("#{result_root}/matrix.json", '{}')
      File.write("#{result_root}/empty.json", '')
    end

    it 'skips them' do
      allow(self).to receive(:log_warn)

      stats = create_stats_matrix(result_root)

      expect(stats.keys.grep(/unknown|empty/)).to be_empty
      expect(saved_matrix.keys).not_to include('unknown-monitor.x')
      expect(self).to have_received(:log_warn).with(/skip unite .*unknown-monitor.json/)
    end
  end

  context 'with a gzip monitor file' do
    before do
      File.delete("#{result_root}/vmstat.json")
      Zlib::GzipWriter.open("#{result_root}/vmstat.json.gz") { |gz| gz.write(JSON.generate(vmstat)) }
    end

    it 'reads it as the monitor of the same name' do
      expect(create_stats_matrix(result_root)['vmstat.cpu.user']).to eq 35.0
    end
  end
end
