require 'spec_helper'
require 'open3'

# tools/test-packages (the packages workflow) maps every depends file of the repository to the distribution's
# package names and installs them in one transaction, so a single name the repositories do not have fails the
# image. These are generic (Debian) names whose repository equivalent has another name or does not exist; the
# names were checked against each distribution's repository metadata.
describe 'package adaptation for the RPM distributions of the packages workflow' do
  def mapped_packages(distro, version)
    script = <<~BASH
      source #{LKP_SRC}/lib/install.sh
      distro=#{distro}
      _system_version=#{version}
      detect_system() { _system_name_lowercase=$distro; }
      generic_packages="$(find #{LKP_SRC} -path '*/.claude' -prune -o -type f -name 'depends*' -print | xargs cat | grep -hv '^\\s*#\\|^\\s*$' | sort -u)"
      parse_packages_arch
      remove_packages_version
      remove_packages_repository
      map_python_packages
      adapt_packages
    BASH
    out, = Open3.capture2({ 'LKP_SRC' => LKP_SRC }, 'bash', '-c', script)
    out.split
  end

  debian_only = %w[apache2-utils auditd libinih-dev libinih1 libjson-c5 libsystemd0 util-linux-extra]

  {
    %w[amazon_linux 2023] => debian_only,
    %w[centos 9] => debian_only + %w[xxd],
    %w[centos 10] => debian_only + %w[libiscsi-devel teamd],
    %w[fedora 41] => debian_only,
    %w[oracle 9] => debian_only + %w[xxd],
    %w[rocky 9] => debian_only + %w[xxd]
  }.each do |(distro, version), unavailable|
    it "installs none of the unavailable names on #{distro} #{version}" do
      expect(mapped_packages(distro, version) & unavailable).to be_empty
    end
  end
end
