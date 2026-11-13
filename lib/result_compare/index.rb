class ResultCompare
  module Index
    private

    def get_valid_average(matrix, key)
      samples = matrix[key]
      return unless samples
      return if samples.include? 0
      return if samples.size < matrix_cols(matrix)

      avg = matrix[key].average
      return if !@opt_no_hide_noises && matrix[key].standard_deviation > avg / 2

      avg
    end

    def process_index_stats(k, v, matrix_file1, matrix_file2)
      matrix1 = JSON.parse_cached matrix_file1, cache: true
      matrix2 = JSON.parse_cached matrix_file2, cache: true
      @all_index.each do |stat, weight|
        next if stat.index('iostat\.') && k !~ /\/(dd-write)\//

        avg1 = get_valid_average matrix1, stat
        next unless avg1

        avg2 = get_valid_average matrix2, stat
        next unless avg2

        @changed_stats[stat][k] = v
        type = if @size_index[stat]
                 'size'
               elsif @perf_index[stat]
                 'perf'
               elsif @power_index[stat]
                 'power'
               else
                 'latency'
               end
        @nr_gm[type] ||= 0
        @base_gm[type] ||= 0
        @head_gm[type] ||= 0
        if weight.positive?
          @nr_gm[type] += weight
          @base_gm[type] += weight * Math.log(avg1)
          @head_gm[type] += weight * Math.log(avg2)
        else
          @nr_gm[type] -= weight
          @base_gm[type] -= weight * Math.log(avg2)
          @head_gm[type] -= weight * Math.log(avg1)
        end
      end
    end

    def show_one_index(type)
      return unless @nr_gm[type]

      @base_gm[type] = Math.exp(@base_gm[type] / @nr_gm[type])
      @head_gm[type] = Math.exp(@head_gm[type] / @nr_gm[type])
      index = 100 * @head_gm[type] / @base_gm[type]
      printf "%6d  %8s-index  %s\n", index, type, ARGV[-1]
    end
  end
end
