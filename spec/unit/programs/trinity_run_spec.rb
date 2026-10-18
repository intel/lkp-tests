require 'spec_helper'
require 'open3'
require 'tmpdir'

# Regression guard for programs/trinity/run.
#
# Upstream trinity removed the -l/--logging option when it dropped file
# logging, and its getopt then aborts with "invalid option -- 'l'". Builds
# that predate the removal still log to files unless told "-l off". The run
# script must therefore pass the option only when the installed trinity
# advertises it in its help text.
describe 'programs/trinity/run' do
  let(:script) { File.join(LKP_SRC, 'programs', 'trinity', 'run') }
  let(:source) { File.read(script) }
  let(:function_source) { source[/^trinity_logging_opt\(\)\n\{.*?^\}/m] }

  # Run trinity_logging_opt with a fake "trinity" whose -h output is help_text.
  def logging_opt(help_text)
    Dir.mktmpdir do |dir|
      fake = File.join(dir, 'trinity')
      File.write(fake, "#!/bin/sh\ncat <<'EOF'\n#{help_text}\nEOF\n")
      File.chmod(0o755, fake)
      script = "#{function_source}\ntrinity_logging_opt"
      out, = Open3.capture2({ 'PATH' => "#{dir}:/usr/bin:/bin" }, 'sh', '-c', script)
      out.strip
    end
  end

  it 'defines trinity_logging_opt' do
    expect(function_source).not_to be_nil
  end

  it 'asks for -l off when trinity still has the logging option' do
    help = " --logging,-l [off, <dir>, <hostname>] : disable logging to files.\n --quiet,-q: less output."
    expect(logging_opt(help)).to eq('-l off')
  end

  it 'passes nothing when trinity has no logging option' do
    expect(logging_opt(" --quiet,-q: less output.\n --list,-L: list all syscalls.")).to eq('')
  end

  it 'does not hardcode -l off in any trinity command line' do
    offenders = source.lines.grep(/cmd="trinity .*-l off/)
    expect(offenders).to be_empty
  end
end
