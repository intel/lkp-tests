require 'spec_helper'
require 'json'
require "#{LKP_SRC}/lib/job2sh"

# The expected results in spec/fixtures/job2sh_units were recorded from the
# code before shell_run_program and parse_one were split; UPDATE_GOLDEN=1
# records them again.
describe Job2sh do
  fixtures = File.join(LKP_SRC, 'spec', 'fixtures', 'job2sh_units')

  def job2sh_with_programs(func)
    job2sh = described_class.new
    job2sh.instance_variable_set(:@script_lines, ['#!/bin/sh'])
    job2sh.instance_variable_set(:@stats_lines, [])
    job2sh.instance_variable_set(:@cur_func, func)
    job2sh.instance_variable_set(:@programs, {
                                   'wl' => "#{LKP_SRC}/programs/wl/run", 'wl-parse' => "#{LKP_SRC}/programs/wl/parse",
                                   'dmn' => "#{LKP_SRC}/programs/dmn/daemon", 'mon' => "#{LKP_SRC}/programs/mon/monitor",
                                   'nsm' => "#{LKP_SRC}/programs/nsm/no-stdout-monitor", 'plm' => "#{LKP_SRC}/programs/plm/plain-monitor",
                                   'osm' => "#{LKP_SRC}/programs/osm/one-shot-monitor", 'su' => "#{LKP_SRC}/programs/su/setup",
                                   'fs2' => "#{LKP_SRC}/programs/fs2/setup", 'st' => "#{LKP_SRC}/stats/st", 'tt' => "#{LKP_SRC}/tests/tt",
                                   'other' => "#{LKP_SRC}/misc/other"
                                 })
    job2sh.instance_variable_set(:@monitors, { 'mon2' => "#{LKP_SRC}/programs/mon2/monitor" })
    job2sh.instance_variable_set(:@setups, { 'su' => 1, 'fs2' => 1 })
    job2sh
  end

  def script_lines(job2sh)
    job2sh.instance_variable_get(:@script_lines)[1..]
  end

  def as_json(data)
    JSON.parse(JSON.generate(data))
  end

  def golden(path, actual)
    File.write(path, "#{JSON.pretty_generate(actual)}\n") if ENV['UPDATE_GOLDEN']

    JSON.parse(File.read(path))
  end

  describe '#shell_run_program' do
    envs = {
      'nil' => nil, 'string' => 'a "b c" d', 'integer' => 5,
      'hash' => { 'k' => 'v', 'x' => 'y z' }, 'nested hash' => { 'g' => { 'a' => 1, 'b' => 'c d' } }
    }
    programs = %w[wl wl-parse dmn mon nsm plm osm su fs2 st tt other unknown mon2]

    it 'writes the command of every kind of program with every kind of environment' do
      actual = {}
      programs.each do |program|
        envs.each do |name, env|
          job2sh = job2sh_with_programs(:run_job)
          job2sh.send(:shell_run_program, "\t", program, env)
          actual["#{program}/#{name}"] = script_lines(job2sh) + job2sh.instance_variable_get(:@stats_lines).map { |line| "STATS#{line}" }
        end
      end

      actual = as_json(actual)

      expect(actual).to eq golden(File.join(fixtures, 'shell_run_program.json'), actual)
    end

    it 'does not repeat the blank line between two monitors' do
      job2sh = job2sh_with_programs(:run_job)
      job2sh.send(:shell_run_program, "\t", 'mon', nil)
      job2sh.send(:shell_run_program, "\t", 'mon2', nil)

      expect(script_lines(job2sh)).to eq [nil, "\trun_monitor $LKP_SRC/bin/run-monitor mon", "\trun_monitor $LKP_SRC/bin/run-monitor mon2"]
    end

    it 'does not run a setup that cancels itself' do
      job2sh = job2sh_with_programs(:run_job)
      job2sh.send(:shell_run_program, "\t", 'fs2', nil)

      expect(script_lines(job2sh)).to eq []
    end
  end

  describe '#parse_one' do
    entries = {
      'program' => ['wl', { 'a' => 1 }], 'setup' => ['su', nil], 'monitor' => ['mon2', { 'iv' => 1 }],
      'call' => ['call wl', 'x y'], 'command' => ['command echo hi', nil], 'source' => ['source foo.sh', nil],
      'script' => ['script tests/newt', "echo hi\n"], 'monitor script' => ['script monitors/newm', "echo m\n"],
      'stats script' => ['script stats/newst', "echo s\n"], 'function' => ['function myfn', "echo a\necho b\n"],
      'if block' => ['if true', { 'wl' => nil }], 'for block' => ['for i in 1 2', { 'export_x' => '1' }],
      'background function' => ['bgfn', { 'wl' => nil }], 'variable' => ['my_var', 'val ue'],
      'integer variable' => ['count', 3], 'bad key' => %w[bad-key v], 'bad key hash' => ['bad key!', { 'a' => 1 }]
    }
    passes = %i[PASS_EXPORT_ENV PASS_NEW_SCRIPT PASS_RUN_SETUP PASS_RUN_MONITORS PASS_RUN_COMMANDS]

    it 'acts only in the pass of every kind of entry' do
      actual = {}
      %i[run_job extract_stats].each do |func|
        entries.each do |name, (key, val)|
          passes.each do |pass|
            job2sh = job2sh_with_programs(func)
            result = job2sh.send(:parse_one, ['anc'], key, val.dup, pass)
            programs = job2sh.instance_variable_get(:@programs)
            actual["#{func}/#{name}/#{pass}"] = [result, script_lines(job2sh), programs.keys.sort.last(2)]
          end
        end
      end

      actual = as_json(actual)

      expect(actual).to eq golden(File.join(fixtures, 'parse_one.json'), actual)
    end
  end
end
