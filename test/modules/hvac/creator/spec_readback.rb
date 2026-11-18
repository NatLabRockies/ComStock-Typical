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
    '_r' => ['R', 'K'], '_inh2o' => ['inH_{2}O', 'Pa'], '_fth2o' => ['ftH_{2}O', 'Pa']
  }.freeze

  # the SI spelling of a key takes the reader of its IP spelling
  SI_SUFFIXES = { '_w' => %w[_btuh], '_m3_per_s' => %w[_cfm _gpm], '_c' => %w[_f], '_k' => %w[_r], '_pa' => %w[_inh2o _fth2o] }.freeze

  # keys that find the object and are checked by finding it
  LOCATORS = %w[name obj_type spm_type zone_name].freeze

  # part-load power coefficients of a variable speed pump, by vsd_control_type
  PUMP_CURVES = {
    'Riding Curve' => [0.0, 3.2485, -4.7443, 2.5294], 'VSD No Reset' => [0.0, 0.5726, -0.301, 0.7347],
    'VSD DP Reset' => [0.0, 0.0205, 0.4101, 0.5753]
  }.freeze

  # the names a spec gives the model's own always-on and always-off schedules
  SCHEDULE_SENTINELS = { 'AlwaysOn' => 'Always On Discrete', 'AlwaysOff' => 'Always Off Discrete' }.freeze

  # a component type OpenStudio has no class for, by the class it is built as
  MODEL_CLASSES = { 'ZoneHVACWindowAirConditioner' => 'ZoneHVACPackagedTerminalAirConditioner' }.freeze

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

  # context => key => reader. A context is a component's obj_type, 'spm <spm_type>', or the path of a
  # block of the spec without its indices. A reader is the name of the getter on the object the
  # context describes, or one of the forms above.
  READERS = {
    'spec' => {
      'custom_system_type' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('custom_system_type'))] },
      'description' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('custom_system_description'))] },
      'schema_version' => custom { |_s, value, env| [value, SpecReadback.plain(env[:model].getBuilding.additionalProperties.getFeatureAsString('hvac_schema_version'))] }
    },
    'schedules' => {
      'value' => custom do |schedule, value, _env|
        limits = OpenstudioStandards::Schedules.schedule_get_min_max(schedule)
        [value, limits['min'] == limits['max'] ? limits['min'] : [limits['min'], limits['max']]]
      end,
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
    'plant_loop_info' => { 'load_distribution_scheme' => :loadDistributionScheme },
    'plant_loop_info.design_info' => {
      'loop_type' => via(->(loop, _env) { loop.sizingPlant }, :loopType),
      'supply_temp_f' => via(->(loop, _env) { loop.sizingPlant }, :designLoopExitTemperature),
      'temp_delta_r' => via(->(loop, _env) { loop.sizingPlant }, :loopDesignTemperatureDifference)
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
    'BoilerHotWater' => { 'capacity_btuh' => :nominalCapacity, 'eff' => :nominalThermalEfficiency, 'fuel_type' => :fuelType },
    'ChillerElectricEIR' => {
      'capacity_btuh' => :referenceCapacity, 'cop' => :referenceCOP, 'condenser_type' => :condenserType,
      'condenser_loop_name' => :secondaryPlantLoop, 'entering_cw_temp_f' => :referenceEnteringCondenserFluidTemperature,
      'leaving_chw_temp_f' => :referenceLeavingChilledWaterTemperature
    },
    'CoilCoolingDXSingleSpeed' => { 'rated_capacity_btuh' => :ratedTotalCoolingCapacity, 'rated_cop' => :ratedCOP },
    'CoilCoolingWater' => { 'plant_loop_name' => :plantLoop },
    'CoilHeatingWater' => {
      'plant_loop_name' => :plantLoop, 'ewt_f' => :ratedInletWaterTemperature,
      # EnergyPlus reads the rated capacity only under the NominalCapacity input method
      'capacity_btuh' => custom do |coil, value, env|
        [[SpecReadback.si(env[:key], value), 'NominalCapacity'], [SpecReadback.read(coil, :ratedCapacity), coil.performanceInputMethod]]
      end,
      'lwt_f' => :ratedOutletWaterTemperature
    },
    'CoolingTowerVariableSpeed' => { 'fan_power_w' => :designFanPower, 'sizing_factor' => :sizingFactor },
    'DistrictHeatingWater' => { 'capacity_btuh' => :nominalCapacity },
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
        env = { section => subject }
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
    (spec.keys.select { |key| key.end_with?('_info') } - SECTIONS.keys - ['ems_info']).each { |section| unsupported('spec', 'spec', section, spec[section]) }
    @rows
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
      if value.is_a?(Hash)
        nested(value, key, context, subject, env, "#{path}.#{key}")
      elsif value.is_a?(Array) && value.flatten.any? { |item| item.is_a?(Hash) }
        value.flatten.each_with_index { |item, index| nested(item, key, context, subject, env, "#{path}.#{key}[#{index}]") if item.is_a?(Hash) }
      else
        value_row(path, context, key, value, subject, env)
      end
    end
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
    finder = "get#{MODEL_CLASSES.fetch(type, type)}ByName"
    object = hash['name'] && @model.respond_to?(finder) ? SpecReadback.plain_object(@model.public_send(finder, hash['name'].to_s)) : nil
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
    block(hash.reject { |key, _| %w[name obj_type].include?(key) }, type, object, env.merge(parent: object), path)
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
    expected, actual = reader.is_a?(Symbol) ? [:converted, SpecReadback.read(subject, reader)] : reader.call(subject, value, env.merge(model: @model, key: key))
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
