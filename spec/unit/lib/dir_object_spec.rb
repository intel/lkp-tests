require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/common"

describe DirObject do
  let(:dir) { Dir.mktmpdir }

  let(:object) do
    path = dir
    Class.new do
      include DirObject

      define_method(:initialize) { @path = path }
    end.new
  end

  after { FileUtils.remove_entry(dir) }

  it 'opens a file below the directory with a mode and a block' do
    object.open('out', 'w') { |f| f.puts 'data' }

    expect(File.read("#{dir}/out")).to eq "data\n"
  end

  it 'opens a nested file given as an array' do
    FileUtils.mkdir_p("#{dir}/sub")
    object.open(%w[sub out], 'w') { |f| f.print 'x' }

    expect(File.read("#{dir}/sub/out")).to eq 'x'
  end

  it 'returns the file when no block is given' do
    File.write("#{dir}/in", 'abc')
    file = object.open('in')

    expect(file.read).to eq 'abc'
    file.close
  end

  it 'creates the file with the given permission' do
    object.open('out', 'w', 0o600) { |f| f.print 'x' }

    expect(File.stat("#{dir}/out").mode & 0o777).to eq 0o600
  end

  it 'passes keyword options on to File.open' do
    object.open('out', 'w', 0o600) { |f| f.print 'x' }
    object.open('out', 'a', encoding: 'UTF-8') { |f| f.print 'y' }

    expect(File.read("#{dir}/out")).to eq 'xy'
  end
end
