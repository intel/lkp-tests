require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# keep_newest_rpms() runs on the centos boot ramdisk before dnf. Run the real function under sh, with
# `rpm -qp --qf` stubbed to print what the real rpm prints for a file named <name>-<version>-<release>.<arch>.rpm
# (checked against a real RPM: "libaio.x86_64<TAB>0:0.3.112-1.el10<TAB>libaio-0.3.112-1.el10.x86_64.rpm").
describe 'keep_newest_rpms' do
  let(:source) { File.read(File.join(LKP_SRC, 'lib/bootstrap.sh')) }
  let(:function) { source.match(/^keep_newest_rpms\(\)\n\{.*?^\}$/m)[0] }

  around do |example|
    Dir.mktmpdir { |dir| (@dir = dir) && example.run }
  end

  def run_keep_newest(files, rpm_status: 0, epochs: {})
    files.each { |file| FileUtils.touch(File.join(@dir, file)) }
    epoch_cases = epochs.map { |file, epoch| %(*/#{file}) + ") epoch=#{epoch};;" }.join("\n")

    script = <<~SH
      rpm() {
        [ #{rpm_status} -eq 0 ] || return #{rpm_status}
        for path in "$@"; do
          case $path in /*) ;; *) continue ;; esac
          file=${path##*/}
          epoch=0
          case $path in
            #{epoch_cases}
            *) ;;
          esac
          base=${file%.rpm}
          arch=${base##*.}
          base=${base%.*}
          release=${base##*-}
          base=${base%-*}
          version=${base##*-}
          name=${base%-*}
          printf '%s.%s\\t%s:%s-%s\\t%s\\n' "$name" "$arch" "$epoch" "$version" "$release" "$file"
        done
      }
      #{function}
      keep_newest_rpms #{@dir}
    SH

    stdout, stderr, status = Open3.capture3('sh', '-c', script)
    raise "keep_newest_rpms failed: #{stderr}" unless status.success?

    [stdout, Dir.children(@dir).sort]
  end

  it 'drops the older of two versions of one package' do
    _out, left = run_keep_newest(%w[gcc-14.4.1-3.el10.x86_64.rpm gcc-14.4.1-4.el10.x86_64.rpm])

    expect(left).to eq(%w[gcc-14.4.1-4.el10.x86_64.rpm])
  end

  it 'compares numbers, not strings' do
    _out, left = run_keep_newest(%w[glibc-devel-2.39-147.el10.x86_64.rpm glibc-devel-2.39-141.el10.x86_64.rpm
                                    openssl-devel-3.5.8-1.el10.x86_64.rpm openssl-devel-3.5.10-1.el10.x86_64.rpm])

    expect(left).to eq(%w[glibc-devel-2.39-147.el10.x86_64.rpm openssl-devel-3.5.10-1.el10.x86_64.rpm])
  end

  it 'keeps one version per architecture' do
    files = %w[glibc-devel-2.39-147.el10.x86_64.rpm glibc-devel-2.39-141.el10.i686.rpm]

    _out, left = run_keep_newest(files)

    expect(left).to match_array(files)
  end

  it 'prefers a higher epoch over a higher version' do
    files = %w[openssl-3.0.0-1.el10.x86_64.rpm openssl-3.5.9-1.el10.x86_64.rpm]

    _out, left = run_keep_newest(files, epochs: { 'openssl-3.0.0-1.el10.x86_64.rpm' => 1 })

    expect(left).to eq(%w[openssl-3.0.0-1.el10.x86_64.rpm])
  end

  it 'says what it dropped' do
    out, _left = run_keep_newest(%w[rpm-4.19.1.1-26.el10.x86_64.rpm rpm-4.19.1.1-27.el10.x86_64.rpm])

    expect(out).to include('drop rpm-4.19.1.1-26.el10.x86_64.rpm')
  end

  it 'leaves every file when each package has one version' do
    files = %w[make-4.4.1-9.el10.x86_64.rpm libaio-0.3.112-1.el10.x86_64.rpm]

    _out, left = run_keep_newest(files)

    expect(left).to match_array(files)
  end

  it 'leaves every file when rpm cannot read them' do
    files = %w[gcc-14.4.1-3.el10.x86_64.rpm gcc-14.4.1-4.el10.x86_64.rpm]

    _out, left = run_keep_newest(files, rpm_status: 1)

    expect(left).to match_array(files)
  end

  it 'is run by install_packages before the install' do
    function = source.match(/^install_packages\(\)\n\{.*?^\}$/m)[0]

    expect(function.index('keep_newest_rpms')).to be < function.index('install_rpms')
  end
end
