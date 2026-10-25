require 'rubygems'
require 'bundler/setup'
require 'rake/file_utils'
require 'rspec/core/rake_task'
require 'fileutils'
require 'rubocop/rake_task'
require 'English'
require 'open3'
require 'term/ansicolor'

class String
  include Term::ANSIColor
end

def tool_available?(cmd)
  system("which #{cmd} >/dev/null 2>&1")
end

LINT_FILES = File.expand_path('tools/verify/lint-files', __dir__).freeze

# The files a language's linters check, decided in one place so every lint task
# agrees about a file.
def lint_files_cmd(language)
  "ruby #{LINT_FILES} -0 #{language}"
end

# An empty or failed list must stop the task: shfmt with no file arguments reads stdin
# and rubocop or ruff with none lint the whole tree, so "nothing to lint" is never OK.
# A task that has its own answer for "no files" (this repo has no python) passes allow_empty.
def lint_files(language, allow_empty: false)
  out, status = Open3.capture2(lint_files_cmd(language))
  abort "lint-files #{language} failed (exit #{status.exitstatus})" unless status.success?

  files = out.split("\0")
  abort "lint-files #{language} listed no files" if files.empty? && !allow_empty

  files
end

desc 'Show help'
task :help do
  puts <<~EOF
## SPEC

usage
  rake spec [spec=result_path]

example
  rake spec                       # check all unit tests status
  rake spec spec=job              # check spec/job_spec.rb status

## RUBOCOP

usage
  rake rubocop [file=pattern]

example
  rake rubocop file="lib/**/*.rb" # check all lib files
  EOF
end

RSpec::Core::RakeTask.new do |t|
  ENV['LKP_SRC'] ||= File.expand_path File.dirname(__FILE__).to_s

  puts "PWD = #{Dir.pwd}"
  puts "ENV['LKP_SRC'] = #{ENV.fetch('LKP_SRC', nil)}"

  spec = ENV['spec'] || '*'
  spec = spec.sub(/_spec$/, '')
  t.pattern = "spec/**{,/*/**}/#{spec}_spec.rb"
  t.rspec_opts = "--example '#{ENV['example']}'" if ENV['example']
end

desc 'Run option-list quoting check'
RSpec::Core::RakeTask.new(:quoting) do |t|
  ENV['LKP_SRC'] ||= File.expand_path File.dirname(__FILE__).to_s

  t.pattern = 'spec/unit/option_list_quoting_spec.rb'
end

if ENV['GENERATE_REPORTS'] == 'true'
  require 'ci/reporter/rake/rspec'
  task spec: 'ci:setup:rspec'
end

RuboCop::RakeTask.new(:rubocop) do |t|
  ruby_version = `ruby --version | grep -oE "[0-9]+\\.[0-9]+"`.chomp

  rubocop_config_file = ".rubocop.#{ruby_version}.yml"
  rubocop_config_file = '.rubocop.yml' unless File.size?(rubocop_config_file)

  t.options = ['-D', "-c#{rubocop_config_file}"]
  t.options.unshift('-a') if ENV['fix'] == '1'
  t.patterns = ENV['file'] ? [ENV['file']] : lint_files('ruby')

  version = `rubocop --version 2>&1`.strip
  puts "rubocop (#{version}) start...".yellow
  puts "PWD = #{Dir.pwd}"
  puts "rubocop.patterns = #{t.patterns}"
  puts "rubocop.options = #{t.options}"
end

desc 'Sort etc/ lists and other sortable files'
task :sort do
  ENV['SORT_FILES_KCONFIG_FALLBACK'] ||= 'ruby'

  sh "#{__dir__}/tools/sort-files"
end

desc 'Run syntax check'
task :syntax do
  puts 'syntax start...'.yellow
  ruby = lint_files('ruby')
  posix, bash = lint_files('shell').partition { |file| File.foreach(file).first.to_s.match?(%r{\A#!\s*/bin/sh\s*\z}) }

  { 'ruby -c >/dev/null' => ruby, 'bash -n' => bash, 'dash -n' => posix }.each do |cmd, files|
    next if files.empty?

    sh "printf '%s\\0' #{files.shelljoin} | xargs -0 -P$(nproc) -n1 #{cmd}", verbose: false do |ok, res|
      exit res.exitstatus unless ok
    end
  end

  puts 'syntax OK'.green
end

desc 'Run shfmt'
task :shfmt do
  unless tool_available?('shfmt')
    puts 'shfmt not installed, skipping'.yellow
    next
  end

  executables = ENV['file'] || lint_files('shell').shelljoin

  version = `shfmt --version 2>&1`.strip.delete_prefix('v')
  puts "shfmt (#{version}) start...".yellow

  mode_flag = ENV['fix'] == '1' ? '-w' : '-d'
  sh "shfmt #{mode_flag} -ln bash -i 0 -fn #{executables}", verbose: false do |ok, res|
    if ok
      puts "shfmt (#{version}) OK".green
    else
      exit res.exitstatus
    end
  end
end

desc 'Run shellcode (shellcheck and shfmt)'
task shellcode: %i[shellcheck shfmt]

desc 'Run shellcheck'
task :shellcheck do
  unless tool_available?('shellcheck')
    puts 'shellcheck not installed, skipping'.yellow
    next
  end

  list_cmd = "printf '%s\\0' #{ENV['file'] || lint_files('shell').shelljoin}"

  format = ENV['format'] || 'tty'

  base_cmd = "shellcheck -S warning -f #{format}"
  base_cmd += " -i #{ENV['code']}" if ENV['code']

  version = `shellcheck --version 2>&1`.match(/^version: (\S+)/)&.captures&.first || '?'
  puts "shellcheck (#{version}) start...".yellow

  # Bound each shellcheck in batch size, time (300s) and address space (8G) so
  # one pathological script can't exhaust memory and OOM the linting host.
  sh %(#{list_cmd} | xargs -0 -r -n 50 -P 1 sh -c 'ulimit -v 8388608; exec timeout 300 #{base_cmd} "$@"' _),
     verbose: false do |ok, res|
    if ok
      puts "shellcheck (#{version}) OK".green
    else
      exit res.exitstatus
    end
  end
end

desc 'Run yamllint'
task :yamllint do
  unless tool_available?('yamllint')
    puts 'yamllint not installed, skipping'.yellow
    next
  end

  version = `yamllint --version 2>&1`.strip.split.last
  puts "yamllint (#{version}) start...".yellow

  sh 'yamllint', '--strict', '--format=auto', '.', verbose: false do |ok, res|
    if ok
      puts "yamllint (#{version}) OK".green
    else
      exit res.exitstatus
    end
  end
end

desc 'Run ruff'
task :ruff do
  unless tool_available?('ruff')
    puts 'ruff not installed, skipping'.yellow
    next
  end

  ENV['RUFF_CACHE_DIR'] ||= '/tmp/.ruff_cache'
  version = `python3 -m ruff --version 2>&1`.strip.split.last
  puts "ruff (#{version}) start...".yellow

  fix_flag = ENV['fix'] == '1' ? '--fix' : ''
  format_flag = ENV['fix'] == '1' ? '' : '--check'
  targets = ENV['file'] || lint_files('python', allow_empty: true).shelljoin
  if targets.empty?
    puts 'no python files, skipping'.yellow
    next
  end

  sh "python3 -m ruff check #{fix_flag} #{targets} && python3 -m ruff format #{format_flag} #{targets}", verbose: false do |ok, res|
    if ok
      puts "ruff (#{version}) OK".green
    else
      exit res.exitstatus
    end
  end
end

desc 'Run pylint'
task :pylint do
  unless tool_available?('pylint')
    puts 'pylint not installed, skipping'.yellow
    next
  end

  version = `pylint --version 2>&1`.split[1]
  puts "pylint (#{version}) start...".yellow

  targets = ENV['file'] || lint_files('python', allow_empty: true).shelljoin
  if targets.empty?
    puts 'no python files, skipping'.yellow
    next
  end

  sh "pylint #{targets}", verbose: false do |ok, res|
    if ok
      puts "pylint (#{version}) OK".green
    else
      exit res.exitstatus
    end
  end
end

desc 'Run code check'
task code: %i[syntax yamllint shellcode rubocop ruff pylint quoting]

namespace :docker do
  desc 'Build docker image'
  task :build do
    # image is in the form of debian/buster
    raise "ENV['image'] can't be #{ENV['image'].inspect}" unless ENV['image']

    sh "docker build . -f docker/#{ENV['image'].split('/').first}/Dockerfile -t lkp-tests/#{ENV.fetch('image', nil)} --build-arg base_image=#{ENV['image'].sub('/', ':')}"
  end
end
