module Compare
  module Sorting
    ## Compare result renderer

    def sort_group(compare_result)
      compare_result.sort_by! { |gd| -gd.score }
    end

    def stat_sort_key(key, base)
      number = STAT_SORT_KEY_NUMBER[base]
      if number
        key.split('.')[0, number].join '.'
      else
        key
      end
    end

    def sort_stats(stat_enum)
      stats = stat_enum.to_a
      stat_base_map = {}
      stats.each do |stat|
        base = stat_key_base stat[STAT_KEY]
        stat[STAT_BASE] = base
        stat_base_map[base] ||= stat[FAILURE] ? -10_000 : 0
        stat_base_map[base] += 1
      end

      LKP::Programs.all_tests_set.each do |test|
        c = stat_base_map[test]
        stat_base_map[test] = 0 if c&.positive?
      end

      stats.sort_by! do |stat|
        [
          stat_base_map[stat[STAT_BASE]],
          stat_sort_key(stat[STAT_KEY], stat[STAT_BASE]),
          stat[CHANGES]
        ]
      end

      stats.each
    end
  end
end
