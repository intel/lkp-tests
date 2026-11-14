require 'spec_helper'
require "#{LKP_SRC}/lib/lkp_git"

describe 'lkp_git commit caches' do
  before { GIT_CACHE.clear }

  after { GIT_CACHE.clear }

  it 'runs git once per commit for the committer name' do
    allow(Bash).to receive(:run).and_return("Some One\n")

    2.times { expect(git_committer_name('abc')).to eq 'Some One' }
    expect(Bash).to have_received(:run).once
  end

  it 'caches the parents of a commit' do
    allow(Bash).to receive(:run).and_return("abc p1 p2\n")

    2.times { expect(git_parents('abc')).to eq %w[p1 p2] }
    expect(Bash).to have_received(:run).once
  end

  it 'asks git again for a commit whose parents were not found' do
    allow(Bash).to receive(:run).and_raise(Bash::BashCallError.new('git', '', '', 1))

    2.times { expect(git_parents('abc')).to be_nil }
    expect(Bash).to have_received(:run).twice
  end

  it 'does not run git for a full sha1' do
    sha1 = 'a' * 40
    allow(Bash).to receive(:run)

    expect(git_commit(sha1)).to eq sha1
    expect(Bash).not_to have_received(:run)
  end

  it 'caches the resolved sha1 of a ref' do
    sha1 = 'b' * 40
    allow(Bash).to receive(:run).and_return("#{sha1}\n")

    2.times { expect(git_commit('v6.1')).to eq sha1 }
    expect(Bash).to have_received(:run).once
  end

  it 'does not cache an unresolved ref' do
    allow(Bash).to receive(:run).and_return("\n")

    2.times { expect(git_commit('nothing')).to eq '' }
    expect(Bash).to have_received(:run).twice
  end

  it 'runs git once for the patch id of a commit' do
    allow(Bash).to receive(:run).and_return("pid1\n", "pid2\n")

    2.times { expect(git_patchid('abc')).to eq 'pid1' }
    expect(Bash).to have_received(:run).once
  end

  it 'does not cache a commit without a patch id' do
    allow(Bash).to receive(:run).and_return("\n")

    2.times { expect(git_patchid('nothing')).to be_nil }
    expect(Bash).to have_received(:run).twice
  end

  it 'caches a commit without a tag too' do
    allow(self).to receive(:linus_tags).and_return({})
    allow(Bash).to receive(:run).and_return('')

    2.times { expect(commit_tag('abc')).to be_nil }
    expect(Bash).to have_received(:run).once
  end

  it 'caches the display name of a commit' do
    allow(self).to receive(:git_commit_subject).and_return('fix a bug')

    2.times { expect(commit_name('0123456789abcdef')).to eq '0123456789ab fix a bug' }
    expect(self).to have_received(:git_commit_subject).once
  end

  it 'builds the ordered linus tags once' do
    allow(self).to receive(:__linus_tags).and_return('v6.1' => 0)

    2.times { expect(linus_tags).to eq('v6.1' => 0) }
    expect(self).to have_received(:__linus_tags).once
  end

  it 'caches the last release tag of a commit' do
    allow(self).to receive(:__last_linus_release_tag).and_return(['v6.1', true])

    2.times { expect(last_linus_release_tag('abc')).to eq ['v6.1', true] }
    expect(self).to have_received(:__last_linus_release_tag).once
  end
end
