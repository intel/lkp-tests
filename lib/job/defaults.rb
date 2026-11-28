class Job
  module Defaults
    def delete_keys_from_spec(spec_file)
      return unless File.exist? spec_file

      spec_file_context = load_yaml(spec_file, nil)
      spec_file_context.each_key { |k| @job.delete k }
    end

    def load_hosts_config
      return if @job.include?(:no_defaults)
      return unless @job.include? 'tbox_group'

      hosts_file = "#{lkp_src}/hosts/#{@job['tbox_group']}"
      return unless File.exist? hosts_file

      hwconfig = load_yaml(hosts_file, nil)
      @job[source_file_symkey(hosts_file)] = nil
      @job.merge!(hwconfig) { |_k, a, _b| a } # job's key/value has priority over hwconfig
    end

    def include_files
      return @include_files if @include_files

      @include_files = {}
      Dir["#{lkp_src}/include/*"].each do |d|
        key = File.basename d
        @include_files[key] = {}

        Dir[d, "#{d}/*"].each do |f|
          next if File.directory? f

          @include_files[key][File.basename(f)] = f
        end
      end

      Dir["#{lkp_src}/programs/*/include"].each do |d|
        key = File.basename(File.dirname(d))
        @include_files[key] = {}

        Dir[d, "#{d}/*"].each do |f|
          next if File.directory? f

          name = File.basename(f) == 'include' ? key : File.basename(f)
          @include_files[key][name] = f
        end
      end

      @include_files
    end

    def load_one_defaults(file, job)
      return unless File.exist? file
      return if File.directory? file

      context_hash = deepcopy(@defaults)
      revise_hash(context_hash, job, overwrite_top_keys: true)
      revise_hash(context_hash, @overrides, overwrite_top_keys: true)

      begin
        defaults = load_yaml(file, context_hash)
      rescue KeyError
        return false
      end

      if defaults.is_a?(Hash) && !defaults.empty?
        @defaults[source_file_symkey(file)] = nil
        revise_hash(@defaults, defaults, overwrite_top_keys: true)
      end
      true
    end

    # the job as the include files see it, with the dimensions to expand hidden
    def defaults_context_job
      job = deepcopy(@job)
      revise_hash(job, deepcopy(@job2), overwrite_top_keys: true)
      revise_hash(job, deepcopy(@overrides), overwrite_top_keys: true)
      job['___'] = nil

      expand_each_in(job, @dims_to_expand) do |h, k, v|
        h.delete(k) if v.is_a?(Array)
      end

      @jobx = job
      expand_params(run_scripts: false)
      @jobx = nil

      job
    end

    # true when the file is loaded now, nil when there is none, it was loaded
    # before or it cannot be rendered
    def load_include_file(includes, key, name, job)
      return unless includes[key][name]
      return if @file_loaded.include?(key) && @file_loaded[key].include?(name)
      return unless load_one_defaults(includes[key][name], job)

      @file_loaded[key] ||= {}
      @file_loaded[key][name] = true
    end

    def load_referenced_program_includes(includes, key, options, job)
      options.each do |name, value|
        next unless @referenced_programs[key].include? name

        job['___'] = value
        load_include_file(includes, key, name, job)
      end
    end

    # For testbox vm-lkp-wsx01-4G,
    # try "vm", "vm-lkp", "vm-lkp-wsx01", "vm-lkp-wsx01-4G" in turn.
    def load_prefixed_includes(includes, key, value, job)
      rest = value
      prefix = ''
      hit = nil

      loop do
        head, separator, rest = rest.partition(/[:-]/)
        prefix += head
        hit = load_include_file(includes, key, prefix, job)
        break if rest.empty?

        prefix += separator
      end

      hit
    end

    def load_key_includes(includes, key, value, job)
      job['___'] = value

      if @referenced_programs.include?(key) && includes.include?(key)
        return unless load_include_file(includes, key, key, job).nil?

        load_referenced_program_includes(includes, key, value, job) if value.is_a?(Hash)
      end
      return unless value.is_a?(String)

      hit = load_prefixed_includes(includes, key, value, job)
      load_include_file(includes, key, 'OTHERS', job) if hit.nil?
      load_include_file(includes, key, 'ALL', job)
    end

    def load_defaults(first_time: true)
      if @job.include? :no_defaults
        merge_defaults first_time: first_time
        return
      end

      if first_time
        @file_loaded = {}
      else
        @file_loaded ||= {}
      end

      includes = include_files
      job = defaults_context_job

      for_each_in(job, includes.keys) do |_pk, _h, k, v|
        load_key_includes(includes, k, v, job)
      end

      merge_defaults first_time: first_time
    end

    def merge_defaults(first_time: true)
      revise_hash(@job, @defaults, overwrite_top_keys: false)
      @defaults = {}

      return unless first_time

      revise_hash(@job, @job2, overwrite_top_keys: true)

      return if @overrides.empty?

      key = comment_to_symbol('user overrides')
      @job.delete key
      @job[key] = nil
      revise_hash(@job, @overrides, overwrite_top_keys: true)
    end
  end
end
