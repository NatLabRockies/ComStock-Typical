require_relative '../../../helpers/minitest_helper'

class TestHVACCreatorPlantDemand < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @plant = OpenstudioStandards::HVAC::PlantLoopBuilder
    @air = OpenstudioStandards::HVAC::AirLoopBuilder
    @zones = OpenstudioStandards::HVAC::ZoneBuilder
    @zone = OpenStudio::Model::ThermalZone.new(@model)
    @zone.setName('Zone 1')
  end

  def chw_loop_spec
    { name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 44.0 },
      supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', pump_head_fth2o: 60.0 }],
      supply_branches: [[{ obj_type: 'DistrictCooling', name: 'District Clg' }]],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 44.0 }] }
  end

  def hw_loop_spec
    { name: 'HW Loop', design_info: { loop_type: 'Heating', supply_temp_f: 180.0 },
      supply_inlet_components: [{ obj_type: 'PumpConstantSpeed', pump_head_fth2o: 60.0 }],
      supply_branches: [[{ obj_type: 'BoilerHotWater', eff: 0.9 }]],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] }
  end

  # a cooling water coil placed on an air loop should be connected on BOTH the air supply side
  # and the chilled water loop demand side — the same coil object on both loops.
  def test_cooling_water_coil_connects_air_and_plant
    @plant.build(chw_loop_spec, @ctx)
    air_loop = @air.build({ name: 'AHU',
                            supply_components: [
                              { obj_type: 'CoilCoolingWater', name: 'CW Coil', plant_loop_name: 'CHW Loop', ewt_f: 44.0 },
                              { obj_type: 'FanVariableVolume', name: 'SF' }
                            ],
                            controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }, @ctx)
    chw = @ctx.plant_loop('CHW Loop')
    on_air = air_loop.supplyComponents.find { |c| c.to_CoilCoolingWater.is_initialized }
    on_plant = chw.demandComponents.find { |c| c.to_CoilCoolingWater.is_initialized }
    refute_nil(on_air, 'cooling coil should be on the air loop supply')
    refute_nil(on_plant, 'cooling coil should be on the chilled water loop demand')
    assert_equal(on_air.handle.to_s, on_plant.handle.to_s, 'same coil object on both loops')
  end

  # a hot water reheat coil inside a VAV terminal should be connected to the hot water loop demand.
  def test_hot_water_reheat_coil_connects_to_plant
    @plant.build(hw_loop_spec, @ctx)
    @air.build({ name: 'AHU', supply_components: [{ obj_type: 'FanVariableVolume', name: 'SF' }],
                 controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }, @ctx)
    @zones.build({ zone_name: 'Zone 1', air_loop_name: 'AHU',
                   air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVReheat',
                                        reheat: { coil_info: { obj_type: 'CoilHeatingWater', plant_loop_name: 'HW Loop', ewt_f: 180.0 } } } }, @ctx)
    hw = @ctx.plant_loop('HW Loop')
    assert(hw.demandComponents.any? { |c| c.to_CoilHeatingWater.is_initialized })
  end

  # a water coil in a unitary system on an air loop should reach the plant demand too.
  def test_unitary_water_cooling_coil_connects_to_plant
    @plant.build(chw_loop_spec, @ctx)
    @air.build({ name: 'AHU',
                 supply_components: [
                   { obj_type: 'AirLoopHVACUnitarySystem',
                     components: [
                       { obj_type: 'FanOnOff' },
                       { obj_type: 'CoilCoolingWater', plant_loop_name: 'CHW Loop' },
                       { obj_type: 'CoilHeatingElectric' }
                     ] }
                 ],
                 controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }, @ctx)
    chw = @ctx.plant_loop('CHW Loop')
    assert(chw.demandComponents.any? { |c| c.to_CoilCoolingWater.is_initialized })
  end

  def test_apply_hvac_water_coil_end_to_end
    spec = { plant_loop_info: [chw_loop_spec],
             air_system_info: [{ name: 'AHU',
                                 supply_components: [
                                   { obj_type: 'CoilCoolingWater', plant_loop_name: 'CHW Loop' },
                                   { obj_type: 'FanVariableVolume', name: 'SF' }
                                 ],
                                 controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }] }
    OpenstudioStandards::HVAC.apply_hvac(@model, spec)
    chw = @model.getPlantLoopByName('CHW Loop').get
    assert(chw.demandComponents.any? { |c| c.to_CoilCoolingWater.is_initialized })
  end

  def test_water_coil_missing_plant_raises
    assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'CoilCoolingWater', plant_loop_name: 'Nonexistent' }, @ctx)
    end
  end

  # A hot-water coil that names only its loop takes the loop's design exit temperature as its
  # entering water temperature, and that less the loop design difference as its leaving temperature.
  def test_heating_water_coil_water_temperatures_default_from_loop
    @plant.build(hw_loop_spec.merge(design_info: { loop_type: 'Heating', supply_temp_f: 180.0, temp_delta_r: 30.0 }), @ctx)
    coil = @factory.build({ obj_type: 'CoilHeatingWater', plant_loop_name: 'HW Loop' }, @ctx).to_CoilHeatingWater.get
    assert_in_delta(OpenStudio.convert(180.0, 'F', 'C').get, coil.ratedInletWaterTemperature, 0.01)
    assert_in_delta(OpenStudio.convert(150.0, 'F', 'C').get, coil.ratedOutletWaterTemperature, 0.01)
  end

  def test_heating_water_coil_leaving_temperature_defaults_from_given_entering
    @plant.build(hw_loop_spec.merge(design_info: { loop_type: 'Heating', supply_temp_f: 180.0, temp_delta_r: 30.0 }), @ctx)
    coil = @factory.build({ obj_type: 'CoilHeatingWater', plant_loop_name: 'HW Loop', ewt_f: 170.0 }, @ctx).to_CoilHeatingWater.get
    assert_in_delta(OpenStudio.convert(170.0, 'F', 'C').get, coil.ratedInletWaterTemperature, 0.01)
    assert_in_delta(OpenStudio.convert(140.0, 'F', 'C').get, coil.ratedOutletWaterTemperature, 0.01)
  end

  # A coil takes a capacity or a UA: EnergyPlus reads each under its own performance input method
  # (test_spec_keys_take_effect.rb has the refusal of both together).
  def test_heating_water_coil_capacity_or_ua
    @plant.build(hw_loop_spec, @ctx)
    coil = @factory.build({ obj_type: 'CoilHeatingWater', name: 'By Capacity', plant_loop_name: 'HW Loop', capacity_btuh: 100_000.0 }, @ctx).to_CoilHeatingWater.get
    assert_in_delta(29_307.1, coil.ratedCapacity.get, 1.0)
    assert_equal('NominalCapacity', coil.performanceInputMethod)
    coil = @factory.build({ obj_type: 'CoilHeatingWater', name: 'By UA', plant_loop_name: 'HW Loop', ua_ip: 1000.0 }, @ctx).to_CoilHeatingWater.get
    assert_in_delta(527.5, coil.uFactorTimesAreaValue.get, 0.5)
    assert_equal('UFactorTimesAreaAndDesignWaterFlowRate', coil.performanceInputMethod)
  end

  def test_heating_water_coil_autosizes_capacity_when_not_given
    @plant.build(hw_loop_spec, @ctx)
    coil = @factory.build({ obj_type: 'CoilHeatingWater', plant_loop_name: 'HW Loop' }, @ctx).to_CoilHeatingWater.get
    assert(coil.isRatedCapacityAutosized)
  end

  def test_district_cooling_autosizes_without_capacity
    district = @factory.build({ obj_type: 'DistrictCooling' }, @ctx)
    assert(district.to_DistrictCooling.is_initialized)
    assert(district.isNominalCapacityAutosized)
  end

  def test_district_cooling_capacity
    district = @factory.build({ obj_type: 'DistrictCooling', capacity_btuh: 100_000.0 }, @ctx)
    assert_in_delta(29_307.1, district.nominalCapacity.get, 1.0)
  end

  # --- a district source with hours of its own ---

  # the lines of the one program in the model
  def program_lines
    @model.getEnergyManagementSystemPrograms.first.body.split("\n").map(&:strip).reject(&:empty?)
  end

  # A district source has no availability schedule. Its schedule_name builds the program that takes
  # it out of its loop's dispatch while the schedule is 0: the plant component's supervisory
  # actuator, released with Null, called inside the HVAC iteration loop.
  def test_district_schedule_builds_the_program_that_turns_the_source_off
    district = @factory.build({ obj_type: 'DistrictCooling', name: 'District Clg', schedule_name: 'AlwaysOff' }, @ctx)

    actuator = @model.getEnergyManagementSystemActuators.first
    assert_equal(district.handle, actuator.actuatedComponent.get.handle)
    assert_equal('Plant Component DistrictCooling', actuator.actuatedComponentType)
    assert_equal('On/Off Supervisory', actuator.actuatedComponentControlType)
    sensor = @model.getEnergyManagementSystemSensors.first
    assert_equal('Schedule Value', sensor.outputVariableOrMeterName)
    assert_equal(@model.alwaysOffDiscreteSchedule.name.get, sensor.keyName)
    assert_equal(['IF ems_District_Clg_schedule > 0', 'SET ems_District_Clg_on = Null', 'ELSE', 'SET ems_District_Clg_on = 0', 'ENDIF'],
                 program_lines)
    manager = @model.getEnergyManagementSystemProgramCallingManagers.first
    assert_equal('InsideHVACSystemIterationLoop', manager.callingPoint)
    assert_equal(%w[ems_District_Clg_hours], manager.programs.map { |program| program.name.get })
    assert_empty(@ctx.messages.select { |message| message[:level] == OpenStudio::Warn })
  end

  def test_district_without_a_schedule_has_no_program
    @factory.build({ obj_type: 'DistrictCooling', name: 'District Clg' }, @ctx)
    assert_empty(@model.getEnergyManagementSystemActuators)
    assert_empty(@model.getEnergyManagementSystemPrograms)
  end

  # EnergyPlus names the actuated component type after its own object, which for district heating
  # is not the OpenStudio class name
  def test_each_district_source_takes_the_actuator_of_its_energyplus_type
    { 'DistrictCooling' => 'Plant Component DistrictCooling', 'DistrictHeatingWater' => 'Plant Component DistrictHeating:Water',
      'DistrictHeatingSteam' => 'Plant Component DistrictHeating:Steam' }.each do |obj_type, component_type|
      source = @factory.build({ obj_type: obj_type, name: "#{obj_type} Source", schedule_name: 'AlwaysOn' }, @ctx)
      actuator = @model.getEnergyManagementSystemActuators.find { |candidate| candidate.actuatedComponent.get.handle == source.handle }
      assert_equal(component_type, actuator.actuatedComponentType, obj_type)
    end
    assert_equal(3, @model.getEnergyManagementSystemPrograms.size)
    assert_equal(3, @model.getEnergyManagementSystemProgramCallingManagers.size)
  end

  # the program refers to its sensor and actuator by name, and an EnergyPlus runtime language name
  # holds letters, digits and underscores only
  def test_district_schedule_program_names_hold_no_other_characters
    @factory.build({ obj_type: 'DistrictCooling', name: 'Bldg-2 Chilled Water (district)', schedule_name: 'AlwaysOn' }, @ctx)
    names = @model.getEnergyManagementSystemSensors.map { |sensor| sensor.name.get } +
            @model.getEnergyManagementSystemActuators.map { |actuator| actuator.name.get } +
            @model.getEnergyManagementSystemPrograms.map { |program| program.name.get }
    assert_equal(3, names.size)
    names.each { |name| assert_match(/\A[A-Za-z]\w*\z/, name) }
    assert_equal("IF #{names[0]} > 0", program_lines.first)
    assert_equal("SET #{names[1]} = Null", program_lines[1])
  end

  def test_district_schedule_builds_under_a_strict_spec_and_in_the_energyplus_input
    spec = chw_loop_spec
    spec[:supply_branches] = [[{ obj_type: 'DistrictCooling', name: 'District Clg', schedule_name: 'AlwaysOff' }],
                              [{ obj_type: 'ChillerElectricEIR', name: 'Chiller' }]]
    OpenstudioStandards::HVAC.apply_hvac(@model, { plant_loop_info: [spec] }, strict: true)

    idf = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    actuator = idf.getObjectsByType('EnergyManagementSystem:Actuator'.to_IddObjectType).first
    assert_equal(['ems_District_Clg_on', 'District Clg', 'Plant Component DistrictCooling', 'On/Off Supervisory'],
                 (0..3).map { |index| actuator.getString(index).get })
    manager = idf.getObjectsByType('EnergyManagementSystem:ProgramCallingManager'.to_IddObjectType).first
    assert_equal('InsideHVACSystemIterationLoop', manager.getString(1).get)
    program = idf.getObjectsByType('EnergyManagementSystem:Program'.to_IddObjectType).first
    assert_equal('SET ems_District_Clg_on = Null', program.getString(2).get)
  end

  # The program is built through the EMS builder, which reuses an actuator by its name and finds
  # the actuated object by name. An actuator that is not on the source would turn nothing off.
  def test_district_schedule_refuses_an_actuator_that_is_not_on_the_source
    other = OpenStudio::Model::DistrictCooling.new(@model)
    other.setName('Other Source')
    taken = OpenStudio::Model::EnergyManagementSystemActuator.new(other, 'Plant Component DistrictCooling', 'On/Off Supervisory')
    taken.setName('ems_District_Clg_on')

    error = assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'DistrictCooling', name: 'District Clg', schedule_name: 'AlwaysOff' }, @ctx)
    end
    assert_includes(error.message, "actuator 'ems_District_Clg_on' is on 'Other Source'")
    assert_empty(@model.getEnergyManagementSystemPrograms)
  end

  # a cooling tower takes no schedule, and says so
  def test_a_schedule_on_a_source_that_takes_none_still_warns
    @factory.build({ obj_type: 'CoolingTowerSingleSpeed', name: 'Tower', schedule_name: 'AlwaysOn' }, @ctx)
    assert(@ctx.messages.any? { |message| message[:message].include?('has no availability schedule') })
    assert_empty(@model.getEnergyManagementSystemPrograms)
  end

  # --- a boiler or a chiller with hours of its own, or never run ---

  def test_a_boiler_and_a_chiller_take_a_schedule_as_a_district_source_does
    { 'BoilerHotWater' => 'Plant Component Boiler:HotWater', 'ChillerElectricEIR' => 'Plant Component Chiller:Electric:EIR' }.each do |obj_type, component_type|
      source = @factory.build({ obj_type: obj_type, name: "#{obj_type} Source", schedule_name: 'AlwaysOn' }, @ctx)
      actuator = @model.getEnergyManagementSystemActuators.find { |candidate| candidate.actuatedComponent.get.handle == source.handle }
      assert_equal(component_type, actuator.actuatedComponentType, obj_type)
      assert_equal('On/Off Supervisory', actuator.actuatedComponentControlType)
    end
    assert_equal(2, @model.getEnergyManagementSystemPrograms.size)
    assert_empty(@ctx.messages.select { |message| message[:level] == OpenStudio::Warn })
  end

  # present_but_off: the source is in the model, and a program that never releases it keeps it out of
  # its loop's dispatch
  def test_present_but_off_builds_the_program_that_never_releases_the_source
    boiler = @factory.build({ obj_type: 'BoilerHotWater', name: 'Boiler 2', present_but_off: true, capacity_btuh: 500_000.0 }, @ctx)

    assert_in_delta(146_535.5, boiler.nominalCapacity.get, 1.0)
    actuator = @model.getEnergyManagementSystemActuators.first
    assert_equal(boiler.handle, actuator.actuatedComponent.get.handle)
    assert_equal('Plant Component Boiler:HotWater', actuator.actuatedComponentType)
    assert_equal('On/Off Supervisory', actuator.actuatedComponentControlType)
    assert_equal(['SET ems_Boiler_2_on = 0'], program_lines)
    manager = @model.getEnergyManagementSystemProgramCallingManagers.first
    assert_equal('InsideHVACSystemIterationLoop', manager.callingPoint)
    assert_equal(%w[ems_Boiler_2_off], manager.programs.map { |program| program.name.get })
    assert_empty(@model.getEnergyManagementSystemSensors)
    assert_empty(@ctx.messages.select { |message| message[:level] == OpenStudio::Warn })
  end

  def test_present_but_off_false_builds_nothing
    @factory.build({ obj_type: 'ChillerElectricEIR', name: 'Chiller', present_but_off: false }, @ctx)
    assert_empty(@model.getEnergyManagementSystemActuators)
    assert_empty(@model.getEnergyManagementSystemPrograms)
  end

  def test_each_source_that_can_be_off_takes_the_actuator_of_its_energyplus_type
    { 'DistrictCooling' => 'Plant Component DistrictCooling', 'DistrictHeatingWater' => 'Plant Component DistrictHeating:Water',
      'BoilerHotWater' => 'Plant Component Boiler:HotWater', 'ChillerElectricEIR' => 'Plant Component Chiller:Electric:EIR' }.each do |obj_type, component_type|
      source = @factory.build({ obj_type: obj_type, name: "#{obj_type} Source", present_but_off: true }, @ctx)
      actuator = @model.getEnergyManagementSystemActuators.find { |candidate| candidate.actuatedComponent.get.handle == source.handle }
      assert_equal(component_type, actuator.actuatedComponentType, obj_type)
    end
  end

  def test_present_but_off_refuses_a_schedule_and_what_is_not_a_source
    error = assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'BoilerHotWater', name: 'Boiler 2', present_but_off: true, schedule_name: 'AlwaysOn' }, @ctx)
    end
    assert_includes(error.message, "BoilerHotWater 'Boiler 2' gives present_but_off and schedule_name 'AlwaysOn'")

    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'PumpVariableSpeed', name: 'Pump', present_but_off: true }, @ctx) }
    assert_includes(error.message, 'present_but_off is for a plant source the loop dispatches')
  end

  # a steam boiler is a hot water boiler in the model: the EnergyPlus input names the steam boiler
  # in its place, in the actuator too
  def test_a_steam_boiler_that_is_off_keeps_its_actuator_in_the_energyplus_input
    spec = { name: 'Steam Loop', fluid_type: 'Steam', design_info: { loop_type: 'Steam', supply_temp_f: 221.0 },
             supply_branches: [[{ obj_type: 'BoilerSteam', name: 'Boiler 1', max_operating_pressure_psig: 10.0 }],
                               [{ obj_type: 'BoilerSteam', name: 'Boiler 2', max_operating_pressure_psig: 10.0, present_but_off: true }]] }
    OpenstudioStandards::HVAC.apply_hvac(@model, { plant_loop_info: [spec] }, strict: true)

    idf = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    OpenstudioStandards::HVAC::EnergyPlusObjects.apply(@model, idf)
    actuator = idf.getObjectsByType('EnergyManagementSystem:Actuator'.to_IddObjectType).first
    assert_equal(['ems_Boiler_2_on', 'Boiler 2', 'Plant Component Boiler:Steam', 'On/Off Supervisory'], (0..3).map { |index| actuator.getString(index).get })
  end

  # --- the capacity of a chilled water coil ---

  def chw_coil(overrides = {})
    spec = chw_loop_spec
    spec[:design_info] = spec[:design_info].merge(temp_delta_r: 12.0)
    @plant.build(spec, @ctx)
    @factory.build({ obj_type: 'CoilCoolingWater', name: 'CW Coil', plant_loop_name: 'CHW Loop' }.merge(overrides), @ctx)
  end

  # a capacity is the design water flow that carries it at the loop's design temperature difference:
  # 480,000 Btu/h at a 12 F rise is 80 gpm
  def test_cooling_water_coil_capacity_is_its_design_water_flow_at_the_loop_rise
    coil = chw_coil(capacity_btuh: 480_000.0)
    assert_in_delta(80.0, OpenStudio.convert(coil.designWaterFlowRate.get, 'm^3/s', 'gal/min').get, 0.2)
    assert(coil.isDesignAirFlowRateAutosized, 'the air side is left to be sized')
  end

  def test_cooling_water_coil_capacity_in_watts_is_the_same_flow
    coil = chw_coil(capacity_w: 140_674.1)
    assert_in_delta(80.0, OpenStudio.convert(coil.designWaterFlowRate.get, 'm^3/s', 'gal/min').get, 0.2)
  end

  # the coil's own rise, when the spec gives both water temperatures: 10 F here, so 96 gpm
  def test_cooling_water_coil_capacity_at_the_rise_of_its_own_water_temperatures
    coil = chw_coil(capacity_btuh: 480_000.0, ewt_f: 44.0, lwt_f: 54.0)
    assert_in_delta(96.0, OpenStudio.convert(coil.designWaterFlowRate.get, 'm^3/s', 'gal/min').get, 0.2)
  end

  def test_cooling_water_coil_without_a_capacity_sizes_its_water_flow
    assert(chw_coil.isDesignWaterFlowRateAutosized)
  end

  def test_cooling_water_coil_capacity_refuses_a_water_flow_too
    error = assert_raises(ArgumentError) { chw_coil(capacity_btuh: 480_000.0, water_flow_gpm: 70.0) }
    assert_includes(error.message, "CoilCoolingWater 'CW Coil' gives a capacity and a water_flow")
  end

  def test_cooling_water_coil_capacity_needs_a_rise
    error = assert_raises(ArgumentError) { chw_coil(capacity_btuh: 480_000.0, ewt_f: 54.0, lwt_f: 44.0) }
    assert_includes(error.message, 'must be above zero')
  end
end
