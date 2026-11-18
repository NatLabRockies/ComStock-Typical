module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ProfileSchedule
    # A schedule with a profile, from the hours and the season its spec states.
    #
    # A +schedules+ entry with +hours+, +season+ or both is not constant. It holds +value+ (1 when
    # not given) in those hours of the days in the season, and +off_value+ (0 when not given) the
    # rest of the time:
    #
    #   { "name": "AHU Hours", "hours": { "weekday": { "start": 5, "end": 19 }, "saturday": { "start": 9, "end": 13 } } }
    #   { "name": "Chilled Water Hours", "hours": { "weekday": { "start": 6, "end": 18 } },
    #     "season": { "start_month": 5, "end_month": 10 } }
    #
    # +hours+ gives a start and an end by day (+weekday+, +saturday+, +sunday+), in decimal hours.
    # A day left out is off all day. An end at or before the start runs past midnight into the next
    # day, whichever day that is: Friday's into Saturday. Without +hours+ every hour of every day is on.
    #
    # +season+ gives the part of the year, from the start day through the end day; a start after the
    # end runs over the new year. It is applied by calendar day: a day in the season keeps its whole
    # profile, the hours past midnight of the day before included, and a day outside it is off.
    #
    # The schedule is a ScheduleRuleset. Its default day is off, so a holiday is off. The summer and
    # winter design days keep the weekday hours whatever the season, so that sizing sees the
    # equipment run as on a working day.
    module ProfileSchedule
      # The days of the week, in the order a day's hours past midnight run on into the next.
      WEEK = %w[Monday Tuesday Wednesday Thursday Friday Saturday Sunday].freeze

      # The keys of +hours+ and the days each stands for.
      DAY_KEYS = { weekday: WEEK.first(5), saturday: ['Saturday'], sunday: ['Sunday'] }.freeze

      # The day whose profile the design days keep: a weekday that follows a weekday.
      DESIGN_DAY = 'Wednesday'.freeze

      DAY_MINUTES = 1440
      MONTH_DAYS = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].freeze

      # @param spec [Hash] a schedules entry
      # @return [Boolean] whether the entry describes a schedule with a profile
      def self.profile?(spec)
        spec.key?(:hours) || spec.key?(:season)
      end

      # Create the schedule a schedules entry with hours or a season describes.
      #
      # @param spec [Hash] a schedules entry
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ScheduleRuleset] the schedule
      # @raise [ArgumentError] on hours or a season that cannot be applied
      def self.build(spec, context)
        name = spec[:name]
        if spec[:constant_object]
          raise ArgumentError, "schedule '#{name}': constant_object makes a Schedule:Constant, which holds one value and takes no hours or season"
        end

        value, off_value = values(spec)
        periods = week_periods(spec)
        season = season_dates(spec, context.model)
        limits = HVAC.schedule_type_limits(spec, context)

        ruleset = OpenStudio::Model::ScheduleRuleset.new(context.model)
        context.name_object(ruleset, name)
        CheckedSetters.checked(ruleset, :type_limits).setScheduleTypeLimits(limits) if limits
        fill(ruleset.defaultDaySchedule, "#{name} Default", [], value, off_value)
        WEEK.group_by { |day| periods[day] }.each do |day_periods, days|
          # a day with no hours is the default day
          next if day_periods.empty?

          rule = OpenStudio::Model::ScheduleRule.new(ruleset)
          rule.setName("#{name} #{day_label(days)} Rule")
          days.each { |day| CheckedSetters.checked(rule).public_send("setApply#{day}", true) }
          if season
            CheckedSetters.checked(rule, :season).setStartDate(season[0])
            CheckedSetters.checked(rule, :season).setEndDate(season[1])
          end
          fill(rule.daySchedule, "#{name} #{day_label(days)}", day_periods, value, off_value)
        end
        unless periods[DESIGN_DAY].empty?
          # setting a design day schedule copies the one given, so each is set and then filled
          CheckedSetters.checked(ruleset).setSummerDesignDaySchedule(ruleset.summerDesignDaySchedule)
          fill(ruleset.summerDesignDaySchedule, "#{name} Summer Design Day", periods[DESIGN_DAY], value, off_value)
          CheckedSetters.checked(ruleset).setWinterDesignDaySchedule(ruleset.winterDesignDaySchedule)
          fill(ruleset.winterDesignDaySchedule, "#{name} Winter Design Day", periods[DESIGN_DAY], value, off_value)
        end
        ruleset
      end

      # The value in the hours and the value outside them. Each is 1 and 0 when not given, unless
      # either is given as a temperature: a temperature has no default, so both are needed then.
      #
      # @param spec [Hash] a schedules entry
      # @return [Array<Float>] [value, off_value], a temperature in C
      # @raise [ArgumentError] when one is a temperature and the other is not given
      def self.values(spec)
        temperatures = %w[value off_value].map { |stem| Quantities.resolve(spec, stem, :temperature) }
        given = temperatures.zip([spec[:value], spec[:off_value]]).map { |temperature, plain| temperature || plain }
        if temperatures.any? && given.any?(&:nil?)
          raise ArgumentError, "schedule '#{spec[:name]}' gives one of value and off_value as a temperature and not the other, " \
                               'which then has no default: give both'
        end
        [(given[0] || 1.0).to_f, (given[1] || 0.0).to_f]
      end

      # The periods each day of the week is on, in minutes from midnight: the day's own hours up to
      # midnight, and the hours of the day before that run past it.
      #
      # @param spec [Hash] a schedules entry
      # @return [Hash{String=>Array<Array<Integer>>}] day => its [from, to] periods, in order, apart
      # @raise [ArgumentError] on hours that name no day, an unknown day, or a time outside the day
      def self.week_periods(spec)
        hours = spec[:hours]
        return WEEK.to_h { |day| [day, [[0, DAY_MINUTES]]] } if hours.nil?

        name = spec[:name]
        unknown = hours.is_a?(Hash) ? hours.keys - DAY_KEYS.keys : []
        unless hours.is_a?(Hash) && !hours.empty? && unknown.empty?
          raise ArgumentError, "schedule '#{name}': hours gives the hours of #{DAY_KEYS.keys.join(', ')}, at least one of them" \
                               "#{unknown.empty? ? '' : "; it has no #{unknown.join(', ')}"}"
        end

        own = {}
        DAY_KEYS.each do |key, days|
          next if hours[key].nil?

          span = day_span(name, key, hours[key])
          days.each { |day| own[day] = span }
        end
        WEEK.each_with_index.to_h do |day, index|
          periods = []
          from, to = own[day]
          periods << [from, to > from ? to : DAY_MINUTES] if from
          before_from, before_to = own[WEEK[index - 1]]
          periods << [0, before_to] if before_from && before_to <= before_from
          [day, merge(periods)]
        end
      end

      # @param name [String] the schedule's name, for the message
      # @param key [Symbol] the day key
      # @param day [Hash] the day's hours: start and end
      # @return [Array<Integer>] the start and the end in minutes from midnight
      # @raise [ArgumentError] when either is missing or is not a time of day
      def self.day_span(name, key, day)
        start, finish = day.is_a?(Hash) ? [day[:start], day[:end]] : []
        unless start.is_a?(Numeric) && finish.is_a?(Numeric)
          raise ArgumentError, "schedule '#{name}': hours.#{key} needs a start and an end, in hours (17.25 is 5:15pm)"
        end

        from = (start * 60).round
        to = (finish * 60).round
        unless from.between?(0, DAY_MINUTES - 1) && to.between?(1, DAY_MINUTES)
          raise ArgumentError, "schedule '#{name}': hours.#{key} runs from #{start} to #{finish}; a start is from 0 to less than 24 " \
                               'and an end from more than 0 to 24'
        end
        [from, to]
      end

      # @param periods [Array<Array<Integer>>] [from, to] periods
      # @return [Array<Array<Integer>>] the periods in order, those that touch or overlap made one
      def self.merge(periods)
        periods.sort.each_with_object([]) do |(from, to), merged|
          if merged.any? && from <= merged.last[1]
            merged.last[1] = [merged.last[1], to].max
          else
            merged << [from, to]
          end
        end
      end

      # The first and the last date of the season, in the model's year. A start month with no day
      # starts on its first day, and an end month with no day ends on its last.
      #
      # @param spec [Hash] a schedules entry
      # @param model [OpenStudio::Model::Model] the model
      # @return [Array<OpenStudio::Date>, nil] the start and the end date, or nil without a season
      # @raise [ArgumentError] on a month or a day the year does not have
      def self.season_dates(spec, model)
        season = spec[:season]
        return nil if season.nil?

        name = spec[:name]
        year = model.getYearDescription
        %w[start end].map do |edge|
          month = whole(season[:"#{edge}_month"])
          raise ArgumentError, "schedule '#{name}': season needs a start_month and an end_month, each 1 to 12" unless month&.between?(1, 12)

          last = MONTH_DAYS[month - 1] + (month == 2 && year.isLeapYear ? 1 : 0)
          given = season[:"#{edge}_day"]
          day = given.nil? ? (edge == 'start' ? 1 : last) : whole(given)
          unless day&.between?(1, last)
            raise ArgumentError, "schedule '#{name}': season #{edge}_day #{given} is not a day of month #{month}, which has #{last} in the model's year"
          end

          year.makeDate(month, day)
        end
      end

      # @param value [Object] a spec value
      # @return [Integer, nil] the value as a whole number, or nil when it is not one
      def self.whole(value)
        value.is_a?(Numeric) && value == value.round ? value.round : nil
      end

      # @param days [Array<String>] days of the week
      # @return [String] what the days are called in the names of a rule and its day schedule
      def self.day_label(days)
        return 'All Days' if days.size == WEEK.size
        return 'Weekdays' if days == DAY_KEYS[:weekday]

        days.map { |day| day[0, 3] }.join('/')
      end

      # Make a day schedule hold the value in its periods and the off value outside them.
      #
      # @param day_schedule [OpenStudio::Model::ScheduleDay] the day schedule
      # @param name [String] its name
      # @param periods [Array<Array<Integer>>] the [from, to] periods the day is on, in order, apart
      # @param value [Float] the value in the periods
      # @param off_value [Float] the value outside them
      # @return [void]
      def self.fill(day_schedule, name, periods, value, off_value)
        day_schedule.setName(name)
        day_schedule.clearValues
        at = 0
        periods.each do |from, to|
          CheckedSetters.checked(day_schedule, :off_value).addValue(time(from), off_value) if from > at
          CheckedSetters.checked(day_schedule, :value).addValue(time(to), value)
          at = to
        end
        CheckedSetters.checked(day_schedule, :off_value).addValue(time(DAY_MINUTES), off_value) if at < DAY_MINUTES
        nil
      end

      # @param minutes [Integer] minutes from midnight
      # @return [OpenStudio::Time] the time of day
      def self.time(minutes)
        OpenStudio::Time.new(0, minutes / 60, minutes % 60, 0)
      end
    end
  end
end
