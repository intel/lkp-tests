require 'spec_helper'
require 'open3'

# `lkp install` fails on a package the distribution repositories do not have ("No match for argument",
# "No provider of ... found"), so the adaptation must map each lkp-lint depend to the distribution's own name,
# or to nothing when it has none.
describe 'lkp-lint depends adapted per distribution' do
  def adapted(distro, version)
    script = "source #{LKP_SRC}/lib/install.sh; distro=#{distro}; _system_version=#{version}; " \
             "generic_packages=\"$(cat #{LKP_SRC}/distro/depends/lkp-lint) make\"; adapt_packages"
    out, = Open3.capture2({ 'LKP_SRC' => LKP_SRC }, 'bash', '-c', script)
    out.split
  end

  {
    # Neither package is in the Amazon Linux repositories
    %w[amazon_linux 2] => ['make'],
    %w[amazon_linux 2023] => ['make'],
    # openSUSE names it ShellCheck and has shfmt on both releases
    %w[opensuse 15.6] => %w[ShellCheck shfmt make],
    %w[opensuse 16.0] => %w[ShellCheck shfmt make],
    %w[opensuse 16.1] => %w[ShellCheck shfmt make]
  }.each do |(distro, version), expected|
    it "installs #{expected.join(' ')} on #{distro} #{version}" do
      expect(adapted(distro, version)).to eq(expected)
    end
  end
end
