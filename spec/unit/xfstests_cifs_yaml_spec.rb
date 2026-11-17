require 'spec_helper'
require 'yaml'

# The cifs/smb setup path (setup_cifs_config) never exports SCRATCH_LOGDEV or
# LOGWRITES_DEV, and both TEST_DEV and SCRATCH_DEV are network shares, so
# groups that need an external log device or a raw block scratch device only
# end up as "[not run] This test requires a valid $SCRATCH_LOGDEV".
describe 'jobs/xfstests/xfstests-cifs.yaml' do
  tests = YAML.load_file("#{LKP_SRC}/jobs/xfstests/xfstests-cifs.yaml").dig('xfstests', 'test')

  %w[generic-logdev generic-log-writes].each do |group|
    it "does not schedule #{group}" do
      expect(tests).not_to include(group)
    end
  end
end
