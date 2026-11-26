require 'spec_helper'
require 'fileutils'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"
require "#{LKP_SRC}/lib/job"

# The filter reads the available memory of the host with `free`, so the examples use sizes that are far below and far
# above any host instead of deriving them from the host's free memory.
SMALL_NEED_MEMORY = '1M'.freeze
HUGE_NEED_MEMORY = '1000000000G'.freeze
HUGE_NR_CPU = 1_000_000_000

describe 'filters/need_memory' do
  before(:all) do
    @tmp_dir = LKP::TmpDir.new('filter-need-memory-spec-')
    @tmp_dir.add_permission
    @test_yaml_file = @tmp_dir.path('test.yaml')
  end

  after(:all) do
    @tmp_dir.clean!
  end

  def generate_job(contents)
    File.write(@test_yaml_file, contents.to_yaml)
    Job.open(@test_yaml_file)
  end

  context 'when do not have need_memory' do
    it 'does not filter the job' do
      job = generate_job('testcase' => 'testcase')
      expect { job.expand_params }.not_to raise_error
    end
  end

  context 'when need_memory smaller than available_memory' do
    it 'does not filter the job' do
      skip 'free is not installed' unless system('command -v free > /dev/null')

      job = generate_job('testcase' => 'testcase', 'need_memory' => SMALL_NEED_MEMORY)
      expect { job.expand_params }.not_to raise_error
    end
  end

  context 'when need_memory in GB is larger than available_memory' do
    it 'filter the job' do
      job = generate_job('testcase' => 'testcase', 'need_memory' => HUGE_NEED_MEMORY)
      expect { redirect_to_string { job.expand_params } }.to raise_error Job::ParamError
    end
  end

  context 'when need_memory larger than available_memory' do
    it 'filter the job' do
      job = generate_job('testcase' => 'testcase', 'need_memory' => '100%', 'nr_cpu' => HUGE_NR_CPU)
      expect { redirect_to_string { job.expand_params } }.to raise_error Job::ParamError
    end
  end
end
