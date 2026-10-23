require 'spec_helper'
require 'open3'
require 'tmpdir'

# lib/bootstrap.sh runs under /bin/sh in the boot ramdisk and installs packages
# before anything else, so run just install_packages() (extracted from the real
# source) under sh, with the two installers stubbed.
describe 'install_packages' do
  let(:source) { File.read(File.join(LKP_SRC, 'lib/bootstrap.sh')) }
  let(:function) { source.match(/^install_packages\(\)\n\{.*?^\}$/m)[0] }

  around do |example|
    Dir.mktmpdir { |dir| (@marker = File.join(dir, 'failed')) && example.run }
  end

  def run_install_packages(install_rpms_status:)
    script = <<~SH
      INSTALL_RPMS_FAILED_FILE=#{@marker}
      install_deb() { :; }
      keep_newest_rpms() { :; }
      install_rpms() { return #{install_rpms_status}; }
      #{function}
      install_packages
    SH

    Open3.capture3('sh', '-c', script)
  end

  it 'records the failure and reports it on stderr when the rpm install fails' do
    _stdout, stderr, status = run_install_packages(install_rpms_status: 1)

    expect(File.exist?(@marker)).to be(true)
    expect(stderr).to include('error: failed to install the packages in /opt/rpms, exit code 1')
    expect(status.exitstatus).to eq(0)
  end

  it 'leaves no marker when the rpm install succeeds' do
    _stdout, stderr, _status = run_install_packages(install_rpms_status: 0)

    expect(File.exist?(@marker)).to be(false)
    expect(stderr).to be_empty
  end

  # A rootfs that carries no rpms (debian, yocto) has no /opt/rpms at all.
  it 'treats a missing /opt/rpms as nothing to install, not as a failure' do
    rpm_function = source.match(/^install_rpms\(\)\n\{.*?^\}$/m)[0]
    script = <<~SH
      detect_system() { :; }
      #{rpm_function.gsub('/opt/rpms', File.join(File.dirname(@marker), 'no-rpms'))}
      install_rpms
    SH

    _stdout, _stderr, status = Open3.capture3('sh', '-c', script)

    expect(status.exitstatus).to eq(0)
  end

  it 'is checked by run-lkp, which ends the job when the marker exists' do
    run_lkp = File.read(File.join(LKP_SRC, 'bin/run-lkp'))

    expect(run_lkp).to match(/\[ -e "\$INSTALL_RPMS_FAILED_FILE" \] && \{.*?fail_job.*?\}/m)
  end
end
