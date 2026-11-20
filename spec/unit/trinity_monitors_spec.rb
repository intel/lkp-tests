require 'spec_helper'
require 'open3'
require 'yaml'

# trinity fuzzes /proc and the RAM rootfs: its meminfo samples are corrupted by
# other files' content (see programs/meminfo/parse) and the file is cut when
# the rootfs fills, and no bug is found through it, so trinity runs without it.
describe 'trinity monitors' do
  let(:job) { File.read(File.join(LKP_SRC, 'jobs', 'trinity.yaml')) }

  it 'disables the meminfo monitor in every document of jobs/trinity.yaml' do
    docs = YAML.load_stream(job)

    expect(docs.map { |doc| doc['disable_monitor'] || docs.first['disable_monitor'] }).to all(eq('meminfo'))
  end

  # run_monitor of lib/job.sh with its helpers stubbed: it starts a monitor
  # unless disable_monitor names it
  def started(program, disable_monitor)
    script = <<~SH
      . #{LKP_SRC}/lib/job.sh
      get_program_name() { echo "$1"; }
      run_program_in_background() { echo "started $1"; }
      run_monitor "$1"
    SH
    out, = Open3.capture2({ 'disable_monitor' => disable_monitor }, 'sh', '-c', script, 'sh', program)
    out.strip
  end

  it 'does not start the monitor that disable_monitor names' do
    expect(started('meminfo', 'meminfo')).to eq('')
  end

  it 'still starts the other monitors' do
    expect(started('heartbeat', 'meminfo')).to eq('started heartbeat')
  end
end
