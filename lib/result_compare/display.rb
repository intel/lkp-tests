class ResultCompare
  module Display
    private

    def plot_bar(dims, cases)
      return unless cases.empty?

      x = cases.keys
      Gnuplot.open do |gp|
        Gnuplot::Plot.new(gp) do |plot|
          plot.style 'data histograms'
          plot.xtics 'nomirror rotate by -45'
          plot.terminal 'dumb nofeed'

          dims.each do |dim, name|
            y = []
            cases.each_value do |value|
              y.push value[dim] || 0
            end

            plot.data << Gnuplot::DataSet.new([x, y]) do |ds|
              ds.using = '2:xtic(1)'
              ds.title = name
            end
          end
        end
      end
    end

    def show_one_diff(stat, dim, v0, v, v0_stddev, v_stddev, is_float: false, is_exp: false, is_fail: false)
      if dim == @first_dim
        buf = ''
      else
        p = if is_fail
              100 * ((v.to_f / v_stddev) - (v0.to_f / v0_stddev))
            elsif v0 != 0
              100.0 * (v - v0) / v0
            else
              0
            end
        buf = if is_fail
                format "%#{REL_WIDTH - 2}.0f%% ", p
              elsif stat =~ ABS_CHANGE_STATS_RE
                format "%#{REL_WIDTH - 1}.0g ", v - v0
              elsif p.abs < 3
                sprintf ' ' * REL_WIDTH
              elsif p.abs < 100_000 # rubocop:disable Lint/DuplicateBranch
                format "%#{REL_WIDTH - 2}.0f%% ", p
              else
                format "%#{REL_WIDTH - 2}.0g%% ", p
              end

        buf = Term::ANSIColor.intense_red(buf) if p.abs >= 50 && @colorful
      end

      buf += if is_exp
               if is_float == false && v.abs < 100_000_000
                 format "%#{ABS_WIDTH}d", v
               else
                 format "%#{ABS_WIDTH}.4g", v
               end
             elsif is_fail
               if v.zero?
                 format "%#{ABS_WIDTH + 1}s", ' '
               else
                 format "%#{ABS_WIDTH + 1}d", v
               end
             elsif is_float
               format "%#{ABS_WIDTH}.2f", v
             else
               format "%#{ABS_WIDTH}d", v
             end

      buf += format_stddev(v, v_stddev, is_fail)

      printf '%s  ', buf
    end

    def format_stddev(v, v_stddev, is_fail)
      if v_stddev
        if is_fail
          format ":%-#{ERR_WIDTH - 2}d", v_stddev
        else
          v_stddev = 100 * v_stddev / v if v != 0
          if v_stddev > 3
            format " ±%#{ERR_WIDTH - 3}d%%", v_stddev
          else
            ' ' * ERR_WIDTH
          end
        end
      else
        ' ' * ERR_WIDTH
      end
    end

    def show_test_group(key)
      rtp = ResultPath.new
      printf "#{rtp.test_desc_keys(@opt_dimension, @dim_not_a_param).join '/'}: "
      puts key
      puts

      @dims.each do |dim, name|
        width = (dim == @first_dim ? ABS_WIDTH + ERR_WIDTH : REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
        printf "%#{width}s  ", name[0..(width - 1)]
      end

      puts

      @dims.each_key do |dim|
        width = (dim == @first_dim ? ABS_WIDTH + ERR_WIDTH : REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
        printf "#{'-' * width}  "
      end

      puts
    end

    def get_v_and_stddev(value, dim, is_fail)
      v = value[dim] || 0

      v_stddev = nil
      if v.is_a?(Array)
        if is_fail
          v_stddev = v.length
          v = v.sum
        else
          v_stddev = v.standard_deviation if v.many?
          v = v.average
        end
      elsif is_fail
        v_stddev = 1
      end

      [v, v_stddev]
    end

    def show_header(is_fail)
      puts '---------------------------' unless @group_by_test
      nr_headers = @dims.length - 1
      if is_fail
        # (ABS_WIDTH + ERR_WIDTH)   (2 + REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
        #      |<-------------->|   |<--------------------------->|
        printf "       fail:runs#{'  %%reproduction    fail:runs' * nr_headers}\n"
        printf "           |    #{'         |             |    ' * nr_headers}\n"
      else
        printf "         %%stddev#{'      change         %%stddev' * nr_headers}\n"
        printf "             \\  #{'        |                \  ' * nr_headers}\n"
      end
      @header_shown[is_fail] = true
    end

    def filter_cases(is_fail, is_latency)
      dims = []
      @cases.each_value { |v| dims += v.keys }
      if dims.uniq.size == 1
        puts "error: same dim #{dims.first} used, please use -d/--dimension"
        exit 1
      end

      @cases.delete_if do |_rt, value|
        next true if value.size < 2
        next false if is_fail
        next false if is_latency
        next false if @opt_no_hide_noises

        noisy = false

        value.each_value do |v|
          next unless v.is_a?(Array) && v.many?

          if v.standard_deviation.abs > v.average.abs / 2 || v.average.negative?
            noisy = true
            break
          end
        end

        noisy
      end
    end

    def calculate_number_formats
      is_float = false
      is_exp   = false

      @cases.each_value do |value|
        value.each_value do |v|
          case v
          when Array
            is_float ||= v.any? { |vv| vv.abs < 100 && vv != 0 && vv.is_a?(Float) }
            is_exp ||= v.any? { |vv| vv.abs >= 100_000_000 }
          else
            is_float = true if v.abs < 100 && v != 0 && v.is_a?(Float)
            is_exp = true if v.abs >= 100_000_000
          end
        end
      end

      [is_float, is_exp]
    end

    def show_delta_rows(key_g, stat, is_fail, is_float, is_exp)
      @cases.each do |_rt, value|
        result_path = ResultPath.new
        result_path.parse_result_root(_rt)
        test = result_path.test_desc @opt_dimension, @dim_not_a_param

        next if @group_by_test && test != key_g

        show_header(is_fail) unless @header_shown[is_fail]

        v0, v0_stddev = get_v_and_stddev value, @first_dim, is_fail

        @dims.each_key do |dim|
          v, v_stddev = get_v_and_stddev value, dim, is_fail

          show_one_diff stat, dim, v0, v, v0_stddev, v_stddev, is_float: is_float, is_exp: is_exp, is_fail: is_fail
          if is_fail
            @sum[dim] += v
          elsif v.positive?
            @sum[dim] += Math.log(v)
          end

          if v_stddev && is_fail
            @stddev[dim] += v_stddev if @stddev[dim]
          else
            @stddev[dim] = nil
          end
        end

        if @group_by_test
          puts @opt_field
        else
          if Dir.exist?(GIT_WORK_TREE)
            git = Git.open(project: @project, working_dir: GIT_WORK_TREE)
            result_path['commit'] = git.gcommit(result_path['commit']).name if @opt_dimension !~ /^(.*_)?commit$/
          end
          test = result_path.test_desc @opt_dimension, @dim_not_a_param
          puts test
        end
      end
    end

    def show_delta(stat, key_g)
      is_fail = StatClassifier.function_stat?(stat)
      is_latency = StatClassifier.latency_stat?(stat)

      filter_cases(is_fail, is_latency)
      return if @cases.empty?

      @cases = @cases.sort.to_h

      unless @group_by_test
        @dims.each do |dim, name|
          width = (dim == @first_dim ? ABS_WIDTH + ERR_WIDTH : REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
          printf "%#{width}s  ", name[0..(width - 1)]
        end

        if @header_shown[is_fail]
          puts
        else
          puts 'testcase/testparams/testbox'
        end

        @dims.each_key do |dim|
          width = (dim == @first_dim ? ABS_WIDTH + ERR_WIDTH : REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
          printf "#{'-' * width}  "
        end
      end

      is_float, is_exp = calculate_number_formats

      puts if @header_shown[is_fail] && !@group_by_test

      show_delta_rows(key_g, stat, is_fail, is_float, is_exp)

      unless is_fail
        @sum.each_key do |k|
          @sum[k] = Math.exp(@sum[k] / @cases.length)
        end
      end

      return if @group_by_test

      v0 = @sum[@first_dim]
      v0_stddev = @stddev[@first_dim]
      @sum.each do |dim, v|
        show_one_diff stat, dim, v0, v, v0_stddev, @stddev[dim], is_float: is_float, is_exp: is_exp, is_fail: is_fail
      end

      if is_fail
        puts "TOTAL #{@opt_field}"
      else
        puts "GEO-MEAN #{@opt_field}"
      end
    end

    def call_mmplot
      @cases.each_key do |_rt|
        file = "#{_rt}/matrix.json"
        matrix1 = JSON.parse_cached file, cache: true
        matrix2 = JSON.parse_cached file.sub(@opt_dims[0], @opt_dims[1]), cache: true
        mmplot(matrix2, matrix1, [@opt_field], File.dirname(_rt, 2))
      end
    end
  end
end
