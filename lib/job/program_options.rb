class Job
  module ProgramOptions
    def available_programs(type)
      @available_programs[type] ||=
        case type
        when Array
          p = {}
          type.each do |t|
            p.merge! available_programs(t)
          end

          p
        when :workload_and_monitors
          # This is all scripts that run in testbox.
          # The other programs/*/parse and filters/* run in server.
          available_programs %i(workload_elements monitors)
        when :workload_elements
          # the options of these programs could impact test result
          available_programs %i(setup tests daemon)
        else
          script_name = {
            tests: 'run',
            stats: 'parse',
            setup: 'setup',
            daemon: 'daemon',
            monitors: 'monitor'
          }[type]

          programs = if script_name
                       Programs.create("programs/*/#{script_name}", lkp_src)
                     else
                       Programs.create("#{type}/**/*", lkp_src)
                     end

          if type == :monitors
            programs = programs.merge Programs.create('programs/*/no-stdout-monitor', lkp_src)
            programs = programs.merge Programs.create('programs/*/one-shot-monitor', lkp_src)
            programs = programs.merge Programs.create('programs/*/plain-monitor', lkp_src)
          end
          programs
        end
    end

    def read_single_program(key, file)
      options = Bash.run("#{LKP_SRC}/bin/program-options #{file}").split("\n")
      @referenced_programs[key] = {}

      options.each do |line|
        type, name = line.split
        @program_options[name] = type
        @referenced_programs[key][name] = nil
      end
    end

    def init_program_options
      @referenced_programs = {}
      @program_options = {
        'cluster' => '-'
      }
      programs = available_programs(:workload_elements)
      for_each_in(@job, programs) do |_pk, _h, k, _v|
        read_single_program(k, programs[k])
      end

      read_single_program('wrapper', "#{LKP_SRC}/bin/run-test")
      read_single_program('dwrapper', "#{LKP_SRC}/bin/run-daemon")
    end

    def each_job_init
      init_program_options
      @dims_to_expand = Set.new EXPAND_DIMS
      @dims_to_expand.merge @referenced_programs.keys
      @dims_to_expand.merge @program_options.keys
    end

    def each_param
      init_program_options

      # Some programs, especially setup/*, can accept params directly
      # via command line string, ie.
      #
      #   program: param
      #
      # instead of the normal
      #
      #   program:
      #     option1: v1
      #     option2: v2
      #
      # So need to iterate programs, too.
      set = @program_options.merge available_programs(:workload_elements)

      # We also allow program options to be set non-locally, ie.
      #
      #   option1: param1
      #   program:
      #     option2: param2
      #
      monitors = available_programs(:monitors)
      for_each_in(@job, set) do |pk, _h, k, v|
        next if v.is_a?(Hash)

        # skip monitor options which happen to have the same
        # name with referenced :workload_elements programs
        next if pk && monitors.include?(pk)

        yield k, v, @program_options[k]
      end
    end

    def each_program(type)
      for_each_in(@job, available_programs(type)) do |_pk, _h, k, v|
        yield k, v
      end
    end

    def monitor_params
      m = []
      each_program(:monitors) do |k, _v|
        m << k
      end

      m
    end
  end
end
