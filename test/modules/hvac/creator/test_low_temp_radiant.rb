require_relative '../../../helpers/minitest_helper'
require_relative 'legacy_reference'

# model_add_low_temp_radiant builds from a spec. These tests compare what it builds with what the
# method built before, and check the slab and the existing plant loop entries that spec is made of.
class TestHVACCreatorLowTempRadiant < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  # Two 10 m square stories with people and a thermostat, the lower one on the ground, and beside them
  # a room over outdoor air.
  def build_model(climate_zone: 'ASHRAE 169-2013-5B', loops: true)
    model = OpenStudio::Model::Model.new
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: climate_zone) unless climate_zone.nil?
    spaces = OpenStudio::Model::SpaceVector.new
    [['Lower', 0.0, 0.0], ['Upper', 0.0, 3.0], ['Bridge', 10.0, 3.0]].each { |name, east, height| spaces << add_room(model, name, east, height) }
    OpenStudio::Model.matchSurfaces(spaces)
    surface(model, 'Bridge Floor').setOutsideBoundaryCondition('Outdoors')
    if loops
      @hvac.model_get_or_add_hot_water_loop(model, 'DistrictHeating', hot_water_loop_type: 'LowTemperature')
      @hvac.model_get_or_add_chilled_water_loop(model, 'DistrictCooling')
    end
    model
  end

  def add_room(model, name, east, height)
    points = OpenStudio::Point3dVector.new
    [[0, 10], [10, 10], [10, 0], [0, 0]].each { |x, y| points << OpenStudio::Point3d.new(x + east, y, height) }
    space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, model).get
    space.setName("#{name} Space")
    space.surfaces.each { |surface| surface.setName("#{name} #{surface.surfaceType} #{surface.surfaceType == 'Wall' ? surface.azimuth.round(2) : ''}".strip) }
    zone = OpenStudio::Model::ThermalZone.new(model)
    zone.setName(name)
    zone.additionalProperties.setFeature('zone_group', 'Rooms')
    space.setThermalZone(zone)
    thermostat = OpenStudio::Model::ThermostatSetpointDualSetpoint.new(model)
    { 'Heating' => 21.0, 'Cooling' => 24.0 }.each do |mode, value|
      schedule = OpenstudioStandards::Schedules.create_constant_schedule_ruleset(model, value, name: "Room #{mode} Setpoint", schedule_type_limit: 'Temperature')
      thermostat.public_send("set#{mode}SetpointTemperatureSchedule", schedule)
    end
    zone.setThermostatSetpointDualSetpoint(thermostat)
    add_people(model, space)
    space
  end

  def add_people(model, space)
    people = OpenStudio::Model::People.new(OpenStudio::Model::PeopleDefinition.new(model).tap { |definition| definition.setNumberofPeople(10.0) })
    people.setSpace(space)
    schedule = model.getScheduleRulesetByName('Occupancy')
    if schedule.empty?
      schedule = OpenStudio::Model::ScheduleRuleset.new(model)
      schedule.setName('Occupancy')
      [[8, 0.0], [17, 1.0], [24, 0.0]].each { |hour, value| schedule.defaultDaySchedule.addValue(OpenStudio::Time.new(0, hour, 0, 0), value) }
    else
      schedule = schedule.get
    end
    people.setNumberofPeopleSchedule(schedule)
  end

  def zones(model)
    model.getThermalZones.sort_by(&:nameString)
  end

  def loops(model)
    [model.getPlantLoopByName('Hot Water Loop').get, model.getPlantLoopByName('Chilled Water Loop').get]
  end

  def surface(model, name)
    model.getSurfaceByName(name).get
  end

  # --- a model as values to compare, which leaves out what an object is called where that changed ---

  def layers(surface)
    construction = surface.construction
    return nil if construction.empty?

    layered = construction.get.to_ConstructionWithInternalSource
    return construction.get.nameString if layered.empty?

    materials = layered.get.layers.map { |layer| layer.to_StandardOpaqueMaterial.get }
    { layers: materials.map { |m| [m.roughness, m.thickness, m.conductivity, m.density, m.specificHeat, m.thermalAbsorptance, m.solarAbsorptance, m.visibleAbsorptance].map { |v| v.is_a?(Float) ? v.round(6) : v } },
      tubes_after: layered.get.sourcePresentAfterLayerNumber, spacing: layered.get.tubeSpacing.round(6) }
  end

  def day(schedule)
    ruleset = schedule.to_ScheduleRuleset
    return [0, [[24.0, 1.0]]] if schedule.nameString == 'Always On Discrete'
    return schedule.nameString if ruleset.empty?

    profile = ruleset.get.defaultDaySchedule
    [ruleset.get.scheduleRules.size, profile.times.map { |time| time.totalHours.round(2) }.zip(profile.values.map { |value| value.round(4) })]
  end

  def loop_values(loop)
    sizing = loop.sizingPlant
    managers = loop.supplyOutletNode.setpointManagers.map do |manager|
      scheduled = manager.to_SetpointManagerScheduled
      reset = manager.to_SetpointManagerOutdoorAirReset
      if scheduled.is_initialized then [manager.nameString, scheduled.get.schedule.nameString, day(scheduled.get.schedule)]
      else [manager.nameString, reset.get.setpointatOutdoorLowTemperature.round(4), reset.get.outdoorLowTemperature.round(4), reset.get.setpointatOutdoorHighTemperature.round(4), reset.get.outdoorHighTemperature.round(4)]
      end
    end
    { exit: sizing.designLoopExitTemperature.round(4), delta: sizing.loopDesignTemperatureDifference.round(4), managers: managers,
      availability: loop.availabilityManagers.map { |manager| manager.iddObjectType.valueName },
      demand: loop.demandComponents.map { |component| component.iddObjectType.valueName }.tally }
  end

  def radiant_values(radiant)
    heating = radiant.heatingCoil.get.to_CoilHeatingLowTempRadiantVarFlow.get
    cooling = radiant.coolingCoil.get.to_CoilCoolingLowTempRadiantVarFlow.get
    { name: radiant.nameString, coils: [heating.nameString, cooling.nameString], type: radiant.radiantSurfaceType.get, available: day(radiant.availabilitySchedule),
      tube: radiant.hydronicTubingInsideDiameter, circuits: radiant.numberofCircuits, circuit: radiant.circuitLength,
      control: radiant.temperatureControlType, setpoint: radiant.setpointControlType,
      changeover: radiant.changeoverDelayTimePeriodSchedule.is_initialized ? day(radiant.changeoverDelayTimePeriodSchedule.get) : nil,
      heating: [day(heating.heatingControlTemperatureSchedule.get), heating.heatingControlThrottlingRange],
      cooling: [day(cooling.coolingControlTemperatureSchedule.get), cooling.coolingControlThrottlingRange] }
  end

  def values(model)
    thermostats = zones(model).map { |zone| zone.thermostatSetpointDualSetpoint.get }
    { surfaces: model.getSurfaces.sort_by(&:nameString).to_h { |s| [s.nameString, [s.outsideBoundaryCondition, layers(s)]] },
      loops: loops(model).map { |loop| loop_values(loop) },
      radiants: model.getZoneHVACLowTempRadiantVarFlows.sort_by(&:nameString).map { |radiant| radiant_values(radiant) },
      thermostats: thermostats.map { |t| [day(t.heatingSetpointTemperatureSchedule.get), day(t.coolingSetpointTemperatureSchedule.get)] },
      programs: model.getEnergyManagementSystemPrograms.map { |program| [program.nameString, program.body.gsub(/\{[0-9a-f-]{36}\}/i, '{}')] }.sort,
      managers: model.getEnergyManagementSystemProgramCallingManagers.map { |manager| [manager.nameString, manager.callingPoint, manager.programs.map(&:nameString).sort] }.sort,
      sensors: model.getEnergyManagementSystemSensors.map { |sensor| [sensor.nameString, sensor.outputVariableOrMeterName, sensor.keyName] }.sort,
      actuators: model.getEnergyManagementSystemActuators.map { |actuator| [actuator.nameString, actuator.actuatedComponentControlType] }.sort }
  end

  # What the method built before, and what it builds now.
  def assert_builds_the_same(climate_zone: 'ASHRAE 169-2013-5B', but: [], **options)
    skip("pinned legacy reference unavailable: #{LegacyReference.unavailable_reason}") unless LegacyReference.available?
    before, now = [LegacyReference.hvac, @hvac].map do |hvac|
      model = build_model(climate_zone: climate_zone)
      radiants = hvac.model_add_low_temp_radiant(model, zones(model), *loops(model), **options)
      assert_equal(zones(model).map { |zone| "#{zone.name} Radiant Loop" }, radiants.map(&:nameString))
      yield model if block_given?
      values(model)
    end
    before.except(*but).each { |part, expected| expected.is_a?(Hash) ? expected.each { |key, value| assert_equal(value, now[part][key], "#{part} #{key}") } : assert_equal(expected, now[part], part.to_s) }
  end

  # --- the same system as before ---

  def test_radiant_floor
    assert_builds_the_same
  end

  def test_radiant_ceiling
    assert_builds_the_same(radiant_type: 'ceiling')
  end

  def test_slab_without_carpet_or_with_another
    assert_builds_the_same(include_carpet: false)
    assert_builds_the_same(radiant_type: 'ceiling', include_carpet: false)
    assert_builds_the_same(carpet_thickness_in: 0.5)
  end

  def test_insulation_and_water_temperature_by_climate_zone
    ['ASHRAE 169-2013-1A', 'ASHRAE 169-2013-3B', 'ASHRAE 169-2013-6A', 'ASHRAE 169-2013-8A'].each do |climate_zone|
      assert_builds_the_same(climate_zone: climate_zone, control_strategy: 'none')
    end
    assert_builds_the_same(climate_zone: 'ASHRAE 169-2013-7A', control_strategy: 'none', radiant_type: 'ceiling')
    assert_builds_the_same(climate_zone: nil, control_strategy: 'none')
  end

  def test_control_strategies
    assert_builds_the_same(control_strategy: 'oa_based_control', slab_sp_at_oat_low: 75, slab_oat_high: 82)
    assert_builds_the_same(control_strategy: 'constant_control', switch_over_time: 12.0)
    assert_builds_the_same(use_zone_occupancy_for_control: false, model_occ_hr_start: 7.5, model_occ_hr_end: 19.0, proportional_gain: 0.2)
    assert_builds_the_same(occupied_percentage_threshold: 0.5, radiant_temperature_control_type: 'SurfaceInteriorTemperature')
  end

  def test_availability
    %w[all_day precool afternoon_shutoff occupancy].each { |type| assert_builds_the_same(control_strategy: 'none', radiant_availability_type: type) }
    assert_builds_the_same(control_strategy: 'none', radiant_lockout: true, radiant_lockout_start_time: 13.5)
  end

  def test_two_pipe
    assert_builds_the_same(two_pipe_system: true, two_pipe_lockout_temperature: 60.0)
  end

  def test_supply_water_temperature_control
    assert_builds_the_same(plant_supply_water_temperature_control: true, hwsp_at_oat_low: 115.0)
  end

  # --- what is different ---

  # The programs that count the zones that call for heating or cooling were made before the slab
  # control gave the zones its thermostat schedules, so they compared the air with the ones it
  # replaced. They now read the thermostat the zone has.
  def test_plant_control_by_zone_demand_reads_the_thermostat_in_effect
    options = { two_pipe_system: true, two_pipe_control_strategy: 'zone_demand', plant_supply_water_temperature_control: true,
                plant_supply_water_temperature_control_strategy: 'zone_demand' }
    assert_builds_the_same(but: %i[programs sensors], **options)
    # with no slab control the thermostats stay, and all of it is the same
    assert_builds_the_same(control_strategy: 'none', **options)

    model = build_model
    @hvac.model_add_low_temp_radiant(model, zones(model), *loops(model), **options)
    setpoints = model.getEnergyManagementSystemSensors.map(&:keyName).grep(/Setpoint/).uniq.sort
    assert_equal(['Radiant System Cooling Setpoint', 'Radiant System Heating Setpoint'], setpoints)
    read = model.getEnergyManagementSystemProgramByName('Determine_Zone_Cooling_Needs').get.body.scan(/ems_\w+/).uniq
    assert_empty(read - model.getEnergyManagementSystemSensors.map(&:nameString), 'every sensor the program reads is there')
  end

  # The slab program of a zone with no people found it never occupied, and never changed the slab's
  # setpoint from 20 C, all year.
  def test_a_zone_without_people_follows_the_stated_hours
    model = build_model
    model.getSpaceByName('Bridge Space').get.people.each(&:remove)
    @hvac.model_add_low_temp_radiant(model, zones(model), *loops(model))
    occupied = model.getEnergyManagementSystemSensors.to_h { |sensor| [sensor.nameString, sensor.keyName] }
    assert_equal('Whole Building Radiant System Occupied Schedule', occupied['ems_Bridge_occupied_status'])
    assert_equal('Upper Radiant System Occupied Schedule', occupied['ems_Upper_occupied_status'])
  end

  def test_an_f_factor_floor_is_changed_to_one_on_the_ground
    model = build_model
    floor = surface(model, 'Lower Floor')
    floor.setConstruction(OpenStudio::Model::FFactorGroundFloorConstruction.new(model, 1.2, 100.0, 40.0))
    floor.setOutsideBoundaryCondition('GroundFCfactorMethod')
    @hvac.model_add_low_temp_radiant(model, zones(model), *loops(model))
    assert_equal('Ground', floor.outsideBoundaryCondition)
    assert(floor.construction.get.to_ConstructionWithInternalSource.is_initialized)
  end

  def test_it_needs_both_loops
    model = build_model
    assert_raises(ArgumentError) { @hvac.model_add_low_temp_radiant(model, zones(model), loops(model).first, nil) }
  end

  # --- the spec of it ---

  def test_its_spec_can_be_captured
    [{ radiant_type: 'floor' }, { radiant_type: 'ceiling', two_pipe_system: true, two_pipe_control_strategy: 'zone_demand' },
     { plant_supply_water_temperature_control: true }].each do |options|
      model = build_model
      spec = @hvac.capture_hvac_spec(model) { |copy| @hvac.model_add_low_temp_radiant(copy, zones(copy), *loops(copy), **options) }
      assert_equal([true, true], spec[:plant_loop_info].map { |entry| entry[:existing] })
      assert_equal(1, spec[:zone_info].size, 'one entry for the zone group')
      assert_equal('Rooms', spec[:zone_info].first[:zone_group])
      unit = spec[:zone_info].first[:zone_equipment].first
      assert_equal(4, unit[:slab][:ground_insulation_in])
      assert_equal(options[:radiant_type] == 'ceiling' ? 10 : 5, unit[:slab][:exposed_insulation_in])
      @hvac.apply_hvac(model, spec, strict: true)
      assert_equal(3, model.getZoneHVACLowTempRadiantVarFlows.size)
    end
  end

  # The entry that makes a loop gets the temperatures the radiant system changes it to.
  def test_a_captured_loop_has_the_radiant_water_temperatures
    model = build_model(loops: false)
    spec = @hvac.capture_hvac_spec(model) do |copy|
      hot = @hvac.model_get_or_add_hot_water_loop(copy, 'NaturalGas')
      chilled = @hvac.model_get_or_add_chilled_water_loop(copy, 'Electricity', chilled_water_loop_cooling_type: 'WaterCooled')
      @hvac.model_add_low_temp_radiant(copy, zones(copy), hot, chilled)
    end
    assert_equal(%w[Chilled\ Water\ Loop Condenser\ Water\ Loop Hot\ Water\ Loop], spec[:plant_loop_info].map { |entry| entry[:name] }.sort)
    refute(spec[:plant_loop_info].any? { |entry| entry.key?(:existing) })
    hot = spec[:plant_loop_info].find { |entry| entry[:name] == 'Hot Water Loop' }
    assert_equal([110.0, 10.0], hot[:design_info].values_at(:supply_temp_f, :temp_delta_r))
    assert_equal(['Hot Water Loop Temp - 110F'], hot[:controls].map { |control| control[:spm_sch_name] })
  end

  # --- a slab made of what is there ---

  def constructions(model)
    concrete = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', 0.2, 1.7, 2240.0, 830.0)
    concrete.setName('Heavy Concrete')
    insulation = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'Rough', 0.05, 0.03, 40.0, 1200.0)
    insulation.setName('Board')
    carpet = OpenStudio::Model::MasslessOpaqueMaterial.new(model, 'Rough', 0.2)
    carpet.setName('Carpet')
    deck = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'Smooth', 0.0015, 45.0, 7824.0, 500.0)
    deck.setName('Metal Deck')
    { 'Floor' => [insulation, concrete, carpet], 'Interior' => [concrete, carpet], 'Roof' => [insulation, deck] }.each do |name, materials|
      vector = OpenStudio::Model::MaterialVector.new
      materials.each { |material| vector << material }
      construction = OpenStudio::Model::Construction.new(model)
      construction.setLayers(vector)
      construction.setName("Own #{name}")
    end
    { 'Lower Floor' => 'Floor', 'Upper Floor' => 'Interior', 'Bridge Floor' => 'Floor', 'Upper RoofCeiling' => 'Roof', 'Bridge RoofCeiling' => 'Roof' }.each do |name, construction|
      surface(model, name).setConstruction(model.getConstructionByName("Own #{construction}").get)
    end
    model
  end

  def radiant_spec(slab, zone_names: %w[Lower Upper Bridge], **extra)
    { zone_info: zone_names.map do |zone|
      { zone_name: zone, zone_equipment: [{ obj_type: 'ZoneHVACLowTempRadiantVarFlow', name: "#{zone} Radiant", hot_water_loop_name: 'Hot Water Loop',
                                            chilled_water_loop_name: 'Chilled Water Loop', slab: slab }.compact.merge(extra)] }
    end }
  end

  def resistance(construction)
    construction.to_LayeredConstruction.get.layers.sum { |layer| 1.0 / layer.to_OpaqueMaterial.get.thermalConductance }
  end

  def test_tubes_in_the_existing_concrete
    model = constructions(build_model)
    before = resistance(surface(model, 'Lower Floor').construction.get)
    @hvac.apply_hvac(model, radiant_spec({ ground: 'existing', exposed: 'existing', interior: 'existing', tube_depth_in: 2.0, tube_spacing_in: 6.0 }), strict: true)

    slab = surface(model, 'Lower Floor').construction.get.to_ConstructionWithInternalSource.get
    assert_equal(['Board', 'Heavy Concrete 5.87in', 'Heavy Concrete 2in', 'Carpet'], slab.layers.map(&:nameString))
    assert_equal(2, slab.sourcePresentAfterLayerNumber)
    assert_in_delta(0.1524, slab.tubeSpacing, 1e-6)
    assert_in_delta(before, resistance(slab), 1e-6)
    assert_equal(slab.handle, surface(model, 'Bridge Floor').construction.get.handle, 'one construction for both floors')

    above = surface(model, 'Upper Floor').construction.get.to_ConstructionWithInternalSource.get
    below = surface(model, 'Lower RoofCeiling').construction.get.to_ConstructionWithInternalSource.get
    assert_equal(above.layers.map(&:nameString), below.layers.map(&:nameString).reverse)
    assert_equal([1, 2], [above, below].map(&:sourcePresentAfterLayerNumber))
    assert_equal('Own Roof', surface(model, 'Upper RoofCeiling').construction.get.nameString)
  end

  def test_only_the_surfaces_asked_for
    model = constructions(build_model)
    @hvac.apply_hvac(model, radiant_spec({ ground: 'new', exposed: 'none', interior: 'existing', ground_insulation_in: 0 }), strict: false)
    assert_equal('Own Floor', surface(model, 'Bridge Floor').construction.get.nameString)
    ground = surface(model, 'Lower Floor').construction.get.to_ConstructionWithInternalSource.get
    assert_equal(['Creator Radiant Concrete 3.5in', 'Creator Radiant Concrete 1.5in'], ground.layers.map(&:nameString), 'no insulation')
  end

  def test_a_zone_left_with_no_radiant_surface_is_reported
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(build_model, radiant_spec({ exposed: 'none' }, zone_names: ['Bridge']), strict: true) }
    assert_match(/zone 'Bridge' has no floor with a radiant slab, so the system has no surface to work through/, error.message)
  end

  def test_a_construction_without_concrete_is_refused
    model = constructions(build_model)
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(model, radiant_spec({ exposed: 'existing' }, zone_names: ['Upper'], radiant_type: 'ceiling')) }
    assert_match(/construction 'Own Roof' has no layer of concrete 50 mm thick or more \(Board; Metal Deck\)/, error.message)
    surface(model, 'Lower Floor').setConstruction(OpenStudio::Model::FFactorGroundFloorConstruction.new(model, 1.2, 100.0, 40.0))
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(model, radiant_spec({ ground: 'existing' }, zone_names: ['Lower'])) }
    assert_match(/\(Construction_FfactorGroundFloor\) is not made of layers.*on surface 'Lower Floor'/, error.message)
  end

  def test_a_slab_has_one_radiant_system
    model = build_model
    spec = radiant_spec(nil, zone_names: ['Upper'])
    spec[:zone_info] += radiant_spec(nil, zone_names: ['Lower'], radiant_type: 'ceiling')[:zone_info]
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(model, spec) }
    assert_match(/'Lower Radiant': the slab of surface 'Lower RoofCeiling' is that of radiant system 'Upper Radiant' in zone 'Upper' already/, error.message)
  end

  def test_settings_that_say_nothing_are_refused
    { { ground: 'existing', ground_insulation_in: 2 } => /slab.ground_insulation is for a new slab, and slab.ground is 'existing'/,
      { exposed: 'none', exposed_insulation_mm: 50 } => /slab.exposed_insulation is for a new slab, and slab.exposed is 'none'/,
      { tube_depth_in: 5 } => /slab.tube_depth 127.0 mm is not inside the 127 mm of concrete of a new slab/,
      { interior: 'old' } => /slab.interior 'old' is not one of new, existing, none/ }.each do |slab, message|
      error = assert_raises(ArgumentError) { @hvac.apply_hvac(build_model, radiant_spec(slab)) }
      assert_match(message, error.message)
    end
    all_existing = { ground: 'existing', exposed: 'existing', interior: 'existing' }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(constructions(build_model), radiant_spec(all_existing, include_carpet: true)) }
    assert_match(/include_carpet is for a new slab, and slab has none/, error.message)
  end

  # --- changes to a plant loop the model has ---

  def test_an_existing_loop_takes_temperatures_and_controls
    model = build_model
    loop = loops(model).first
    pumps = loop.supplyComponents.size
    @hvac.apply_hvac(model, { plant_loop_info: [{ name: 'Hot Water Loop', existing: true, design_info: { supply_temp_f: 105.0, temp_delta_r: 15.0 },
                                                  controls: [{ spm_type: 'Scheduled', name: 'Warm', spm_temp_f: 105.0 }] }] }, strict: true)
    assert_equal(2, model.getPlantLoops.size)
    assert_equal(pumps, loop.supplyComponents.size)
    assert_in_delta(40.556, loop.sizingPlant.designLoopExitTemperature, 0.001)
    assert_in_delta(8.333, loop.sizingPlant.loopDesignTemperatureDifference, 0.001)
    assert_equal(['Warm'], loop.supplyOutletNode.setpointManagers.map(&:nameString))
  end

  def test_an_existing_loop_that_is_not_there_is_refused
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(build_model, { plant_loop_info: [{ name: 'Steam', existing: true }] }) }
    assert_match(/plant loop 'Steam' is not defined earlier in the spec or present in the model/, error.message)
  end

  def test_a_new_loop_with_a_taken_name_points_to_existing
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(build_model, { plant_loop_info: [{ name: 'Hot Water Loop', design_info: { loop_type: 'Heating' } }] }) }
    assert_match(/give it another name, or existing: true to change the one in the model/, error.message)
  end

  def test_equipment_is_refused_on_an_existing_loop
    spec = { plant_loop_info: [{ name: 'Hot Water Loop', existing: true, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler' }]] }] }
    assert_raises(ArgumentError) { @hvac.apply_hvac(build_model, spec, strict: true) }
    errors = @hvac::Validation.schema_errors(spec)
    skip('json_schemer is not installed') if errors.nil?

    refute_empty(errors)
    assert_empty(@hvac::Validation.schema_errors({ plant_loop_info: [{ name: 'Hot Water Loop', existing: true, design_info: { supply_temp_f: 105.0 } }] }))
    refute_empty(@hvac::Validation.schema_errors({ plant_loop_info: [{ name: 'Loop', design_info: { supply_temp_f: 105.0 } }] }), 'a new loop needs its loop_type')
  end
end
