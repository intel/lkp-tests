LKP_SRC ||= ENV['LKP_SRC'] || File.expand_path('..', __dir__)

require 'rspec'
require "#{LKP_SRC}/lib/constant"
require "#{LKP_SRC}/lib/lkp_tmpdir"
require "#{LKP_SRC}/lib/log"

# Suppress MailLogHandler for all unit tests. LKP::Notifier sends real emails
# when log_warn/log_error are called and the alert log directory exists (i.e.
# on deployed servers). This only applies when LKP_SRC resolves to a runtime
# tree whose lib/log.rb defines the mail-integrated LKP::Log class rather than
# this repo's own plain Log class.
if defined?(LKP::MailLogHandler)
  LKP::MailLogHandler.prepend(Module.new do
    def publish(*)
      nil
    end
  end)
end

$LOAD_PATH.delete_if { |p| File.expand_path(p) == File.expand_path('./lib') }

if ENV['GENERATE_COVERAGE'] == 'true'
  require 'simplecov'
  require 'simplecov-rcov'
  SimpleCov.formatter = SimpleCov::Formatter::RcovFormatter
  SimpleCov.start
end

Dir[File.join(LKP_SRC, 'spec', 'support', '**', '*.rb')].each { |f| require f }

# An example tagged needs_kernel_repo reads the full history of the Linux clone that a test host has at
# GIT_ROOT_DIR/linux. A runner that has no such clone (a GitHub Actions job) skips it, a test host runs it.
RSpec.configure do |config|
  config.filter_run_excluding needs_kernel_repo: true unless File.directory?(File.join(GIT_ROOT_DIR, 'linux'))
end
