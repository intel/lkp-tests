require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# Regression guard for programs/blktests/run.
#
# nvme-cli 3.x loads its subcommand plugins (keys, id, ns, ...) as modules
# from a directory compiled in at build time. The package is built under a
# staging prefix and unpacked elsewhere, so the compiled-in directory does
# not exist and every plugin command fails ("plugin ... not installed: no
# module in ..."). nvme/041-045 then end as [not run] because
# "nvme keys gen-kxchap-secret" is missing. setup_nvme_cli must point
# NVME_PLUGIN_DIR at the unpacked modules.
describe 'programs/blktests/run setup_nvme_cli' do
  let(:script) { File.join(LKP_SRC, 'programs', 'blktests', 'run') }
  let(:function_source) { File.read(script)[/^setup_nvme_cli\(\)\n\{.*?^\}/m] }

  # Run setup_nvme_cli against a fake benchmark dir and print NVME_PLUGIN_DIR.
  def plugin_dir_after_setup(dirs)
    Dir.mktmpdir do |base|
      FileUtils.mkdir_p(File.join(base, 'bin'))
      File.write(File.join(base, 'bin', 'nvme'), "#!/bin/sh\n")
      File.chmod(0o755, File.join(base, 'bin', 'nvme'))
      dirs.each { |d| FileUtils.mkdir_p(File.join(base, d)) }
      code = "get_benchmark_path() { echo #{base}; }\n#{function_source}\n" \
             "setup_nvme_cli\necho \"${NVME_PLUGIN_DIR-unset}\""
      out, = Open3.capture2({ 'PATH' => '/usr/bin:/bin' }, 'bash', '-c', code)
      out.strip.sub(base, '<base>')
    end
  end

  it 'defines setup_nvme_cli' do
    expect(function_source).not_to be_nil
  end

  it 'points NVME_PLUGIN_DIR at the unpacked nvme-cli 3.x plugin modules' do
    expect(plugin_dir_after_setup(['lib/nvme-cli/3.2/plugins'])).to eq('<base>/lib/nvme-cli/3.2/plugins')
  end

  it 'leaves NVME_PLUGIN_DIR alone for nvme-cli 2.x, which has no plugin modules' do
    expect(plugin_dir_after_setup(['lib'])).to eq('unset')
  end
end
