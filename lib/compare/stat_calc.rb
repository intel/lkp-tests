module Compare
  module StatCalc
    ## Stat load/store functions

    def stats_to_data(stats)
      stats.map do |stat|
        ns = stat.clone
        ns.delete GROUP
        ns
      end
    end

    def stats_from_data(stats, group)
      stats.each { |stat| stat[GROUP] = group }
    end

    ## Stat Calculation Functions

    def calc_failure_fail(stat)
      return unless stat[FAILURE]

      stat[FAILS] = stat[VALUES].map do |v|
        v ? v.sum : 0
      end
    end

    def calc_failure_change(stat)
      return unless stat[FAILURE]

      fs = stat[FAILS]
      runs = stat[RUNS]
      reproduce0 = fs[0].to_f / runs[0]
      stat[CHANGES] = fs.drop(1).each_with_index.map do |f, i|
        100 * ((f.to_f / runs[i]) - reproduce0)
      end
    end

    def calc_avg_stddev(stat)
      return if stat[FAILURE]

      vs = stat[VALUES]
      stat[AVGS] = vs.map { |v| v && !v.empty? ? v.average : 0 }
      stat[STDDEVS] = vs.map { |v| v && v.many? ? v.standard_deviation : -1 }
    end

    def calc_min_max(stat)
      return if stat[FAILURE]

      vs = stat[VALUES]
      stat[MIN] = vs.map { |v| v && !v.empty? ? v.min : 0 }
      stat[MAX] = vs.map { |v| v && !v.empty? ? v.max : 0 }
    end

    def use_absolute_changes?(key)
      STAT_ABSOLUTE_CHANGES.any? { |p| key =~ p }
    end

    def calc_perf_change(stat)
      return if stat[FAILURE]

      key = stat[STAT_KEY]
      avgs = stat[AVGS]
      avg0 = avgs[0]
      if use_absolute_changes? key
        stat[CHANGES] = avgs.drop(1).map do |avg|
          avg - avg0
        end

        stat[ABS_CHANGES] = true
      else
        # To avoid divide 0 problem
        avg0 = 1e-100 if avg0.zero?

        stat[CHANGES] = avgs.drop(1).map do |avg|
          100.0 * (avg - avg0) / avg0
        end
      end
    end

    def calc_stat_change(stat)
      calc_failure_fail stat
      calc_failure_change stat
      calc_avg_stddev stat
      calc_min_max stat
      calc_perf_change stat
    end
  end
end
