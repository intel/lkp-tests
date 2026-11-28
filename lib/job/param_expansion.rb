class Job
  module ParamExpansion
    def expand_each_in(ah, set, &block)
      ah.each do |k, v|
        yield ah, k, v if set.include?(k) || (v.is_a?(String) && v =~ /{{(.*)}}/m)
        next unless v.is_a?(Hash)

        expand_each_in(v, set, &block)
      end
    end

    def each_job(&block)
      expand_each_in(@job, @dims_to_expand) do |h, k, v|
        if v.is_a?(String) && v =~ /^(.*){{(.*)}}(.*)$/m
          head = $1.lstrip
          tail = $3.chomp.rstrip
          expr = expand_expression(@job, $2, k)
          return if expr.nil?

          h[k] = if head.empty? && tail.empty?
                   expr
                 else
                   "#{head}#{expr}#{tail}"
                 end
          each_job(&block)
          h[k] = v
          return
        elsif v.is_a?(Array)
          v.each do |vv|
            h[k] = vv
            each_job(&block)
          end

          h[k] = v
          return
        end
      end

      job = deepcopy self
      job.load_defaults first_time: false
      job.delete :no_defaults
      yield job
    end

    def each_jobs(&)
      each_job_init
      load_hosts_config
      job = deepcopy(@job)
      @job2 = {}
      load_defaults
      each_job_init
      each_job(&)

      @jobs.each do |hash|
        @job = deepcopy(job)
        @job2 = hash
        load_defaults
        each_job_init
        each_job(&)
      end
    end

    def param_files
      @param_files ||= begin
        maps = {}
        ruby_scripts = {}
        misc_scripts = {}
        Dir["#{lkp_src}/params/*",
            "#{lkp_src}/filters/*"].map do |f|
          name = File.basename f
          case name
          when /(.*)\.rb$/
            ruby_scripts[$1] = f
          else
            if File.executable? f
              misc_scripts[name] = f
            else
              maps[name] = f
            end
          end
        end

        [maps, ruby_scripts, misc_scripts]
      end
    end

    def map_param(hash, key, val, rule_file)
      return unless val.is_a?(String)

      ___ = val.dup # for reference by expressions
      output = nil
      rules = read_param_map_rules(rule_file)
      rules.each do |pattern, expression|
        val.sub!(pattern) do |_s|
          # puts s, pattern, expression
          job = JobEval.new @jobx
          o = job.instance_eval(expression)
          case output
          when nil
            output = o
          when Hash
            output.merge! o
          else
            log_error "confused while mapping param: #{___}"
            break 2
          end
          nil
        end
      end

      hash[key] = replace_symbol_keys(output) if output
    end

    def evaluate_param(_hash, _key, val, script)
      hash = @jobx.merge(___: val)
      expr = File.read script
      expand_expression(hash, expr, script)
    end

    def job_env(job)
      job_env = {}
      for_each_in(job, available_programs(:workload_elements)) do |_pk, _h, program, env|
        if env.is_a? Hash
          env.each do |key, val|
            key = "#{program}_#{key}".gsub(/[^a-zA-Z0-9_]/, '_')
            job_env[key] = val.to_s
          end
        else
          job_env[program] = env.to_s
        end
      end

      job_env
    end

    def top_env(job)
      top_env = expand_toplevel_vars({}, job)
      top_env['LKP_SRC'] = lkp_src
      top_env['job_file'] = job['job_file'] || @jobfile
      top_env
    end

    def run_filter(_hash, _key, _val, script)
      Bash.run(@filter_env, script, unsetenv_others: true) do |stdout, _stderr, status|
        unless status.zero?
          puts stdout
          raise Job::ParamError, "#{script}: exitstatus #{status}. Output: #{stdout}"
        end
      end
    end

    def expand_params(run_scripts: true)
      @jobx ||= deepcopy @job
      maps, ruby_scripts, misc_scripts = param_files

      begin
        hash = nil
        file = nil
        for_each_in(@jobx, maps.keys.to_set) do |_pk, h, k, v|
          hash = h
          file = maps[k]
          map_param(h, k, v, file)
        end

        return true unless run_scripts

        for_each_in(@jobx, ruby_scripts.keys.to_set) do |_pk, h, k, v|
          hash = h
          file = ruby_scripts[k]
          evaluate_param(h, k, v, file)
        end

        @filter_env = top_env(@jobx).merge(job_env(@jobx))

        for_each_in(top_env(@jobx), misc_scripts.keys.to_set) do |_pk, h, k, v|
          hash = h
          file = misc_scripts[k]
          run_filter(h, k, v, file)
        end
      rescue TypeError => e
        log_error "#{file}: #{e.message} hash: #{hash}"
        raise
      rescue KeyError => e # no conclusion due to lack of information
        log_error "#{file}: #{e.message} hash: #{hash}"
        return
      end

      true
    end
  end
end
