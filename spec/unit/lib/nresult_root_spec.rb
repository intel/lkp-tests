require 'spec_helper'
require 'json'
require 'tmpdir'
require "#{LKP_SRC}/lib/nresult_root"

describe 'result root file lookups' do
  let(:dir) { Dir.mktmpdir }

  after { FileUtils.remove_entry(dir) }

  def touch(*names)
    names.each do |name|
      FileUtils.mkdir_p(File.dirname("#{dir}/#{name}"))
      File.write("#{dir}/#{name}", '{}')
    end
  end

  describe CResultRoot do
    let(:root) { described_class.new(dir) }

    it 'returns the path of a dmesg.json that exists' do
      touch('dmesg.json')

      expect(root.dmesg_json_file).to eq "#{dir}/dmesg.json"
    end

    it 'returns nil for a missing dmesg.json' do
      expect([root.dmesg_json_file, root.dmesg_json]).to eq [nil, nil]
    end

    it 'returns the path of a kmsg.json that exists' do
      touch('kmsg.json')

      expect(root.kmsg_json_file).to eq "#{dir}/kmsg.json"
    end

    it 'returns nil for a missing kmsg.json' do
      expect([root.kmsg_json_file, root.kmsg_json]).to eq [nil, nil]
    end

    it 'parses dmesg.json and kmsg.json' do
      File.write("#{dir}/dmesg.json", '{"a": [1]}')
      File.write("#{dir}/kmsg.json", '{"b": [2]}')

      expect([root.dmesg_json, root.kmsg_json]).to eq [{ 'a' => [1] }, { 'b' => [2] }]
    end
  end

  describe CMResultRoot do
    let(:root) do
      path = dir
      Class.new do
        include DirObject
        include CMResultRoot

        define_method(:initialize) { @path = path }
      end.new
    end

    it 'prefers job.yaml of the result root as the job file' do
      touch('job.yaml', '0/job.yaml')

      expect(root.job_file).to eq "#{dir}/job.yaml"
    end

    it 'falls back to the first job.yaml of a run' do
      touch('0/job.yaml')

      expect(root.job_file).to eq "#{dir}/0/job.yaml"
    end

    it 'returns nil without any job.yaml' do
      expect(root.job_file).to be_nil
    end

    it 'returns the first reproduce.sh of a run, or nil' do
      expect(root.reproduce_file).to be_nil

      touch('0/reproduce.sh')

      expect(root.reproduce_file).to eq "#{dir}/0/reproduce.sh"
    end
  end
end
