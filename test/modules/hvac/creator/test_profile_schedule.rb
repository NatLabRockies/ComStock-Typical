require_relative '../../../helpers/minitest_helper'

# A schedules entry with hours, a season or both makes a schedule with a profile: the value in those
# hours of the days in the season, the off value the rest of the time (profile_schedule.rb).
class TestHVACCreatorProfileSchedule < Minitest::Test
  HVAC = OpenstudioStandards::HVAC

  # 2023 starts on a Sunday: January 2 is a Monday, January 7 a Saturday and January 8 a Sunday.
  MONDAY = [1, 2].freeze
  TUESDAY = [1, 3].freeze
  SATURDAY = [1, 7].freeze
  SUNDAY = [1, 8].freeze

  def setup
    @model = OpenStudio::Model::Model.new
    @model.getYearDescription.setCalendarYear(2023)
  end

  def build(entry, strict: true)
    HVAC.apply_hvac(@model, { schedules: [entry] }, strict: strict)
    @model.getScheduleRulesetByName(entry[:name]).get
  end

  # the day schedule of a date as [[until hour, value], ...]
  def day(schedule, date)
    at = @model.getYearDescription.makeDate(*date)
    steps(schedule.getDaySchedules(at, at).first)
  end

  def steps(day_schedule)
    day_schedule.times.map { |time| time.totalHours.round(4) }.zip(day_schedule.values.map { |value| value.round(4) })
  end

  # the error of an entry the builder refuses (the build is not strict, so that the schema check
  # does not refuse the entry first)
  def refused(entry)
    error = assert_raises(HVAC::SpecError) { HVAC.apply_hvac(@model, { schedules: [entry] }) }
    assert_equal('schedules[0]', error.path)
    assert_empty(@model.getScheduleRulesets, 'a refused entry should leave no schedule')
    error.message
  end

  def test_hours_by_weekday_saturday_and_sunday
    schedule = build({ name: 'AHU Hours', hours: { weekday: { start: 5, end: 19 }, saturday: { start: 9, end: 13 } } })
    [MONDAY, TUESDAY, [1, 6]].each { |date| assert_equal([[5.0, 0.0], [19.0, 1.0], [24.0, 0.0]], day(schedule, date)) }
    assert_equal([[9.0, 0.0], [13.0, 1.0], [24.0, 0.0]], day(schedule, SATURDAY))
    assert_equal([[24.0, 0.0]], day(schedule, SUNDAY), 'a day that is left out is off')
    assert_equal(['AHU Hours Sat Rule', 'AHU Hours Weekdays Rule'], schedule.scheduleRules.map { |rule| rule.name.get }.sort)
    assert_equal('AHU Hours Default', schedule.defaultDaySchedule.name.get)
    refute(schedule.scheduleTypeLimits.is_initialized, 'no limits are made up: OpenStudio gives the schedule those of its first use')
  end

  def test_hours_are_decimal_and_the_whole_day_is_0_to_24
    schedule = build({ name: 'Hours', hours: { weekday: { start: 6.5, end: 17.25 }, sunday: { start: 0, end: 24 } } })
    assert_equal([[6.5, 0.0], [17.25, 1.0], [24.0, 0.0]], day(schedule, MONDAY))
    assert_equal([[24.0, 1.0]], day(schedule, SUNDAY))
  end

  # an end at or before the start is on the next day, whichever day that is
  def test_hours_past_midnight_run_into_the_next_day
    schedule = build({ name: 'Night', hours: { weekday: { start: 22, end: 6 } } })
    assert_equal([[22.0, 0.0], [24.0, 1.0]], day(schedule, MONDAY), 'Sunday is off, so Monday starts off')
    assert_equal([[6.0, 1.0], [22.0, 0.0], [24.0, 1.0]], day(schedule, TUESDAY))
    assert_equal([[6.0, 1.0], [24.0, 0.0]], day(schedule, SATURDAY), "Friday's hours end on Saturday morning")
    assert_equal([[24.0, 0.0]], day(schedule, SUNDAY))
    assert_equal(['Night Mon Rule', 'Night Sat Rule', 'Night Tue/Wed/Thu/Fri Rule'], schedule.scheduleRules.map { |rule| rule.name.get }.sort)
  end

  def test_an_end_at_the_start_is_a_day_around_the_clock
    schedule = build({ name: 'Round', hours: { weekday: { start: 8, end: 8 }, saturday: { start: 6, end: 10 } } })
    assert_equal([[8.0, 0.0], [24.0, 1.0]], day(schedule, MONDAY))
    assert_equal([[24.0, 1.0]], day(schedule, TUESDAY))
    assert_equal([[10.0, 1.0], [24.0, 0.0]], day(schedule, SATURDAY), "Friday's hours run into Saturday's own")
  end

  def test_a_season_bounds_the_hours
    schedule = build({ name: 'Chilled Water Hours', hours: { weekday: { start: 6, end: 18 } }, season: { start_month: 5, end_month: 10 } })
    on = [[6.0, 0.0], [18.0, 1.0], [24.0, 0.0]]
    off = [[24.0, 0.0]]
    assert_equal(off, day(schedule, [4, 28]), 'the last weekday of April')
    assert_equal(on, day(schedule, [5, 1]), 'a month with no day starts on its first')
    assert_equal(on, day(schedule, [10, 31]), 'and ends on its last')
    assert_equal(off, day(schedule, [11, 1]))
    assert_equal(off, day(schedule, [7, 1]), 'a Saturday in the season')
    rule = schedule.scheduleRules.first
    assert_equal([5, 1, 10, 31], [rule.startDate.get.monthOfYear.value, rule.startDate.get.dayOfMonth,
                                  rule.endDate.get.monthOfYear.value, rule.endDate.get.dayOfMonth])
  end

  # with no hours, every hour of every day in the season; a start after the end runs over the new year
  def test_a_season_alone_over_the_new_year
    schedule = build({ name: 'Heating Season', season: { start_month: 10, start_day: 15, end_month: 4, end_day: 15 } })
    on = [[24.0, 1.0]]
    off = [[24.0, 0.0]]
    [[10, 15], [12, 31], [1, 1], [4, 15]].each { |date| assert_equal(on, day(schedule, date), date.join('/')) }
    [[4, 16], [7, 4], [10, 14]].each { |date| assert_equal(off, day(schedule, date), date.join('/')) }
    assert_equal(['Heating Season All Days Rule'], schedule.scheduleRules.map { |rule| rule.name.get })
  end

  def test_a_season_ends_on_the_last_day_february_has_in_the_year
    schedule = build({ name: 'To February', season: { start_month: 1, end_month: 2 } })
    assert_equal(28, schedule.scheduleRules.first.endDate.get.dayOfMonth)
    @model.getYearDescription.setCalendarYear(2024)
    leap = build({ name: 'To Leap February', season: { start_month: 1, end_month: 2 } })
    assert_equal(29, leap.scheduleRules.first.endDate.get.dayOfMonth)
  end

  def test_value_and_off_value
    schedule = build({ name: 'Minimum Flow', value: 0.8, off_value: 0.2, type_limits: 'Fractional', hours: { weekday: { start: 7, end: 18 } } })
    assert_equal([[7.0, 0.2], [18.0, 0.8], [24.0, 0.2]], day(schedule, MONDAY))
    assert_equal([[24.0, 0.2]], day(schedule, SUNDAY))
    assert_equal('Fraction', schedule.scheduleTypeLimits.get.name.get, 'the standard limits Fractional names')
  end

  def test_temperatures_convert
    schedule = build({ name: 'Hot Water Setpoint', value_f: 180.0, off_value_c: 60.0, type_limits: 'Temperature',
                       hours: { weekday: { start: 6, end: 18 } } })
    assert_equal([[6.0, 60.0], [18.0, 82.2222], [24.0, 60.0]], day(schedule, MONDAY))
  end

  # 1 and 0 are the defaults of an on/off schedule, not of a temperature
  def test_a_temperature_needs_both_values
    hours = { weekday: { start: 6, end: 18 } }
    assert_match(/schedule 'S' gives one of value and off_value as a temperature and not the other/, refused({ name: 'S', value_f: 180.0, hours: hours }))
    assert_match(/gives one of value and off_value as a temperature/, refused({ name: 'S', off_value_c: 60.0, hours: hours }))
    build({ name: 'Mixed', value_f: 68.0, off_value: 15.0, hours: hours })
  end

  # sizing sees the equipment run as on a working day, in or out of its season; a holiday is the
  # default day, which is off
  def test_design_days_keep_the_weekday_hours
    schedule = build({ name: 'Summer Hours', hours: { weekday: { start: 6, end: 18 }, saturday: { start: 8, end: 12 } },
                       season: { start_month: 5, end_month: 10 } })
    weekday = [[6.0, 0.0], [18.0, 1.0], [24.0, 0.0]]
    assert_equal(weekday, steps(schedule.summerDesignDaySchedule))
    assert_equal(weekday, steps(schedule.winterDesignDaySchedule))
    assert_equal(['Summer Hours Summer Design Day', 'Summer Hours Winter Design Day'],
                 [schedule.summerDesignDaySchedule.name.get, schedule.winterDesignDaySchedule.name.get])
    assert(schedule.isHolidayScheduleDefaulted)
    assert_equal([[24.0, 0.0]], steps(schedule.defaultDaySchedule))

    weekend = build({ name: 'Weekend Hours', hours: { saturday: { start: 8, end: 12 } } })
    assert(weekend.isSummerDesignDayScheduleDefaulted && weekend.isWinterDesignDayScheduleDefaulted, 'no weekday hours, no design day hours')
  end

  def test_the_simulation_input_holds_the_holiday_off_and_the_design_days_on
    build({ name: 'Fan Hours', hours: { weekday: { start: 6, end: 18 } } })
    fan = OpenStudio::Model::FanZoneExhaust.new(@model)
    zone = OpenStudio::Model::ThermalZone.new(@model)
    OpenStudio::Model::Space.new(@model).setThermalZone(zone)
    fan.addToThermalZone(zone)
    assert(fan.setAvailabilitySchedule(@model.getScheduleRulesetByName('Fan Hours').get))
    idf = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    weeks = idf.getObjectsByType('Schedule:Week:Daily'.to_IddObjectType).select { |week| week.name.get.start_with?('Fan Hours') }
    refute_empty(weeks)
    weeks.each do |week|
      assert_equal('Fan Hours Default', week.getString(8).get, 'holiday')
      assert_equal('Fan Hours Summer Design Day', week.getString(9).get)
      assert_equal('Fan Hours Winter Design Day', week.getString(10).get)
      assert_equal('Fan Hours Weekdays', week.getString(2).get, 'Monday')
      assert_equal('Fan Hours Default', week.getString(7).get, 'Saturday')
    end
  end

  def test_hours_that_are_not_hours_are_refused
    assert_match(/schedule 'S': hours gives the hours of weekday, saturday, sunday, at least one of them$/, refused({ name: 'S', hours: {} }))
    assert_match(/at least one of them; it has no monday/, refused({ name: 'S', hours: { monday: { start: 6, end: 18 } } }))
    assert_match(/hours\.weekday needs a start and an end/, refused({ name: 'S', hours: { weekday: { start: 6 } } }))
    assert_match(/hours\.saturday needs a start and an end/, refused({ name: 'S', hours: { saturday: 'closed' } }))
    assert_match(/hours\.weekday runs from 24 to 6; a start is from 0 to less than 24/, refused({ name: 'S', hours: { weekday: { start: 24, end: 6 } } }))
    assert_match(/hours\.sunday runs from 6 to 0;/, refused({ name: 'S', hours: { sunday: { start: 6, end: 0 } } }))
    assert_match(/hours\.sunday runs from 6 to 25;/, refused({ name: 'S', hours: { sunday: { start: 6, end: 25 } } }))
  end

  def test_a_season_that_is_not_one_is_refused
    assert_match(/schedule 'S': season needs a start_month and an end_month, each 1 to 12/, refused({ name: 'S', season: { start_month: 5 } }))
    assert_match(/season needs a start_month and an end_month/, refused({ name: 'S', season: { start_month: 5, end_month: 13 } }))
    assert_match(/season needs a start_month and an end_month/, refused({ name: 'S', season: { start_month: 5.5, end_month: 10 } }))
    assert_match(/season end_day 31 is not a day of month 4, which has 30/, refused({ name: 'S', season: { start_month: 1, end_month: 4, end_day: 31 } }))
    assert_match(/season start_day 29 is not a day of month 2, which has 28/, refused({ name: 'S', season: { start_month: 2, start_day: 29, end_month: 4 } }))
  end

  def test_a_constant_schedule_and_a_profile_do_not_mix
    hours = { weekday: { start: 6, end: 18 } }
    assert_match(/schedule 'S': constant_object makes a Schedule:Constant, which holds one value and takes no hours or season/,
                 refused({ name: 'S', value: 1.0, constant_object: true, hours: hours }))
    assert_match(/schedule 'S' gives an off_value with no hours or season/, refused({ name: 'S', value: 1.0, off_value: 0.0 }))
    assert_match(/schedule 'S' needs a value, or the hours or the season of a schedule with a profile/, refused({ name: 'S', type_limits: 'OnOff' }))
    assert_match(/type_limits 'Fractionl' is neither a standard limit/, refused({ name: 'S', type_limits: 'Fractionl', hours: hours }))
    build({ name: 'Not Constant', constant_object: false, hours: hours })
  end

  # a name the model holds would be numbered, and a reference to it would find the other schedule
  def test_a_name_that_is_taken_is_refused_in_a_strict_build
    OpenStudio::Model::ScheduleRuleset.new(@model).setName('Hours')
    error = assert_raises(ArgumentError) { build({ name: 'Hours', hours: { weekday: { start: 6, end: 18 } } }) }
    assert_match(/name 'Hours' was not applied to the ScheduleRuleset: OpenStudio named it 'Hours 1'/, error.message)
  end

  def test_other_sections_name_the_schedule
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName('Restroom')
    OpenStudio::Model::Space.new(@model).setThermalZone(zone)
    spec = {
      schedules: [{ name: 'Exhaust Hours', type_limits: 'OnOff', hours: { weekday: { start: 5, end: 19 } } }],
      zone_info: [{ zone_name: 'Restroom',
                    zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Restroom Exhaust', schedule_name: 'Exhaust Hours',
                                       system_availability_coupling_mode: 'Decoupled' }] }],
      ems_info: [{ sensors: [{ name: 'Exhaust_Hours', keyname: 'Exhaust Hours', variable: 'Schedule Value' }] }]
    }
    context = HVAC.apply_hvac(@model, spec, strict: true)
    assert_empty(context.unread_keys)
    assert_equal('Exhaust Hours', @model.getFanZoneExhaustByName('Restroom Exhaust').get.availabilitySchedule.get.name.get)
    assert_equal('Exhaust Hours', @model.getEnergyManagementSystemSensorByName('Exhaust_Hours').get.keyName)
  end

  # every key of a profile is read, so a strict build has nothing to report as unread
  def test_every_key_of_a_profile_is_read
    entry = { name: 'All Keys', value: 1.0, off_value: 0.0, type_limits: 'OnOff', constant_object: false,
              hours: { weekday: { start: 6, end: 18 }, saturday: { start: 8, end: 12 }, sunday: { start: 8, end: 12 } },
              season: { start_month: 5, start_day: 15, end_month: 9, end_day: 15 } }
    context = HVAC.apply_hvac(@model, { schedules: [entry] }, strict: true)
    assert_empty(context.unread_keys)
  end

  def test_schema_takes_a_profile_and_refuses_what_the_build_refuses
    skip('json_schemer is not installed') if HVAC::Validation.schema_errors({}).nil?

    hours = { weekday: { start: 6, end: 18 } }
    errors = ->(entry) { HVAC::Validation.schema_errors({ schedules: [entry] }) }
    [{ name: 'S', value: 1.0 }, { name: 'S', value_f: 55.0, constant_object: true }, { name: 'S', hours: hours },
     { name: 'S', hours: { weekday: { start: 22, end: 6 }, saturday: { start: 0, end: 24 }, sunday: { start: 6.5, end: 17.25 } } },
     { name: 'S', season: { start_month: 10, end_month: 4 } }, { name: 'S', hours: hours, constant_object: false },
     { name: 'S', value_f: 180.0, off_value_f: 140.0, type_limits: 'Temperature', hours: hours,
       season: { start_month: 10, start_day: 15, end_month: 4, end_day: 15 } }].each do |entry|
      assert_empty(errors.call(entry), "#{entry} should be valid")
    end
    [{ name: 'S' }, { name: 'S', value: 1.0, off_value: 0.0 }, { name: 'S', value: 1.0, off_value_f: 60.0 },
     { name: 'S', value: 1.0, constant_object: true, hours: hours }, { name: 'S', constant_object: true, season: { start_month: 5, end_month: 10 } },
     { name: 'S', hours: {} }, { name: 'S', hours: { monday: { start: 6, end: 18 } } }, { name: 'S', hours: { weekday: { start: 6 } } },
     { name: 'S', hours: { weekday: { start: 24, end: 6 } } }, { name: 'S', hours: { weekday: { start: 6, end: 0 } } },
     { name: 'S', hours: { saturday: 'closed' } }, { name: 'S', season: { start_month: 5 } },
     { name: 'S', season: { start_month: 5, end_month: 13 } }, { name: 'S', season: { start_month: 5.5, end_month: 10 } },
     { name: 'S', season: { start_month: 5, end_month: 10, end_day: 32 } }, { name: 'S', hours: hours, months: [5, 10] }].each do |entry|
      refute_empty(errors.call(entry), "#{entry} should be refused")
    end
  end
end
