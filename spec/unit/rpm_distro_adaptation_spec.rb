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

  # Leap 16.1 is opensuse/leap:latest; these are Leap 15 names or sonames its repositories no longer have
  # (zlib-devel conflicts with the zlib-ng-compat-devel the image has installed)
  opensuse_leap_latest = %w[crda ipv6toolkit java-1_8_0-openjdk-devel libasan5-32bit libevent-2_1-8 libicu60_2 libinih-dev libinih1
                            liboop-devel liboop4 libopenssl10 libpython2_7-1_0 libpython3_12-1_0 libreadline5 libsodium23 liburcu6
                            liburing1 msr-tools netsniff-ng ocfs2-tools openmpi2 openmpi2-devel pixz python3-csvkit python3-pyrad
                            ruby2.5-rubygem-asciidoctor rustc xen-devel zlib-devel]
  # openmpi5 needs an openssh the Leap 16.1 image cannot install next to its crypto-policies
  opensuse_leap_latest += %w[openmpi openmpi-devel]

  {
    %w[amazon_linux 2023] => debian_only,
    %w[centos 9] => debian_only + %w[xxd],
    %w[centos 10] => debian_only + %w[libiscsi-devel teamd],
    %w[fedora 41] => debian_only,
    %w[opensuse 15.6] => %w[auditd libinih-dev libinih1 libpython2_7-1_0 rustc util-linux-extra],
    %w[opensuse 16.1] => opensuse_leap_latest,
    %w[oracle 9] => debian_only + %w[xxd],
    # Ubuntu 24.04 has libpython3.12 only
    %w[ubuntu 24.04] => %w[libpython3.10],
    %w[rocky 9] => debian_only + %w[xxd]
  }.each do |(distro, version), unavailable|
    it "installs none of the unavailable names on #{distro} #{version}" do
      expect(mapped_packages(distro, version) & unavailable).to be_empty
    end
  end
end
