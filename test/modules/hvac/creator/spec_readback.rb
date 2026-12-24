# Did each value of an HVAC creator spec reach the model?
#
# The creator's read tracking shows that a builder read a key. It does not show that the value is in
# the model: a builder can read a key and set another field, convert it wrongly, or have a later step
# overwrite it. The readback takes a spec and the model built from it, finds the model object each
# part of the spec describes, and compares every value with the field it should have set:
#
#   rows = SpecReadback.new(model).check(spec)
#   SpecReadback.dropped(rows)   # values the model does not hold
#   SpecReadback.unchecked(rows) # keys the readback has no reader for
#
# It is written from what a key means, not from the builder that applies it: each reader below names
# the OpenStudio field a key sets, and the unit conversion comes from the key's suffix. A key with no
# reader is reported as unchecked, never as passed.
#
# Each row has a status:
#   ok        the model holds the value
#   dropped   the model holds something else (or nothing: an autosized or default field)
#   located   a name or type that was used to find the object, which was found
#   missing   the object the spec describes is not in the model, so its keys cannot be checked
#   unchecked the readback has no reader for the key
class SpecReadback
  Row = Struct.new(:path, :context, :key, :value, :status, :expected, :actual) do
    def to_s
      detail = status == 'dropped' ? " (model: #{actual.inspect}, expected: #{expected.inspect})" : ''
      "#{path}.#{key} = #{value.inspect}: #{status}#{detail}"
    end
  end

  # unit of the value of a key, by its suffix, and the SI unit OpenStudio holds it in
  UNITS = {
    '_btuh' => ['Btu/h', 'W'], '_cfm' => ['cfm', 'm^3/s'], '_gpm' => ['gal/min', 'm^3/s'], '_f' => ['F', 'C'],
    '_r' => ['R', 'K'], '_inh2o' => ['inH_{2}O', 'Pa'], '_fth2o' => ['ftH_{2}O', 'Pa'], '_btu_per_lb' => ['Btu/lb', 'J/kg']
  }.freeze

  # the SI spelling of a key takes the reader of its IP spelling
  SI_SUFFIXES = { '_w' => %w[_btuh], '_m3_per_s' => %w[_cfm _gpm], '_c' => %w[_f], '_k' => %w[_r], '_pa' => %w[_inh2o _fth2o],
                  '_j_per_kg' => %w[_btu_per_lb] }.freeze

  # keys that find the object and are checked by finding it
  LOCATORS = %w[name obj_type spm_type zone_name fault_id target_name].freeze

  # part-load power coefficients of a variable speed pump, by vsd_control_type
  PUMP_CURVES = {
    'Riding Curve' => [0.0, 3.2485, -4.7443, 2.5294], 'VSD No Reset' => [0.0, 0.5726, -0.301, 0.7347],
    'VSD DP Reset' => [0.0, 0.0205, 0.4101, 0.5753]
  }.freeze

  # the names a spec gives the model's own always-on and always-off schedules
  SCHEDULE_SENTINELS = { 'AlwaysOn' => 'Always On Discrete', 'AlwaysOff' => 'Always Off Discrete' }.freeze

  # a component type OpenStudio has no class for, by the class it is built as (the first of several
  # that holds the name: district steam is its own class on a water loop, and a stand-in on a steam loop)
  MODEL_CLASSES = {
    'ZoneHVACWindowAirConditioner' => 'ZoneHVACPackagedTerminalAirConditioner',
    'BoilerSteam' => 'BoilerHotWater', 'CoilHeatingSteam' => 'CoilHeatingWater',
    'ZoneHVACBaseboardRadiantConvectiveSteam' => 'ZoneHVACBaseboardConvectiveWater',
    'DistrictHeatingSteam' => %w[DistrictHeatingSteam DistrictHeatingWater]
  }.freeze

  # a steam component type the model holds as a stand-in, by the EnergyPlus object its tag must name
  STAND_INS = {
    'BoilerSteam' => 'Boiler:Steam', 'CoilHeatingSteam' => 'Coil:Heating:Steam',
    'ZoneHVACBaseboardRadiantConvectiveSteam' => 'ZoneHVAC:Baseboard:RadiantConvective:Steam'
  }.freeze

  # the standard kinds of schedule type limits a spec can name: lower limit, upper limit, numeric type
  TYPE_LIMITS = {
    'dimensionless' => [0.0, 1000.0, 'Continuous'], 'temperature' => [0.0, 100.0, 'Continuous'],
    'humidity ratio' => [0.0, 0.3, 'Continuous'], 'fraction' => [0.0, 1.0, 'Continuous'], 'fractional' => [0.0, 1.0, 'Continuous'],
    'onoff' => [0.0, 1.0, 'Discrete'], 'activity' => [70.0, 1000.0, 'Continuous']
  }.freeze

  SPM_CLASSES = {
    'Scheduled' => 'SetpointManagerScheduled', 'OutdoorAirReset' => 'SetpointManagerOutdoorAirReset',
    'FollowOutdoorAir' => 'SetpointManagerFollowOutdoorAirTemperature'
  }.freeze

  # a reader that gives the expected and the actual value itself: ->(subject, value, env) { [expected, actual] }
  def self.custom(&block)
    block
  end

  # a reader on another object than the subject: via(->(subject, env) { object }, :getter)
  def self.via(finder, getter)
    ->(subject, value, env) { [:converted, SpecReadback.read(finder.call(subject, env), getter)] }
  end

  def self.read(object, getter)
    return nil if object.nil?

    SpecReadback.plain(object.public_send(getter))
  end

  # an OpenStudio optional as its value or nil, a model object as its name
  def self.plain(value)
    value = value.is_initialized ? value.get : nil if value.respond_to?(:is_initialized)
    value = value.name.get if value.respond_to?(:iddObjectType)
    value
  end

  # the object as its own class (OpenStudio returns many objects as a base class)
  def self.typed(object)
    return nil if object.nil?

    type = object.iddObjectType.valueName.sub(/\AOS_/, '').delete('_')
    cast = "to_#{type}"
    object.respond_to?(cast) && object.public_send(cast).is_initialized ? object.public_send(cast).get : object
  end

  OA_CONTROLLER = ->(loop, _env) { loop.airLoopHVACOutdoorAirSystem.is_initialized ? loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir : nil }
  MECHANICAL_VENTILATION = ->(loop, env) { OA_CONTROLLER.call(loop, env)&.controllerMechanicalVentilation }
  NIGHT_CYCLE = lambda do |loop, _env|
    manager = loop.availabilityManagers.find { |m| m.to_AvailabilityManagerNightCycle.is_initialized }
    manager&.to_AvailabilityManagerNightCycle&.get
  end
  # What a plant loop's availability keys say, from how EnergyPlus reads a plant loop's availability
  # managers: in list order, and the first that gives a status sets the loop's. A scheduled manager
  # gives one at every time step, so a manager listed after it decides nothing and is not read. A
  # temperature limit counts when it senses the outdoor air.
  PLANT_AVAILABILITY = lambda do |type, getter|
    custom do |loop, _value, env|
      managers = loop.availabilityManagers.map { |manager| SpecReadback.typed(manager) }
      last = managers.index { |manager| manager.class.name.end_with?('::AvailabilityManagerScheduled') }
      manager = managers.first(last.nil? ? managers.size : last + 1).find { |m| m.class.name.end_with?("::AvailabilityManager#{type}") }
      if manager.respond_to?(:sensorNode)
        sensor = SpecReadback.plain_object(manager.sensorNode)
        manager = nil unless sensor && sensor.handle == env[:model].outdoorAirNode.handle
      end
      [:converted, SpecReadback.read(manager, getter)]
    end
  end
  # The schedule of a district source, from how EnergyPlus takes a plant source out of its loop's
  # dispatch: the supervisory actuator of the plant component, set to 0 while the schedule is 0 and
  # released with Null, by a program called inside the HVAC iteration loop. EnergyPlus clears the
  # override at the start of every HVAC time step, so a program called before the loop does
  # nothing, and a program that sets 1 where it should release keeps the source out of the
  # dispatch at all hours. Either one is in the model and does not do what the key says.
  SOURCE_ACTUATORS = {
    'OS_DistrictCooling' => 'Plant Component DistrictCooling', 'OS_DistrictHeating_Water' => 'Plant Component DistrictHeating:Water',
    'OS_DistrictHeating_Steam' => 'Plant Component DistrictHeating:Steam', 'OS_Boiler_HotWater' => 'Plant Component Boiler:HotWater',
    'OS_Chiller_Electric_EIR' => 'Plant Component Chiller:Electric:EIR'
  }.freeze
  # the supervisory actuator of a plant source, and the programs EnergyPlus calls where an override holds
  SOURCE_ACTUATOR = lambda do |source, model|
    model.getEnergyManagementSystemActuators.find do |candidate|
      component = SpecReadback.plain_object(candidate.actuatedComponent)
      component && component.handle == source.handle && candidate.actuatedComponentControlType == 'On/Off Supervisory' &&
        candidate.actuatedComponentType == SOURCE_ACTUATORS[source.iddObjectType.valueName]
    end
  end
  PROGRAMS_INSIDE = lambda do |model|
    inside = model.getEnergyManagementSystemProgramCallingManagers.select { |manager| manager.callingPoint == 'InsideHVACSystemIterationLoop' }
    inside.flat_map(&:programs).map { |program| program.body.split("\n").map(&:strip).reject(&:empty?) }
  end
  # A source that is never run: a program called inside the HVAC iteration loop that sets the
  # source's supervisory actuator to 0 and does nothing else, so it never releases it.
  SOURCE_OFF = custom do |source, value, env|
    actuator = SOURCE_ACTUATOR.call(source, env[:model])
    [value, !actuator.nil? && PROGRAMS_INSIDE.call(env[:model]).include?(["SET #{actuator.name.get} = 0"])]
  end
  SOURCE_SCHEDULE = custom do |source, _value, env|
    model = env[:model]
    actuator = SOURCE_ACTUATOR.call(source, model)
    inside = model.getEnergyManagementSystemProgramCallingManagers.select { |manager| manager.callingPoint == 'InsideHVACSystemIterationLoop' }
    sensor = nil
    inside.flat_map(&:programs).each do |program|
      lines = program.body.split("\n").map(&:strip).reject(&:empty?)
      match = lines.first.to_s.match(/\AIF (\w+) > 0\z/)
      next unless actuator && match && lines.drop(1) == ["SET #{actuator.name.get} = Null", 'ELSE', "SET #{actuator.name.get} = 0", 'ENDIF']

      found = SpecReadback.plain_object(model.getEnergyManagementSystemSensorByName(match[1]))
      sensor = found if found && found.outputVariableOrMeterName == 'Schedule Value'
    end
    [:converted, sensor&.keyName]
  end
  # The operation scheme a value of a plant loop's operation_schemes belongs to: the loop's scheme
  # of the type its entry gives.
  OPERATION_SCHEME = lambda do |loop, env|
    index = env[:path][/operation_schemes\[(\d+)\]/, 1].to_i
    optional = case env[:entry]['operation_schemes'][index]['type']
               when 'cooling_load' then loop.plantEquipmentOperationCoolingLoad
               when 'heating_load' then loop.plantEquipmentOperationHeatingLoad
               when 'outdoor_dry_bulb', 'outdoor_wet_bulb' then loop.primaryPlantEquipmentOperationScheme
               end
    optional.nil? ? nil : SpecReadback.typed(SpecReadback.plain_object(optional))
  end
  SCHEME_TYPES = {
    'PlantEquipmentOperationCoolingLoad' => 'cooling_load', 'PlantEquipmentOperationHeatingLoad' => 'heating_load',
    'PlantEquipmentOperationOutdoorDryBulb' => 'outdoor_dry_bulb', 'PlantEquipmentOperationOutdoorWetBulb' => 'outdoor_wet_bulb'
  }.freeze
  SCHEME_SCHEDULES = {
    'PlantEquipmentOperationCoolingLoad' => :plantEquipmentOperationCoolingLoadSchedule,
    'PlantEquipmentOperationHeatingLoad' => :plantEquipmentOperationHeatingLoadSchedule
  }.freeze
  # the upper limit of the range a value is in: the nth of the scheme's, counted from the lowest
  RANGE_LIMIT = lambda do |loop, env|
    scheme = OPERATION_SCHEME.call(loop, env)
    scheme.nil? ? nil : scheme.loadRangeUpperLimits[env[:path][/ranges\[(\d+)\]/, 1].to_i]
  end
  TERMINAL = lambda do |zone, _env|
    terminal = zone.airLoopHVACTerminals.first
    terminal.nil? ? nil : SpecReadback.typed(terminal)
  end
  HEATING_COIL = ->(unit, _env) { SpecReadback.typed(unit.heatingCoil) }
  COOLING_COIL = ->(unit, _env) { SpecReadback.typed(unit.coolingCoil) }
  SPM_SCHEDULE_VALUE = custom do |spm, value, _env|
    limits = OpenstudioStandards::Schedules.schedule_get_min_max(spm.schedule)
    [:converted, limits['min'] == limits['max'] ? limits['min'] : [limits['min'], limits['max']]]
  end
  EQUIPMENT_PRIORITY = lambda do |getter|
    custom do |object, value, env|
      list = env[:model].getZoneHVACEquipmentLists.find { |l| l.thermalZone.handle == env[:zone].handle }
      [value, list.nil? || object.nil? ? nil : list.public_send(getter, object)]
    end
  end
  NO_OUTDOOR_AIR = lambda do |*getters|
    custom do |unit, value, _env|
      flows = getters.map { |getter| SpecReadback.read(unit, getter) }
      [value, flows.all? { |flow| flow.is_a?(Numeric) && flow.zero? }]
    end
  end
  FAN = { 'fan_total_eff' => :fanTotalEfficiency, 'motor_eff' => :motorEfficiency, 'pressure_rise_inh2o' => :pressureRise,
          'max_airflow_cfm' => :maximumFlowRate }.freeze

  # What a schedules entry with hours or a season says its schedule holds, from what the keys mean:
  # at a time of a date the schedule holds value when the date is in the season and the time is in
  # the hours of its day, or in those of the day before that run past midnight, and off_value
  # otherwise. A time is a minute of the day, 1 to 1440: the minute that ends then, as an
  # EnergyPlus schedule counts.
  module Profile
    WEEK = %w[Monday Tuesday Wednesday Thursday Friday Saturday Sunday].freeze
    DAYS = { 'weekday' => WEEK.first(5), 'saturday' => ['Saturday'], 'sunday' => ['Sunday'] }.freeze
    MONTH_DAYS = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].freeze
    # the times of a day a reader samples that looks at whole days
    TIMES = (15..1425).step(30).to_a.freeze

    def self.profile?(entry)
      entry.key?('hours') || entry.key?('season')
    end

    # @return [Array<Float>] value and off_value, a temperature in C
    def self.values(entry)
      [['value', 1.0], ['off_value', 0.0]].map do |stem, default|
        fahrenheit = entry["#{stem}_f"]
        fahrenheit.nil? ? (entry["#{stem}_c"] || entry[stem] || default).to_f : OpenStudio.convert(fahrenheit.to_f, 'F', 'C').get
      end
    end

    # @return [Array<Integer>, nil] the start and the end of a day's hours in minutes, or nil for a day with none
    def self.span(entry, day_name)
      day = (entry['hours'] || {})[DAYS.keys.find { |key| DAYS[key].include?(day_name) }]
      return nil unless day.is_a?(Hash) && day['start'].is_a?(Numeric) && day['end'].is_a?(Numeric)

      [(day['start'] * 60).round, (day['end'] * 60).round]
    end

    def self.in_hours?(entry, day_name, time)
      return true unless entry.key?('hours')

      from, to = span(entry, day_name)
      return true if from && time > from && (to <= from || time <= to)

      before_from, before_to = span(entry, WEEK[WEEK.index(day_name) - 1])
      !before_from.nil? && before_to <= before_from && time <= before_to
    end

    # @return [Integer, nil] the day of the year a season starts or ends on, or nil when the season does not give one
    def self.season_day(entry, edge, year)
      season = entry['season']
      month = season["#{edge}_month"]
      return nil unless month.is_a?(Integer) && month.between?(1, 12)

      last = MONTH_DAYS[month - 1] + (month == 2 && year.isLeapYear ? 1 : 0)
      day = season.fetch("#{edge}_day", edge == 'start' ? 1 : last)
      day.is_a?(Integer) && day.between?(1, last) ? year.makeDate(month, day).dayOfYear : nil
    end

    def self.in_season?(entry, date, year)
      return true unless entry.key?('season')

      first = season_day(entry, 'start', year)
      last = season_day(entry, 'end', year)
      return false if first.nil? || last.nil?

      first <= last ? date.dayOfYear.between?(first, last) : date.dayOfYear >= first || date.dayOfYear <= last
    end

    def self.on?(entry, date, time, year)
      in_season?(entry, date, year) && in_hours?(entry, date.dayOfWeek.valueName, time)
    end

    # @return [Array<OpenStudio::Date>] the days of the year from one to another, counted round the year
    def self.dates(year, from, to)
      length = year.isLeapYear ? 366 : 365
      (from..to).map { |day| year.makeDate(((day - 1) % length) + 1) }
    end

    # @return [Array<OpenStudio::Date>] a week to sample: the first of the season, or the second of January
    def self.week(entry, year)
      first = entry.key?('season') ? season_day(entry, 'start', year) : nil
      first ||= 8
      dates(year, first, first + 6)
    end

    # Compare the schedule with its entry at each [date, time].
    #
    # @return [Array] [value, value] when they agree at every one, so that the row passes; otherwise
    #   the value and what was found in its place
    def self.compare(entry, schedule, year, points, value)
      return [value, 'no time the key applies at was found to sample'] if points.empty?

      on, off = values(entry)
      differing = points.filter_map do |date, time|
        expected = on?(entry, date, time, year) ? on : off
        actual = schedule.getDaySchedules(date, date).first.getValue(OpenStudio::Time.new(0, time / 60, time % 60, 0))
        (expected - actual).abs > 1e-6 ? [date, time, expected, actual] : nil
      end
      return [value, value] if differing.empty?

      date, time, expected, actual = differing.first
      at = format('%<month>d/%<day>d %<hour>d:%<minute>02d', month: date.monthOfYear.value, day: date.dayOfMonth, hour: time / 60, minute: time % 60)
      [value, "#{actual} for #{expected} at #{at}, and at #{differing.size - 1} more of #{points.size} sampled times"]
    end

    # Compare the schedule with its entry on each date, by whether the day holds value at any time:
    # what a season decides, whatever the hours are.
    #
    # @return [Array] as {compare}
    def self.compare_days(entry, schedule, year, dates, value)
      return [value, 'no day the key applies on was found to sample'] if dates.empty?

      on, off = values(entry)
      differing = dates.filter_map do |date|
        expected = TIMES.any? { |time| on?(entry, date, time, year) }
        day = schedule.getDaySchedules(date, date).first
        held = TIMES.map { |time| day.getValue(OpenStudio::Time.new(0, time / 60, time % 60, 0)) }
        actual = held.any? { |sample| (sample - on).abs < (sample - off).abs }
        expected == actual ? nil : [date, actual]
      end
      return [value, value] if differing.empty?

      date, actual = differing.first
      [value, "#{actual ? 'on' : 'off all day'} on #{date.monthOfYear.value}/#{date.dayOfMonth}, and not as the season has it on #{differing.size - 1} more of #{dates.size} sampled days"]
    end
  end

  # a day's start or end: just before and just after it, on each such day of a sampled week
  PROFILE_HOUR = custom do |schedule, value, env|
    year = env[:model].getYearDescription
    time = value.is_a?(Numeric) ? (value * 60).round : nil
    times = time.nil? ? [] : [time - 1, time + 1].select { |minute| minute.between?(1, 1440) }
    days = Profile::DAYS.fetch(env[:context].split('.').last)
    dates = Profile.week(env[:entry], year).select { |date| days.include?(date.dayOfWeek.valueName) }
    Profile.compare(env[:entry], schedule, year, dates.product(times), value)
  end
  PROFILE_HOURS = { 'start' => PROFILE_HOUR, 'end' => PROFILE_HOUR }.freeze

  # a season's start or end: which days of the week before and the week after it are on
  PROFILE_SEASON = lambda do |edge|
    custom do |schedule, value, env|
      year = env[:model].getYearDescription
      day = Profile.season_day(env[:entry], edge, year)
      dates = day.nil? ? [] : Profile.dates(year, day - 7, day + 7)
      Profile.compare_days(env[:entry], schedule, year, dates, value)
    end
  end

  # value or off_value: the times of a sampled week the schedule should hold it. A constant
  # schedule holds its value all the time.
  PROFILE_VALUE = lambda do |held|
    custom do |schedule, value, env|
      entry = env[:entry]
      unless Profile.profile?(entry)
        limits = OpenstudioStandards::Schedules.schedule_get_min_max(schedule)
        next [value, limits['min'] == limits['max'] ? limits['min'] : [limits['min'], limits['max']]]
      end
      year = env[:model].getYearDescription
      points = Profile.week(entry, year).product(Profile::TIMES).select { |date, time| Profile.on?(entry, date, time, year) == held }
      Profile.compare(entry, schedule, year, points, value)
    end
  end

  # context => key => reader. A context is a component's obj_type, 'spm <spm_type>', or the path of a
  # block of the spec without its indices. A reader is the name of the getter on the object the
  # context describes, or one of the forms above.
  # A value only the EnergyPlus object has is read from the tag of the model object that stands in
  # for it: TAG.call('subcooling_k') reads that entry of the subject's stand-in tag.
  TAG = lambda do |entry, of: ->(subject, _env) { subject }|
    custom { |subject, _value, env| [:converted, (OpenstudioStandards::HVAC::EnergyPlusObjects.stand_in(of.call(subject, env)) || {})[entry]] }
  end

  # A plant loop key that a steam loop holds in its tag and a water loop in the model:
  # STEAM_OR.call('steam_temp_c', reader of the water loop)
  STEAM_OR = lambda do |entry, water|
    custom do |loop, value, env|
      tag = OpenstudioStandards::HVAC::EnergyPlusObjects.stand_in(loop)
      next [:converted, tag[entry]] if tag && tag['fluid_type'] == 'Steam'

      water.is_a?(Symbol) ? [:converted, SpecReadback.read(loop, water)] : water.call(loop, value, env)
    end
  end

  # A fault is read from the tag of the object it is a fault of: FAULT.call('name') reads an entry
  # of the fault, FAULT_FIELD.call(...) the first of the EnergyPlus fields its fault type has.
  FAULT = ->(entry) { custom { |fault, _value, _env| [:converted, fault[entry]] } }
  FAULT_FIELD = lambda do |*fields, convert: nil|
    custom do |fault, value, _env|
      [convert ? convert.call(value) : :converted, fault['fields'].values_at(*fields).compact.first]
    end
  end

  READERS = {
    'spec' => {
      'custom_system_type' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('custom_system_type'))] },
      'description' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('custom_system_description'))] },
      'schema_version' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('hvac_schema_version'))] }
    },
    'schedules' => {
      'value' => PROFILE_VALUE.call(true),
      'off_value' => PROFILE_VALUE.call(false),
      # the name of limits already in the model, or a standard kind of limits, which is made under another name
      'type_limits' => custom do |schedule, value, _env|
        limits = SpecReadback.plain_object(schedule.scheduleTypeLimits)
        kind = TYPE_LIMITS[value.to_s.downcase]
        if limits.nil? || kind.nil? || limits.name.get == value
          [value, limits && limits.name.get]
        else
          [kind, [SpecReadback.plain(limits.lowerLimitValue), SpecReadback.plain(limits.upperLimitValue), SpecReadback.plain(limits.numericType)]]
        end
      end
    },
    'schedules.hours.weekday' => PROFILE_HOURS,
    'schedules.hours.saturday' => PROFILE_HOURS,
    'schedules.hours.sunday' => PROFILE_HOURS,
    'schedules.season' => {
      'start_month' => PROFILE_SEASON.call('start'), 'start_day' => PROFILE_SEASON.call('start'),
      'end_month' => PROFILE_SEASON.call('end'), 'end_day' => PROFILE_SEASON.call('end')
    },
    'plant_loop_info' => {
      'load_distribution_scheme' => :loadDistributionScheme,
      # a steam loop is a water loop in the model, tagged as the steam loop it stands for
      'fluid_type' => STEAM_OR.call('fluid_type', :fluidType)
    },
    'plant_loop_info.operation_schemes' => {
      'type' => custom { |loop, value, env| [value, SCHEME_TYPES[OPERATION_SCHEME.call(loop, env).class.name.split('::').last]] },
      'schedule_name' => custom do |loop, _value, env|
        kind = OPERATION_SCHEME.call(loop, env).class.name.split('::').last
        [:converted, SpecReadback.read(loop, SCHEME_SCHEDULES.fetch(kind, :primaryPlantEquipmentOperationSchemeSchedule))]
      end
    },
    'plant_loop_info.operation_schemes.ranges' => {
      'upper_limit_btuh' => custom { |loop, _value, env| [:converted, RANGE_LIMIT.call(loop, env)] },
      'upper_limit_f' => custom { |loop, _value, env| [:converted, RANGE_LIMIT.call(loop, env)] },
      'equipment' => custom do |loop, value, env|
        limit = RANGE_LIMIT.call(loop, env)
        [value, limit.nil? ? nil : OPERATION_SCHEME.call(loop, env).equipment(limit).map(&:nameString)]
      end
    },
    'plant_loop_info.design_info' => {
      'loop_type' => STEAM_OR.call('fluid_type', via(->(loop, _env) { loop.sizingPlant }, :loopType)),
      'supply_temp_f' => STEAM_OR.call('steam_temp_c', via(->(loop, _env) { loop.sizingPlant }, :designLoopExitTemperature)),
      'temp_delta_r' => STEAM_OR.call('condensate_subcooling_k', via(->(loop, _env) { loop.sizingPlant }, :loopDesignTemperatureDifference))
    },
    'fault_info' => {
      'fault_type' => FAULT.call('fault_type'),
      'availability_schedule_name' => FAULT_FIELD.call('Availability Schedule Name'),
      'severity_schedule_name' => FAULT_FIELD.call('Severity Schedule Name'),
      'temperature_offset_r' => FAULT_FIELD.call('Temperature Sensor Offset', 'Reference Sensor Offset', 'Reference Thermostat Offset'),
      'humidity_ratio_offset_kgpkg' => FAULT_FIELD.call('Humidity Sensor Offset'),
      'enthalpy_offset_btu_per_lb' => FAULT_FIELD.call('Enthalpy Sensor Offset'),
      'humidity_offset_percent' => FAULT_FIELD.call('Reference Humidistat Offset'),
      'fouling_factor' => FAULT_FIELD.call('Fouling Factor'),
      'ua_reduction_factor' => FAULT_FIELD.call('Reference UA Reduction Factor'),
      'ua_fouled_ip' => FAULT_FIELD.call('UAFouled', convert: ->(value) { OpenStudio.convert(value.to_f, 'Btu/hr*R', 'W/K').get }),
      'ua_fouled_si' => FAULT_FIELD.call('UAFouled'),
      'water_side_fouling_factor_si' => FAULT_FIELD.call('Water Side Fouling Factor'),
      'air_side_fouling_factor_si' => FAULT_FIELD.call('Air Side Fouling Factor'),
      'outside_coil_surface_area_m2' => FAULT_FIELD.call('Outside Coil Surface Area'),
      'inside_to_outside_area_ratio' => FAULT_FIELD.call('Inside to Outside Coil Surface Area Ratio')
    },
    'plant_loop_info.availability' => {
      'schedule_name' => PLANT_AVAILABILITY.call('Scheduled', :schedule),
      'max_oat_f' => PLANT_AVAILABILITY.call('HighTemperatureTurnOff', :temperature),
      'min_oat_f' => PLANT_AVAILABILITY.call('LowTemperatureTurnOff', :temperature)
    },
    'air_system_info.availability' => { 'schedule_name' => :availabilitySchedule },
    'air_system_info.availability.night_cycle' => {
      'control_type' => via(NIGHT_CYCLE, :controlType), 'run_time_s' => via(NIGHT_CYCLE, :cyclingRunTime)
    },
    'air_system_info.design_info' => {
      'des_cool_sat_f' => via(->(loop, _env) { loop.sizingSystem }, :centralCoolingDesignSupplyAirTemperature),
      'des_heat_sat_f' => via(->(loop, _env) { loop.sizingSystem }, :centralHeatingDesignSupplyAirTemperature),
      'des_supply_airflow_cfm' => :designSupplyAirFlowRate,
      'min_sys_airflow_ratio' => via(->(loop, _env) { loop.sizingSystem }, :centralHeatingMaximumSystemAirFlowRatio),
      'sizing_option' => via(->(loop, _env) { loop.sizingSystem }, :sizingOption)
    },
    'air_system_info.oa_control.economizer' => {
      'type' => via(OA_CONTROLLER, :getEconomizerControlType),
      'max_oa_frac_sch_name' => via(OA_CONTROLLER, :maximumFractionofOutdoorAirSchedule)
    },
    'air_system_info.oa_control.ventilation' => {
      'dcv' => via(MECHANICAL_VENTILATION, :demandControlledVentilation),
      'min_oa_flow_cfm' => via(OA_CONTROLLER, :minimumOutdoorAirFlowRate),
      'min_oa_frac_sch_name' => via(OA_CONTROLLER, :minimumFractionofOutdoorAirSchedule),
      'min_oa_sch_name' => via(OA_CONTROLLER, :minimumOutdoorAirSchedule),
      'sys_oa_method' => via(MECHANICAL_VENTILATION, :systemOutdoorAirMethod)
    },
    'zone_info' => {
      'air_loop_name' => custom { |zone, value, _env| [value, zone.airLoopHVACs.map { |loop| loop.name.get }.find { |name| name == value }] }
    },
    'zone_info.air_terminal_info' => {
      'air_terminal_type' => custom { |zone, value, env| [value, TERMINAL.call(zone, env)&.iddObjectType&.valueName&.sub(/\AOS_/, '')&.delete('_')] }
    },
    'zone_info.air_terminal_info.vav' => {
      'min_flow_frac' => via(TERMINAL, :constantMinimumAirFlowFraction),
      'min_flow_input_method' => via(TERMINAL, :zoneMinimumAirFlowInputMethod)
    },
    'zone_info.air_terminal_info.equipment_list_position' => {
      'cool_priority' => custom { |zone, value, env| EQUIPMENT_PRIORITY.call(:coolingPriority).call(TERMINAL.call(zone, env), value, env) },
      'heat_priority' => custom { |zone, value, env| EQUIPMENT_PRIORITY.call(:heatingPriority).call(TERMINAL.call(zone, env), value, env) }
    },
    '*.equipment_list_position' => {
      'cool_priority' => EQUIPMENT_PRIORITY.call(:coolingPriority), 'heat_priority' => EQUIPMENT_PRIORITY.call(:heatingPriority)
    },
    'ems_info.sensors' => { 'keyname' => :keyName, 'variable' => custom { |sensor, value, _env| [value, sensor.outputVariableOrMeterName] } },
    'ems_info.actuators' => {
      'component_name' => :actuatedComponent, 'component_type' => :actuatedComponentType, 'control_type' => :actuatedComponentControlType
    },
    'ems_info.programs' => { 'body' => custom { |program, value, _env| [value.strip, program.body.strip] } },
    'ems_info.calling_managers' => {
      'calling_point' => :callingPoint,
      'program_names' => custom { |manager, value, _env| [value, manager.programs.map { |program| program.name.get }] }
    },
    'BoilerHotWater' => {
      'capacity_btuh' => :nominalCapacity, 'eff' => :nominalThermalEfficiency, 'fuel_type' => :fuelType,
      'schedule_name' => SOURCE_SCHEDULE, 'present_but_off' => SOURCE_OFF,
      # a condensing boiler's efficiency follows the water it is returned, any other's the water it makes
      'type' => custom do |boiler, value, _env|
        [{ 'Condensing' => 'EnteringBoiler', 'HotWater' => 'LeavingBoiler' }[value], SpecReadback.read(boiler, :efficiencyCurveTemperatureEvaluationVariable)]
      end
    },
    # a steam boiler: what a hot water boiler has too is in its stand-in, the rest in the stand-in's tag
    'BoilerSteam' => {
      'capacity_btuh' => :nominalCapacity, 'eff' => :nominalThermalEfficiency, 'fuel_type' => :fuelType,
      'schedule_name' => SOURCE_SCHEDULE, 'present_but_off' => SOURCE_OFF,
      'max_operating_pressure_pa' => TAG.call('max_operating_pressure_pa'),
      'max_operating_pressure_psig' => custom do |boiler, value, _env|
        [OpenStudio.convert(value + 14.696, 'psi', 'Pa').get, (OpenstudioStandards::HVAC::EnergyPlusObjects.stand_in(boiler) || {})['max_operating_pressure_pa']]
      end,
      'fuel_use_plr_coefficients' => TAG.call('fuel_use_plr_coefficients')
    },
    'ChillerElectricEIR' => {
      'capacity_btuh' => :referenceCapacity, 'cop' => :referenceCOP, 'condenser_type' => :condenserType,
      'condenser_loop_name' => :secondaryPlantLoop, 'entering_cw_temp_f' => :referenceEnteringCondenserFluidTemperature,
      'leaving_chw_temp_f' => :referenceLeavingChilledWaterTemperature,
      'schedule_name' => SOURCE_SCHEDULE, 'present_but_off' => SOURCE_OFF
    },
    'CoilCoolingDXSingleSpeed' => { 'rated_capacity_btuh' => :ratedTotalCoolingCapacity, 'rated_cop' => :ratedCOP },
    'CoilCoolingWater' => {
      'plant_loop_name' => :plantLoop,
      # A capacity is what the coil's design water flow carries at its design water temperature rise:
      # its own (lwt less ewt) when the spec gives both, otherwise that of the loop it is on. At
      # 4.186 MJ/m3-K, the rule a capacity is stated by: gpm = Btu/h / (500 x the rise in F).
      'capacity_btuh' => custom do |coil, _value, env|
        spec = env[:spec] || {}
        ewt, lwt = %w[ewt lwt].map do |stem|
          spec["#{stem}_f"].nil? ? spec["#{stem}_c"] : OpenStudio.convert(spec["#{stem}_f"].to_f, 'F', 'C').get
        end
        loop = SpecReadback.plain_object(coil.plantLoop)
        rise = ewt && lwt ? lwt - ewt : loop && loop.sizingPlant.loopDesignTemperatureDifference
        flow = SpecReadback.read(coil, :designWaterFlowRate)
        [:converted, flow.is_a?(Numeric) && rise ? flow * 4.186e6 * rise : nil]
      end
    },
    'CoilHeatingWater' => {
      'plant_loop_name' => :plantLoop, 'ewt_f' => :ratedInletWaterTemperature,
      # EnergyPlus reads the rated capacity only under the NominalCapacity input method
      'capacity_btuh' => custom do |coil, value, env|
        [[SpecReadback.si(env[:key], value), 'NominalCapacity'], [SpecReadback.read(coil, :ratedCapacity), coil.performanceInputMethod]]
      end,
      'lwt_f' => :ratedOutletWaterTemperature
    },
    'CoilHeatingSteam' => {
      'plant_loop_name' => :plantLoop,
      'capacity_btuh' => custom do |coil, value, env|
        [[SpecReadback.si(env[:key], value), 'NominalCapacity'], [SpecReadback.read(coil, :ratedCapacity), coil.performanceInputMethod]]
      end,
      'subcooling_r' => TAG.call('subcooling_k'), 'loop_subcooling_r' => TAG.call('loop_subcooling_k')
    },
    'CoolingTowerVariableSpeed' => { 'fan_power_w' => :designFanPower, 'sizing_factor' => :sizingFactor },
    'DistrictCooling' => { 'schedule_name' => SOURCE_SCHEDULE },
    'DistrictHeatingWater' => { 'capacity_btuh' => :nominalCapacity, 'schedule_name' => SOURCE_SCHEDULE },
    'DistrictHeatingSteam' => { 'capacity_btuh' => :nominalCapacity, 'schedule_name' => SOURCE_SCHEDULE },
    'FanConstantVolume' => FAN,
    'FanVariableVolume' => FAN,
    'FanZoneExhaust' => {
      'fan_total_eff' => :fanTotalEfficiency, 'pressure_rise_inh2o' => :pressureRise, 'max_airflow_cfm' => :maximumFlowRate,
      'schedule_name' => :availabilitySchedule, 'system_availability_coupling_mode' => :systemAvailabilityManagerCouplingMode
    },
    'PumpConstantSpeed' => { 'pump_ctrl_type' => :pumpControlType, 'pump_head_fth2o' => :ratedPumpHead },
    'PumpVariableSpeed' => {
      'pump_ctrl_type' => :pumpControlType, 'pump_head_fth2o' => :ratedPumpHead, 'pump_flow_gpm' => :ratedFlowRate,
      'motor_efficiency' => :motorEfficiency,
      'vsd_control_type' => custom do |pump, value, _env|
        [PUMP_CURVES[value], [pump.coefficient1ofthePartLoadPerformanceCurve, pump.coefficient2ofthePartLoadPerformanceCurve,
                              pump.coefficient3ofthePartLoadPerformanceCurve, pump.coefficient4ofthePartLoadPerformanceCurve]]
      end
    },
    'ZoneHVACBaseboardConvectiveWater' => {
      'coil_name' => :heatingCoil, 'hot_water_loop_name' => via(HEATING_COIL, :plantLoop)
    },
    'ZoneHVACBaseboardRadiantConvectiveSteam' => {
      'steam_loop_name' => via(HEATING_COIL, :plantLoop), 'capacity_btuh' => via(HEATING_COIL, :heatingDesignCapacity),
      'fraction_radiant' => TAG.call('fraction_radiant'), 'fraction_radiant_on_people' => TAG.call('fraction_radiant_on_people'),
      'subcooling_r' => TAG.call('subcooling_k')
    },
    'ZoneHVACFourPipeFanCoil' => {
      'capacity_ctrl_method' => :capacityControlMethod, 'schedule_name' => :availabilitySchedule,
      'chilled_water_loop_name' => via(COOLING_COIL, :plantLoop), 'hot_water_loop_name' => via(HEATING_COIL, :plantLoop),
      'no_ventilation' => NO_OUTDOOR_AIR.call(:maximumOutdoorAirFlowRate)
    },
    'ZoneHVACPackagedTerminalAirConditioner' => {
      'no_ventilation' => NO_OUTDOOR_AIR.call(:outdoorAirFlowRateDuringCoolingOperation, :outdoorAirFlowRateDuringHeatingOperation,
                                              :outdoorAirFlowRateWhenNoCoolingorHeatingisNeeded)
    },
    'ZoneHVACUnitHeater' => {
      'control_type' => :fanControlType, 'max_airflow_cfm' => :maximumSupplyAirFlowRate,
      'heating_type' => custom do |unit, value, env|
        coil = HEATING_COIL.call(unit, env).iddObjectType.valueName
        [value, { 'OS_Coil_Heating_Electric' => 'Electric', 'OS_Coil_Heating_Water' => 'Water', 'OS_Coil_Heating_Gas' => 'NaturalGas' }.fetch(coil, coil)]
      end
    },
    'spm Scheduled' => { 'spm_temp_f' => SPM_SCHEDULE_VALUE },
    'spm OutdoorAirReset' => {
      'setpoint_at_oat_low_f' => :setpointatOutdoorLowTemperature, 'oat_low_f' => :outdoorLowTemperature,
      'setpoint_at_oat_high_f' => :setpointatOutdoorHighTemperature, 'oat_high_f' => :outdoorHighTemperature
    },
    'spm FollowOutdoorAir' => {
      'ref_temp' => :referenceTemperatureType, 'offset_temp_r' => :offsetTemperatureDifference,
      'min_setpt_f' => :minimumSetpointTemperature, 'max_setpt_f' => :maximumSetpointTemperature
    }
  }.freeze

  # how the entries of a section are found in the model: section => [key that names the entry, finder]
  SECTIONS = {
    'schedules' => ['name', ->(model, name) { model.getScheduleByName(name) }],
    'curves' => ['name', ->(model, name) { model.getCurveByName(name) }],
    'plant_loop_info' => ['name', ->(model, name) { model.getPlantLoopByName(name) }],
    'air_system_info' => ['name', ->(model, name) { model.getAirLoopHVACByName(name) }],
    'zone_info' => ['zone_name', ->(model, name) { model.getThermalZoneByName(name) }]
  }.freeze

  EMS_OBJECTS = {
    'sensors' => 'EnergyManagementSystemSensor', 'actuators' => 'EnergyManagementSystemActuator',
    'programs' => 'EnergyManagementSystemProgram', 'calling_managers' => 'EnergyManagementSystemProgramCallingManager'
  }.freeze

  def self.dropped(rows)
    rows.select { |row| %w[dropped missing].include?(row.status) }
  end

  def self.unchecked(rows)
    rows.select { |row| row.status == 'unchecked' }
  end

  # every (context, key) the readback has a reader for
  def self.reader_keys
    READERS.flat_map { |context, readers| readers.keys.map { |key| [context, key] } }
  end

  # the [context, key] of every reader a check used
  attr_reader :used

  def initialize(model)
    @model = model
    @used = []
  end

  # A spec that selects zones by zone group is read back as the spec with zone names it stands for
  # (HVAC.resolve_zone_groups): one zone_info entry per zone, with that zone's share of each
  # absolute quantity. The rows' paths are those of the resolved spec.
  #
  # @param spec [Hash] the spec the model was built from, with string or symbol keys
  # @return [Array<Row>] one row per value of the spec
  def check(spec)
    @rows = []
    @found = {}
    spec = stringify(OpenstudioStandards::HVAC.resolve_zone_groups(@model, spec))
    block(spec.reject { |key, _| SECTIONS.key?(key) || key.end_with?('_info') }, 'spec', nil, {}, 'spec')
    SECTIONS.each do |section, (name_key, finder)|
      Array(spec[section]).each_with_index do |entry, index|
        path = "#{section}[#{index}]"
        subject = SpecReadback.typed(SpecReadback.plain_object(finder.call(@model, entry[name_key].to_s)))
        env = { section => subject, entry: entry }
        env[:zone] = subject if section == 'zone_info'
        env[:loop] = subject if section.end_with?('loop_info', 'system_info')
        locate(path, section, name_key, entry[name_key], subject) if entry.key?(name_key)
        block(entry.reject { |key, _| key == name_key }, section, subject, env, path)
      end
    end
    Array(spec['ems_info']).each_with_index do |entry, index|
      entry.each do |kind, objects|
        next unsupported("ems_info[#{index}]", 'ems_info', kind, objects) unless EMS_OBJECTS.key?(kind) && objects.is_a?(Array)

        objects.each_with_index do |object, at|
          path = "ems_info[#{index}].#{kind}[#{at}]"
          subject = SpecReadback.plain_object(@model.public_send("get#{EMS_OBJECTS[kind]}ByName", object['name'].to_s))
          locate(path, "ems_info.#{kind}", 'name', object['name'], subject)
          block(object.reject { |key, _| key == 'name' }, "ems_info.#{kind}", subject, {}, path)
        end
      end
    end
    Array(spec['fault_info']).each_with_index do |entry, index|
      path = "fault_info[#{index}]"
      fault = recorded_fault(entry)
      # the fault is found by its fault_id on the object its target names
      found_by = %w[fault_id target_name zone_name]
      found_by.each { |key| locate(path, 'fault_info', key, entry[key], fault) if entry.key?(key) }
      # a name is a name the fault carries, or one it does not
      if entry.key?('name')
        status = fault.nil? ? 'missing' : (fault['name'] == entry['name'] ? 'located' : 'dropped')
        @rows << Row.new(path, 'fault_info', 'name', entry['name'], status, entry['name'], fault && fault['name'])
      end
      block(entry.reject { |key, _| found_by.include?(key) || key == 'name' }, 'fault_info', fault, {}, path)
    end
    (spec.keys.select { |key| key.end_with?('_info') } - SECTIONS.keys - %w[ems_info fault_info]).each { |section| unsupported('spec', 'spec', section, spec[section]) }
    @rows
  end

  # The fault a fault_info entry describes, as the object it is a fault of carries it: the fault of
  # the entry's fault_id on the zone the entry names, or on the object of the name it gives as its
  # target (for an outdoor or return air sensor, the outdoor air controller of the air loop of that
  # name).
  #
  # @return [Hash, nil] the recorded fault, nil when no such object carries it
  def recorded_fault(entry)
    helper = OpenstudioStandards::HVAC::EnergyPlusObjects
    helper.tagged_objects(@model).each do |object|
      fault = helper.faults(object).find { |candidate| candidate['fault_id'] == entry['fault_id'].to_s }
      next if fault.nil?

      names = [object.nameString]
      controller = object.to_ControllerOutdoorAir
      if controller.is_initialized
        system = controller.get.airLoopHVACOutdoorAirSystem
        names << system.get.airLoopHVAC.get.nameString if system.is_initialized && system.get.airLoopHVAC.is_initialized
      end
      return fault if names.include?((entry['zone_name'] || entry['target_name']).to_s)
    end
    nil
  end

  # the value of a key in the unit OpenStudio holds it in, which the key's suffix gives
  def self.si(key, value)
    return value unless value.is_a?(Numeric)

    from, to = UNITS.find { |suffix, _| key.end_with?(suffix) }&.last
    from.nil? ? value : OpenStudio.convert(value.to_f, from, to).get
  end

  def self.plain_object(optional)
    optional.is_initialized ? optional.get : nil
  end

  private

  def stringify(node)
    case node
    when Hash then node.each_with_object({}) { |(key, value), hash| hash[key.to_s] = stringify(value) }
    when Array then node.map { |value| stringify(value) }
    when Symbol then node.to_s
    else node
    end
  end

  # the values of one block of the spec, read from the object the block describes
  def block(hash, context, subject, env, path)
    hash.each do |key, value|
      if key == 'metadata' && value.is_a?(Hash)
        metadata_row(path, context, value, subject, env)
      elsif value.is_a?(Hash)
        nested(value, key, context, subject, env, "#{path}.#{key}")
      elsif value.is_a?(Array) && value.flatten.any? { |item| item.is_a?(Hash) }
        value.flatten.each_with_index { |item, index| nested(item, key, context, subject, env, "#{path}.#{key}[#{index}]") if item.is_a?(Hash) }
      else
        value_row(path, context, key, value, subject, env)
      end
    end
  end

  # Metadata is one value: what the object of its block carries as its metadata (the Building for
  # the spec's own, the fault for a fault's, the terminal for a terminal's) is what the spec gives.
  def metadata_row(path, context, value, subject, env)
    helper = OpenstudioStandards::HVAC::Metadata
    return @rows << Row.new(path, context, 'metadata', value, 'missing', value, nil) if subject.nil? && context != 'spec'

    carried = if context == 'spec' then helper.of(@model.getBuilding, feature: helper::BUILDING_FEATURE)
              elsif subject.is_a?(Hash) then subject['metadata']
              elsif context.end_with?('air_terminal_info') then (terminal = TERMINAL.call(subject, env)) && helper.of(terminal)
              else helper.of(subject)
              end
    @rows << Row.new(path, context, 'metadata', value, carried == value ? 'ok' : 'dropped', value, carried)
  end

  def nested(hash, key, context, subject, env, path)
    if hash.key?('obj_type')
      component(hash, env, path)
    elsif hash.key?('spm_type')
      setpoint_manager(hash, env, path)
    else
      block(hash, "#{context}.#{key}", subject, env, path)
    end
  end

  def component(hash, env, path)
    type = hash['obj_type']
    object = nil
    Array(MODEL_CLASSES.fetch(type, type)).each do |model_class|
      finder = "get#{model_class}ByName"
      object ||= hash['name'] && @model.respond_to?(finder) ? SpecReadback.plain_object(@model.public_send(finder, hash['name'].to_s)) : nil
    end
    # a steam object is its stand-in only when the stand-in says so: a hot water boiler of the name is not one
    if object && STAND_INS.key?(type) && (OpenstudioStandards::HVAC::EnergyPlusObjects.stand_in(object) || {})['becomes'] != STAND_INS[type]
      @rows << Row.new(path, type, 'obj_type', type, 'dropped', STAND_INS[type], "a #{object.iddObjectType.valueName} that stands in for nothing")
      return block(hash.reject { |key, _| %w[name obj_type].include?(key) }, type, nil, env.merge(parent: nil), path)
    end
    first = object && @found[object.handle.to_s]
    if first
      # two parts of the spec give one name: OpenStudio numbered the second object, and the name finds the first
      @rows << Row.new(path, type, 'name', hash['name'], 'dropped', hash['name'], "the object of #{first}")
      object = nil
    elsif hash['name']
      @found[object.handle.to_s] = path unless object.nil?
      locate(path, type, 'name', hash['name'], object)
      @rows << Row.new(path, type, 'obj_type', type, object.nil? ? 'missing' : 'located', type, object && type)
    else
      # a component the spec does not name cannot be told from its neighbours
      @rows << Row.new(path, type, 'obj_type', type, 'unchecked', nil, nil)
    end
    block(hash.reject { |key, _| %w[name obj_type].include?(key) }, type, object, env.merge(parent: object, spec: hash), path)
  end

  # a setpoint manager has no name in most specs: it is the one of its type on the enclosing loop,
  # or the nth of them where the loop has several
  def setpoint_manager(hash, env, path)
    type = hash['spm_type']
    context = "spm #{type}"
    env[:spm_seen] ||= Hash.new(0)
    object = nil
    if env[:loop] && SPM_CLASSES.key?(type)
      candidates = env[:loop].supplyComponents.select { |c| c.to_Node.is_initialized }.flat_map { |c| c.to_Node.get.setpointManagers }
      candidates = candidates.map { |spm| SpecReadback.typed(spm) }.select { |spm| spm.class.name.end_with?("::#{SPM_CLASSES[type]}") }
      candidates = candidates.select { |spm| spm.name.get == hash['name'] } if hash['name']
      object = candidates.sort_by { |spm| spm.name.get }[hash['name'] ? 0 : env[:spm_seen][type]]
      env[:spm_seen][type] += 1 unless hash['name']
    end
    @rows << Row.new(path, context, 'spm_type', type, SPM_CLASSES.key?(type) ? (object.nil? ? 'missing' : 'located') : 'unchecked', type, object && type)
    block(hash.reject { |key, _| key == 'spm_type' }, context, object, env, path)
  end

  def locate(path, context, key, value, object)
    @rows << Row.new(path, context, key, value, object.nil? ? 'missing' : 'located', value, object && value)
  end

  # a part of the spec the readback does not walk: every value in it is unchecked
  def unsupported(path, context, key, node)
    leaves = lambda do |value, at|
      case value
      when Hash then value.each { |k, v| leaves.call(v, "#{at}.#{k}") }
      when Array then value.each_with_index { |v, i| leaves.call(v, "#{at}[#{i}]") }
      else @rows << Row.new(at.rpartition('.').first, context, at.rpartition('.').last, value, 'unchecked', nil, nil)
      end
    end
    leaves.call(node, "#{path}.#{key}")
  end

  # @return [Array] the reader of a key and the [context, key] it is listed under, or nil
  def reader(context, key)
    listed = READERS.key?(context) ? context : "*.#{context.split('.').last}"
    readers = READERS[listed] || {}
    return [readers[key], [listed, key]] if readers.key?(key)

    SI_SUFFIXES.each do |si, ips|
      next unless key.end_with?(si)

      ips.each { |ip| return [readers[key.delete_suffix(si) + ip], [listed, key.delete_suffix(si) + ip]] if readers.key?(key.delete_suffix(si) + ip) }
    end
    nil
  end

  def value_row(path, context, key, value, subject, env)
    reader, listed = reader(context, key)
    return @rows << Row.new(path, context, key, value, 'unchecked', nil, nil) if reader.nil?
    return @rows << Row.new(path, context, key, value, 'missing', value, nil) if subject.nil? && context != 'spec'

    @used |= [listed]
    expected, actual = reader.is_a?(Symbol) ? [:converted, SpecReadback.read(subject, reader)] : reader.call(subject, value, env.merge(model: @model, key: key, context: context, path: path))
    expected = SpecReadback.si(key, value) if expected == :converted
    expected = SCHEDULE_SENTINELS.fetch(expected, expected) if key.end_with?('sch_name', 'schedule_name')
    @rows << Row.new(path, context, key, value, same?(expected, actual) ? 'ok' : 'dropped', expected, actual)
  rescue NoMethodError => e
    # the object is not of the kind the reader expects: the value is not where it should be
    @rows << Row.new(path, context, key, value, 'dropped', value, "#{e.class}: #{e.message[0, 80]}")
  end

  def same?(expected, actual)
    case expected
    when Numeric then actual.is_a?(Numeric) && (expected - actual).abs <= (1e-4 * [expected.abs, actual.abs].max) + 1e-9
    when String then actual.is_a?(String) && expected.casecmp?(actual)
    when Array then actual.is_a?(Array) && expected.size == actual.size && expected.zip(actual).all? { |e, a| same?(e, a) }
    else expected == actual
    end
  end
end
