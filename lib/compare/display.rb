module Compare
  module Display
    def show_failure_change(stat)
      return unless stat[FAILURE]

      fails = stat[FAILS]
      changes = stat[CHANGES]
      abs_changes = stat[ABS_CHANGES]
      runs = stat[RUNS]
      fails.each_with_index do |f, i|
        unless i.zero?
          if abs_changes
            printf "%#{REL_WIDTH}.0f  ", changes[i - 1]
          else
            printf "%#{REL_WIDTH}.0f%% ", changes[i - 1]
          end
        end
        if f.zero?
          printf "%#{ABS_WIDTH + 1}s", ' '
        else
          printf "%#{ABS_WIDTH + 1}d", f
        end
        printf ":%-#{ERR_WIDTH - 2}d", runs[i]
      end
    end

    def show_perf_change(stat)
      return if stat[FAILURE]

      avgs = stat[AVGS]
      stddevs = stat[STDDEVS]
      changes = stat[CHANGES]
      abs_changes = stat[ABS_CHANGES]
      avgs.each_with_index do |avg, i|
        unless i.zero?
          p = changes[i - 1]
          fmt = p.abs < 100_000 ? '.1f' : '.2g'
          if abs_changes
            printf "%+#{REL_WIDTH}#{fmt}  ", p
          else
            printf "%+#{REL_WIDTH}#{fmt}%% ", p
          end
        end
        fmt = if avg.abs < 1000
                '.2f'
              elsif avg.abs > 100_000_000
                '.4g'
              else
                'd'
              end
        printf "%#{ABS_WIDTH}#{fmt}", avg
        stddev = stddevs[i]
        stddev = 100 * stddev / avg if avg != 0
        if stddev > 2
          printf " ±%#{ERR_WIDTH - 3}d%%", stddev
        else
          printf ' ' * ERR_WIDTH
        end
      end
    end

    def show_stat(stat)
      printf "  %s\n", stat[STAT_KEY]
    end

    def axes_format(axes)
      naxes = {}
      axes.each do |k, v|
        nk, nv = axis_format k, v
        naxes[nk] = nv
      end

      naxes
    end

    def show_common_axes(common_axes, group)
      if common_axes.empty?
        group.mresult_roots.each do |rt|
          printf "%s:\n", rt.axes.keys.join('/')
          printf "  %s\n\n", rt.axes.values.join('/')
        end
      else
        printf "%s:\n", common_axes.keys.join('/')
        printf "  %s\n\n", common_axes.values.join('/')
      end
    end

    def show_compare_columns(compare_axeses)
      puts
      first_width = ABS_WIDTH + ERR_WIDTH
      width = first_width + REL_WIDTH + 1
      printf "%#{first_width}s ", compare_axeses[0].values.join('/')[0...first_width]

      compare_axeses.drop(1).each do |compare_axes|
        printf "%#{width}s ", compare_axes.values.join('/')[0...width]
      end

      puts
      printf "#{'-' * first_width} "

      compare_axeses.drop(1).size.times do
        printf "#{'-' * width} "
      end

      puts
    end

    private :show_common_axes, :show_compare_columns

    def show_group_header(group)
      common_axes = axes_format group.axes

      compare_axeses = group.compare_axeses.map do |axes|
        axes_format axes
      end

      puts '========================================================================================='
      show_common_axes(common_axes, group)
      printf "%s: \n", compare_axeses[0].keys.join('/')

      compare_axeses.each do |compare_axes|
        printf "  %s\n", compare_axes.values.join('/')
      end

      show_compare_columns(compare_axeses)
    end

    def compact_show_group_header(group)
      common_axes = group.axes
      puts common_axes.map { |k, v| "#{k}=#{v}" }.join('/')
    end

    def show_perf_header(n = 1)
      # (ABS_WIDTH + ERR_WIDTH)   (2 + REL_WIDTH + ABS_WIDTH + ERR_WIDTH)
      #      |<-------------->|   |<--------------------------->|
      printf "         %%stddev#{'     %%change         %%stddev' * n}\n"
      printf "             \\  #{'        |                \  ' * n}\n"
    end

    def show_failure_header(n = 1)
      printf "       fail:runs#{'  %%reproduction    fail:runs' * n}\n"
      printf "           |    #{'         |             |    ' * n}\n"
    end

    def show_group(group, stat_enum)
      compact_show = group.comparer.compact_show

      failure, perf = stat_enum.partition { |stat| stat[FAILURE] }

      return if failure.empty? && perf.empty? && !group.comparer.show_empty_group

      if compact_show
        compact_show_group_header group
      else
        show_group_header group
      end
      nr_header = group.mresult_roots.size - 1

      unless failure.empty?
        show_failure_header(nr_header) unless compact_show

        failure.each do |stat|
          show_failure_change stat
          show_stat stat
        end
      end

      unless perf.empty?
        show_perf_header(nr_header) unless compact_show

        perf.each do |stat|
          show_perf_change stat
          show_stat stat
        end
      end

      puts
    end

    def show_by_group(compare_result)
      compare_result.each do |gd|
        show_group gd.group, gd.stat_enum
      end
    end

    def group_by_stat(stat_enum)
      stat_map = {}
      stat_enum.each do |stat|
        key = stat[STAT_KEY]
        stat_map[key] ||= []
        stat_map[key] << stat
      end

      stat_map
    end

    def show_by_stats(compare_result)
      stat_enums = compare_result.map do |d|
        sort_stats d.stat_enum
      end

      stat_enum = EnumeratorCollection.new(*stat_enums)
      stat_map = group_by_stat(stat_enum)
      stat_map.each do |stat_key, stats|
        puts "#{stat_key}:"

        stats.each do |stat|
          if stat[FAILURE]
            show_failure_change stat
          else
            show_perf_change stat
          end
          printf "  %s\n", stat[GROUP].axes.values.join('/')
        end
      end
    end
  end
end
