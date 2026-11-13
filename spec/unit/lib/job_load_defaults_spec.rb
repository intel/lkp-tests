require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/job"

describe Job do
  describe '#load_defaults' do
    let(:lkp_src) { Dir.mktmpdir }
    let(:job_hash) { { 'testbox' => 'vm-lkp-wsx01-4G', 'testcase' => 'aim7' } }
    let(:overrides) { {} }
    let(:referenced_programs) { {} }

    let(:job) do
      described_class.new(job_hash, {}, overrides).tap do |job|
        allow(job).to receive(:lkp_src).and_return(lkp_src)
        job.instance_variable_set(:@job2, {})
        job.instance_variable_set(:@referenced_programs, referenced_programs)
        job.instance_variable_set(:@dims_to_expand, Set.new)
      end
    end

    def write_include(key, name, yaml)
      FileUtils.mkdir_p("#{lkp_src}/include/#{key}")
      File.write("#{lkp_src}/include/#{key}/#{name}", yaml)
    end

    def values
      job.to_hash.reject { |key, _| key.is_a?(Symbol) }
    end

    def loaded_files
      job.to_hash.keys.grep(Symbol).map { |key| key.to_s.delete_prefix('#! ') }
    end

    after { FileUtils.remove_entry(lkp_src) }

    context 'with the include files of a testbox' do
      before do
        %w[vm vm-lkp vm-lkp-wsx01 vm-lkp-wsx01-4G OTHERS ALL].each do |name|
          write_include('testbox', name, "from_#{name.tr('-', '_')}: 1\n")
        end
      end

      it 'loads the file of every prefix of the value and ALL, not OTHERS' do
        job.load_defaults

        expect(values.keys.grep(/^from_/).sort).to eq %w[from_ALL from_vm from_vm_lkp from_vm_lkp_wsx01 from_vm_lkp_wsx01_4G]
        expect(loaded_files).to eq %w[include/testbox/vm include/testbox/vm-lkp include/testbox/vm-lkp-wsx01
                                      include/testbox/vm-lkp-wsx01-4G include/testbox/ALL]
      end

      it 'keeps the values of the job over the defaults' do
        write_include('testbox', 'vm', "testcase: other\nfrom_vm: 1\n")

        job.load_defaults

        expect(values['testcase']).to eq 'aim7'
        expect(values['from_vm']).to eq 1
      end

      it 'lets the overrides win over the job and the defaults' do
        write_include('testbox', 'vm', "from_vm: 1\n")
        job.overrides = { 'from_vm' => 2, 'testcase' => 'dbench' }

        job.load_defaults

        expect(values).to include('from_vm' => 2, 'testcase' => 'dbench')
      end
    end

    context 'when the last prefix has no file' do
      let(:job_hash) { { 'testbox' => 'vm-lkp-other' } }

      before do
        %w[vm OTHERS ALL].each { |name| write_include('testbox', name, "from_#{name}: 1\n") }
      end

      it 'loads the first match, OTHERS and ALL' do
        job.load_defaults

        expect(values.keys.grep(/^from_/).sort).to eq %w[from_ALL from_OTHERS from_vm]
      end
    end

    context 'when no prefix has a file' do
      let(:job_hash) { { 'testbox' => 'xx-yy' } }

      before do
        %w[OTHERS ALL].each { |name| write_include('testbox', name, "from_#{name}: 1\n") }
      end

      it 'loads OTHERS and ALL' do
        job.load_defaults

        expect(values.keys.grep(/^from_/).sort).to eq %w[from_ALL from_OTHERS]
      end
    end

    context 'with a value split by a colon' do
      let(:job_hash) { { 'testbox' => 'vm:small' } }

      before do
        %w[vm vm:small].each { |name| write_include('testbox', name, "from_#{name.tr(':', '_')}: 1\n") }
      end

      it 'tries the part before the colon first' do
        job.load_defaults

        expect(values.keys.grep(/^from_/).sort).to eq %w[from_vm from_vm_small]
      end
    end

    context 'with a value that is not a string' do
      let(:job_hash) { { 'testbox' => %w[vm], 'category' => 5 } }

      before do
        write_include('testbox', 'vm', "from_vm: 1\n")
        write_include('testbox', 'ALL', "from_all: 1\n")
      end

      it 'loads no file for it' do
        job.load_defaults

        expect(values.keys.grep(/^from_/)).to be_empty
      end
    end

    context 'with a template that needs a key the job lacks' do
      before do
        write_include('testbox', 'vm', "from_vm: <%= missing_key %>\n")
        write_include('testbox', 'vm-lkp', "from_vm_lkp: 1\n")
      end

      it 'skips that file and goes on with the next prefix' do
        job.load_defaults

        expect(values.keys.grep(/^from_/)).to eq %w[from_vm_lkp]
      end
    end

    context 'with a template that reads the value of the key' do
      before { write_include('testbox', 'vm', "value_seen: <%= ___ %>\n") }

      it 'renders the value of the key it is included for' do
        job.load_defaults

        expect(values['value_seen']).to eq 'vm-lkp-wsx01-4G'
      end
    end

    context 'with an empty include file' do
      before do
        write_include('testbox', 'vm', '')
        write_include('testbox', 'vm-lkp', "from_vm_lkp: 1\n")
      end

      it 'records nothing for it' do
        job.load_defaults

        expect(loaded_files).to eq %w[include/testbox/vm-lkp]
      end
    end

    context 'with a referenced program' do
      let(:job_hash) { { 'prog' => { 'opt1' => 'x', 'opt2' => 'y', 'other' => 'z' }, 'testcase' => 'prog' } }
      let(:referenced_programs) { { 'prog' => { 'opt1' => nil, 'opt2' => nil } } }

      before do
        write_include('prog', 'prog', "from_prog: 1\n")
        write_include('prog', 'opt1', "from_opt1: <%= ___ %>\n")
        write_include('prog', 'opt2', "from_opt2: <%= ___ %>\n")
        write_include('prog', 'other', "from_other: 1\n")
      end

      it 'loads the file of the program and not those of its options' do
        job.load_defaults

        expect(values).to include('from_prog' => 1)
        expect(values.keys.grep(/^from_/)).to eq %w[from_prog]
      end

      it 'loads the files of the options of the program once its own file was loaded' do
        job.load_defaults
        job.load_defaults first_time: false

        expect(values).to include('from_prog' => 1, 'from_opt1' => 'x', 'from_opt2' => 'y')
        expect(values).not_to include('from_other')
      end
    end

    context 'with a referenced program without a file of its own' do
      let(:job_hash) { { 'prog' => { 'opt1' => 'x' } } }
      let(:referenced_programs) { { 'prog' => { 'opt1' => nil } } }

      before { write_include('prog', 'opt1', "from_opt1: <%= ___ %>\n") }

      it 'loads the files of the options' do
        job.load_defaults

        expect(values['from_opt1']).to eq 'x'
      end
    end

    context 'with a referenced program set to a string' do
      let(:job_hash) { { 'prog' => 'big' } }
      let(:referenced_programs) { { 'prog' => {} } }

      before do
        write_include('prog', 'prog', "from_prog: 1\n")
        write_include('prog', 'big', "from_big: 1\n")
        write_include('prog', 'ALL', "from_all: 1\n")
      end

      it 'loads the file of the program only' do
        job.load_defaults

        expect(values.keys.grep(/^from_/)).to eq %w[from_prog]
      end

      it 'loads the files of the value once the file of the program was loaded' do
        job.load_defaults
        job.load_defaults first_time: false

        expect(values.keys.grep(/^from_/).sort).to eq %w[from_all from_big from_prog]
      end
    end

    context 'when the job has no defaults' do
      let(:job_hash) { { 'testbox' => 'vm', :no_defaults => nil } }

      before { write_include('testbox', 'vm', "from_vm: 1\n") }

      it 'only merges the defaults it already has' do
        job.defaults = { 'preset' => 1 }

        job.load_defaults

        expect(values).to eq('testbox' => 'vm', 'preset' => 1)
        expect(job.defaults).to eq({})
      end
    end

    context 'when called again without the first time flag' do
      before { write_include('testbox', 'vm', "from_vm: 1\n") }

      it 'does not load a file twice' do
        job.load_defaults
        File.write("#{lkp_src}/include/testbox/vm", "from_vm: 2\n")
        job.instance_variable_get(:@job).delete('from_vm')
        job.load_defaults first_time: false

        expect(values).not_to include('from_vm')
      end

      it 'loads every file again with the first time flag' do
        job.load_defaults
        File.write("#{lkp_src}/include/testbox/vm", "from_vm: 2\n")
        job.instance_variable_get(:@job).delete('from_vm')
        job.load_defaults

        expect(values['from_vm']).to eq 2
      end
    end

    context 'with a job2 that overrides the job' do
      before do
        write_include('testbox', 'vm', "from_vm: <%= extra %>\n")
        job.instance_variable_set(:@job2, { 'extra' => 'job2', 'testcase' => 'dbench' })
      end

      it 'renders the template with the values of job2 and merges them last' do
        job.load_defaults

        expect(values).to include('from_vm' => 'job2', 'extra' => 'job2', 'testcase' => 'dbench')
      end
    end

    context 'with an array in the job' do
      let(:job_hash) { { 'testbox' => 'vm', 'sizes' => %w[1 2] } }

      before do
        job.instance_variable_set(:@dims_to_expand, Set.new(['sizes']))
        write_include('testbox', 'vm', "sizes_seen: '<%= defined?(sizes) ? 'yes' : 'no' %>'\n")
      end

      it 'hides the array of a dimension from the templates' do
        job.load_defaults

        expect(values['sizes_seen']).to eq 'no'
        expect(values['sizes']).to eq %w[1 2]
      end
    end
  end
end
