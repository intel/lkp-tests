require 'spec_helper'
require 'open3'

# The lkp-lint depends (shellcheck, shfmt) are not in the Amazon Linux repositories, so `lkp install` fails
# on them with "No match for argument" unless the adaptation maps them to nothing.
describe 'lkp-lint depends on Amazon Linux' do
  def adapted(version)
    script = "source #{LKP_SRC}/lib/install.sh; distro=amazon_linux; _system_version=#{version}; " \
             "generic_packages=\"$(cat #{LKP_SRC}/distro/depends/lkp-lint) make\"; adapt_packages"
    out, = Open3.capture2({ 'LKP_SRC' => LKP_SRC }, 'bash', '-c', script)
    out.split
  end

  %w[2 2023].each do |version|
    it "installs only packages the repositories have on version #{version}" do
      expect(adapted(version)).to eq(['make'])
    end
  end
end
