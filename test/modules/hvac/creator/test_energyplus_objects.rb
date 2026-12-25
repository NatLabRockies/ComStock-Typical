require_relative '../../../helpers/minitest_helper'

# What OpenStudio cannot hold - a steam system, an EnergyPlus fault object - built as stand-ins and
# tags on the model, and written into the EnergyPlus workspace after forward translation.
class TestHVACCreatorEnergyPlusObjects < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @hvac = OpenstudioStandards::HVAC
    @ep = @hvac::EnergyPlusObjects
    @ctx = @hvac::BuildContext.new(@model)
  end

  def steam_loop_spec(overrides = {})
    { name: 'Steam Loop', fluid_type: 'Steam', design_info: { loop_type: 'Steam', supply_temp_f: 220.0 },
      supply_branches: [[{ obj_type: 'BoilerSteam', name: 'Boiler', eff: 0.78, capacity_btuh: 1_000_000.0, max_operating_pressure_psig: 10.0 }]] }.merge(overrides)
  end

  def hw_loop_spec
    { name: 'HW Loop', design_info: { loop_type: 'Heating', supply_temp_f: 180.0 },
      supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'HW Pump', pump_head_fth2o: 60.0 }],
      supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'HW Boiler', eff: 0.9 }]],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] }
  end

  def translate
    OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
  end

  def objects(workspace, type)
    workspace.getObjectsByType(type.to_IddObjectType)
  end

  # --- a steam loop is a hot water loop that stands in for it ---

  def test_a_steam_loop_is_built_as_a_hot_water_loop_and_tagged
    loop = @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)

    assert_equal('Water', loop.fluidType)
    assert_equal('Heating', loop.sizingPlant.loopType)
    assert_in_delta(82.22, loop.sizingPlant.designLoopExitTemperature, 0.01)
    assert_in_delta(11.11, loop.sizingPlant.loopDesignTemperatureDifference, 0.01)
    tag = @ep.stand_in(loop)
    assert_equal('PlantLoop', tag['becomes'])
    assert_equal('Steam', tag['fluid_type'])
    assert_in_delta(104.44, tag['steam_temp_c'], 0.01)
    manager = loop.supplyOutletNode.setpointManagers.first.to_SetpointManagerScheduled.get
    assert_in_delta(82.22, manager.schedule.to_ScheduleRuleset.get.defaultDaySchedule.values.first, 0.01)
    assert_empty(@ctx.messages.select { |message| message[:level] == OpenStudio::Warn })
  end

  def test_a_steam_boiler_is_a_hot_water_boiler_that_carries_what_only_steam_has
    @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)

    assert_empty(@model.getBoilerSteams)
    boiler = @model.getBoilerHotWaterByName('Boiler').get
    assert_in_delta(0.78, boiler.nominalThermalEfficiency, 1e-9)
    assert_in_delta(293_071.0, boiler.nominalCapacity.get, 1.0)
    tag = @ep.stand_in(boiler)
    assert_equal('Boiler:Steam', tag['becomes'])
    # 10 psi gauge is 24.696 psi absolute
    assert_in_delta(170_273.0, tag['max_operating_pressure_pa'], 5.0)
    refute(tag.key?('fuel_use_plr_coefficients'))
    assert_equal('Boiler:Steam', @ep.energyplus_type(boiler))
  end

  def test_a_steam_loop_with_no_pump_is_given_a_condensate_pump
    @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)
    assert_equal(['Steam Loop Condensate Pump'], @model.getPumpVariableSpeeds.map(&:nameString))
  end

  def test_a_pump_a_steam_loop_lists_is_its_only_pump
    @hvac::PlantLoopBuilder.build(steam_loop_spec(supply_inlet_components: [{ obj_type: 'PumpConstantSpeed', name: 'Condensate Return' }]), @ctx)
    assert_empty(@model.getPumpVariableSpeeds)
    assert_equal(['Condensate Return'], @model.getPumpConstantSpeeds.map(&:nameString))
  end

  def test_a_steam_loop_refuses_what_only_a_water_loop_takes
    { { controls: [{ spm_type: 'Scheduled', spm_temp_f: 220.0 }] } => /does not take controls/,
      { max_loop_temp_f: 250.0 } => /does not take max_loop_temp_f/,
      { supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'B' }]] } => /does not take BoilerHotWater: its sources are BoilerSteam and DistrictHeatingSteam/,
      { demand_components: [{ obj_type: 'PumpVariableSpeed' }] } => /does not take demand_components/,
      { fluid_type: 'Water' } => /fluid_type Steam and design_info.loop_type Steam, both/,
      { design_info: { loop_type: 'Heating' } } => /fluid_type Steam and design_info.loop_type Steam, both/ }.each do |overrides, message|
      model = OpenStudio::Model::Model.new
      error = assert_raises(ArgumentError, overrides.inspect) { @hvac::PlantLoopBuilder.build(steam_loop_spec(overrides), @hvac::BuildContext.new(model)) }
      assert_match(message, error.message)
    end
  end

  # EnergyPlus reports a severe error at every time step for a boiler asked to make steam above its pressure.
  def test_a_boiler_pressure_below_the_pressure_of_the_steam_is_refused
    hot = { design_info: { loop_type: 'Steam', supply_temp_f: 250.0 } }
    boiler = { obj_type: 'BoilerSteam', name: 'Boiler' }
    error = assert_raises(ArgumentError) { @hvac::PlantLoopBuilder.build(steam_loop_spec(hot.merge(supply_branches: [[boiler]])), @ctx) }
    assert_match(/steam at the loop's 121.1 C is at 15.\d psig, above the boiler's maximum operating pressure of 8.5 psig \(the default\)/, error.message)

    model = OpenStudio::Model::Model.new
    stated = steam_loop_spec(hot.merge(supply_branches: [[boiler.merge(max_operating_pressure_psig: 20.0)]]))
    @hvac::PlantLoopBuilder.build(stated, @hvac::BuildContext.new(model))
    assert_equal(1, model.getBoilerHotWaters.size)
    # the pressure of saturated steam, within 1 % of the steam tables: 101.3 kPa at 100 C, 198.5 kPa at 120 C
    assert_in_delta(101_325.0, @hvac::SteamLoopBuilder.saturation_pressure(100.0), 1100.0)
    assert_in_delta(198_500.0, @hvac::SteamLoopBuilder.saturation_pressure(120.0), 2000.0)
  end

  # District steam is an object OpenStudio has, and EnergyPlus cannot run it on a water loop.
  def test_district_steam_on_a_steam_loop_is_a_district_hot_water_stand_in
    @hvac::PlantLoopBuilder.build(steam_loop_spec(supply_branches: [[{ obj_type: 'DistrictHeatingSteam', name: 'Utility Steam', capacity_btuh: 500_000.0 }]]), @ctx)

    assert_empty(@model.getDistrictHeatingSteams)
    source = @model.getDistrictHeatingWaterByName('Utility Steam').get
    assert_in_delta(146_535.5, source.nominalCapacity.get, 1.0)
    assert_equal('DistrictHeating:Steam', @ep.stand_in(source)['becomes'])
  end

  def test_district_steam_on_a_water_loop_is_built_as_before
    spec = hw_loop_spec
    spec[:supply_branches] = [[{ obj_type: 'DistrictHeatingSteam', name: 'Utility Steam' }]]
    @hvac::PlantLoopBuilder.build(spec, @ctx)
    assert_equal(1, @model.getDistrictHeatingSteams.size)
    assert_nil(@ep.stand_in(@model.getDistrictHeatingSteams.first))
  end

  def test_a_steam_coil_is_a_hot_water_coil_on_the_stand_in_loop
    loop = @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)
    coil = @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingSteam', name: 'Preheat', plant_loop_name: 'Steam Loop', capacity_btuh: 100_000.0,
                                           subcooling_r: 9.0, loop_subcooling_k: 15.0 }, @ctx)

    coil = coil.to_CoilHeatingWater.get
    assert_equal(loop.handle, coil.plantLoop.get.handle)
    assert_equal('NominalCapacity', coil.performanceInputMethod)
    assert_in_delta(29_307.1, coil.ratedCapacity.get, 1.0)
    tag = @ep.stand_in(coil)
    assert_equal('Coil:Heating:Steam', tag['becomes'])
    assert_in_delta(5.0, tag['subcooling_k'], 1e-6)
    assert_in_delta(15.0, tag['loop_subcooling_k'], 1e-6)
  end

  def test_a_steam_radiator_is_a_convective_baseboard_on_the_stand_in_loop
    loop = @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)
    radiator = @hvac::ComponentFactory.build({ obj_type: 'ZoneHVACBaseboardRadiantConvectiveSteam', name: 'Radiator', steam_loop_name: 'Steam Loop',
                                               capacity_w: 5000.0, fraction_radiant: 0.3 }, @ctx)

    radiator = radiator.to_ZoneHVACBaseboardConvectiveWater.get
    coil = radiator.heatingCoil.to_CoilHeatingWaterBaseboard.get
    assert_equal(loop.handle, coil.plantLoop.get.handle)
    assert_in_delta(5000.0, coil.heatingDesignCapacity.get, 1e-6)
    tag = @ep.stand_in(radiator)
    assert_equal('ZoneHVAC:Baseboard:RadiantConvective:Steam', tag['becomes'])
    assert_in_delta(0.3, tag['fraction_radiant'], 1e-9)
    refute(tag.key?('fraction_radiant_on_people'))
  end

  def test_a_radiant_fraction_on_people_needs_a_radiant_fraction
    @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'ZoneHVACBaseboardRadiantConvectiveSteam', name: 'Radiator', steam_loop_name: 'Steam Loop',
                                      fraction_radiant_on_people: 0.3 }, @ctx)
    end
    assert_match(/fraction_radiant_on_people with no fraction_radiant/, error.message)
  end

  # --- a steam object belongs on a steam loop, and a steam loop takes steam objects only ---

  def test_a_steam_coil_on_a_hot_water_loop_is_reported
    @hvac::PlantLoopBuilder.build(hw_loop_spec, @ctx)
    @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingSteam', name: 'Preheat', plant_loop_name: 'HW Loop' }, @ctx)
    problems = @ep.check(@model)
    assert_equal(1, problems.size)
    assert_match(/'Preheat' is a Coil:Heating:Steam and is on plant loop 'HW Loop', which is not a steam loop/, problems.first)
  end

  def test_a_hot_water_coil_on_a_steam_loop_is_reported
    @hvac::PlantLoopBuilder.build(steam_loop_spec, @ctx)
    @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingWater', name: 'Reheat', plant_loop_name: 'Steam Loop' }, @ctx)
    problems = @ep.check(@model)
    assert_equal(1, problems.size)
    assert_match(/'Reheat' \(Coil:Heating:Water\) is on steam loop 'Steam Loop' and is not a steam object/, problems.first)
  end

  def test_a_strict_build_refuses_a_steam_object_on_a_hot_water_loop
    spec = { plant_loop_info: [hw_loop_spec.merge(demand_components: [])] }
    spec[:plant_loop_info].first.delete(:demand_components)
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName('Zone 1')
    spec[:zone_info] = [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardRadiantConvectiveSteam', name: 'Radiator', steam_loop_name: 'HW Loop' }] }]
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec, strict: true) }
    assert_match(/'Radiator' is a ZoneHVAC:Baseboard:RadiantConvective:Steam and is on plant loop 'HW Loop'/, error.message)
  end

  # --- faults are recorded on what they are faults of ---

  def test_a_fault_is_recorded_on_its_target_in_the_terms_of_its_energyplus_object
    spec = { schedules: [{ name: 'Fault Season', season: { start_month: 11, end_month: 3 } }],
             plant_loop_info: [hw_loop_spec],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler', fouling_factor: 0.9,
                            availability_schedule_name: 'Fault Season' }] }
    @hvac.apply_hvac(@model, spec, strict: true)

    boiler = @model.getBoilerHotWaterByName('HW Boiler').get
    assert_equal([{ 'fault_type' => 'FaultModel:Fouling:Boiler', 'name' => 'F-04 HW Boiler', 'fault_id' => 'F-04',
                    'fields' => { 'Fouling Factor' => 0.9, 'Availability Schedule Name' => 'Fault Season' } }], @ep.faults(boiler))
    assert_equal([boiler.handle], @ep.tagged_objects(@model).map(&:handle))
  end

  def test_a_temperature_offset_is_recorded_in_kelvin
    spec = { plant_loop_info: [hw_loop_spec.merge(name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 44.0 },
                                                  supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', condenser_type: 'AirCooled' }]],
                                                  controls: [{ spm_type: 'Scheduled', spm_temp_f: 44.0 }])],
             fault_info: [{ fault_id: 'F-01', name: 'Chiller stat', fault_type: 'FaultModel:TemperatureSensorOffset:ChillerSupplyWater',
                            target_name: 'Chiller', temperature_offset_r: 3.6 }] }
    @hvac.apply_hvac(@model, spec, strict: true)
    fault = @ep.faults(@model.getChillerElectricEIRs.first).first
    assert_equal('Chiller stat', fault['name'])
    assert_in_delta(2.0, fault['fields']['Reference Sensor Offset'], 1e-9)
  end

  def test_a_fouled_coil_is_stated_by_its_ua_or_by_fouling_factors
    builder = @hvac::FaultBuilder
    assert_equal({ 'Fouling Input Method' => 'FouledUARated', 'UAFouled' => 500.0 },
                 builder.magnitudes({ fault_id: 'F', ua_fouled_si: 500.0 }, 'FaultModel:Fouling:Coil'))
    assert_equal({ 'Air Side Fouling Factor' => 0.0005, 'Outside Coil Surface Area' => 20.0, 'Fouling Input Method' => 'FoulingFactor' },
                 builder.magnitudes({ fault_id: 'F', air_side_fouling_factor_si: 0.0005, outside_coil_surface_area_m2: 20.0 }, 'FaultModel:Fouling:Coil'))
    assert_match(/one or the other/, assert_raises(ArgumentError) { builder.magnitudes({ fault_id: 'F' }, 'FaultModel:Fouling:Coil') }.message)
    assert_match(/needs outside_coil_surface_area_m2/,
                 assert_raises(ArgumentError) { builder.magnitudes({ fault_id: 'F', air_side_fouling_factor_si: 0.0005 }, 'FaultModel:Fouling:Coil') }.message)
  end

  def test_a_fault_needs_its_magnitude_and_a_target_it_takes
    base = { plant_loop_info: [hw_loop_spec] }
    { { fault_id: 'F-1', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler' } => /FaultModel:Fouling:Boiler needs fouling_factor/,
      { fault_id: 'F-2', fault_type: 'FaultModel:ThermostatOffset', zone_name: 'Zone 1' } => /needs temperature_offset_r or temperature_offset_k/,
      { fault_id: 'F-3', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'No Boiler', fouling_factor: 0.9 } => /cannot be on 'No Boiler': the model has no object of that name/,
      { fault_id: 'F-4', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Pump', fouling_factor: 0.9 } =>
        /cannot be on 'HW Pump': it is a Pump:VariableSpeed, and the fault takes Boiler:HotWater/,
      { fault_id: 'F-5', fault_type: 'FaultModel:Fouling:Boiler', zone_name: 'Zone 1', fouling_factor: 0.9 } => /takes target_name, not zone_name or zone_group/,
      { fault_id: 'F-6', fault_type: 'FaultModel:TemperatureSensorOffset:OutdoorAir', target_name: 'AHU', temperature_offset_k: 2.0 } =>
        /takes the name of an air system, and the model has no air loop 'AHU'/,
      { fault_id: 'F-7', fault_type: 'FaultModel:ThermostatOffset', zone_name: 'Zone 1', temperature_offset_k: 2.0 } => /'Zone 1' has no thermostat for the fault to be on/ }.each do |fault, message|
      model = OpenStudio::Model::Model.new
      OpenStudio::Model::ThermalZone.new(model).setName('Zone 1')
      error = assert_raises(ArgumentError, fault.inspect) { @hvac.apply_hvac(model, base.merge(fault_info: [fault]), strict: true) }
      assert_match(message, error.message)
    end
  end

  # EnergyPlus's boiler fouling fault takes a hot water boiler, and a steam boiler will not be one.
  def test_a_fault_a_steam_object_cannot_take_is_refused
    spec = { plant_loop_info: [steam_loop_spec],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'Boiler', fouling_factor: 0.9 }] }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec, strict: true) }
    assert_match(/cannot be on 'Boiler': it is a Boiler:Steam, and the fault takes Boiler:HotWater/, error.message)
  end

  def test_a_key_the_fault_type_does_not_read_is_an_unread_key
    spec = { plant_loop_info: [hw_loop_spec],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler', fouling_factor: 0.9, temperature_offset_k: 2.0 }] }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec, strict: true) }
    assert_match(/no builder read these spec keys.*fault_info\[0\]\.temperature_offset_k/m, error.message)
  end

  def test_a_zone_group_fault_is_one_fault_for_each_zone
    zones = %w[A B].map do |name|
      zone = OpenStudio::Model::ThermalZone.new(@model)
      zone.setName("Office #{name}")
      zone.additionalProperties.setFeature('zone_group', 'Office')
      zone.setThermostatSetpointDualSetpoint(OpenStudio::Model::ThermostatSetpointDualSetpoint.new(@model))
      zone
    end
    spec = { fault_info: [{ fault_id: 'F-02', name: 'Stat reads low', fault_type: 'FaultModel:ThermostatOffset', zone_group: 'Office', temperature_offset_k: -1.5 }] }
    @hvac.apply_hvac(@model, spec, strict: true)

    assert_equal(['Stat reads low Office A', 'Stat reads low Office B'], zones.map { |zone| @ep.faults(zone).first['name'] })
    resolved = @hvac.resolve_zone_groups(@model, spec)[:fault_info]
    assert_equal([['Office A', 'Stat reads low Office A'], ['Office B', 'Stat reads low Office B']], resolved.map { |entry| [entry[:zone_name], entry[:name]] })
    refute(resolved.any? { |entry| entry.key?(:zone_group) })
  end

  def test_the_programs_of_a_fault_carry_its_fault_id
    spec = { ems_info: [{ fault_id: 'F-09', global_vars: ['stuck'], programs: [{ name: 'Valve_Stuck', body: 'SET stuck = 1' }],
                          calling_managers: [{ name: 'Valve_Stuck_Manager', calling_point: 'BeginTimestepBeforePredictor', program_names: ['Valve_Stuck'] }] }] }
    @hvac.apply_hvac(@model, spec, strict: true)
    program = @model.getEnergyManagementSystemPrograms.first
    assert_equal('F-09', program.additionalProperties.getFeatureAsString('fault_id').get)
  end

  # --- the EnergyPlus workspace ---

  def test_apply_writes_the_steam_loop_in_place_of_its_stand_in
    @hvac.apply_hvac(@model, { plant_loop_info: [steam_loop_spec] }, strict: true)
    workspace = translate
    report = @ep.apply(@model, workspace)

    assert_equal(["steam loop 'Steam Loop' at 104.4 C: 1 Boiler:Steam, 6 Pipe:Adiabatic:Steam, 1 Pump:VariableSpeed:Condensate"], report)
    %w[Boiler:HotWater Pipe:Adiabatic Pump:VariableSpeed].each { |type| assert_empty(objects(workspace, type), type) }
    loop = objects(workspace, 'PlantLoop').first
    assert_equal('Steam', loop.getString(1).get)
    sizing = objects(workspace, 'Sizing:Plant').first
    assert_equal('Steam', sizing.getString(1).get)
    assert_in_delta(104.44, sizing.getDouble(2).get, 0.01)

    boiler = objects(workspace, 'Boiler:Steam').first
    assert_equal(%w[Boiler NaturalGas], [boiler.getString(0).get, boiler.getString(1).get])
    assert_in_delta(170_273.0, boiler.getDouble(2).get, 5.0)
    assert_in_delta(0.78, boiler.getDouble(3).get, 1e-9)
    assert_in_delta(109.44, boiler.getDouble(4).get, 0.01)
    assert_in_delta(293_071.0, boiler.getDouble(5).get, 1.0)
    assert_equal([1.0, 0.0, 0.0], (9..11).map { |index| boiler.getDouble(index).get })

    # every branch and the equipment list name the new objects by their new types
    types = objects(workspace, 'Branch').flat_map { |branch| (2...branch.numFields).step(4).map { |index| branch.getString(index).get } }
    assert_equal(['Boiler:Steam', 'Pipe:Adiabatic:Steam', 'Pump:VariableSpeed:Condensate'], types.uniq.sort)
    assert_equal('Boiler:Steam', objects(workspace, 'PlantEquipmentList').first.getString(1).get)

    # the loop is held at its steam temperature
    managers = objects(workspace, 'SetpointManager:Scheduled')
    assert_equal(1, managers.size)
    schedule = objects(workspace, 'Schedule:Constant').find { |object| object.getString(0).get == managers.first.getString(2).get }
    assert_in_delta(104.44, schedule.getDouble(2).get, 0.01)
    assert_equal(loop.getString(4).get, managers.first.getString(3).get)
  end

  def test_apply_leaves_the_stand_in_when_told_to
    @hvac.apply_hvac(@model, { plant_loop_info: [steam_loop_spec] }, strict: true)
    workspace = translate
    assert_empty(@ep.apply(@model, workspace, stand_ins: false))
    assert_equal(1, objects(workspace, 'Boiler:HotWater').size)
    assert_equal('Water', objects(workspace, 'PlantLoop').first.getString(1).get)
  end

  # the program that turns a district source off names the plant component by its EnergyPlus type
  def test_apply_keeps_a_district_steam_source_schedule_working
    spec = steam_loop_spec(supply_branches: [[{ obj_type: 'DistrictHeatingSteam', name: 'Utility Steam', schedule_name: 'AlwaysOn' }]])
    @hvac.apply_hvac(@model, { plant_loop_info: [spec] }, strict: true)
    workspace = translate
    @ep.apply(@model, workspace)

    assert_equal(1, objects(workspace, 'DistrictHeating:Steam').size)
    actuator = objects(workspace, 'EnergyManagementSystem:Actuator').first
    assert_equal(['Utility Steam', 'Plant Component DistrictHeating:Steam'], [actuator.getString(1).get, actuator.getString(2).get])
  end

  def test_apply_adds_a_fault_object_that_names_the_translated_target
    spec = { plant_loop_info: [hw_loop_spec],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler', fouling_factor: 0.9 }] }
    @hvac.apply_hvac(@model, spec, strict: true)
    workspace = translate
    report = @ep.apply(@model, workspace)

    assert_equal(["fault F-04: FaultModel:Fouling:Boiler 'F-04 HW Boiler' on Boiler:HotWater 'HW Boiler'"], report)
    fault = objects(workspace, 'FaultModel:Fouling:Boiler').first
    assert_equal(['F-04 HW Boiler', '', '', 'Boiler:HotWater', 'HW Boiler'], (0..4).map { |index| fault.getString(index).get })
    assert_in_delta(0.9, fault.getDouble(5).get, 1e-9)
  end

  def test_apply_leaves_faults_out_by_fault_id_and_all_of_them_when_told_to
    spec = { plant_loop_info: [hw_loop_spec],
             ems_info: [{ fault_id: 'F-09', global_vars: ['stuck'], programs: [{ name: 'Valve_Stuck', body: 'SET stuck = 1' }],
                          calling_managers: [{ name: 'Valve_Stuck_Manager', calling_point: 'BeginTimestepBeforePredictor', program_names: ['Valve_Stuck'] }] }],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler', fouling_factor: 0.9 }] }
    @hvac.apply_hvac(@model, spec, strict: true)

    workspace = translate
    report = @ep.apply(@model, workspace, exclude_fault_ids: ['F-09'])
    assert_equal(1, objects(workspace, 'FaultModel:Fouling:Boiler').size)
    assert_empty(objects(workspace, 'EnergyManagementSystem:Program'))
    assert_empty(objects(workspace, 'EnergyManagementSystem:ProgramCallingManager'))
    assert_includes(report, "fault F-09 left out: EnergyManagementSystem program 'Valve_Stuck'")

    workspace = translate
    report = @ep.apply(@model, workspace, exclude_fault_ids: ['F-04'])
    assert_empty(objects(workspace, 'FaultModel:Fouling:Boiler'))
    assert_equal(1, objects(workspace, 'EnergyManagementSystem:Program').size)
    assert_includes(report, "fault F-09: EnergyManagementSystem program 'Valve_Stuck'")

    workspace = translate
    @ep.apply(@model, workspace, faults: false)
    assert_empty(objects(workspace, 'FaultModel:Fouling:Boiler'))
    assert_empty(objects(workspace, 'EnergyManagementSystem:Program'))
  end

  # A later measure may take the target away. The fault then has nothing to be on, and says so.
  def test_apply_refuses_a_fault_whose_target_is_not_in_the_workspace
    spec = { plant_loop_info: [hw_loop_spec],
             fault_info: [{ fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'HW Boiler', fouling_factor: 0.9 }] }
    @hvac.apply_hvac(@model, spec, strict: true)
    workspace = translate
    objects(workspace, 'Boiler:HotWater').first.remove
    error = assert_raises(ArgumentError) { @ep.apply(@model, workspace) }
    assert_match(/'HW Boiler' is not in the EnergyPlus input, and the fault takes Boiler:HotWater/, error.message)
  end
end
