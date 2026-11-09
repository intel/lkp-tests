require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/dirable"

describe LKP::Dirable do
  let(:dir) { Dir.mktmpdir }

  let(:klass) do
    Class.new do
      include LKP::Dirable

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end
  end

  let(:dirable) { klass.new(dir) }

  after { FileUtils.remove_entry(dir) }

  describe 'the checks of an entry' do
    before do
      FileUtils.mkdir_p(File.join(dir, 'sub'))
      FileUtils.touch(File.join(dir, 'file'))
      File.symlink('sub', File.join(dir, 'link'))
    end

    it 'tells a directory from a file and from nothing' do
      expect(dirable).to be_directory('sub')
      expect(dirable).not_to be_directory('file')
      expect(dirable).not_to be_directory('gone')
    end

    it 'tells a file from a directory and from nothing' do
      expect(dirable).to be_file('file')
      expect(dirable).not_to be_file('sub')
      expect(dirable).not_to be_file('gone')
    end

    it 'tells an entry that exists from one that does not' do
      expect(dirable).to be_exist
      expect(dirable).to exist('file')
      expect(dirable).to exist('sub')
      expect(dirable).not_to exist('gone')
    end

    it 'gives the size of a non-empty entry and nil for an empty or missing one' do
      File.write(File.join(dir, 'full'), 'abc')

      expect(dirable.size?('full')).to eq 3
      expect(dirable.size?('file')).to be_nil
      expect(dirable.size?('gone')).to be_nil
    end

    it 'tells a symlink from what it points to' do
      expect(dirable).to be_symlink('link')
      expect(dirable).not_to be_symlink('sub')
    end

    it 'tells an empty directory from one with content and from nothing' do
      expect(dirable).to be_empty('sub')
      expect(dirable).not_to be_empty
      expect { dirable.empty?('gone') }.to raise_error(Errno::ENOENT)
    end

    it 'reads the modification time of an entry, or of the directory itself' do
      past = Time.now - 3600
      File.utime(past, past, File.join(dir, 'file'))

      expect(dirable.mtime('file')).to eq(File.mtime(File.join(dir, 'file')))
      expect(dirable.mtime).to eq(File.mtime(dir))
    end

    it 'stats a symlink itself, and gives nil for nothing' do
      expect(dirable.lstat('link')).to be_symlink
      expect(dirable.lstat('sub')).to be_directory
      expect(dirable.lstat('gone')).to be_nil
    end

    it 'tells whether an entry changed less than the seconds ago' do
      past = Time.now - 60
      File.utime(past, past, File.join(dir, 'file'))

      expect(dirable.changed_within?(1800, 'file')).to be true
      expect(dirable.changed_within?(30, 'file')).to be false
      expect(dirable.changed_within?(60, 'file')).to be false
    end

    it 'tells an entry that is gone was not changed within the seconds' do
      expect(dirable.changed_within?(1800, 'gone')).to be false
    end
  end

  describe '#read and #write' do
    it 'writes an entry and reads it back' do
      dirable.write('note', "hello\n")

      expect(File.read(File.join(dir, 'note'))).to eq("hello\n")
      expect(dirable.read('note')).to eq("hello\n")
    end

    it 'raises when reading what is not there' do
      expect { dirable.read('gone') }.to raise_error(Errno::ENOENT)
    end
  end

  describe '#children' do
    it 'lists the names in the directory' do
      FileUtils.touch([File.join(dir, 'a'), File.join(dir, 'b')])

      expect(dirable.children).to contain_exactly('a', 'b')
    end

    it 'is empty when the directory does not exist' do
      expect(klass.new(File.join(dir, 'gone')).children).to eq([])
    end
  end

  describe '#child_dirs' do
    before do
      FileUtils.mkdir_p([File.join(dir, 'full'), File.join(dir, 'blank')])
      FileUtils.touch([File.join(dir, 'file'), File.join(dir, 'full', 'x')])
      File.symlink('blank', File.join(dir, 'link'))
    end

    it 'lists the subdirectories, not files or symlinks' do
      expect(dirable.child_dirs).to contain_exactly('full', 'blank')
    end

    it 'lists only the empty ones with empty: true' do
      expect(dirable.child_dirs(empty: true)).to eq(['blank'])
    end

    it 'is empty when the directory does not exist' do
      expect(klass.new(File.join(dir, 'gone')).child_dirs).to eq([])
    end
  end

  describe 'extended by a class' do
    let(:extended) do
      path = dir
      Class.new do
        extend LKP::Dirable

        define_singleton_method(:path) { path }
      end
    end

    it 'queries the class directory' do
      FileUtils.mkdir_p(File.join(dir, 'sub'))

      expect(extended.child_dirs).to eq(['sub'])
    end

    it 'keeps the to_s of the class' do
      expect(extended.to_s).not_to eq(dir)
    end
  end

  it 'does not stringify an instance as its path' do
    expect(dirable.to_s).not_to eq(dir)
  end

  describe '#remove' do
    before do
      FileUtils.mkdir_p(File.join(dir, 'sub', 'deep'))
      FileUtils.touch(File.join(dir, 'file'))
    end

    it 'removes the named entries with their content and keeps the rest' do
      dirable.remove('sub')

      expect(dirable).not_to exist('sub')
      expect(dirable).to exist('file')
    end

    it 'removes the directory itself without names' do
      klass.new(File.join(dir, 'sub')).remove

      expect(dirable).not_to exist('sub')
      expect(dirable).to exist('file')
    end

    it 'passes the options on' do
      allow(FileUtils).to receive(:rm_rf)

      dirable.remove('sub', verbose: true)

      expect(FileUtils).to have_received(:rm_rf).with(File.join(dir, 'sub'), verbose: true)
    end

    it 'does not fail on a missing entry' do
      expect { dirable.remove('gone') }.not_to raise_error
    end
  end

  describe '#mkdir_p' do
    it 'creates the directory below the path with its parents' do
      dirable.mkdir_p('a', 'b')

      expect(dirable).to be_directory('a', 'b')
    end

    it 'creates the directory itself without names' do
      klass.new(File.join(dir, 'new', 'deep')).mkdir_p

      expect(dirable).to be_directory('new', 'deep')
    end

    it 'passes the options on' do
      allow(FileUtils).to receive(:mkdir_p)

      dirable.mkdir_p('a', verbose: true)

      expect(FileUtils).to have_received(:mkdir_p).with(File.join(dir, 'a'), verbose: true)
    end
  end
end
