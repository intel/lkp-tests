require 'spec_helper'
require 'open3'
require 'tmpdir'

# lib/bootstrap.sh runs under /bin/sh in the boot ramdisk, so run just
# run_boot_hook() (extracted from the real source) under sh.
describe 'run_boot_hook' do
  let(:source) { File.read(File.join(LKP_SRC, 'lib/bootstrap.sh')) }
  let(:function) { source.match(/^run_boot_hook\(\)\n\{.*?^\}$/m)[0] }

  around do |example|
    Dir.mktmpdir { |dir| (@src = dir) && example.run }
  end

  def write_hook(name, body)
    FileUtils.mkdir_p(File.join(@src, 'lib/boot-hooks'))
    File.write(File.join(@src, 'lib/boot-hooks', "#{name}.sh"), body)
  end

  def run_hook(name)
    Open3.capture3('sh', '-c', "LKP_SRC=#{@src}\n#{function}\nrun_boot_hook #{name}")
  end

  it 'runs the hook of that name in the shell of the caller' do
    write_hook('pre-packages', "hook_ran=yes\necho \"ran $hook_ran\"\n")

    stdout, _stderr, status = run_hook('pre-packages')

    expect(stdout).to eq("ran yes\n")
    expect(status.exitstatus).to eq(0)
  end

  it 'does nothing when the deployment has no such hook' do
    stdout, stderr, status = run_hook('pre-packages')

    expect(stdout + stderr).to be_empty
    expect(status.exitstatus).to eq(0)
  end

  it 'is called before the packages are installed in boot_init' do
    boot_init = source.match(/^boot_init\(\)\n\{.*?^\}$/m)[0]

    expect(boot_init).to match(/run_boot_hook pre-packages\n\s+fixup_packages/)
  end
end
