require 'json'
require 'set'
require_relative '../../../helpers/minitest_helper'

# The retrofit_info section: remove, replace and add_to on the systems a model has, which a selector
# selects by role, type or metadata (see Selector, SystemRoles and RetrofitBuilder).
#
# The fixture is four zones of two zone groups on one story, with a typical system on them.
class TestHVACCreatorRetrofit < Minitest::Test
  HVAC = OpenstudioStandards::HVAC
  ROLES = HVAC::SystemRoles

  HOT_WATER = { what: 'plant_loop', role: 'hot_water' }.freeze
  CHILLED_WATER = { what: 'plant_loop', role: 'chilled_water' }.freeze
  BOILERS = { what: 'component', role: 'boiler', of: HOT_WATER }.freeze

  def zones_model
    model = OpenStudio::Model::Model.new
    story = OpenStudio::Model::BuildingStory.new(model)
    story.setName('Story 1')
    %w[Office Office Retail Retail].each_with_index do |group, index|
      zone = OpenStudio::Model::ThermalZone.new(model)
      zone.setName("Zone #{index + 1}")
      zone.additionalProperties.setFeature('zone_group', group)
      points = OpenStudio::Point3dVector.new
      [[0.0, 10.0], [10.0, 10.0], [10.0, 0.0], [0.0, 0.0]].each { |x, y| points << OpenStudio::Point3d.new(x + (10.0 * index), y, 0.0) }
      space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, model).get
      space.setBuildingStory(story)
      space.setThermalZone(zone)
      zone.setThermostatSetpointDualSetpoint(thermostat(model))
      outdoor_air = OpenStudio::Model::DesignSpecificationOutdoorAir.new(model)
      outdoor_air.setOutdoorAirFlowperFloorArea(0.0005)
      space.setDesignSpecificationOutdoorAir(outdoor_air)
    end
    model
  end

  def thermostat(model)
    thermostat = OpenStudio::Model::ThermostatSetpointDualSetpoint.new(model)
    { Heating: 21.0, Cooling: 24.0 }.each do |mode, value|
      schedule = OpenStudio::Model::ScheduleRuleset.new(model, value)
      schedule.setName("#{mode} Setpoint")
      thermostat.public_send("set#{mode}SetpointTemperatureSchedule", schedule)
    end
    thermostat
  end

  def model_with(type, heating = 'NaturalGas', zone_heating = nil, zones: nil)
    @model = zones_model
    served = @model.getThermalZones.sort_by(&:nameString)
    served = served.first(zones) if zones
    HVAC.model_add_hvac_system(@model, type, heating, zone_heating, 'Electricity', served)
    @model
  end

  def vav
    model_with('VAV Reheat', 'NaturalGas', 'NaturalGas')
  end

  def retrofit(*operations, strict: true, **sections)
    HVAC.apply_hvac(@model, { **sections, retrofit_info: operations }, strict: strict)
  end

  def names(objects)
    objects.map(&:nameString).sort
  end

  def select(selector)
    HVAC.select_hvac(@model, selector)
  end

  def plant(role)
    found = select({ what: 'plant_loop', role: role })
    assert_equal(1, found.size, "plant loops of role #{role}: #{names(found)}")
    found.first
  end

  def supply(loop)
    loop.supplyComponents.map { |component| ROLES.type(component) }.reject { |type| type.match?(/\A(?:Node|Connector|Pipe|AirLoopHVACOutdoorAirSystem)/) }
  end

  def air_loop
    assert_equal(1, @model.getAirLoopHVACs.size)
    @model.getAirLoopHVACs.first
  end

  def refused(*operations, strict: true, **sections)
    before = @model.to_s
    error = assert_raises(ArgumentError) { retrofit(*operations, strict: strict, **sections) }
    assert_equal(before, @model.to_s, 'a retrofit that is refused leaves the model as it was')
    error.message
  end

  # ---- roles ----

  # every kind of system the composers build is told by its equipment, whatever its name
  def test_role_of_each_typical_air_system
    {
      ['PSZ-AC', 'NaturalGas', nil] => 'single_zone_packaged',
      ['PSZ-HP', nil, nil] => 'single_zone_packaged',
      ['PSZ-VAV', 'NaturalGas', nil] => 'single_zone_packaged',
      ['VAV Reheat', 'NaturalGas', 'NaturalGas'] => 'multizone_central_vav',
      ['VAV PFP Boxes', 'NaturalGas', 'NaturalGas'] => 'multizone_central_vav',
      ['PVAV Reheat', 'NaturalGas', 'NaturalGas'] => 'multizone_packaged_vav',
      ['PVAV PFP Boxes', 'Electricity', 'Electricity'] => 'multizone_packaged_vav',
      ['VAV No Reheat', 'NaturalGas', nil] => 'multizone_central_vav',
      ['Fan Coil with DOAS', 'NaturalGas', nil] => 'doas',
      ['Residential AC', nil, nil] => 'recirculating',
      ['Evaporative Cooler', 'NaturalGas', nil] => 'evaporative_cooler'
    }.each do |(type, heating, zone_heating), role|
      model_with(type, heating, zone_heating)
      loops = @model.getAirLoopHVACs
      refute_empty(loops, type)
      loops.each { |loop| loop.setName('System') }
      assert_equal([role], loops.map { |loop| HVAC.air_loop_role(loop) }.uniq, type)
    end
  end

  # A model from an older version of OpenStudio has connections with the port numbers of that version.
  def shift_ports(component, by)
    connections = @model.getObjectsByType('OS:Connection'.to_IddObjectType)
    ends = connections.flat_map { |connection| [[1, 2], [3, 4]].map { |object, port| [connection, object, port] } }
    ends = ends.select { |connection, object, _| connection.getTarget(object).is_initialized && connection.getTarget(object).get.handle == component.handle }
    ends.each { |connection, _, port| assert(connection.setInt(port, connection.getInt(port).get + by)) }
    ends.size
  end

  def test_replace_in_a_model_with_port_numbers_of_an_older_version
    model_with('VAV Reheat', 'NaturalGas')
    boiler = @model.getBoilerHotWaters.first
    loop = boiler.plantLoop.get
    assert_equal(2, shift_ports(boiler, 1))
    HVAC.apply_hvac(@model, { retrofit_info: [{ operation: 'replace', select: { what: 'component', role: 'boiler' },
                                                with: { obj_type: 'DistrictHeatingWater', name: 'District Heat' } }] }, strict: true)
    assert_empty(@model.getBoilerHotWaters)
    assert_equal(['District Heat'], loop.supplyComponents.map(&:nameString).grep(/District/))
    assert_equal(loop.handle, @model.getDistrictHeatingWaters.first.plantLoop.get.handle)
  end

  def test_port_numbers_that_are_right_are_left_alone
    model_with('VAV Reheat', 'NaturalGas')
    assert_equal(0, HVAC::ConnectionPorts.correct(@model))
    count = shift_ports(@model.getBoilerHotWaters.first, 1)
    assert_equal(count, HVAC::ConnectionPorts.correct(@model))
    assert_equal(0, HVAC::ConnectionPorts.correct(@model))
  end

  # a furnace is sized on outdoor air, as a dedicated outdoor air system is, and heats the zone
  def test_furnace_beside_window_air_conditioners_is_not_a_doas
    model_with('Forced Air Furnace', 'NaturalGas')
    HVAC.model_add_hvac_system(@model, 'Window AC', nil, nil, 'Electricity', @model.getThermalZones.sort_by(&:nameString))
    refute_empty(@model.getAirLoopHVACs)
    refute_empty(@model.getZoneHVACPackagedTerminalAirConditioners)
    assert_equal(['single_zone_packaged'], @model.getAirLoopHVACs.map { |loop| HVAC.air_loop_role(loop) }.uniq)
  end

  def test_role_of_each_plant_loop
    vav
    @model.getPlantLoops.each { |loop| loop.setName('Loop') }
    assert_equal(%w[chilled_water condenser_water hot_water], @model.getPlantLoops.map { |loop| HVAC.plant_loop_role(loop) }.sort)
    model_with('Water Source Heat Pumps')
    assert_equal(['heat_pump'], @model.getPlantLoops.map { |loop| HVAC.plant_loop_role(loop) })
    model_with('Ground Source Heat Pumps', 'Electricity')
    assert_includes(%w[heat_pump ground], HVAC.plant_loop_role(@model.getPlantLoops.first))
  end

  def test_stated_role_wins_and_is_checked
    vav
    HVAC.apply_hvac(@model, { plant_loop_info: [{ existing: true, select: { role: 'hot_water' }, role: 'intermediate' }] }, strict: true)
    assert_equal(['Hot Water Loop'], names(select({ what: 'plant_loop', role: 'intermediate' })))
    assert_empty(select(HOT_WATER))
    check = HVAC.check_hvac_spec(@model, { plant_loop_info: [{ existing: true, name: 'Hot Water Loop', role: 'boiler' }] }, strict: false)
    assert_includes(check[:errors].join, "role 'boiler' is not one of")
  end

  # ---- selectors ----

  def test_select_components
    vav
    assert_equal(['BoilerHotWater'], select(BOILERS).map { |object| ROLES.type(object) })
    heating = select({ what: 'component', role: 'heating_coil', of: { what: 'air_loop', role: 'multizone_central_vav' } })
    assert_equal(5, heating.size, 'the main coil and the reheat coils in the terminals')
    assert_equal(1, select({ what: 'component', role: 'heating_coil', of: { what: 'zone', name: 'Zone 1' } }).size)
    chw_pumps = select({ what: 'component', role: 'pump', of: CHILLED_WATER })
    assert_equal(1, select({ what: 'component', role: 'pump', of: CHILLED_WATER, side: 'supply' }).size)
    assert_operator(chw_pumps.size, :>=, 1)
    assert_equal(4, select({ what: 'component', type: %w[AirTerminalSingleDuctVAVReheat CoilHeatingGas] }).size)
    # a selected object is of its own class
    assert_respond_to(select(BOILERS).first, :nominalThermalEfficiency)
  end

  def test_select_supplemental_coil_apart_from_the_main_one
    model_with('PSZ-HP', nil)
    assert_equal(4, select({ what: 'component', role: 'supplemental_heating_coil' }).size)
    assert_equal(['CoilHeatingDXSingleSpeed'], select({ what: 'component', role: 'heating_coil' }).map { |coil| ROLES.type(coil) }.uniq)
  end

  def test_select_by_zone_and_by_metadata
    model_with('PSZ-AC')
    assert_equal(2, select({ what: 'air_loop', serves: { zone_group: 'Retail' } }).size)
    first = select({ what: 'air_loop' }).first
    HVAC.apply_hvac(@model, { air_system_info: [{ existing: true, name: first.nameString, metadata: { tags: %w[RTU-1 A], year: 1998 } }] })
    assert_equal([first.nameString], names(select({ what: 'air_loop', metadata: { tags: 'RTU-1' } })))
    assert_equal([first.nameString], names(select({ what: 'air_loop', metadata: { tags: 'A', year: 1998 } })))
    assert_empty(select({ what: 'air_loop', metadata: { tags: 'RTU-1', year: 2000 } }))
    zone = first.thermalZones.first.nameString
    assert_equal([zone], names(select({ what: 'zone', of: { what: 'air_loop', name: first.nameString } })))
  end

  def test_selector_errors
    vav
    { { what: 'boiler' } => 'is not one of air_loop, plant_loop, zone, space, component',
      { what: 'component' } => 'give one of name, role, type, metadata',
      { what: 'component', role: 'boilers' } => "role 'boilers' is not one of",
      { what: 'plant_loop', type: 'x' } => "'type' is not one of its keys",
      { what: 'component', role: 'pump', side: 'supply' } => 'side needs an of',
      { what: 'air_loop', serves: { stories: ['1'] } } => 'stories needs a zone_group',
      { what: 'component', role: 'pump', of: { role: 'hot_water' } } => 'of: what nil is not one of' }.each do |selector, message|
      error = assert_raises(ArgumentError) { select(selector) }
      assert_includes(error.message, message)
    end
  end

  # ---- remove ----

  def test_remove_air_loops_and_the_plant_they_leave_unused
    vav
    zones = @model.getThermalZones.size
    context = retrofit({ operation: 'remove', select: { what: 'air_loop', role: 'multizone_central_vav' } },
                       { operation: 'remove', select: { what: 'plant_loop', role: %w[hot_water chilled_water condenser_water] }, only_unused: true },
                       zone_info: [{ zone_group: 'Office', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'Baseboard' }] },
                                   { zone_group: 'Retail', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'Baseboard' }] }])
    assert_empty(@model.getAirLoopHVACs)
    assert_empty(@model.getPlantLoops)
    assert_empty(@model.getCoilCoolingWaters)
    assert_empty(@model.getCoilHeatingWaters)
    assert_empty(@model.getChillerElectricEIRs)
    assert_empty(@model.getAvailabilityManagerNightCycles)
    assert_equal(zones, @model.getThermalZones.size)
    assert_equal(4, @model.getZoneHVACBaseboardConvectiveElectrics.size)
    assert_equal(3, context.retrofits.last[:removed].size)
  end

  def test_only_unused_leaves_a_loop_in_use_and_a_plain_remove_refuses
    vav
    retrofit({ operation: 'remove', select: { what: 'plant_loop' }, only_unused: true })
    assert_equal(3, @model.getPlantLoops.size)
    message = refused({ operation: 'remove', select: HOT_WATER })
    assert_includes(message, "'Hot Water Loop' serves")
    assert_includes(message, 'only_unused')
  end

  def test_remove_dedicated_outdoor_air_leaves_the_fan_coils
    model_with('Fan Coil with DOAS')
    assert(@model.getThermalZones.first.sizingZone.accountforDedicatedOutdoorAirSystem)
    coils = @model.getCoilCoolingWaters.size
    retrofit({ operation: 'remove', select: { what: 'air_loop', role: 'doas' } })
    assert_equal(4, @model.getZoneHVACFourPipeFanCoils.size)
    assert_equal(4, @model.getCoilCoolingWaters.size)
    assert_equal(5, coils)
    refute(@model.getThermalZones.any? { |zone| zone.sizingZone.accountforDedicatedOutdoorAirSystem })
  end

  def test_remove_components
    model_with('PSZ-HP', nil)
    retrofit({ operation: 'remove', select: { what: 'component', role: 'supplemental_heating_coil' } })
    assert_empty(@model.getCoilHeatingElectrics)
    refute(@model.getAirLoopHVACUnitarySystems.any? { |unit| unit.supplementalHeatingCoil.is_initialized })
    @model.getAirLoopHVACUnitarySystems.each { |unit| assert(unit.heatingCoil.is_initialized) }

    model_with('PTAC', 'NaturalGas')
    message = refused({ operation: 'remove', select: { what: 'component', role: 'cooling_coil' } })
    assert_includes(message, 'replace it, or the whole unit')
  end

  def test_what_a_retrofit_leaves_behind_is_reported
    vav
    assert_includes(refused({ operation: 'remove', select: BOILERS }), "plant loop 'Hot Water Loop' is left with nothing that heats or cools it")
    model_with('PTAC', 'NaturalGas')
    assert_includes(refused({ operation: 'remove', select: { what: 'component', role: 'zone_equipment' } }), 'left without HVAC equipment: Zone 1, Zone 2, Zone 3, Zone 4')
    # a build that is not strict does it and logs it
    context = retrofit({ operation: 'remove', select: { what: 'component', role: 'zone_equipment' } }, strict: false)
    assert_equal(1, context.messages.count { |entry| entry[:message].include?('left without HVAC equipment') })
  end

  # EMS programs of the supply fan and of the hot water pump of a VAV system
  #
  # @yield [body] gives the text of a program as the model is to have it
  # @return [Hash] the operation that replaces the fan
  def ems_of_fan_and_pump
    vav
    fan = @model.getFanVariableVolumes.first
    pump = select({ what: 'component', role: 'pump', of: HOT_WATER }).first
    { 'Fan_Act' => fan, 'Pump_Act' => pump }.each do |name, object|
      actuator = OpenStudio::Model::EnergyManagementSystemActuator.new(object, name.start_with?('Fan') ? 'Fan' : 'Pump', "#{name[0..2]} Mass Flow Rate")
      actuator.setName(name)
    end
    { 'Fan_Sensor' => fan.handle.to_s, 'Outdoor_Sensor' => '' }.each do |name, key|
      sensor = OpenStudio::Model::EnergyManagementSystemSensor.new(@model, 'Fan Electricity Rate')
      sensor.setName(name)
      sensor.setKeyName(key)
    end
    { 'Fan_Program' => 'SET Fan_Act = Fan_Sensor', 'Pump_Program' => 'SET Pump_Act = Outdoor_Sensor' }.each do |name, body|
      program = OpenStudio::Model::EnergyManagementSystemProgram.new(@model)
      program.setName(name)
      program.setBody(yield(body))
      manager = OpenStudio::Model::EnergyManagementSystemProgramCallingManager.new(@model)
      manager.setName("#{name}_Manager")
      manager.addProgram(program)
    end
    { operation: 'replace', select: { what: 'component', role: 'fan', of: { what: 'air_loop' } }, with: { obj_type: 'FanVariableVolume', pressure_rise_inh2o: 4.0 } }
  end

  # The text of a program with the handles of its sensors and actuators for their names
  def with_handles(body)
    points = @model.getEnergyManagementSystemActuators + @model.getEnergyManagementSystemSensors
    points.reduce(body) { |text, point| text.gsub(/\b#{point.nameString}\b/, point.handle.to_s) }
  end

  def test_programs_of_removed_objects_go_with_them
    fan_swap = ems_of_fan_and_pump { |body| body }
    retrofit(fan_swap)
    assert_equal(['Pump_Program'], names(@model.getEnergyManagementSystemPrograms))
    assert_equal(['Pump_Program_Manager'], names(@model.getEnergyManagementSystemProgramCallingManagers))
    assert_equal(['Pump_Act'], names(@model.getEnergyManagementSystemActuators))
    assert_equal(['Outdoor_Sensor'], names(@model.getEnergyManagementSystemSensors))

    # a program that acts on what is left too is for its author to mend
    @model.getEnergyManagementSystemPrograms.first.setBody("SET Pump_Act = Fan_Speed\nSET Fan_Speed = 1")
    actuator = OpenStudio::Model::EnergyManagementSystemActuator.new(@model.getFanVariableVolumes.first, 'Fan', 'Fan Mass Flow Rate')
    actuator.setName('Fan_Speed')
    assert_includes(refused(fan_swap), "program 'Pump_Program' uses Fan_Speed")
  end

  def test_programs_written_with_handles_go_with_removed_objects
    fan_swap = ems_of_fan_and_pump { |body| with_handles(body) }
    assert_match(/\ASET \{\h{8}-/, @model.getEnergyManagementSystemPrograms.first.body)
    retrofit(fan_swap)
    assert_equal(['Pump_Program'], names(@model.getEnergyManagementSystemPrograms))
    assert_equal(['Pump_Act'], names(@model.getEnergyManagementSystemActuators))
    assert_equal(['Outdoor_Sensor'], names(@model.getEnergyManagementSystemSensors))

    actuator = OpenStudio::Model::EnergyManagementSystemActuator.new(@model.getFanVariableVolumes.first, 'Fan', 'Fan Mass Flow Rate')
    actuator.setName('Fan_Speed')
    @model.getEnergyManagementSystemPrograms.first.setBody(with_handles("SET Pump_Act = Fan_Speed\nSET Fan_Speed = 1"))
    assert_includes(refused(fan_swap), "program 'Pump_Program' uses Fan_Speed")
  end

  # a schedule nothing uses any more is still there for the programs that lost nothing else
  def test_programs_of_a_schedule_without_users_stay
    vav
    schedule = OpenStudio::Model::ScheduleConstant.new(@model)
    manager = OpenStudio::Model::SetpointManagerScheduled.new(@model, schedule)
    manager.addToNode(@model.getAirLoopHVACs.first.supplyOutletNode)
    pump = select({ what: 'component', role: 'pump', of: HOT_WATER }).first
    OpenStudio::Model::EnergyManagementSystemActuator.new(pump, 'Pump', 'Pump Mass Flow Rate').setName('Pump_Act')
    OpenStudio::Model::EnergyManagementSystemActuator.new(schedule, 'Schedule:Constant', 'Schedule Value').setName('Schedule_Act')
    sensor = OpenStudio::Model::EnergyManagementSystemSensor.new(@model, 'Schedule Value')
    sensor.setName('Schedule_Sensor')
    sensor.setKeyName(schedule.handle.to_s)
    OpenStudio::Model::EnergyManagementSystemGlobalVariable.new(@model, 'Shared')
    bodies = { 'Reader' => 'SET Pump_Act = Schedule_Sensor', 'Giver' => 'SET Shared = Schedule_Sensor', 'Taker' => 'SET Pump_Act = Shared', 'Setter' => 'SET Schedule_Act = 1' }
    bodies.each do |name, body|
      program = OpenStudio::Model::EnergyManagementSystemProgram.new(@model)
      program.setName(name)
      program.setBody(body)
    end
    # one that also uses something the retrofit removes
    fan_sensor = OpenStudio::Model::EnergyManagementSystemSensor.new(@model, 'Fan Electricity Rate')
    fan_sensor.setName('Fan_Sensor')
    fan_sensor.setKeyName(@model.getFanVariableVolumes.first.handle.to_s)
    program = OpenStudio::Model::EnergyManagementSystemProgram.new(@model)
    program.setName('Fan_Setter')
    program.setBody('SET Schedule_Act = Fan_Sensor')

    retrofit({ operation: 'remove', select: { what: 'air_loop' } }, strict: false)
    assert_empty(manager.sources.to_a + @model.getSetpointManagerScheduleds.select { |other| other.schedule.handle == schedule.handle })
    assert_equal(bodies.keys.sort, names(@model.getEnergyManagementSystemPrograms))
    assert_equal(['Pump_Act', 'Schedule_Act'], names(@model.getEnergyManagementSystemActuators), 'another program sets the schedule too')
    assert_equal(['Schedule_Sensor'], names(@model.getEnergyManagementSystemSensors))
  end

  # a program that also sets the schedule of something that stays has lost nothing
  def test_a_program_of_the_schedules_of_two_loops_stays_when_one_goes
    vav
    schedules = { select({ what: 'air_loop' }).first => 'Air_Act', plant('hot_water') => 'Water_Act' }.map do |loop, name|
      schedule = OpenStudio::Model::ScheduleConstant.new(@model)
      OpenStudio::Model::SetpointManagerScheduled.new(@model, schedule).addToNode(loop.supplyOutletNode)
      OpenStudio::Model::EnergyManagementSystemActuator.new(schedule, 'Schedule:Constant', 'Schedule Value').setName(name)
      schedule
    end
    program = OpenStudio::Model::EnergyManagementSystemProgram.new(@model)
    program.setName('Both')
    program.setBody("SET Air_Act = 13\nSET Water_Act = 60")
    retrofit({ operation: 'remove', select: { what: 'air_loop' } }, strict: false)
    assert_equal(['Both'], names(@model.getEnergyManagementSystemPrograms))
    assert_equal(['Air_Act', 'Water_Act'], names(@model.getEnergyManagementSystemActuators))
    assert(schedules.all? { |schedule| @model.getSchedule(schedule.handle).is_initialized })
  end

  def test_a_program_of_a_schedule_goes_with_all_that_used_the_schedule
    vav
    loop = @model.getAirLoopHVACs.first
    schedule = OpenStudio::Model::ScheduleRuleset.new(@model, 13.0)
    schedule.setName('Supply Setpoint')
    OpenStudio::Model::ScheduleRule.new(schedule)
    OpenStudio::Model::SetpointManagerScheduled.new(@model, schedule).addToNode(loop.supplyOutletNode)
    OpenStudio::Model::EnergyManagementSystemActuator.new(schedule, 'Schedule:Year', 'Schedule Value').setName('Setpoint_Act')
    sensor = OpenStudio::Model::EnergyManagementSystemSensor.new(@model, 'Fan Electricity Rate')
    sensor.setName('Fan_Sensor')
    sensor.setKeyName(@model.getFanVariableVolumes.first.handle.to_s)
    program = OpenStudio::Model::EnergyManagementSystemProgram.new(@model)
    program.setName('Setpoint_Program')
    program.setBody('SET Setpoint_Act = Fan_Sensor')

    # the schedule is in use as long as the air loop is there
    fan_swap = { operation: 'replace', select: { what: 'component', role: 'fan', of: { what: 'air_loop' } }, with: { obj_type: 'FanVariableVolume', pressure_rise_inh2o: 4.0 } }
    assert_includes(refused(fan_swap), "program 'Setpoint_Program' uses Fan_Sensor")

    # and as long as anything else uses it
    other = OpenStudio::Model::SetpointManagerScheduled.new(@model, schedule)
    assert_includes(refused({ operation: 'remove', select: { what: 'air_loop' } }), "program 'Setpoint_Program' uses Fan_Sensor")

    other.remove
    retrofit({ operation: 'remove', select: { what: 'air_loop' } }, strict: false)
    assert(@model.getSchedule(schedule.handle).is_initialized)
    assert_empty(@model.getEnergyManagementSystemPrograms)
    assert_empty(@model.getEnergyManagementSystemActuators)
    assert_empty(@model.getEnergyManagementSystemSensors)
  end

  def test_ems_that_had_lost_its_object_before_a_retrofit_is_left_alone
    fan_swap = ems_of_fan_and_pump { |body| body }
    sensor = @model.getEnergyManagementSystemSensorByName('Outdoor_Sensor').get
    sensor.setKeyName("{#{'0' * 8}-0000-0000-0000-#{'0' * 12}}")
    retrofit(fan_swap)
    assert_equal(['Outdoor_Sensor'], names(@model.getEnergyManagementSystemSensors))
    assert_equal(['Pump_Program'], names(@model.getEnergyManagementSystemPrograms))
  end

  # ---- replace ----

  def test_replace_a_boiler_in_place
    vav
    old = select(BOILERS).first.nameString
    context = retrofit({ operation: 'replace', select: BOILERS, with: { obj_type: 'DistrictHeatingWater' } })
    loop = plant('hot_water')
    assert_empty(@model.getBoilerHotWaters)
    assert_equal(%w[PumpVariableSpeed DistrictHeatingWater], supply(loop))
    assert_equal([old], context.retrofits.first[:removed])
    assert_equal([old], context.retrofits.first[:added], 'it has the name of the one it replaces')
  end

  def test_a_list_goes_beside_on_a_plant_loop
    vav
    retrofit({ operation: 'replace', select: BOILERS, with: [{ obj_type: 'BoilerHotWater', name: 'Lead' }, { obj_type: 'BoilerHotWater', name: 'Lag' }] })
    assert_equal(%w[Lag Lead], names(@model.getBoilerHotWaters))
    loop = plant('hot_water')
    inlets = @model.getBoilerHotWaters.map { |boiler| boiler.inletModelObject.get.handle.to_s }
    assert_equal(2, inlets.uniq.size)
    assert_equal(%w[BoilerHotWater BoilerHotWater PumpVariableSpeed], supply(loop).sort)
    # and one in the place of both
    retrofit({ operation: 'replace', select: BOILERS, one_per: 'loop', with: { obj_type: 'BoilerHotWater', name: 'Only' } })
    assert_equal(['Only'], names(@model.getBoilerHotWaters))
    assert_equal(3, loop.supplyComponents(loop.supplySplitter, loop.supplyMixer).count { |component| component.to_BoilerHotWater.is_initialized || component.to_PipeAdiabatic.is_initialized || component.to_ConnectorSplitter.is_initialized })
  end

  def test_replace_a_chiller_frees_its_condenser_loop
    vav
    retrofit({ operation: 'replace', select: { what: 'component', role: 'chiller' }, with: { obj_type: 'ChillerElectricEIR', name: 'Air Cooled Chiller', condenser_type: 'AirCooled' } },
             { operation: 'remove', select: { what: 'plant_loop', role: 'condenser_water' } })
    assert_equal(['Air Cooled Chiller'], names(@model.getChillerElectricEIRs))
    assert_equal('AirCooled', @model.getChillerElectricEIRs.first.condenserType)
    assert_equal(['Chilled Water Loop', 'Hot Water Loop'], names(@model.getPlantLoops))
  end

  def test_replace_pump_keeps_its_place
    vav
    retrofit({ operation: 'replace', select: { what: 'component', role: 'pump', of: HOT_WATER }, with: { obj_type: 'PumpVariableSpeed', motor_efficiency: 0.95 } })
    loop = plant('hot_water')
    assert_equal(%w[PumpVariableSpeed BoilerHotWater], supply(loop))
    assert_equal(loop.supplyInletNode.handle, @model.getPumpVariableSpeeds.find { |pump| pump.plantLoop.get.handle == loop.handle }.inletModelObject.get.handle)
  end

  def test_replace_in_the_air_stream
    vav
    order = supply(air_loop)
    fan = @model.getFanVariableVolumes.first
    managers = air_loop.supplyOutletNode.setpointManagers.size
    retrofit({ operation: 'replace', select: { what: 'component', role: 'cooling_coil', of: { what: 'air_loop' } }, with: { obj_type: 'CoilCoolingDXTwoSpeed', name: 'DX' } },
             { operation: 'replace', select: { what: 'component', role: 'fan', of: { what: 'air_loop' } }, with: { obj_type: 'FanVariableVolume' } },
             { operation: 'remove', select: { what: 'plant_loop', role: %w[chilled_water condenser_water] } })
    assert_equal(order.map { |type| type == 'CoilCoolingWater' ? 'CoilCoolingDXTwoSpeed' : type }, supply(air_loop))
    assert_equal(managers, air_loop.supplyOutletNode.setpointManagers.size)
    refute_equal(fan.handle, @model.getFanVariableVolumes.first.handle)
    assert_equal(['Hot Water Loop'], names(@model.getPlantLoops))
  end

  # a manager on the outlet of what is replaced would be lost with the node it is on
  def test_setpoint_manager_on_the_outlet_of_a_replaced_coil
    vav
    coil = select({ what: 'component', role: 'cooling_coil', of: { what: 'air_loop' } }).first
    manager = OpenStudio::Model::SetpointManagerScheduled.new(@model, OpenStudio::Model::ScheduleRuleset.new(@model, 13.0))
    manager.setName('Coil Leaving')
    manager.addToNode(coil.airOutletModelObject.get.to_Node.get)
    retrofit({ operation: 'replace', select: { what: 'component', role: 'cooling_coil', of: { what: 'air_loop' } }, with: { obj_type: 'CoilCoolingWater', name: 'New', plant_loop_name: { role: 'chilled_water' } } })
    node = @model.getSetpointManagerScheduledByName('Coil Leaving').get.setpointNode.get
    assert_equal(node.handle, @model.getCoilCoolingWaterByName('New').get.airOutletModelObject.get.handle)
    assert_equal(1, @model.getSetpointManagerScheduleds.count { |spm| spm.nameString.start_with?('Coil Leaving') })
  end

  def test_replace_the_coil_in_each_unit_by_role_of_the_loop
    model_with('PSZ-AC', 'Electricity')
    spec = { plant_loop_info: [{ name: 'New HW', role: 'hot_water', design_info: { loop_type: 'Heating', supply_temp_f: 120.0, temp_delta_r: 20.0 },
                                 supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'New HW Pump' }],
                                 supply_branches: [[{ obj_type: 'DistrictHeatingWater', name: 'New HW Source' }]] }] }
    retrofit({ operation: 'replace', select: { what: 'component', role: 'heating_coil', of: { what: 'air_loop', role: 'single_zone_packaged' } },
               with: { obj_type: 'CoilHeatingWater', name: 'HW Coil', plant_loop_name: 'New HW' } }, **spec)
    assert_equal(4, @model.getCoilHeatingWaters.size)
    loops = names(@model.getAirLoopHVACs)
    assert_equal(loops.map { |name| "HW Coil - #{name}" }.sort, names(@model.getCoilHeatingWaters))
    @model.getAirLoopHVACUnitarySystems.each { |unit| assert(unit.heatingCoil.get.to_CoilHeatingWater.is_initialized) }
    assert_equal(4, HVAC::RetrofitBuilder.loads(plant('hot_water')).size)
  end

  # a whole packaged unit: what is on the supply side of each loop, for one heat pump unit
  def test_replace_each_rooftop_unit
    model_with('PSZ-AC')
    retrofit({ operation: 'replace', select: { what: 'component', role: 'unitary_system', of: { what: 'air_loop', role: 'single_zone_packaged' } },
               with: { obj_type: 'AirLoopHVACUnitarySystem', name: 'Heat Pump',
                       components: [{ obj_type: 'FanOnOff', name: 'HP Fan' }, { obj_type: 'CoilCoolingDXSingleSpeed', name: 'HP Clg' },
                                    { obj_type: 'CoilHeatingDXSingleSpeed', name: 'HP Htg' }, { obj_type: 'CoilHeatingElectric', name: 'HP Sup' }] } })
    units = @model.getAirLoopHVACUnitarySystems
    assert_equal(4, units.size)
    assert_empty(@model.getCoilHeatingGass)
    units.each do |unit|
      air_loop = unit.airLoopHVAC.get
      assert_equal("Heat Pump - #{air_loop.nameString}", unit.nameString)
      assert_equal(air_loop.thermalZones.first.handle, unit.controllingZoneorThermostatLocation.get.handle)
      assert(unit.supplementalHeatingCoil.get.to_CoilHeatingElectric.is_initialized)
    end
  end

  # a new unit around the heating coil and the fan of the old one
  def test_replace_a_unit_and_keep_its_parts
    model_with('PSZ-AC', 'DistrictHeatingWater')
    units = select({ what: 'component', role: 'unitary_system' }).map { |unit| ROLES.concrete(unit) }
    kept = units.to_h { |unit| [unit.airLoopHVAC.get.nameString, [unit.heatingCoil.get, unit.supplyFan.get].map(&:to_s)] }
    gone = units.flat_map { |unit| [unit, unit.coolingCoil.get, unit.supplementalHeatingCoil.get].map(&:handle) }
    replace = { operation: 'replace', select: { what: 'component', role: 'unitary_system' }, keep: %w[heating_coil supply_fan],
                with: { obj_type: 'AirLoopHVACUnitarySystem', name: 'New Unit',
                        components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'New Clg' }, { obj_type: 'CoilHeatingElectric', name: 'New Backup', role: 'supplemental' }] } }
    context = retrofit(replace)
    new_units = @model.getAirLoopHVACUnitarySystems
    assert_equal(4, new_units.size)
    new_units.each do |unit|
      air_loop = unit.airLoopHVAC.get.nameString
      assert_equal(kept[air_loop], [unit.heatingCoil.get, unit.supplyFan.get].map(&:to_s), 'the parts are the same objects, with the same settings')
      assert_equal(["New Clg - #{air_loop}", "New Backup - #{air_loop}"], [unit.coolingCoil.get, unit.supplementalHeatingCoil.get].map(&:nameString))
      [unit.heatingCoil.get, unit.supplyFan.get].each { |part| assert_equal(unit.handle, part.containingHVACComponent.get.handle) }
    end
    gone.each { |handle| assert(@model.getObject(handle).empty?) }
    assert_equal(4, @model.getCoilHeatingWaters.size)
    assert_equal(names(@model.getCoilHeatingWaters), names(HVAC::RetrofitBuilder.loads(plant('hot_water'))), 'the coils are on the plant loop once')
    assert_equal(4, context.retrofits.first[:removed].size)

    { replace.merge(keep: %w[pump]) => 'keep is a list of cooling_coil, heating_coil',
      replace.merge(keep: []) => 'keep is a list of',
      replace.merge(keep: %w[cooling_coil]) => "keeps the old unit's cooling coil and has one of its own",
      replace.merge(with: [replace[:with], { obj_type: 'FanConstantVolume', name: 'Booster' }]) => 'one unit takes the place',
      replace.merge(with: { obj_type: 'FanConstantVolume', name: 'Fan Alone' }) => 'a FanConstantVolume has no heating coil that can be moved',
      replace.merge(select: { what: 'component', role: 'heating_coil' }, with: { obj_type: 'CoilHeatingElectric', name: 'New' }) => 'keep is for a unit on an air stream',
      { operation: 'remove', select: replace[:select], keep: %w[heating_coil] } => "'keep' is not a key of remove" }.each do |entry, message|
      # not strict, where the schema refuses some of these first, if json_schemer is installed
      assert_includes(refused(entry, strict: false), message)
    end
    @model.getAirLoopHVACUnitarySystems.each(&:resetSupplyFan)
    assert_includes(refused(replace), 'has no supply fan to keep')
  end

  # the air flow ratios of a unit are worked out from the coils in its components
  def test_a_multispeed_coil_is_kept_by_a_unit_without_a_multispeed_performance
    model_with('PSZ-AC', zones: 1)
    multispeed = OpenStudio::Model::CoilHeatingDXMultiSpeed.new(@model)
    @model.getAirLoopHVACUnitarySystems.first.setHeatingCoil(multispeed)
    stage = { capacity_w: 10_000.0, flow_m3s: 0.5, cop: 4.0, shr: 0.7 }
    unit = { obj_type: 'AirLoopHVACUnitarySystem', name: 'New Unit', operating_airflows: { cooling_m3s: 0.5, heating_m3s: 0.5, no_load_m3s: 0.2 },
             components: [{ obj_type: 'FanOnOff', name: 'New Fan' }, { obj_type: 'CoilCoolingDXMultiSpeed', name: 'New Clg', stages: [stage] }] }
    replace = { operation: 'replace', select: { what: 'component', role: 'unitary_system' }, keep: %w[heating_coil], with: unit }
    assert_includes(refused(replace.merge(with: unit.merge(multispeed_performance: {}))), 'cannot keep the multispeed coil')
    retrofit(replace)
    assert_equal(multispeed.handle, @model.getAirLoopHVACUnitarySystems.first.heatingCoil.get.handle)
  end

  def test_replace_all_on_a_loop_with_one_unit
    @model = zones_model
    context = HVAC.apply_hvac(@model, {
                                air_system_info: [{ name: 'RTU', zone_group: 'Office', oa_control: { ventilation: { min_oa_flow_cfm: 100.0 } },
                                                    supply_components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'DX' }, { obj_type: 'CoilHeatingGas', name: 'Gas' }, { obj_type: 'FanConstantVolume', name: 'Fan' }],
                                                    controls: [{ spm_type: 'SingleZoneReheat', control_zone_name: { zone_group: 'Office' } }] }],
                                zone_info: [{ zone_group: 'Office', air_loop_name: 'RTU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat', name: 'Diffuser' } }]
                              })
    refute_nil(context)
    retrofit({ operation: 'replace', select: { what: 'component', role: %w[fan heating_coil cooling_coil], of: { what: 'air_loop', role: 'single_zone_packaged' } }, one_per: 'loop',
               with: { obj_type: 'AirLoopHVACUnitarySystem', name: 'Heat Pump',
                       components: [{ obj_type: 'FanOnOff', name: 'HP Fan' }, { obj_type: 'CoilCoolingDXSingleSpeed', name: 'HP Clg' }, { obj_type: 'CoilHeatingDXSingleSpeed', name: 'HP Htg' }] } })
    assert_equal(2, @model.getAirLoopHVACUnitarySystems.size)
    @model.getAirLoopHVACs.each do |loop|
      assert_equal(['AirLoopHVACUnitarySystem'], supply(loop))
      unit = loop.supplyComponents.find { |component| component.to_AirLoopHVACUnitarySystem.is_initialized }.to_AirLoopHVACUnitarySystem.get
      assert_equal(loop.thermalZones.first.handle, unit.controllingZoneorThermostatLocation.get.handle, 'each is controlled from its own zone')
      assert_equal("Heat Pump - #{loop.nameString}", unit.nameString)
    end
    assert_empty(@model.getCoilHeatingGass)
  end

  def test_replace_terminals_and_the_coils_in_them
    vav
    retrofit({ operation: 'replace', select: { what: 'component', role: 'heating_coil', of: { what: 'zone', zone_group: 'Retail' } }, with: { obj_type: 'CoilHeatingElectric', name: 'Electric Reheat' } })
    assert_equal(['Electric Reheat - Zone 3', 'Electric Reheat - Zone 4'], names(@model.getCoilHeatingElectrics))
    assert_equal(3, @model.getCoilHeatingWaters.size)
    retrofit({ operation: 'replace', select: { what: 'component', role: 'air_terminal', of: { what: 'zone', zone_group: 'Retail' } }, with: { air_terminal_type: 'AirTerminalSingleDuctVAVNoReheat', name: 'Cooling Only' } })
    assert_equal(['Cooling Only - Zone 3', 'Cooling Only - Zone 4'], names(@model.getAirTerminalSingleDuctVAVNoReheats))
    assert_empty(@model.getCoilHeatingElectrics)
    assert_equal(4, air_loop.thermalZones.size)
    @model.getThermalZones.each { |zone| assert_equal(1, zone.equipment.size) }
  end

  def test_replace_zone_equipment_keeps_its_rank
    model_with('Fan Coil with DOAS')
    retrofit({ operation: 'replace', select: { what: 'component', role: 'zone_equipment' },
               with: { obj_type: 'ZoneHVACFourPipeFanCoil', name: 'New FCU', hot_water_loop_name: { role: 'hot_water' }, chilled_water_loop_name: { role: 'chilled_water' } } })
    @model.getThermalZones.each do |zone|
      assert_equal(["New FCU - #{zone.nameString}"], names(zone.equipmentInCoolingOrder.select { |equipment| equipment.to_ZoneHVACFourPipeFanCoil.is_initialized }))
      assert_equal([true, false], zone.equipmentInCoolingOrder.map { |equipment| ROLES.type(equipment).start_with?('AirTerminal') })
      assert_equal([true, false], zone.equipmentInHeatingOrder.map { |equipment| ROLES.type(equipment).start_with?('AirTerminal') })
    end
    assert_equal(5, HVAC::RetrofitBuilder.loads(plant('hot_water')).size)
  end

  # what a loop's operation scheme does not list never runs
  def test_replacement_is_offered_where_the_old_one_was
    @model = zones_model
    HVAC.apply_hvac(@model, { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating', supply_temp_f: 180.0, temp_delta_r: 20.0 },
                                                  supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'B-1' }], [{ obj_type: 'BoilerHotWater', name: 'B-2' }]],
                                                  operation_schemes: [{ type: 'heating_load', ranges: [{ upper_limit_btuh: 100_000.0, equipment: ['B-1'] }, { equipment: %w[B-1 B-2] }] }] }] })
    retrofit({ operation: 'replace', select: { what: 'component', name: 'B-1' }, with: { obj_type: 'DistrictHeatingWater', name: 'DH' } })
    scheme = @model.getPlantLoops.first.plantEquipmentOperationHeatingLoad.get
    assert_equal([%w[DH], %w[B-2 DH]], scheme.loadRangeUpperLimits.sort.map { |limit| names(scheme.equipment(limit)) })
  end

  # ---- add_to ----

  def test_add_to_an_air_loop
    vav
    retrofit({ operation: 'add_to', select: { what: 'air_loop', role: 'multizone_central_vav' }, oa_components: [{ obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'ERV' }] },
             { operation: 'add_to', select: { what: 'air_loop' }, before: { role: 'cooling_coil' }, supply_components: [{ obj_type: 'CoilHeatingElectric', name: 'Preheat 1' }, { obj_type: 'CoilHeatingElectric', name: 'Preheat 2' }] },
             { operation: 'add_to', select: { what: 'air_loop' }, after: { role: 'cooling_coil' }, supply_components: [{ obj_type: 'CoilHeatingElectric', name: 'Reheat 1' }, { obj_type: 'CoilHeatingElectric', name: 'Reheat 2' }] })
    assert(HVAC.air_loop_hvac_energy_recovery?(air_loop))
    order = air_loop.supplyComponents.map(&:nameString)
    placed = ['Preheat 1', 'Preheat 2', @model.getCoilCoolingWaters.first.nameString, 'Reheat 1', 'Reheat 2']
    assert_equal(placed, order & placed)
  end

  def test_add_to_a_plant_loop_and_a_zone
    vav
    context = retrofit({ operation: 'add_to', select: HOT_WATER, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Standby' }]] },
                       { operation: 'add_to', select: { what: 'zone', zone_group: 'Office' }, zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'Perimeter', hot_water_loop_name: { role: 'hot_water' } }] })
    assert_equal(2, @model.getBoilerHotWaters.size)
    assert_equal(['Perimeter - Zone 1', 'Perimeter - Zone 2'], names(@model.getZoneHVACBaseboardConvectiveWaters))
    assert_equal(['Perimeter - Zone 1', 'Perimeter - Zone 2'], context.retrofits.last[:added].grep(/\APerimeter - Zone \d\z/))
    assert_equal(['Standby'], context.retrofits.first[:added])
  end

  # the supply equipment of a loop in series with a component, in the direction of flow
  def branch_of(component)
    up = ->(part) { part.inletModelObject.get.to_Node.get.inletModelObject.get }
    down = ->(part) { part.outletModelObject.get.to_Node.get.outletModelObject.get }
    parts = { up => [], down => [] }
    parts.each do |step, found|
      part = component
      found << part while (part = concrete_exchanger(step.call(part)))
    end
    (parts[up].reverse + [component] + parts[down]).map(&:nameString)
  end

  def concrete_exchanger(part)
    exchanger = part.to_HeatExchangerFluidToFluid
    return nil if exchanger.empty?

    # with the ports of its supply side
    exchanger = exchanger.get
    Struct.new(:inletModelObject, :outletModelObject, :nameString).new(exchanger.supplyInletModelObject, exchanger.supplyOutletModelObject, exchanger.nameString)
  end

  def test_add_to_the_branch_of_a_component_of_a_plant_loop
    vav
    exchanger = ->(name) { { obj_type: 'HeatExchangerFluidToFluid', name: name, plant_loop_name: 'Heat Pump Loop', hx_mode_type: 'Ideal', control_type: 'UncontrolledOn' } }
    hot = plant('hot_water')
    branches = hot.supplySplitter.outletModelObjects.size
    context = retrofit({ operation: 'add_to', select: HOT_WATER, before: { role: 'boiler' }, supply_components: [exchanger.call('Preheat 1'), exchanger.call('Preheat 2')] },
                       { operation: 'add_to', select: HOT_WATER, after: { role: 'boiler' }, supply_components: [exchanger.call('Reheat 1'), exchanger.call('Reheat 2')] },
                       plant_loop_info: [{ name: 'Heat Pump Loop', role: 'intermediate', design_info: { loop_type: 'Heating', supply_temp_c: 60.0 },
                                           supply_branches: [[{ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'Heat Pump 1', condenser_type: 'AirSource' }]] }])
    assert_equal(['Preheat 1', 'Preheat 2', @model.getBoilerHotWaters.first.nameString, 'Reheat 1', 'Reheat 2'], branch_of(@model.getBoilerHotWaters.first))
    assert_equal(branches, hot.supplySplitter.outletModelObjects.size, 'no branch of its own')
    assert_equal([['Preheat 1', 'Preheat 2'], ['Reheat 1', 'Reheat 2']], context.retrofits.map { |done| done[:added] })
    @model.getHeatExchangerFluidToFluids.each do |added|
      assert_equal(hot.handle, added.plantLoop.get.handle)
      assert_equal('Heat Pump Loop', added.secondaryPlantLoop.get.nameString)
    end
  end

  def test_add_beside_a_component_of_a_plant_loop_is_refused_where_it_has_no_place
    vav
    add = ->(**keys) { { operation: 'add_to', select: HOT_WATER, supply_components: [{ obj_type: 'BoilerHotWater', name: 'Second' }] }.merge(keys) }
    { add.call => /supply_components on a plant loop needs before or after/,
      add.call(before: { role: 'boiler' }, after: { role: 'boiler' }) => /gives both before and after/,
      add.call(before: { role: 'boiler' }).reject { |key, _| key == :supply_components }.merge(supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Second' }]]) => /before places supply_components$/,
      # a coil of the demand side, and a chiller that is on another loop
      add.call(before: { role: 'heating_coil' }) => /has no such component on its supply side/,
      add.call(before: { role: 'chiller' }) => /has no such component on its supply side/ }.each do |operation, message|
      # not strict, where the schema refuses some of these first, if json_schemer is installed
      error = assert_raises(ArgumentError) { retrofit(operation, strict: false) }
      assert_match(message, error.message)
    end
    retrofit({ operation: 'add_to', select: HOT_WATER, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Second' }]] })
    assert_match(/before selects 2 components of plant loop/, assert_raises(ArgumentError) { retrofit(add.call(before: { role: 'boiler' })) }.message)
  end

  # A loop with an operation scheme runs what the scheme lists, and nothing that is added beside it, but for what runs by itself:
  # a pipe, and a heat exchanger with a control of its own.
  def test_add_to_a_plant_loop_with_an_operation_scheme_warns_of_what_needs_the_scheme
    exchanger = ->(control) { { obj_type: 'HeatExchangerFluidToFluid', name: 'Added', plant_loop_name: 'Source Loop', control_type: control } }
    boiler = { obj_type: 'BoilerHotWater', name: 'Added' }
    { boiler => true, exchanger.call('OperationSchemeModulated') => true, exchanger.call('OperationSchemeOnOff') => true, exchanger.call('UncontrolledOn') => false,
      exchanger.call('HeatingSetpointModulated') => false, { obj_type: 'PipeAdiabatic', name: 'Added' } => false }.each do |component, warned|
      { supply_components: { before: { role: 'boiler' }, supply_components: [component] }, supply_branches: { supply_branches: [[component]] } }.each do |key, place|
        vav
        plant('hot_water').setPlantEquipmentOperationHeatingLoad(OpenStudio::Model::PlantEquipmentOperationHeatingLoad.new(@model))
        source = { name: 'Source Loop', role: 'intermediate', design_info: { loop_type: 'Heating' } }
        context = retrofit({ operation: 'add_to', select: HOT_WATER, **place }, strict: false, plant_loop_info: [source])
        found = context.messages.select { |message| message[:message].include?('never runs') }.map { |message| message[:message] }
        assert_equal(warned ? 1 : 0, found.size, "#{component} as #{key}: #{found}")
        assert_includes(found.first, "and Added (#{key}) is not in it, so it never runs") if warned
      end
    end
  end

  # ---- existing loops by selector ----

  def test_change_the_loops_a_selector_selects
    model_with('PSZ-AC')
    HVAC.apply_hvac(@model, { air_system_info: [{ existing: true, select: { role: 'single_zone_packaged' }, design_info: { des_heat_sat_f: 105.0 } },
                                                { existing: true, select: { role: 'doas' }, optional: true, design_info: { des_heat_sat_f: 70.0 } }] }, strict: true)
    assert_equal([40.56], @model.getAirLoopHVACs.map { |loop| loop.sizingSystem.centralHeatingDesignSupplyAirTemperature.round(2) }.uniq)

    vav
    pump = select({ what: 'component', role: 'pump', of: HOT_WATER }).first
    pump.setRatedFlowRate(0.01)
    coil = select({ what: 'component', role: 'heating_coil', of: { what: 'zone', name: 'Zone 1' } }).first
    coil.setMaximumWaterFlowRate(0.001)
    coil.setUFactorTimesAreaValue(100.0)
    boiler = select(BOILERS).first
    boiler.setNominalCapacity(50_000.0)
    HVAC.apply_hvac(@model, { schedules: [{ name: 'Low HW', value_f: 120.0, type_limits: 'Temperature' }],
                              plant_loop_info: [{ existing: true, select: { role: 'hot_water' }, autosize_flows: true, design_info: { supply_temp_f: 120.0 },
                                                  controls: [{ spm_type: 'Scheduled', name: 'Low HW Setpoint', spm_sch_name: 'Low HW' }] }] }, strict: true)
    assert_equal(['Low HW Setpoint'], names(plant('hot_water').supplyOutletNode.setpointManagers))
    assert_in_delta(48.89, plant('hot_water').sizingPlant.designLoopExitTemperature, 0.01)
    assert(pump.isRatedFlowRateAutosized)
    assert(coil.isMaximumWaterFlowRateAutosized)
    assert(coil.isUFactorTimesAreaValueAutosized)
    refute(boiler.isNominalCapacityAutosized)
    assert(plant('hot_water').isPlantLoopVolumeAutocalculated)
  end

  def test_autosize_an_air_loop_resets_the_fractions_of_its_terminals
    vav
    loop = @model.getAirLoopHVACs.first
    terminals = loop.demandComponents.map(&:to_AirTerminalSingleDuctVAVReheat).select(&:is_initialized).map(&:get)
    terminals.each do |terminal|
      terminal.setConstantMinimumAirFlowFraction(0.3)
      terminal.setMaximumFlowFractionDuringReheat(0.5)
    end
    controller = loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir
    controller.setMinimumOutdoorAirFlowRate(0.2)
    @model.getFanVariableVolumes.each { |fan| fan.setMaximumFlowRate(1.1) }
    @model.getCoilHeatingGass.each { |coil| coil.setNominalCapacity(5000.0) }
    HVAC.apply_hvac(@model, { air_system_info: [{ existing: true, name: loop.nameString, autosize: true }] }, strict: true)
    refute_empty(terminals)
    assert(terminals.all?(&:isConstantMinimumAirFlowFractionAutosized))
    assert(terminals.all?(&:isMaximumFlowFractionDuringReheatAutosized))
    # what is on the supply side stays
    assert_in_delta(0.2, controller.minimumOutdoorAirFlowRate.get)
    assert(@model.getFanVariableVolumes.all? { |fan| fan.maximumFlowRate.is_initialized })
    assert(@model.getCoilHeatingGass.all? { |coil| coil.nominalCapacity.is_initialized })
  end

  def test_autosize_an_air_loop
    model_with('PSZ-AC', zones: 1)
    loop = @model.getAirLoopHVACs.first
    sizing = loop.sizingSystem
    terminal = @model.getAirTerminalSingleDuctConstantVolumeNoReheats.first
    fan = @model.getFanOnOffs.first || @model.getFanConstantVolumes.first
    fan.setMaximumFlowRate(1.1)
    size = lambda do
      loop.setDesignSupplyAirFlowRate(1.1)
      sizing.setDesignOutdoorAirFlowRate(0.2)
      sizing.setCoolingDesignCapacity(9000.0)
      sizing.setHeatingDesignCapacity(8000.0)
      terminal.setMaximumAirFlowRate(1.1)
    end
    entry = { existing: true, name: loop.nameString }
    # a flow an earlier spec stated is no longer one to keep
    HVAC.apply_hvac(@model, { air_system_info: [entry.merge(design_info: { des_supply_airflow_m3s: 1.3 })] }, strict: true)
    size.call
    HVAC.apply_hvac(@model, { air_system_info: [entry.merge(design_info: { des_cool_sat_c: 13.0 })] }, strict: true)
    refute(loop.isDesignSupplyAirFlowRateAutosized || sizing.isCoolingDesignCapacityAutosized || terminal.isMaximumAirFlowRateAutosized)
    HVAC.apply_hvac(@model, { air_system_info: [entry.merge(autosize: true)] }, strict: true)
    assert(loop.isDesignSupplyAirFlowRateAutosized && sizing.isDesignOutdoorAirFlowRateAutosized)
    assert(sizing.isCoolingDesignCapacityAutosized && sizing.isHeatingDesignCapacityAutosized)
    assert(terminal.isMaximumAirFlowRateAutosized)
    assert_in_delta(1.1, fan.maximumFlowRate.get)
    refute_includes(HVAC::StatedValues.of(loop).keys, 'setDesignSupplyAirFlowRate')

    size.call
    HVAC.apply_hvac(@model, { air_system_info: [entry.merge(autosize: true, design_info: { des_outdoor_airflow_m3s: 0.3 })] }, strict: true)
    assert(loop.isDesignSupplyAirFlowRateAutosized)
    assert_in_delta(0.3, sizing.designOutdoorAirFlowRate.get)
    skip('json_schemer is not installed') if HVAC::Validation.schema_errors({}).nil?
    refute_empty(HVAC::Validation.schema_errors({ air_system_info: [{ name: 'New', supply_components: [], autosize: true }] }))
  end

  def test_change_a_heat_exchanger
    model_with('PSZ-AC', zones: 1)
    exchanger = { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'Wheel', hx_type: 'Rotary', sens_eff_heat_100: 0.7, lat_eff_heat_100: 0.6,
                  sens_eff_cool_100: 0.7, lat_eff_cool_100: 0.6, threshold_temp_c: -10.0 }
    retrofit({ operation: 'add_to', select: { what: 'air_loop' }, oa_components: [exchanger] })
    wheel = @model.getHeatExchangerAirToAirSensibleAndLatents.first
    before = wheel.to_s.lines
    wheels = { what: 'component', role: 'energy_recovery' }
    retrofit(change(wheels, { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', nom_elec_power_w: 321.0, hx_type: 'Plate' }))
    changed = before.zip(wheel.to_s.lines).reject { |old, new| old == new }.map { |_, new| new[/!- ([\w ]+)/, 1] }
    assert_equal(['Nominal Electric Power ', 'Heat Exchanger Type'], changed)
    assert_in_delta(321.0, wheel.nominalElectricPower)
    effectiveness = change(wheels, { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', sens_eff_heat_100: 0.8 })
    assert_match(/'sens_eff_heat_100' of a HeatExchangerAirToAirSensibleAndLatent cannot be changed in place/, refused(effectiveness, strict: false))
    # nor can the curves of effectiveness over air flow
    curve = { type: 'Linear', coefficients: [1.2, -0.2], min_x: 0.0, max_x: 1.0 }
    curves = %i[sens_eff_heat_ff lat_eff_heat_ff sens_eff_cool_ff lat_eff_cool_ff].map do |key|
      change(wheels, { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', key => curve })
    end
    curves.each { |spec| assert_match(/'\w+_ff' of a HeatExchangerAirToAirSensibleAndLatent cannot be changed in place/, refused(spec, strict: false)) }
    skip('json_schemer is not installed') if HVAC::Validation.schema_errors({}).nil?
    [effectiveness, *curves].each { |spec| refute_empty(HVAC::Validation.schema_errors({ retrofit_info: [spec] })) }
    assert_empty(HVAC::Validation.schema_errors({ retrofit_info: [change(wheels, { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', nom_elec_power_w: 1.0 })] }))
  end

  # a node can have a manager for each control variable, and controls give all of them again
  def test_change_several_setpoint_managers_of_a_loop
    vav
    HVAC.apply_hvac(@model, { schedules: [{ name: 'Low HW', value_f: 120.0, type_limits: 'Temperature' }],
                              plant_loop_info: [{ existing: true, select: { role: 'hot_water' },
                                                  controls: [{ spm_type: 'Scheduled', name: 'Setpoint', spm_sch_name: 'Low HW' },
                                                             { spm_type: 'Scheduled', name: 'Limit', spm_sch_name: 'Low HW', ctrl_var: 'MaximumTemperature' },
                                                             { spm_type: 'Scheduled', name: 'Floor', spm_temp_f: 100.0, ctrl_var: 'MinimumTemperature' }] }] }, strict: true)
    managers = plant('hot_water').supplyOutletNode.setpointManagers.to_h { |manager| [manager.nameString, manager.to_SetpointManagerScheduled.get.controlVariable] }
    assert_equal({ 'Setpoint' => 'Temperature', 'Limit' => 'MaximumTemperature', 'Floor' => 'MinimumTemperature' }, managers)
  end

  # ---- the hydronic ground source heat pump example ----

  EXAMPLE = File.expand_path('../../../../lib/openstudio-standards/hvac/creator/examples/retrofit/hydronic_gshp.json', __dir__).freeze

  def assert_joined(exchanger, source, load)
    exchanger = @model.getHeatExchangerFluidToFluidByName(exchanger).get
    assert_equal(load, exchanger.plantLoop.get.nameString)
    assert_equal(source, exchanger.secondaryPlantLoop.get.nameString)
  end

  # by role, whatever the loops are called, and whichever kind of chiller there is
  def test_hydronic_gshp_example
    vav
    plant('hot_water').setName('HHW')
    plant('chilled_water').setName('CHW')
    plant('condenser_water').setName('Tower Water')
    context = HVAC.apply_hvac(@model, JSON.parse(File.read(EXAMPLE)), strict: true)
    assert_empty(@model.getBoilerHotWaters)
    assert_empty(@model.getChillerElectricEIRs)
    assert_equal(['CHW', 'Ground Loop', 'HHW', 'Heat Pump Cooling Loop', 'Heat Pump Heating Loop', 'Heat Pump Source Loop'], names(@model.getPlantLoops))
    assert_equal('CHW', plant('chilled_water').nameString)
    assert_equal('HHW', plant('hot_water').nameString)
    assert_joined('Ground Loop Heat Exchanger', 'Ground Loop', 'Heat Pump Source Loop')
    assert_joined('Heating Heat Exchanger', 'Heat Pump Heating Loop', 'HHW')
    assert_joined('Cooling Heat Exchanger', 'Heat Pump Cooling Loop', 'CHW')
    heat_pumps = @model.getHeatPumpPlantLoopEIRHeatings.to_a + @model.getHeatPumpPlantLoopEIRCoolings.to_a
    assert_equal(['WaterSource'], heat_pumps.map(&:condenserType).uniq)
    assert_equal(['Heat Pump Source Loop'], heat_pumps.map { |heat_pump| heat_pump.secondaryPlantLoop.get.nameString }.uniq)
    # every source that nothing controls has the whole flow of its loop
    assert_empty(@model.getPlantLoopByName('Ground Loop').get.supplyComponents.select { |component| component.to_PipeAdiabatic.is_initialized })
    assert_equal(%w[replace replace remove], context.retrofits.map { |record| record[:operation] })
    assert_equal(['Tower Water'], context.retrofits.last[:removed])
  end

  # once the loads of an annual run have sized it, the borefield takes the place of what stood in for it
  def test_ground_heat_exchanger_takes_the_place_of_a_temperature_source
    vav
    HVAC.apply_hvac(@model, JSON.parse(File.read(EXAMPLE)), strict: true)
    HVAC.apply_hvac(@model, { retrofit_info: [{ operation: 'replace', select: { what: 'component', name: 'Ground Heat Exchanger Placeholder' },
                                                with: { obj_type: 'GroundHeatExchangerVertical', name: 'Borefield', num_boreholes: 24 } }] }, strict: true)
    ground_loop = @model.getPlantLoopByName('Ground Loop').get
    assert_empty(@model.getPlantComponentTemperatureSources)
    assert_equal(['Borefield', 'Ground Loop Pump'], names(ground_loop.supplyComponents.reject { |component| component.iddObject.name.match?(/Node|Connector/) }))
    assert_equal(['PropyleneGlycol', 20], [ground_loop.fluidType, ground_loop.glycolConcentration])
  end

  def test_ground_heat_exchanger_added_to_a_main_leaves_the_fluid
    %i[supply_inlet_components supply_outlet_components].each do |place|
      @model = OpenStudio::Model::Model.new
      loop = OpenStudio::Model::PlantLoop.new(@model)
      loop.setName('Ground Loop')
      loop.setFluidType('PropyleneGlycol')
      loop.setGlycolConcentration(20)
      HVAC.apply_hvac(@model, { retrofit_info: [{ operation: 'add_to', select: { what: 'plant_loop', name: 'Ground Loop' },
                                                  place => [{ obj_type: 'GroundHeatExchangerVertical', name: 'Borefield' }] }] }, strict: true)
      assert_equal(1, @model.getGroundHeatExchangerVerticals.count { |ghx| ghx.plantLoop.is_initialized })
      assert_equal(['PropyleneGlycol', 20], [loop.fluidType, loop.glycolConcentration], place)
    end
  end

  def test_ground_heat_exchanger_added_beside_a_component_leaves_the_fluid
    %i[before after].each do |side|
      @model = OpenStudio::Model::Model.new
      loop = OpenStudio::Model::PlantLoop.new(@model)
      loop.setName('Ground Loop')
      boiler = OpenStudio::Model::BoilerHotWater.new(@model)
      loop.addSupplyBranchForComponent(boiler)
      # after the boiler, which makes it water too
      loop.setFluidType('PropyleneGlycol')
      loop.setGlycolConcentration(20)
      HVAC.apply_hvac(@model, { retrofit_info: [{ operation: 'add_to', select: { what: 'plant_loop', name: 'Ground Loop' }, side => { name: boiler.nameString },
                                                  supply_components: [{ obj_type: 'GroundHeatExchangerVertical', name: 'Borefield' }] }] }, strict: true)
      assert_equal(1, @model.getGroundHeatExchangerVerticals.count { |ghx| ghx.plantLoop.is_initialized })
      assert_equal(['PropyleneGlycol', 20], [loop.fluidType, loop.glycolConcentration], side)
    end
  end

  # Two heat pumps, each with a pump of its own on the source loop
  def heat_pumps_with_pumps
    heat_pump = lambda do |number|
      { obj_type: 'HeatPumpPlantLoopEIRHeating', name: "HP #{number}", condenser_type: 'WaterSource', condenser_loop_name: 'Source',
        condenser_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: "HP #{number} Pump" }] }
    end
    HVAC.apply_hvac(@model, { plant_loop_info: [{ name: 'Source', design_info: { loop_type: 'Condenser' } },
                                                { name: 'Load', design_info: { loop_type: 'Heating' }, supply_branches: [[heat_pump.call(1)], [heat_pump.call(2)]] }] }, strict: true)
  end

  def source_loop_equipment
    names(@model.getPlantLoopByName('Source').get.demandComponents.reject { |component| component.iddObject.name.match?(/Node|Connector|Pipe/) })
  end

  def test_the_pump_of_a_heat_pump_goes_with_it
    one = { what: 'component', name: 'HP 1' }
    { { operation: 'remove', select: one } => ['HP 2', 'HP 2 Pump'],
      { operation: 'replace', select: one, with: { obj_type: 'BoilerHotWater', name: 'New' } } => ['HP 2', 'HP 2 Pump'],
      { operation: 'remove', select: { what: 'plant_loop', name: 'Load' } } => [] }.each do |operation, left|
      @model = OpenStudio::Model::Model.new
      heat_pumps_with_pumps
      branches = @model.getPlantLoopByName('Source').get.demandSplitter.outletModelObjects.size
      context = HVAC.apply_hvac(@model, { retrofit_info: [operation] }, strict: true)
      assert_equal(left, source_loop_equipment, operation)
      assert_equal(left.size / 2, @model.getPumpVariableSpeeds.size)
      assert_equal(branches - (left.empty? ? 2 : 1), @model.getPlantLoopByName('Source').get.demandSplitter.outletModelObjects.size)
      assert_includes(context.retrofits.first[:removed], 'HP 1 Pump')
    end
  end

  def test_a_pump_that_stays_without_its_heat_pump_is_reported
    @model = OpenStudio::Model::Model.new
    heat_pumps_with_pumps
    heat_pump = @model.getHeatPumpPlantLoopEIRHeatingByName('HP 1').get
    pipe = OpenStudio::Model::PipeAdiabatic.new(@model)
    pipe.setName('Extra Pipe')
    pipe.addToNode(heat_pump.demandOutletModelObject.get.to_Node.get)
    operation = { retrofit_info: [{ operation: 'remove', select: { what: 'component', name: 'HP 1' } }] }
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model.clone(true).to_Model, operation, strict: true) }
    assert_includes(error.message, "'HP 1 Pump' on the branch of 'HP 1' of plant loop 'Source' stays there with 'Extra Pipe'")
    # with a coil on the branch the pump still has a use
    coil = OpenStudio::Model::CoilHeatingWater.new(@model)
    coil.addToNode(heat_pump.demandOutletModelObject.get.to_Node.get)
    HVAC.apply_hvac(@model, operation, strict: true)
    assert_equal(['HP 1 Pump', 'HP 2', 'HP 2 Pump', coil.nameString].sort, source_loop_equipment)
  end

  def test_hydronic_gshp_example_without_a_chiller
    model_with('PVAV Reheat', 'NaturalGas', 'NaturalGas')
    context = HVAC.apply_hvac(@model, JSON.parse(File.read(EXAMPLE)), strict: true)
    assert_empty(@model.getBoilerHotWaters)
    assert_equal([1, 0, 0], context.retrofits.map { |record| record[:removed].size })
  end

  # ---- errors ----

  def test_entries_that_are_refused
    vav
    with = { obj_type: 'BoilerHotWater', name: 'New' }
    { { operation: 'swap', select: BOILERS } => 'operation "swap" is not one of',
      { operation: 'remove' } => "missing required key 'select'",
      { operation: 'remove', select: { what: 'zone' } } => 'select components of the zone',
      { operation: 'replace', select: BOILERS } => "missing required key 'with'",
      { operation: 'replace', select: HOT_WATER, with: with } => 'remove it and give the new one in its own section',
      { operation: 'add_to', select: HOT_WATER } => 'adds nothing',
      { operation: 'add_to', select: HOT_WATER, zone_equipment: [with] } => "'zone_equipment' is not a key of add_to on a plant loop",
      { operation: 'remove', select: { what: 'air_loop', role: 'doas' } } => 'selects nothing: the model\'s air loops are 4 Zone VAV (multizone_central_vav)',
      { operation: 'replace', select: BOILERS, with: { obj_type: 'CoilCoolingDXSingleSpeed', name: 'Wrong' } } => 'retrofit_info[0]' }.each do |entry, message|
      assert_includes(refused(entry, strict: false), message)
    end
  end

  # trial: false is for a caller that gives the model up when the build fails: the error has to be raised all the same
  def test_without_a_trial_the_build_is_the_same_and_an_error_is_still_raised
    vav
    copy = @model.clone(true).to_Model
    boiler = { retrofit_info: [{ operation: 'replace', select: BOILERS, with: { obj_type: 'BoilerHotWater', name: 'New Boiler', eff: 0.95 } }] }
    HVAC.apply_hvac(@model, boiler, strict: true)
    HVAC.apply_hvac(copy, boiler, strict: true, trial: false)
    contents = ->(model) { model.getModelObjects.map { |object| [object.iddObject.name, object.nameString] }.sort }
    assert_equal(contents.call(@model), contents.call(copy))

    # the first operation is done by the time the second one fails
    failing = { retrofit_info: [{ operation: 'replace', select: BOILERS, with: { obj_type: 'BoilerHotWater', name: 'Newer', eff: 0.8 } },
                                { operation: 'add_to', select: HOT_WATER, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Wrong', eff: -1.0 }]] }] }
    before = @model.to_s
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, failing) }
    assert_includes(error.message, 'the model is unchanged')
    assert_equal(before, @model.to_s)
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(copy, failing, trial: false) }
    assert_includes(error.message, 'retrofit_info[1]')
    refute_includes(error.message, 'unchanged')
  end

  def test_optional_operation_that_selects_nothing
    vav
    context = retrofit({ operation: 'remove', select: { what: 'air_loop', role: 'doas' }, optional: true },
                       { operation: 'replace', select: { what: 'component', role: 'heat_rejection' }, optional: true, with: { obj_type: 'CoolingTowerSingleSpeed', name: 'T' } })
    assert_equal([[], ['Propeller or Axial Variable Speed Fan Open Cooling Tower']], context.retrofits.map { |entry| entry[:selected] })
  end

  # the first operation takes the boiler, the second still means what it said when it was read
  def test_selection_is_of_the_model_before_the_retrofit
    vav
    message = refused({ operation: 'replace', select: BOILERS, with: { obj_type: 'BoilerHotWater', name: 'A' } }, { operation: 'replace', select: BOILERS, with: { obj_type: 'BoilerHotWater', name: 'B' } })
    assert_includes(message, 'an earlier operation removed all it selects')
    retrofit({ operation: 'add_to', select: HOT_WATER, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Added' }]] },
             { operation: 'replace', select: BOILERS, with: { obj_type: 'DistrictHeatingWater', name: 'DH' } })
    assert_equal(['Added'], names(@model.getBoilerHotWaters))
  end

  def test_loop_reference_by_role
    vav
    spec = { zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'BB', hot_water_loop_name: { role: 'hot_water' } }] }] }
    HVAC.apply_hvac(@model, spec, strict: true)
    assert_equal(6, HVAC::RetrofitBuilder.loads(plant('hot_water')).size)
    spec[:zone_info][0][:zone_equipment][0][:hot_water_loop_name] = { role: 'steam' }
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, spec, strict: true) }
    assert_includes(error.message, 'zone_info[0].zone_equipment[0].hot_water_loop_name')
    assert_includes(error.message, 'Hot Water Loop (hot_water)')
  end

  def test_check_says_what_a_retrofit_would_do
    vav
    before = @model.to_s
    check = HVAC.check_hvac_spec(@model, { retrofit_info: [{ operation: 'replace', select: BOILERS, with: { obj_type: 'DistrictHeatingWater', name: 'DH' } }] })
    assert(check[:valid], check[:errors].join("\n"))
    assert_equal([{ operation: 'replace', what: 'component', selected: ['Boiler'], removed: ['Boiler'], added: ['DH'] }], check[:retrofits])
    assert_equal(before, @model.to_s)
  end

  # ---- change ----

  TEMPERATURES = { min_x: 4.0, max_x: 12.0, min_y: 15.0, max_y: 40.0 }.freeze
  CURVES = { cap_ft: { type: 'Biquadratic', name: 'New Cap fT', coefficients: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0], **TEMPERATURES },
             eir_ft: { type: 'Biquadratic', name: 'New EIR fT', coefficients: [0.9, 0.0, 0.0, 0.0, 0.0, 0.0], **TEMPERATURES },
             eir_fplr: { type: 'Quadratic', name: 'New EIR fPLR', coefficients: [0.1, 0.4, 0.5], min_x: 0.1, max_x: 1.0 } }.freeze

  def change(select, set, **rest)
    { operation: 'change', select: select, set: set, **rest }
  end

  def test_change_a_chiller_keeps_what_the_spec_leaves_out
    vav
    chiller = @model.getChillerElectricEIRs.first
    chiller.setReferenceCapacity(500_000.0)
    before = [chiller.handle, chiller.nameString, chiller.plantLoop.get.handle, chiller.secondaryPlantLoop.get.handle, chiller.condenserType, chiller.minimumPartLoadRatio]
    count = @model.getChillerElectricEIRs.size
    context = retrofit(change({ what: 'component', role: 'chiller' }, { obj_type: 'ChillerElectricEIR', cop: 6.83, leaving_chw_temp_c: 6.67, entering_cw_temp_c: 29.4, **CURVES }))

    chiller = @model.getChillerElectricEIRs.find { |found| found.handle == before.first }
    assert_equal(before, [chiller.handle, chiller.nameString, chiller.plantLoop.get.handle, chiller.secondaryPlantLoop.get.handle, chiller.condenserType, chiller.minimumPartLoadRatio])
    assert_equal(count, @model.getChillerElectricEIRs.size)
    assert_in_delta(500_000.0, chiller.referenceCapacity.get)
    assert_in_delta(6.83, chiller.referenceCOP)
    assert_in_delta(6.67, chiller.referenceLeavingChilledWaterTemperature)
    assert_in_delta(29.4, chiller.referenceEnteringCondenserFluidTemperature)
    assert_equal(['New Cap fT', 'New EIR fT', 'New EIR fPLR'],
                 [chiller.coolingCapacityFunctionOfTemperature, chiller.electricInputToCoolingOutputRatioFunctionOfTemperature, chiller.electricInputToCoolingOutputRatioFunctionOfPLR].map(&:nameString))
    assert_equal([{ operation: 'change', what: 'component', selected: names(@model.getChillerElectricEIRs), removed: [], added: [] }], context.retrofits)
  end

  def test_change_gives_all_it_selects_the_same_curve
    vav
    loop = plant('chilled_water')
    2.times { loop.addSupplyBranchForComponent(OpenStudio::Model::ChillerElectricEIR.new(@model)) }
    retrofit(change({ what: 'component', role: 'chiller' }, { obj_type: 'ChillerElectricEIR', **CURVES }))
    assert_operator(@model.getChillerElectricEIRs.size, :>=, 3)
    assert_equal(['New Cap fT'], @model.getChillerElectricEIRs.map { |chiller| chiller.coolingCapacityFunctionOfTemperature.nameString }.uniq)
    assert_equal(1, @model.getCurveBiquadratics.count { |curve| curve.nameString.start_with?('New Cap fT') })
  end

  def test_chiller_built_with_its_own_curves
    chiller = HVAC.build_component(OpenStudio::Model::Model.new, { obj_type: 'ChillerElectricEIR', name: 'C', curve_type: 'AirScroll', **CURVES })
    assert_equal('New Cap fT', chiller.coolingCapacityFunctionOfTemperature.nameString)
    assert_equal('New EIR fPLR', chiller.electricInputToCoolingOutputRatioFunctionOfPLR.nameString)
  end

  def test_change_the_pumps_of_a_loop
    vav
    pumps = select({ what: 'component', role: 'pump', of: HOT_WATER, side: 'supply' })
    variable = pumps.select { |pump| ROLES.type(pump) == 'PumpVariableSpeed' }
    refute_empty(variable)
    variable.first.setRatedFlowRate(0.02)
    others = @model.getPumpVariableSpeeds.reject { |pump| variable.map(&:handle).include?(pump.handle) }.to_h { |pump| [pump.handle, pump.motorEfficiency] }
    retrofit(change({ what: 'component', type: 'PumpVariableSpeed', of: HOT_WATER }, { obj_type: 'PumpVariableSpeed', motor_efficiency: 0.955, vsd_control_type: 'VSD DP Reset' }))
    variable.each do |pump|
      assert_in_delta(0.955, pump.motorEfficiency)
      assert_in_delta(0.4101, pump.coefficient3ofthePartLoadPerformanceCurve)
    end
    assert_in_delta(0.02, variable.first.ratedFlowRate.get)
    others.each { |handle, efficiency| assert_in_delta(efficiency, @model.getPumpVariableSpeed(handle).get.motorEfficiency) }
  end

  def test_change_a_cooling_tower
    vav
    loop = plant('condenser_water')
    tower = OpenStudio::Model::CoolingTowerVariableSpeed.new(@model)
    tower.setDesignFanPower(1234.0)
    loop.addSupplyBranchForComponent(tower)
    retrofit(change({ what: 'component', type: 'CoolingTowerVariableSpeed' },
                    { obj_type: 'CoolingTowerVariableSpeed', design_wet_bulb_temp_f: 75.0, design_approach_temp_k: 4.0, design_range_temp_k: 5.5 }))
    assert_in_delta(OpenStudio.convert(75.0, 'F', 'C').get, tower.designInletAirWetBulbTemperature.get, 0.001)
    assert_in_delta(4.0, tower.designApproachTemperature.get)
    assert_in_delta(5.5, tower.designRangeTemperature.get)
    assert_in_delta(1234.0, tower.designFanPower.get)
  end

  EFFICIENCY = { type: 'Biquadratic', name: 'New Boiler Eff', coefficients: [1.1, -0.02, -0.01, -0.004, 0.00002, 0.0004], min_x: 0.05, max_x: 1.0, min_y: 30.0, max_y: 80.0, max_out: 1.03 }.freeze

  # a boiler as an upgrade finds it: its own limits and sizes, which a new one would not have
  def existing_boiler
    boiler = @model.getBoilerHotWaters.first
    boiler.setNominalCapacity(100_000.0)
    boiler.setDesignWaterFlowRate(0.003)
    boiler.setMaximumPartLoadRatio(1.1)
    boiler.setMinimumPartLoadRatio(0.25)
    boiler.setSizingFactor(1.3)
    boiler.setBoilerFlowMode('NotModulated')
    boiler
  end

  def test_change_a_boiler_keeps_what_the_spec_leaves_out
    vav
    boiler = existing_boiler
    before = [boiler.handle, boiler.nameString, boiler.plantLoop.get.handle, boiler.fuelType, boiler.nominalCapacity.get, boiler.designWaterFlowRate.get]
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', type: 'Condensing', eff: 0.95, eff_curve: EFFICIENCY, outlet_temp_limit_c: 82.0 }))
    assert_equal(before, [boiler.handle, boiler.nameString, boiler.plantLoop.get.handle, boiler.fuelType, boiler.nominalCapacity.get, boiler.designWaterFlowRate.get])
    assert_equal([1.1, 0.25, 1.3, 'NotModulated'], [boiler.maximumPartLoadRatio, boiler.minimumPartLoadRatio, boiler.sizingFactor, boiler.boilerFlowMode])
    assert_in_delta(0.95, boiler.nominalThermalEfficiency)
    assert_in_delta(82.0, boiler.waterOutletUpperTemperatureLimit)
    assert_equal('EnteringBoiler', boiler.efficiencyCurveTemperatureEvaluationVariable.get)
    curve = boiler.normalizedBoilerEfficiencyCurve.get.to_CurveBiquadratic.get
    assert_equal('New Boiler Eff', curve.nameString)
    assert_in_delta(1.1 - 0.01 - 0.0025 - 0.16 + 0.032 + 0.008, curve.evaluate(0.5, 40.0), 1.0e-9)
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', type: 'HotWater' }))
    assert_equal('LeavingBoiler', boiler.efficiencyCurveTemperatureEvaluationVariable.get)
  end

  def test_change_with_autosize_keeps_no_size_but_the_ones_stated
    vav
    boiler = existing_boiler
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', fuel_type: 'Electricity', capacity_w: 80_000.0 }))
    assert_includes(HVAC::StatedValues.of(boiler).keys, 'setNominalCapacity')
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', eff: 1.0 }, autosize: true))
    assert(boiler.isNominalCapacityAutosized && boiler.isDesignWaterFlowRateAutosized)
    assert_equal([1.1, 0.25, 1.3], [boiler.maximumPartLoadRatio, boiler.minimumPartLoadRatio, boiler.sizingFactor])
    assert_equal({ 'setFuelType' => ['Electricity'], 'setNominalThermalEfficiency' => [1.0] }, HVAC::StatedValues.of(boiler), 'a standard does not put the earlier capacity back')

    boiler.setDesignWaterFlowRate(0.003)
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', capacity_w: 50_000.0 }, autosize: true))
    assert_in_delta(50_000.0, boiler.nominalCapacity.get)
    assert(boiler.isDesignWaterFlowRateAutosized)
    assert_match(/'autosize' is not a key of change/, refused(change({ what: 'space' }, { outdoor_air: { per_person_cfm: 3.0 } }, autosize: true), strict: false))
    assert_match(/'autosize' is not a key of remove/, refused({ operation: 'remove', select: BOILERS, autosize: true }, strict: false))
  end

  def test_change_hot_water_coils
    vav
    coils = select({ what: 'component', type: 'CoilHeatingWater' })
    assert_equal(@model.getCoilHeatingWaters.size, coils.size, 'the coils of terminals count')
    coils.first.setMaximumWaterFlowRate(0.001)
    before = coils.map { |coil| [coil.nameString, coil.plantLoop.get.handle, coil.ratedInletAirTemperature, coil.controllerWaterCoil.get.nameString] }
    retrofit(change({ what: 'component', type: 'CoilHeatingWater' }, { obj_type: 'CoilHeatingWater', ewt_c: 71.0, controller_convergence_tolerance: 0.02 }))
    assert_equal(before, coils.map { |coil| [coil.nameString, coil.plantLoop.get.handle, coil.ratedInletAirTemperature, coil.controllerWaterCoil.get.nameString] })
    coils.each do |coil|
      assert_in_delta(71.0, coil.ratedInletWaterTemperature)
      refute_in_delta(71.0 - 11.1, coil.ratedOutletWaterTemperature, 0.2, 'a leaving temperature that is not stated is not worked out')
      assert_in_delta(0.02, coil.controllerWaterCoil.get.controllerConvergenceTolerance.get)
    end
    assert_in_delta(0.001, coils.first.maximumWaterFlowRate.get)
    assert_match(/'plant_loop_name' of a CoilHeatingWater cannot be changed in place/,
                 refused(change({ what: 'component', type: 'CoilHeatingWater' }, { obj_type: 'CoilHeatingWater', ewt_c: 71.0, plant_loop_name: 'X' }), strict: false))
  end

  # EnergyPlus reads the capacity of a coil or its flow and UA, as the performance input method says
  def test_change_a_hot_water_coil_between_capacity_and_flow
    vav
    coil = @model.getCoilHeatingWaters.first
    coils = { what: 'component', type: 'CoilHeatingWater', name: coil.nameString }
    retrofit(change(coils, { obj_type: 'CoilHeatingWater', capacity_w: 9000.0 }))
    assert_equal(['NominalCapacity', 9000.0], [coil.performanceInputMethod, coil.ratedCapacity.get])
    retrofit(change(coils, { obj_type: 'CoilHeatingWater', ewt_c: 71.0 }))
    assert_equal('NominalCapacity', coil.performanceInputMethod, 'what is not stated stays')

    retrofit(change(coils, { obj_type: 'CoilHeatingWater', water_flow_m3s: 0.0004, ua_si: 320.0 }))
    HVAC::StatedValues.restore(coil)
    assert_equal('UFactorTimesAreaAndDesignWaterFlowRate', coil.performanceInputMethod)
    assert_equal([0.0004, 320.0], [coil.maximumWaterFlowRate.get, coil.uFactorTimesAreaValue.get])
    assert(coil.isRatedCapacityAutosized)
    assert_empty(HVAC::StatedValues.of(coil).keys & %w[setRatedCapacity setPerformanceInputMethod])

    retrofit(change(coils, { obj_type: 'CoilHeatingWater', capacity_w: 8000.0 }))
    assert_equal(['NominalCapacity', 8000.0], [coil.performanceInputMethod, coil.ratedCapacity.get])
    assert_match(/takes capacity or ua, not both/, refused(change(coils, { obj_type: 'CoilHeatingWater', capacity_w: 8000.0, ua_si: 320.0 })))
  end

  # EnergyPlus cannot size a tower that is given by its nominal capacity
  def test_change_with_autosize_leaves_a_tower_no_nominal_capacity
    vav
    { 'CoolingTowerSingleSpeed' => 'nominalCapacity', 'CoolingTowerTwoSpeed' => 'highSpeedNominalCapacity' }.each do |type, capacity|
      tower = OpenStudio::Model.const_get(type).new(@model)
      plant('condenser_water').addSupplyBranchForComponent(tower)
      assert(tower.setPerformanceInputMethod('NominalCapacity'))
      assert(tower.public_send("set#{capacity[0].upcase}#{capacity[1..]}", 50_000.0))
      towers = { what: 'component', type: type }

      retrofit(change(towers, { obj_type: type, num_cells: 2 }))
      assert_in_delta(50_000.0, tower.public_send(capacity).get, 1.0e-6, 'without autosize the capacity stays')
      retrofit(change(towers, { obj_type: type, num_cells: 3 }, autosize: true))
      assert_match(/UFactorTimesAreaAndDesignWaterFlowRate, +!- Performance Input Method/, tower.to_s)
      assert(tower.public_send(capacity).empty?, type)
      assert(tower.isDesignWaterFlowRateAutosized)
    end
  end

  # a spec that takes back what an earlier one stated ends the record of it
  def test_a_value_a_later_spec_takes_back_is_not_put_back
    vav
    boiler = existing_boiler
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', type: 'Condensing' }))
    assert_equal(['EnteringBoiler'], HVAC::StatedValues.of(boiler)['setEfficiencyCurveTemperatureEvaluationVariable'])
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', type: 'HotWater' }))
    HVAC::StatedValues.restore(boiler)
    assert_equal('LeavingBoiler', boiler.efficiencyCurveTemperatureEvaluationVariable.get)
  end

  def test_a_size_an_earlier_entry_of_the_spec_stated_is_not_put_back
    vav
    boiler = existing_boiler
    retrofit(change(BOILERS, { obj_type: 'BoilerHotWater', capacity_w: 80_000.0, sizing_factor: 1.2 }),
             change(BOILERS, { obj_type: 'BoilerHotWater', eff: 0.9 }, autosize: true))
    assert_equal({ 'setSizingFactor' => [1.2], 'setNominalThermalEfficiency' => [0.9] }, HVAC::StatedValues.of(boiler))
    HVAC::StatedValues.restore(boiler)
    assert(boiler.isNominalCapacityAutosized)
  end

  # a coil that is changed is on its loop, so its settings need not name it, and a new one's have to
  def test_schema_of_the_changes_of_boilers_and_coils
    skip('json_schemer is not installed') if HVAC::Validation.schema_errors({}).nil?
    coils = { what: 'component', type: 'CoilHeatingWater' }
    errors = ->(entry) { HVAC::Validation.schema_errors({ retrofit_info: [entry] }) }
    assert_empty(errors.call(change(coils, { obj_type: 'CoilHeatingWater', ewt_c: 71.0 })))
    assert_empty(errors.call(change(BOILERS, { obj_type: 'BoilerHotWater', eff: 0.95, eff_curve: EFFICIENCY }, autosize: true)))
    refute_empty(errors.call(change(coils, { obj_type: 'CoilHeatingWater', ewt_c: 71.0, plant_loop_name: 'X' })))
    refute_empty(errors.call(change(coils, { obj_type: 'CoilHeatingWater', ewt_x: 71.0 })))
    refute_empty(errors.call(change({ what: 'space' }, { outdoor_air: { per_person_cfm: 3.0 } }, autosize: true)))
    refute_empty(errors.call({ operation: 'replace', select: coils, with: { obj_type: 'CoilHeatingWater', name: 'C' } }))
  end

  def test_boiler_built_with_its_own_curve
    boiler = HVAC.build_component(OpenStudio::Model::Model.new, { obj_type: 'BoilerHotWater', name: 'B', eff_curve: EFFICIENCY })
    assert_equal('New Boiler Eff', boiler.normalizedBoilerEfficiencyCurve.get.nameString)
    assert_in_delta(0.8, boiler.nominalThermalEfficiency)
  end

  def test_change_the_supply_fan_of_an_air_loop
    vav
    fan = @model.getFanVariableVolumes.first
    fan.setMaximumFlowRate(4.2)
    fan.setFanPowerMinimumFlowRateInputMethod('Fraction')
    fan.setFanPowerMinimumFlowFraction(0.33)
    other = OpenStudio::Model::FanVariableVolume.new(@model)
    before = other.to_s
    kept = ->(object) { object.to_s.lines.grep_v(/Fan Power Coefficient/) }
    rest = kept.call(fan)
    loop = { what: 'air_loop', name: fan.airLoopHVAC.get.nameString }
    retrofit(change({ what: 'component', type: 'FanVariableVolume', of: loop }, { obj_type: 'FanVariableVolume', fan_power_coefficients: [0.1, 0.2, 0.3, 0.4, 0.0] }))
    assert_equal([0.1, 0.2, 0.3, 0.4, 0.0], (1..5).map { |i| fan.public_send("fanPowerCoefficient#{i}").get })
    assert_equal(rest, kept.call(fan), 'what the spec leaves out stays, the minimum flow too')
    assert_equal(before, other.to_s)

    # a named curve has a minimum flow fraction of its own
    retrofit(change({ what: 'component', name: fan.nameString }, { obj_type: 'FanVariableVolume', curve_type: 'Multi Zone VAV with Static Pressure Setpoint Reset' }))
    assert_in_delta(0.943739823, fan.fanPowerCoefficient4.get)
    assert_in_delta(0.1, fan.fanPowerMinimumFlowFraction)
    assert_in_delta(4.2, fan.maximumFlowRate.get)
    assert_match(/'preset' of a FanVariableVolume cannot be changed in place/,
                 refused(change({ what: 'component', name: fan.nameString }, { obj_type: 'FanVariableVolume', preset: 'VAV_System_Fan' }), strict: false))
  end

  # every type that can be changed takes any of its keys alone, and keeps the rest as it was
  def test_every_changeable_type_applies_only_what_is_stated
    HVAC::ComponentFactory::COMPONENT_CHANGERS.each_key do |type|
      model = OpenStudio::Model::Model.new
      object = OpenStudio::Model.const_get(type).new(model)
      key = type.match?(/Pump/) ? [:motor_efficiency, 0.77] : { 'ChillerElectricEIR' => [:cop, 4.4], 'CoilHeatingWater' => [:lwt_c, 61.5],
                                                                 'HeatExchangerAirToAirSensibleAndLatent' => [:nom_elec_power_w, 432.1], 'FanVariableVolume' => [:motor_eff, 0.77] }.fetch(type, [:sizing_factor, 1.3])
      before = object.to_s.lines
      HVAC::ComponentFactory.change(object, { obj_type: type, key[0] => key[1] }, HVAC::BuildContext.new(model, strict: true))
      changed = before.zip(object.to_s.lines).reject { |old, new| old == new }
      assert_equal(1, changed.size, "#{type}: #{changed}")
      assert_includes(changed.first.last, key[1].to_s, type)
      assert_includes(HVAC::ComponentFactory.changeable_keys(type), key[0].to_s)
    end
  end

  def test_a_spec_that_only_changes_settings_leaves_the_connections_alone
    only = ->(spec) { HVAC::RetrofitBuilder.settings_only?(HVAC::SpecHash.wrap(spec, HVAC::SpecAudit.new)) }
    changes = [change({ what: 'component', role: 'chiller' }, { obj_type: 'ChillerElectricEIR', cop: 5.0 })]
    loops = [{ name: 'CHW', existing: true, min_loop_temp_c: 1.0 }]
    assert(only.call({ plant_loop_info: loops, air_system_info: [{ name: 'AHU', existing: true }], retrofit_info: changes }))
    refute(only.call({ retrofit_info: changes + [{ operation: 'remove', select: { what: 'air_loop' } }] }))
    refute(only.call({ plant_loop_info: [{ name: 'New', design_info: { loop_type: 'Heating' } }], retrofit_info: changes }))
    refute(only.call({ plant_loop_info: [loops.first.merge(waterside_economizer: { condenser_loop_name: 'CW' })] }))
    refute(only.call({ zone_info: [{ zone_name: 'Zone 1' }], retrofit_info: changes }))
  end

  def test_change_refuses_what_it_cannot_do
    vav
    chillers = { what: 'component', role: 'chiller' }
    {
      change(chillers, { obj_type: 'ChillerElectricEIR' }) => /changes nothing/,
      change(chillers, { cop: 5.0 }) => /missing obj_type/,
      change(chillers, { obj_type: 'ChillerElectricEIR', cop: 5.0, condenser_type: 'AirCooled' }) => /'condenser_type' of a ChillerElectricEIR cannot be changed in place/,
      change(chillers, { obj_type: 'ChillerElectricEIR', cop: 5.0, name: 'X' }) => /'name' of a ChillerElectricEIR cannot be changed in place/,
      change({ what: 'component', role: 'boiler' }, { obj_type: 'DistrictHeatingWater', capacity_w: 9.0 }) => /a DistrictHeatingWater cannot be changed in place .*replace it/,
      change({ what: 'component', role: 'pump' }, { obj_type: 'ChillerElectricEIR', cop: 5.0 }) => /is a Pump\w+, and set is for a ChillerElectricEIR/,
      change({ what: 'plant_loop', role: 'hot_water' }, { obj_type: 'ChillerElectricEIR', cop: 5.0 }) => /existing: true in plant_loop_info/,
      change({ what: 'space' }, { outdoor_air: {} }) => /changes nothing/,
      change({ what: 'space' }, { outdoor_air: { per_persn_cfm: 3.0 } }) => /'per_persn_cfm' is not one of its keys/,
      { operation: 'change', select: chillers } => /missing required key 'set'/,
      { operation: 'remove', select: { what: 'space', space_type: 'Office' } } => /remove takes/
    }.each { |operation, message| assert_match(message, refused(operation, strict: false), operation.to_s) }
  end

  def test_change_the_outdoor_air_of_spaces_that_share_it
    vav
    shared = OpenStudio::Model::DesignSpecificationOutdoorAir.new(@model)
    shared.setName('Shared OA')
    shared.setOutdoorAirFlowperFloorArea(0.0005)
    shared.setOutdoorAirFlowAirChangesperHour(0.2)
    spaces = @model.getSpaces.sort_by { |space| space.thermalZone.get.nameString }
    spaces.first(3).each { |space| space.setDesignSpecificationOutdoorAir(shared) }

    office = { what: 'space', of: { what: 'zone', zone_group: 'Office' } }
    retrofit(change(office, { outdoor_air: { method: 'Sum', per_person_cfm: 10.0, per_area_cfm_per_ft2: 0.06 } }))
    changed, own, kept, = spaces.map { |space| space.designSpecificationOutdoorAir.get }
    assert_equal(changed.handle, own.handle, 'the two have one object between them')
    refute_equal(shared.handle, changed.handle, 'a third space uses the shared one')
    assert_equal(shared.handle, kept.handle)
    assert_in_delta(0.0, shared.outdoorAirFlowperPerson)
    assert_in_delta(OpenStudio.convert(10.0, 'cfm', 'm^3/s').get, changed.outdoorAirFlowperPerson, 1.0e-6)
    assert_in_delta(0.06 * 0.00508, changed.outdoorAirFlowperFloorArea, 1.0e-6)
    assert_in_delta(0.2, changed.outdoorAirFlowAirChangesperHour, 1.0e-9, 'what the spec leaves out stays')

    # with every user of the object selected, it is changed itself
    retrofit(change(office, { outdoor_air: { per_person_m3s: 0.0 } }))
    assert_equal(changed.handle, spaces.first.designSpecificationOutdoorAir.get.handle)
    assert_in_delta(0.0, changed.outdoorAirFlowperPerson)
  end

  def test_select_spaces
    vav
    type = OpenStudio::Model::SpaceType.new(@model)
    type.setName('Open Plan')
    type.setStandardsSpaceType('OpenOffice')
    spaces = @model.getSpaces.sort_by { |space| space.thermalZone.get.nameString }
    spaces[1].setSpaceType(type)
    spaces.each_with_index { |space, index| space.setName("Room #{index + 1}") }
    assert_equal(['Room 2'], names(select({ what: 'space', space_type: 'OpenOffice' })))
    assert_equal(['Room 2'], names(select({ what: 'space', space_type: ['Open Plan', 'Other'] })))
    assert_equal(['Room 1', 'Room 2'], names(select({ what: 'space', of: { what: 'zone', zone_group: 'Office' } })))
    assert_equal(4, select({ what: 'space', of: { what: 'air_loop', role: 'multizone_central_vav' } }).size)
    assert_match(/space types .* are Open Plan/, refused(change({ what: 'space', space_type: 'Lab' }, { outdoor_air: { flow_m3s: 0.1 } })))
  end

  def test_change_the_outdoor_air_control_of_an_air_loop
    vav
    controller = air_loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir
    controller.setEconomizerControlType('DifferentialEnthalpy')
    controller.controllerMechanicalVentilation.setAvailabilitySchedule(@model.alwaysOffDiscreteSchedule)
    controller.setMinimumOutdoorAirFlowRate(0.3)
    entry = ->(oa_control) { { air_system_info: [{ existing: true, select: { serves: { zone_group: 'Office' } }, oa_control: oa_control }] } }
    HVAC.apply_hvac(@model, entry.call({ ventilation: { dcv: true, controller_mv_sch_name: 'AlwaysOn' } }), strict: true)
    ventilation = controller.controllerMechanicalVentilation
    assert(ventilation.demandControlledVentilation)
    assert_equal(@model.alwaysOnDiscreteSchedule.handle, ventilation.availabilitySchedule.handle)
    assert_in_delta(0.3, controller.minimumOutdoorAirFlowRate.get, 1.0e-9, 'what the spec leaves out stays')
    assert_equal('DifferentialEnthalpy', controller.getEconomizerControlType)

    HVAC.apply_hvac(@model, entry.call({ ventilation: { min_oa_flow_m3s: 0.0 } }), strict: true)
    assert_in_delta(0.0, controller.minimumOutdoorAirFlowRate.get)

    # another type of economizer, without the limits the old one had
    controller.setEconomizerMinimumLimitDryBulbTemperature(2.0)
    controller.setEconomizerMaximumLimitDryBulbTemperature(12.8)
    controller.setEconomizerMaximumLimitEnthalpy(50_000.0)
    controller.setEconomizerMaximumLimitDewpointTemperature(9.0)
    limits = -> { [controller.getEconomizerMinimumLimitDryBulbTemperature, controller.getEconomizerMaximumLimitDryBulbTemperature, controller.getEconomizerMaximumLimitEnthalpy, controller.getEconomizerMaximumLimitDewpointTemperature].map { |limit| limit.is_initialized ? limit.get : nil } }
    HVAC.apply_hvac(@model, entry.call({ economizer: { type: 'FixedDewPointAndDryBulb', max_dewpoint_c: 12.0 } }), strict: true)
    assert_equal('FixedDewPointAndDryBulb', controller.getEconomizerControlType)
    assert_equal([2.0, 12.8, 50_000.0, 12.0], limits.call)
    HVAC.apply_hvac(@model, entry.call({ economizer: { type: 'DifferentialDryBulb', reset_min_db: true, reset_max_db: true, reset_max_enthalpy: true, reset_max_dewpoint: true } }), strict: true)
    assert_equal([nil, nil, nil, nil], limits.call)

    air_loop.airLoopHVACOutdoorAirSystem.get.remove
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, entry.call({ ventilation: { dcv: true } }), strict: true) }
    assert_match(/no outdoor air system/, error.message)
  end
end
