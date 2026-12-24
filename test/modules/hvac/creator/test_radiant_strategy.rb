require_relative '../../../helpers/minitest_helper'

# A variable-flow low temperature radiant system declares, beside its loop and coils, the slab its
# zone's radiant surfaces are made of, when it is available, and how its slab setpoint is
# controlled. These used to be schema keys no builder read.
class TestHVACCreatorRadiantStrategy < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @hvac = OpenstudioStandards::HVAC
    @lower, @lower_space = box('Lower', 0.0)
    @upper, @upper_space = box('Upper', 3.0)
    spaces = OpenStudio::Model::SpaceVector.new
    [@lower_space, @upper_space].each { |space| spaces << space }
    OpenStudio::Model.matchSurfaces(spaces)
    @hvac.apply_hvac(@model, plant_spec)
  end

  # A 10 m square, 3 m high space in its own zone.
  def box(name, elevation)
    points = OpenStudio::Point3dVector.new
    [[0, 10], [10, 10], [10, 0], [0, 0]].each { |x, y| points << OpenStudio::Point3d.new(x, y, elevation) }
    space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, @model).get
    space.setName("#{name} Space")
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName(name)
    space.setThermalZone(zone)
    [zone, space]
  end

  def plant_spec
    { plant_loop_info: [
      { name: 'HW Loop', design_info: { loop_type: 'Heating', supply_temp_f: 120.0, temp_delta_r: 10.0 },
        supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'HW Pump', pump_head_fth2o: 60.0 }],
        supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', eff: 0.9 }]],
        controls: [{ spm_type: 'Scheduled', spm_temp_f: 120.0 }] },
      { name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 55.0, temp_delta_r: 5.0 },
        supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CHW Pump', pump_head_fth2o: 60.0 }],
        supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', cop: 5.5 }]],
        controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }
    ] }
  end

  def radiant_entry(zone_name, extra = {})
    { zone_name: zone_name,
      zone_equipment: [{ obj_type: 'ZoneHVACLowTempRadiantVarFlow', name: "#{zone_name} Radiant",
                         hot_water_loop_name: 'HW Loop', chilled_water_loop_name: 'CHW Loop' }.merge(extra)] }
  end

  # Build radiant systems in strict mode: nothing in the spec may go unread.
  def build(*entries)
    @hvac.apply_hvac(@model, { zone_info: entries }, strict: true)
  end

  def radiant(zone_name)
    @model.getZoneHVACLowTempRadiantVarFlowByName("#{zone_name} Radiant").get
  end

  def surface(space, type)
    space.surfaces.find { |candidate| candidate.surfaceType == type }
  end

  def slab(surface)
    construction = surface.construction.get.to_ConstructionWithInternalSource.get
    [construction.layers.map { |layer| layer.name.get }, construction.sourcePresentAfterLayerNumber]
  end

  def day_values(schedule)
    day = schedule.to_ScheduleRuleset.get.defaultDaySchedule
    day.times.map { |time| time.totalHours.round(2) }.zip(day.values)
  end

  def add_people(space)
    definition = OpenStudio::Model::PeopleDefinition.new(@model)
    definition.setNumberofPeople(10.0)
    people = OpenStudio::Model::People.new(definition)
    people.setSpace(space)
    occupancy = OpenStudio::Model::ScheduleRuleset.new(@model)
    occupancy.setName('Occupancy')
    occupancy.defaultDaySchedule.addValue(OpenStudio::Time.new(0, 8, 0, 0), 0.0)
    occupancy.defaultDaySchedule.addValue(OpenStudio::Time.new(0, 17, 0, 0), 1.0)
    occupancy.defaultDaySchedule.addValue(OpenStudio::Time.new(0, 24, 0, 0), 0.0)
    people.setNumberofPeopleSchedule(occupancy)
  end

  # --- slab constructions ---

  OUTER = 'Creator Radiant Concrete 3.5in'.freeze
  INNER = 'Creator Radiant Concrete 1.5in'.freeze
  INSULATION = 'Creator Radiant Insulation 4in'.freeze

  def test_bare_slab_goes_on_the_floor_and_the_ceiling_below_it
    build(radiant_entry('Upper', radiant_type: 'floor'))
    # layers run from outside to inside, and the tubes are 1.5 in. from the room above
    assert_equal([[OUTER, INNER], 1], slab(surface(@upper_space, 'Floor')))
    assert_equal([[INNER, OUTER], 1], slab(surface(@lower_space, 'RoofCeiling')))
    refute(surface(@lower_space, 'Floor').construction.is_initialized, 'the zone below keeps its own floor')
  end

  def test_a_slab_on_the_ground_is_insulated
    build(radiant_entry('Lower', radiant_type: 'floor', include_carpet: true))
    assert_equal([[INSULATION, OUTER, INNER, 'Creator Radiant Carpet Tile 0.25in'], 2], slab(surface(@lower_space, 'Floor')))
  end

  def test_carpet_lies_on_top_of_a_radiant_floor
    build(radiant_entry('Upper', radiant_type: 'floor', include_carpet: true, carpet_thickness_in: 0.5))
    carpet = 'Creator Radiant Carpet Tile 0.5in'
    assert_equal([[OUTER, INNER, carpet], 1], slab(surface(@upper_space, 'Floor')))
    assert_equal([[carpet, INNER, OUTER], 2], slab(surface(@lower_space, 'RoofCeiling')))
    assert_in_delta(0.0127, @model.getStandardOpaqueMaterialByName(carpet).get.thickness, 1e-9)
  end

  def test_carpet_thickness_defaults_to_a_quarter_inch_and_takes_millimetres
    build(radiant_entry('Upper', include_carpet: true))
    assert(@model.getStandardOpaqueMaterialByName('Creator Radiant Carpet Tile 0.25in').is_initialized)
    build(radiant_entry('Lower', include_carpet: true, carpet_thickness_mm: 10.0))
    assert_in_delta(0.010, @model.getStandardOpaqueMaterialByName('Creator Radiant Carpet Tile 0.39in').get.thickness, 1e-9)
  end

  # OpenStudio's own default is the ceiling, so a system with no radiant_type had its slab on the floor
  # and no surface to work through.
  def test_a_system_with_no_radiant_type_works_through_the_floor_its_slab_is_on
    build(radiant_entry('Upper'))
    assert_equal('Floors', radiant('Upper').radiantSurfaceType.get)
  end

  # A radiant ceiling used to put the slab on the zone's floor. The carpet is on the floor above.
  def test_a_radiant_ceiling_takes_the_slab_with_the_carpet_on_the_floor_above
    build(radiant_entry('Lower', radiant_type: 'ceiling', include_carpet: true))
    carpet = 'Creator Radiant Carpet Tile 0.25in'
    assert_equal('Ceilings', radiant('Lower').radiantSurfaceType.get)
    assert_equal([[carpet, OUTER, INNER], 2], slab(surface(@lower_space, 'RoofCeiling')))
    assert_equal([[INNER, OUTER, carpet], 1], slab(surface(@upper_space, 'Floor')))
    refute(surface(@lower_space, 'Floor').construction.is_initialized)
  end

  # A radiant roof used to be bare concrete, whatever insulation the roof had.
  def test_a_radiant_roof_is_insulated_and_has_no_carpet_over_it
    build(radiant_entry('Upper', radiant_type: 'ceiling', include_carpet: true))
    assert_equal([['Roof Membrane - Highly Reflective', 'Creator Radiant Insulation 10in', OUTER, INNER], 3], slab(surface(@upper_space, 'RoofCeiling')))
  end

  # --- availability ---

  def test_availability_defaults_to_always_on
    build(radiant_entry('Upper'), radiant_entry('Lower', radiant_availability_type: 'all_day'))
    always_on = @model.alwaysOnDiscreteSchedule.name.get
    assert_equal(always_on, radiant('Upper').availabilitySchedule.name.get)
    assert_equal(always_on, radiant('Lower').availabilitySchedule.name.get)
  end

  def test_availability_presets
    build(radiant_entry('Upper', radiant_availability_type: 'precool'),
          radiant_entry('Lower', radiant_availability_type: 'afternoon_shutoff'))
    assert_equal([[10.0, 1.0], [22.0, 0.0], [24.0, 1.0]], day_values(radiant('Upper').availabilitySchedule))
    assert_equal([[15.0, 1.0], [22.0, 0.0], [24.0, 1.0]], day_values(radiant('Lower').availabilitySchedule))
  end

  def test_occupancy_availability_follows_the_occupied_hours
    build(radiant_entry('Upper', radiant_availability_type: 'occupancy', model_occ_hr_start: 7.5, model_occ_hr_end: 19.0),
          radiant_entry('Lower', radiant_availability_type: 'occupancy'))
    assert_equal([[7.5, 0.0], [19.0, 1.0], [24.0, 0.0]], day_values(radiant('Upper').availabilitySchedule))
    assert_equal([[6.0, 0.0], [18.0, 1.0], [24.0, 0.0]], day_values(radiant('Lower').availabilitySchedule))
  end

  def test_lockout_takes_the_place_of_the_preset
    build(radiant_entry('Upper', radiant_lockout: true, radiant_lockout_start_time: 13.0, radiant_lockout_end_time: 19.5),
          radiant_entry('Lower', radiant_lockout: true))
    assert_equal([[13.0, 1.0], [19.5, 0.0], [24.0, 1.0]], day_values(radiant('Upper').availabilitySchedule))
    assert_equal([[12.0, 1.0], [20.0, 0.0], [24.0, 1.0]], day_values(radiant('Lower').availabilitySchedule))
  end

  def test_radiant_systems_with_the_same_preset_share_its_schedule
    build(radiant_entry('Upper', radiant_availability_type: 'precool'), radiant_entry('Lower', radiant_availability_type: 'precool'))
    assert_equal(radiant('Upper').availabilitySchedule.handle, radiant('Lower').availabilitySchedule.handle)
  end

  def test_a_named_schedule_and_a_preset_together_are_refused
    error = assert_raises(ArgumentError) { build(radiant_entry('Upper', schedule_name: 'AlwaysOn', radiant_availability_type: 'precool')) }
    assert_match(/schedule_name names the availability schedule, so it cannot be given with radiant_availability_type or radiant_lockout/, error.message)
  end

  def test_an_unknown_availability_preset_is_refused
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, { zone_info: [radiant_entry('Upper', radiant_availability_type: 'weekends')] }) }
    assert_match(/radiant_availability_type 'weekends' is not one of all_day, precool, afternoon_shutoff, occupancy/, error.message)
  end

  # --- control strategies ---

  def test_no_strategy_leaves_the_control_schedules
    build(radiant_entry('Upper', control_strategy: 'none'))
    assert_empty(@model.getEnergyManagementSystemPrograms)
    assert_equal('Radiant Heating Control Temp', radiant('Upper').heatingCoil.get.to_CoilHeatingLowTempRadiantVarFlow.get.heatingControlTemperatureSchedule.get.name.get)
  end

  def test_constant_control_holds_the_slab_at_22_c
    build(radiant_entry('Upper', control_strategy: 'constant_control', switch_over_time_hr: 12.0))
    unit = radiant('Upper')
    assert_equal('SurfaceFaceTemperature', unit.temperatureControlType)
    heating = unit.heatingCoil.get.to_CoilHeatingLowTempRadiantVarFlow.get.heatingControlTemperatureSchedule.get
    cooling = unit.coolingCoil.get.to_CoilCoolingLowTempRadiantVarFlow.get.coolingControlTemperatureSchedule.get
    assert_equal([[24.0, 22.0]], day_values(heating))
    assert_equal([[24.0, 22.1]], day_values(cooling))
    assert_equal([[24.0, 12.0]], day_values(unit.changeoverDelayTimePeriodSchedule.get))
  end

  def test_proportional_control_from_stated_occupied_hours
    build(radiant_entry('Upper', control_strategy: 'proportional_control', use_zone_occupancy_for_control: false,
                                 model_occ_hr_start: 7.0, model_occ_hr_end: 19.0, proportional_gain: 0.2,
                                 temperature_control_type: 'SurfaceInteriorTemperature'))
    assert_equal('SurfaceInteriorTemperature', radiant('Upper').temperatureControlType)
    assert_match(/SET prp_k\s+= 0\.2$/, @model.getEnergyManagementSystemProgramByName('Set_Constant_Values').get.body)
    occupied = @model.getScheduleRulesetByName('Whole Building Radiant System Occupied Schedule').get
    assert_equal([[7.0, 0.0], [19.0, 1.0], [24.0, 0.0]], day_values(occupied))
    assert(@model.getEnergyManagementSystemProgramByName('ems_Upper_Calculate_Slab_Ctrl_Setpoint').is_initialized)
    thermostat = @upper.thermostatSetpointDualSetpoint.get
    assert_equal('Radiant System Heating Setpoint', thermostat.heatingSetpointTemperatureSchedule.get.name.get)
    assert_equal([[24.0, 24.0]], day_values(radiant('Upper').changeoverDelayTimePeriodSchedule.get))
  end

  def test_proportional_control_from_the_zones_own_occupancy
    add_people(@upper_space)
    build(radiant_entry('Upper', control_strategy: 'proportional_control', occupied_percentage_threshold: 0.25))
    assert(@model.getScheduleRulesetByName('Upper Radiant System Occupied Schedule').is_initialized)
    assert_match(/SET prp_k\s+= 0\.3$/, @model.getEnergyManagementSystemProgramByName('Set_Constant_Values').get.body)
  end

  def test_proportional_control_from_zone_occupancy_needs_people
    error = assert_raises(ArgumentError) { build(radiant_entry('Upper', control_strategy: 'proportional_control')) }
    assert_match(/use_zone_occupancy_for_control needs people in zone 'Upper', which has none/, error.message)
  end

  def test_outdoor_air_control_needs_a_weather_file
    error = assert_raises(ArgumentError) { build(radiant_entry('Upper', control_strategy: 'oa_based_control')) }
    assert_match(/'oa_based_control' sets the slab setpoint from the rolling mean outdoor temperature of the weather file, and the model has none/, error.message)
  end

  def test_outdoor_air_control_follows_the_reset
    OpenstudioStandards::Weather.model_set_building_location(@model, climate_zone: 'ASHRAE 169-2013-4A')
    build(radiant_entry('Upper', control_strategy: 'oa_based_control',
                                 slab_setpoint_reset: { setpoint_at_oat_low_f: 75.0, oat_low_f: 60.0, setpoint_at_oat_high_c: 20.0, oat_high_f: 85.0 }))
    unit = radiant('Upper')
    heating = unit.heatingCoil.get.to_CoilHeatingLowTempRadiantVarFlow.get.heatingControlTemperatureSchedule.get
    cooling = unit.coolingCoil.get.to_CoilCoolingLowTempRadiantVarFlow.get.coolingControlTemperatureSchedule.get
    assert_equal('Sch_Radiant_SlabSetP_Based_On_Rolling_Mean_OAT', heating.name.get)
    assert_equal(heating.handle, cooling.handle)
    values = heating.to_ScheduleFixedInterval.get.timeSeries.values
    setpoints = (0...values.size).map { |index| values[index] }
    assert_equal(8760, setpoints.size)
    # between the two ends of the reset: 20 C (given in SI) and 75 F
    assert_in_delta(20.0, setpoints.min, 0.05)
    assert_in_delta(OpenStudio.convert(75.0, 'F', 'C').get, setpoints.max, 0.05)
  end

  def test_a_strategy_needs_a_slab_control_temperature
    error = assert_raises(ArgumentError) do
      build(radiant_entry('Upper', control_strategy: 'constant_control', temperature_control_type: 'MeanAirTemperature'))
    end
    assert_match(/control_strategy 'constant_control' controls a slab temperature, so temperature_control_type must be one of SurfaceFaceTemperature, SurfaceInteriorTemperature, not 'MeanAirTemperature'/, error.message)
  end

  # A strategy gives both coils one slab setpoint. EnergyPlus stops on that ("Overlapping heating
  # and cooling control temps") unless the system reaches zero flow at its setpoint.
  def test_a_strategy_sets_zero_flow_at_the_setpoint
    build(radiant_entry('Upper', control_strategy: 'constant_control'), radiant_entry('Lower'))
    assert_equal('ZeroFlowPower', radiant('Upper').setpointControlType)
    assert_equal('HalfFlowPower', radiant('Lower').setpointControlType, 'without a strategy the default is left alone')
  end
  
  def test_a_strategy_refuses_half_flow_at_the_setpoint
    error = assert_raises(ArgumentError) do
      build(radiant_entry('Upper', control_strategy: 'constant_control', setpoint_control_type: 'HalfFlowPower'))
    end
    assert_match(/EnergyPlus runs only with setpoint_control_type 'ZeroFlowPower' \(the default with a strategy\), not 'HalfFlowPower'/, error.message)
  end
  
  # The shared control methods keep the switch-over time and the gain in one model-wide schedule and
  # program, so a second radiant system stating another value used to be dropped without comment.
  def test_model_wide_settings_must_agree_between_radiant_systems
    error = assert_raises(ArgumentError) do
      build(radiant_entry('Upper', control_strategy: 'constant_control', switch_over_time_hr: 12.0),
            radiant_entry('Lower', control_strategy: 'constant_control', switch_over_time_hr: 6.0))
    end
    assert_match(/'Lower Radiant': switch_over_time_hr 6.0 differs from 12.0 on ZoneHVACLowTempRadiantVarFlow 'Upper Radiant'; it is one value for every radiant system in the model/, error.message)
  end

  def test_radiant_systems_that_agree_build_together
    build(radiant_entry('Upper', control_strategy: 'proportional_control', use_zone_occupancy_for_control: false, proportional_gain: 0.25),
          radiant_entry('Lower', control_strategy: 'proportional_control', use_zone_occupancy_for_control: false, proportional_gain: 0.25))
    assert(@model.getEnergyManagementSystemProgramByName('ems_Lower_Calculate_Slab_Ctrl_Setpoint').is_initialized)
    assert(@model.getEnergyManagementSystemProgramByName('ems_Upper_Calculate_Slab_Ctrl_Setpoint').is_initialized)
  end

  def test_control_zone_names_is_no_longer_a_key
    refute_includes(@hvac::ComponentFactory.allowed_keys_for('ZoneHVACLowTempRadiantVarFlow'), 'control_zone_names')
  end

  # Every key of the full strategy is schema-valid.
  def test_the_full_strategy_is_schema_valid
    spec = { zone_info: [radiant_entry('Upper', radiant_type: 'ceiling', include_carpet: true, carpet_thickness_mm: 8.0,
                                                radiant_lockout: true, radiant_lockout_start_time: 12.0, radiant_lockout_end_time: 20.0,
                                                control_strategy: 'oa_based_control', switch_over_time_hr: 24.0,
                                                slab_setpoint_reset: { setpoint_at_oat_low_f: 73.0, oat_low_f: 65.0, setpoint_at_oat_high_f: 68.0, oat_high_f: 80.0 })] }
    errors = @hvac::Validation.schema_errors(spec)
    skip('json_schemer is not installed') if errors.nil?

    assert_empty(errors)
  end
end
