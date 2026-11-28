require 'spec_helper'
require 'open3'
require 'timeout'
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

  # Run the real script with a fake chroot and a fake trinity that, like the
  # real one, forks a long-lived fuzzing child. Returns the pids it recorded.
  def run_with_runtime(runtime)
    Dir.mktmpdir do |dir|
      write_fake(dir, 'chroot', <<~SH)
        case "$1" in --help) echo '  --userspec=USER:GROUP'; exit 0 ;; esac
        shift 3
        exec "$@"
      SH
      write_fake(dir, 'trinity', <<~SH)
        case "$1" in -h) echo ' --logging,-l'; exit 0 ;; esac
        sleep 300 &
        echo $! > "#{dir}/child.pid"
        echo $$ > "#{dir}/main.pid"
        wait
      SH
      env = { 'PATH' => "#{dir}:/usr/bin:/bin", 'LKP_SRC' => LKP_SRC, 'runtime' => runtime.to_s, 'seed' => '1' }
      # Output goes to /dev/null so a surviving child holding the pipe open
      # cannot block the example; whatever it leaves behind is killed below.
      runner = Process.spawn(env, 'sh', script, %i[out err] => File::NULL)
      begin
        Timeout.timeout(30) { Process.wait(runner) }
      rescue Timeout::Error
        Process.kill('KILL', runner)
        Process.wait(runner)
      end

      pids = %w[main child].filter_map { |name| File.read("#{dir}/#{name}.pid").to_i if File.exist?("#{dir}/#{name}.pid") }
      begin
        yield pids
      ensure
        pids.each { |pid| kill_quietly(pid) }
      end
    end
  end

  def kill_quietly(pid)
    Process.kill('KILL', pid)
  rescue Errno::ESRCH
    nil
  end

  def write_fake(dir, name, body)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\n#{body}")
    File.chmod(0o755, path)
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  # "kill -9 $pid" must hit trinity itself, not the subshell that launched it,
  # and no fuzzing child may outlive the runtime: a survivor keeps fuzzing
  # while the run is wrapped up and can wedge the guest before it reboots.
  it 'leaves no trinity process running once the runtime is up' do
    run_with_runtime(1) do |main_pid, child_pid|
      sleep 0.5
      expect([alive?(main_pid), alive?(child_pid)]).to eq([false, false])
    end
  end

  # busybox chroot has no --userspec and trinity's own -X leaves the fuzzing
  # children as root, which then wipe the rootfs under the run. trinity must
  # still be started as nobody, through su.
  it 'starts trinity as nobody through su when chroot cannot switch user' do
    Dir.mktmpdir do |dir|
      write_fake(dir, 'chroot', "echo 'Usage: chroot NEWROOT [PROG ARGS]'; exit 1\n")
      write_fake(dir, 'su', <<~SH)
        echo "$@" > "#{dir}/su.args"
        while [ "$1" != -c ]; do shift; done
        exec sh -c "$2"
      SH
      write_fake(dir, 'trinity', <<~SH)
        case "$1" in -h) echo ' --logging,-l'; exit 0 ;; esac
        echo "$@" > "#{dir}/trinity.args"
      SH
      env = { 'PATH' => "#{dir}:/usr/bin:/bin", 'LKP_SRC' => LKP_SRC, 'seed' => '1' }
      Timeout.timeout(30) { system(env, 'sh', script, %i[out err] => File::NULL) }

      expect(File.read("#{dir}/su.args")).to match(/\bnobody\b.*-c exec trinity /)
      expect(File.read("#{dir}/trinity.args")).to include('-N 99999')
      expect(File.read("#{dir}/trinity.args")).not_to include('-X')
    end
  end
end
