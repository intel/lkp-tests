require 'spec_helper'
require 'open3'

# lkp-tests is a public repository: no tracked file may name something that only exists
# inside a private deployment. The terms are not listed here, since a list in a public
# file would name them. LKP_INTERNAL_TERMS names a file with one extended regular
# expression per line (blank lines and lines starting with # are ignored); without it
# there is nothing to check and the spec skips.
describe 'internal terminology' do
  repo_root = File.expand_path('../..', __dir__)
  self_path = 'spec/unit/internal_terminology_spec.rb'

  terms_file = ENV.fetch('LKP_INTERNAL_TERMS', nil)
  terms = []
  terms = File.readlines(terms_file, chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?('#') } if terms_file && File.file?(terms_file)

  it 'has a list of internal terms to check' do
    skip 'LKP_INTERNAL_TERMS does not name a readable file' if terms.empty?

    expect(terms).not_to be_empty
  end

  terms.each_with_index do |pattern, index|
    it "has no internal term ##{index + 1}" do
      toplevel, status = Open3.capture2('git', '-C', repo_root, 'rev-parse', '--show-toplevel', err: File::NULL)
      skip 'not an lkp-tests git checkout' unless status.success? && toplevel.chomp == repo_root && !File.directory?("#{repo_root}/llm")

      hits, err, status = Open3.capture3('git', '-C', repo_root, 'grep', '-nIE', pattern, '--', '.', ":(exclude)#{self_path}")
      raise err unless status.success? || status.exitstatus == 1

      expect(hits).to eq('')
    end
  end
end
