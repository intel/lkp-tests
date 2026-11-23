require 'spec_helper'
require 'yaml'

# The workflow runs each linter only when the change has files of its language (tools/verify/changed-languages). It
# does that by running the tasks of `rake code` one by one, so a task added to `rake code` and not to a step would
# silently stop being checked in CI, and a plain `rake code` step would check everything again.
root = File.expand_path('../..', __dir__)
workflow_path = File.join(root, '.github/workflows/code.yml')
rakefile_path = File.join(root, 'Rakefile')
no_workflow = ('the tree has no .github/workflows/code.yml' unless File.exist?(workflow_path) && File.exist?(rakefile_path))

describe 'the lint steps of the GitHub workflow', skip: no_workflow do
  steps = no_workflow ? [] : YAML.unsafe_load_file(workflow_path).dig('jobs', 'test-code', 'steps')
  code_tasks = no_workflow ? [] : File.read(rakefile_path)[/^task code: %i\[([^\]]+)\]/, 1].split
  rake_steps = steps.select { |step| step['run'].to_s.match?(/\bbundle exec rake\b/) }
  tasks_of = ->(step) { step['run'].to_s[/bundle exec rake ([\w -]+)$/, 1].to_s.split }
  lint_steps = rake_steps.select { |step| tasks_of.call(step).intersect?(code_tasks) }

  it 'runs every task of rake code in a step of its own, never rake code itself' do
    run = lint_steps.flat_map { |step| tasks_of.call(step) }

    expect(run).not_to include('code')
    expect(code_tasks - run).to be_empty
  end

  it 'runs a lint step only when the change has files of its language' do
    # a repo that overlays this one also checks `sort` for every change
    ungated = lint_steps.reject { |step| step['if'].to_s.include?('steps.changes.outputs.') || tasks_of.call(step) == %w[sort] }

    expect(ungated.map { |step| step['name'] }).to be_empty
  end

  it 'detects the changed languages after Ruby is set up and before the first lint step' do
    detect = steps.index { |step| step['id'] == 'changes' }
    ruby = steps.index { |step| step['uses'].to_s.start_with?('ruby/setup-ruby') }

    expect(ruby).to be < detect
    expect(detect).to be < steps.index(lint_steps.first)
    expect(steps[detect]['run']).to include('tools/verify/changed-languages')
  end
end
