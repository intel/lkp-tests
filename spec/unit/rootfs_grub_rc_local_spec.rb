require 'spec_helper'
require 'open3'
require 'tmpdir'

# rc.local splits the fetched job file with a shell loop. A kernel release
# such as "6.18.0+" (the kernel appends '+' when the tree is not at a tag)
# must come through intact: using it as an awk -F separator treats '+' as a
# regex operator, so the options after the kernel URL were lost and the job
# was rejected as an invalid kernel config.
describe 'rootfs/grub/etc/rc.local job file parsing' do
  rc_local = File.join(LKP_SRC, 'rootfs/grub/etc/rc.local')

  loop_text = File.read(rc_local)[/^\s*while read -r line; do\n.*?^\s*done <\$LKP_JOB_DIR\/\$LKP_CONFIG_FILE\n/m]

  def parse(loop_text, kernel, stamp_line: nil)
    Dir.mktmpdir do |dir|
      job_file = File.join(dir, 'ipxe.cgi')
      File.write job_file, <<~JOB
        #{stamp_line}
        #!ipxe

        kernel http://10.0.0.1/~lkp/ipxe/tbox/#{kernel} ip=::::tbox::dhcp root=/dev/ram0 job=/lkp/jobs/scheduled/tbox/a.yaml user=lkp

        initrd http://10.0.0.1/~lkp/ipxe/tbox/initrd.img-6.18.0

        boot
      JOB

      script = "LKP_JOB_DIR=#{dir}\nLKP_CONFIG_FILE=ipxe.cgi\n#{loop_text}\n" \
               "echo \"kernel=$kernel\"\necho \"option=$option\"\necho \"version=$version\"\necho \"initrd=$initrd\"\n"
      out, _err, status = Open3.capture3('sh', '-c', script)
      raise "rc.local loop failed: #{status}" unless status.success?

      out.lines.to_h { |l| l.chomp.split('=', 2) }
    end
  end

  it 'finds the parsing loop in rc.local' do
    expect(loop_text).not_to be_nil
  end

  ['vmlinuz-6.18.0+', 'vmlinuz-7.3.0-rc7+', 'vmlinuz-7.3.0-2026-10-28-intel-next-72524-gf19f55c213c3', 'vmlinuz-7.2.0'].each do |kernel|
    it "keeps the kernel options for #{kernel}" do
      result = parse(loop_text, kernel)

      expect(result['kernel']).to eq kernel
      expect(result['version']).to eq kernel.delete_prefix('vmlinuz-')
      expect(result['option']).to start_with('ip=::::tbox::dhcp root=/dev/ram0 job=')
      expect(result['initrd']).to eq 'initrd.img-6.18.0'
    end
  end

  it 'ignores a stray non-config first line' do
    result = parse(loop_text, 'vmlinuz-6.18.0+', stamp_line: '[2026-11-02 15:49:48] ')

    expect(result['option']).to start_with('ip=::::tbox::dhcp')
  end
end
