class ResultCompare
  module Sorting
    private

    def setup_stats_priority(stats)
      all_stats = LKP::Programs.all_stats.sort

      tests = LKP::Programs.all_tests.sort

      tests.reverse_each do |x|
        all_stats.unshift x if all_stats.delete x
      end

      stats_num = {}
      stats.each do |x|
        k = x.split('.')[0]
        next if tests.include?(k)

        stats_num[k] ||= 0
        stats_num[k] += 1
      end

      sorted_keys = stats_num.keys.sort_by { |x| stats_num[x] }
      sorted_keys.each do |x|
        all_stats.push x if all_stats.delete x
      end

      # convert the array to a hash with array index as values
      @stats_priority = all_stats.map.with_index.to_a.to_h
    end

    def stat_priority(stat)
      @stats_priority[stat] || 0
    end

    def sort_stats(stats)
      setup_stats_priority(stats)

      stats.sort_by! do |x|
        fields = x.split('.')

        record = @stat_records[x].last

        a = record['a'].average
        b = record['b'].average
        abs_change = b - a
        rel_change = abs_change / b

        if x =~ ABS_CHANGE_STATS_RE
          [stat_priority(fields[0]), fields[1], abs_change]
        elsif fields.size >= 3 && fields[1] !~ /^node\d+$/
          # when a monitor can be broken into sub-groups of stats
          # under which values can be logically compared
          [stat_priority(fields[0]), fields[1], rel_change]
        else
          [stat_priority(fields[0]), '', rel_change]
        end
      end
    end
  end
end
