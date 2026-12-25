require_relative '../../../helpers/minitest_helper'

# The spec of a typical system: that it builds the system the system type builds, reads as one a
# person would write, and does not pass its typical values off as facts.
class TestHVACCreatorSpecComposer < Minitest::Test
  TEMPLATE = '90.1-2013'.freeze
  CLIMATE_ZONE = 'ASHRAE 169-2013-5A'.freeze

  def setup
    @hvac = OpenstudioStandards::HVAC
    @stated = OpenstudioStandards::HVAC::StatedValues
    @differences = OpenstudioStandards::HVAC::ModelDifferences
  end

  # Two stories, each with two 'office' zones and one 'shop' zone, heated and cooled.
  def building(tagged: true)
    model = OpenStudio::Model::Model.new
    thermostat = OpenStudio::Model::ThermostatSetpointDualSetpoint.new(model)
    thermostat.setHeatingSetpointTemperatureSchedule(OpenstudioStandards::Schedules.create_constant_schedule_ruleset(model, 20.0, name: 'Heat'))
    thermostat.setCoolingSetpointTemperatureSchedule(OpenstudioStandards::Schedules.create_constant_schedule_ruleset(model, 24.0, name: 'Cool'))
    2.times do |level|
      story = OpenStudio::Model::BuildingStory.new(model)
      story.setName("Story #{level + 1}")
      story.setNominalZCoordinate(level * 3.0)
      ['Office A', 'Office B', 'Shop'].each_with_index do |use, index|
        points = OpenStudio::Point3dVector.new
        [[0, 0], [0, 10], [10, 10], [10, 0]].each { |x, y| points << OpenStudio::Point3d.new(x + (12 * index), y, level * 3.0) }
        space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, model).get
        space.setBuildingStory(story)
        zone = OpenStudio::Model::ThermalZone.new(model)
        zone.setName("#{use} #{level + 1}")
        zone.setThermostatSetpointDualSetpoint(thermostat.clone(model).to_ThermostatSetpointDualSetpoint.get)
        space.setThermalZone(zone)
        zone.additionalProperties.setFeature('zone_group', use.split.first.downcase) if tagged
      end
    end
    model
  end

  def compose(model, type, **options)
    @hvac.compose_hvac_spec(model, type, template: TEMPLATE, **options)
  end

  # The model with the system type built by its own method.
  def typical(model, type)
    copy = model.clone(true).to_Model
    assert(OpenstudioStandards::CreateTypical.add_hvac_system_type(copy, Standard.build(TEMPLATE), type))
    copy
  end

  def built(model, spec)
    copy = model.clone(true).to_Model
    @hvac.apply_hvac(copy, spec, strict: true)
    copy
  end

  def each_component(node, &block)
    case node
    when Hash
      yield node if node[:obj_type]
      node.each_value { |value| each_component(value, &block) }
    when Array then node.each { |element| each_component(element, &block) }
    end
  end

  def component(spec, type)
    each_component(spec) { |part| return part if part[:obj_type] == type }
    flunk("no #{type} in the spec")
  end

  # Every system type, read from the case statement of create_cbecs_hvac_system.
  SYSTEM_TYPES = File.read(File.expand_path('../../../../lib/openstudio-standards/hvac/create_cbecs_hvac_system.rb', __dir__))
                     .scan(/^\s+when '([^']+)'/).flatten.uniq.freeze

  def test_the_system_types_are_found
    assert_operator(SYSTEM_TYPES.size, :>, 100)
  end

  # Composing compares the two models itself, and raises on a difference.
  SYSTEM_TYPES.group_by { |type| type[/\A(?:DOAS with )?\S+/] }.each do |family, types|
    define_method("test_every_#{family.downcase.gsub(/\W+/, '_')}_system_type_has_a_spec_that_builds_it") do
      model = building
      problems = types.filter_map do |type|
        spec = compose(model, type)
        next "#{type}: names zones, not groups" if spec[:zone_info].any? { |entry| entry[:zone_name] }
      rescue StandardError => e
        "#{type}: #{e.message}"
      end
      assert_empty(problems, problems.join("\n"))
    end
  end

  def test_the_spec_can_be_saved_and_built_later
    model = building
    type = 'VAV chiller with gas boiler reheat'
    spec = JSON.parse(JSON.generate(compose(model, type)))
    check = @hvac.check_hvac_spec(model, spec)
    assert(check[:valid], check[:errors].join("\n"))
    # the building carries the spec's name for the system
    problems = @differences.between(typical(model, type), built(model, spec)).grep_v(/OS_(?:AdditionalProperties|Building) /)
    assert_empty(problems, problems.join("\n"))
  end

  def test_composing_does_not_change_the_model
    model = building
    before = model.to_s
    compose(model, 'PSZ-AC with gas boiler')
    assert_equal(before, model.to_s)
  end

  def test_a_zone_group_has_one_entry
    spec = compose(building, 'PSZ-AC with gas coil')
    assert_equal([{ zone_group: 'office', name: 'office PSZ-AC' }, { zone_group: 'shop', name: 'shop PSZ-AC' }],
                 spec[:air_system_info].map { |entry| entry.slice(:zone_group, :name) }.sort_by { |entry| entry[:name] })
    assert_equal(['office PSZ-AC', 'shop PSZ-AC'], spec[:zone_info].map { |entry| entry[:air_loop_name] }.sort)
    assert(spec[:zone_info].all? { |entry| entry[:quantities] == 'per_zone' })
    unitary = component(spec[:air_system_info].find { |entry| entry[:zone_group] == 'office' }, 'AirLoopHVACUnitarySystem')
    assert_equal({ zone_group: 'office' }, unitary[:control_zone_name])
    refute_match(/Office [AB]/, JSON.generate(spec), 'no zone is named')
  end

  # One air system for each story: a group's zones have an entry for each.
  def test_a_zone_group_on_two_stories_has_an_entry_for_each_system
    spec = compose(building, 'VAV chiller with gas boiler reheat')
    selectors = spec[:zone_info].map { |entry| entry.slice(:zone_group, :stories) }
    assert_equal(4, selectors.uniq.size)
    assert(selectors.all? { |selector| selector[:stories].size == 1 })
  end

  def test_zones_are_named_without_zone_groups
    [compose(building(tagged: false), 'PTAC with gas coil'), compose(building, 'PTAC with gas coil', zone_groups: false)].each do |spec|
      assert_equal(6, spec[:zone_info].map { |entry| entry[:zone_name] }.compact.uniq.size)
      refute_includes(JSON.generate(spec), 'zone_group')
    end
  end

  # A group with one zone that differs is not one entry, and the spec still builds the system.
  def test_a_group_whose_zones_differ_keeps_their_names
    model = building
    model.getThermalZoneByName('Office B 2').get.thermostatSetpointDualSetpoint.get.resetCoolingSetpointTemperatureSchedule
    spec = compose(model, 'PTAC with gas coil')
    named = spec[:zone_info].map { |entry| entry[:zone_name] }.compact.uniq
    assert_includes(named, 'Office B 2')
    refute_includes(named, 'Shop 1')
  end

  def test_only_some_zones
    model = building
    zones = model.getThermalZones.select { |zone| zone.nameString.start_with?('Shop') }
    spec = compose(model, 'PTAC with gas coil', zones: zones)
    assert_equal([{ zone_group: 'shop' }], spec[:starting_point][:zone_names])
    copy = built(model, spec)
    assert_equal(2, copy.getZoneHVACPackagedTerminalAirConditioners.size)
    assert_empty(@stated.all(copy))

    story = compose(model, 'PTAC with gas coil', zones: zones.select { |zone| zone.nameString == 'Shop 1' })
    assert_equal([{ zone_group: 'shop', stories: ['Story 1'] }], story[:starting_point][:zone_names])
    named = compose(model, 'PTAC with gas coil', zones: [model.getThermalZoneByName('Office A 1').get])
    assert_equal(['Office A 1'], named[:starting_point][:zone_names])
    assert_empty(@stated.all(built(model, named)))
  end

  # A data center gets a unit of its own beside the building's systems, and a humidity setpoint.
  def test_a_building_with_a_data_center
    model = building
    space_type = OpenStudio::Model::SpaceType.new(model)
    space_type.setStandardsSpaceType('DataCenter')
    definition = OpenStudio::Model::ElectricEquipmentDefinition.new(model)
    definition.setWattsperSpaceFloorArea(1000.0)
    OpenStudio::Model::ElectricEquipment.new(definition).setSpaceType(space_type)
    model.getThermalZoneByName('Shop 1').get.spaces.first.setSpaceType(space_type)
    ['VAV chiller with gas boiler reheat', 'PSZ-AC with gas coil'].each do |type|
      spec = compose(model, type)
      copy = built(model, spec)
      assert_equal(1, copy.getZoneControlHumidistats.size, type)
      assert_in_delta(40.0, copy.getThermalZoneByName('Shop 1').get.sizingZone.zoneHeatingDesignSupplyAirTemperature, 0.01, type)
      assert_empty(@stated.all(copy), type)
    end
  end

  # A plant the building has already is used, not built again.
  def test_a_model_with_a_plant
    model = building
    @hvac.model_add_hw_loop(model, 'NaturalGas')
    spec = compose(model, 'Baseboard gas boiler')
    refute(spec.key?(:plant_loop_info))
    assert_equal(1, built(model, spec).getPlantLoops.size)
  end

  def test_an_unknown_system_type_or_template_is_refused
    error = assert_raises(ArgumentError) { compose(building, 'VAV with magic') }
    assert_match(/'VAV with magic' is not one/, error.message)
    assert_raises(StandardError) { @hvac.compose_hvac_spec(building, 'PTAC with gas coil', template: 'No such code') }
  end

  # Each story has its own condensing unit, and the methods give both the same name.
  def test_systems_the_methods_name_alike_are_told_apart
    spec = compose(building, 'VRF')
    names = spec[:vrf_info].map { |entry| entry[:name] }
    assert_equal(2, names.uniq.size)
    assert_equal(names.sort, spec[:zone_info].map { |entry| JSON.generate(entry)[/"(3 Zone VRF System[^"]*)"/, 1] }.uniq.sort)
  end

  # ---- the typical values are a starting point ----

  def test_an_unchanged_spec_states_nothing
    model = building
    ['VAV chiller with gas boiler reheat', 'PSZ-AC with gas coil', 'DOAS with VRF', 'Water source heat pumps cooling tower with boiler'].each do |type|
      assert_empty(@stated.all(built(model, compose(model, type))), type)
    end
  end

  # A typical building is made again for its spec to be built in, with its zones in another order.
  def test_a_spec_states_nothing_in_the_same_building_made_again
    ['VRF', 'DOAS with VRF', 'VAV chiller with gas boiler reheat', 'PSZ-AC with gas coil'].each do |type|
      spec = compose(building, type)
      records = @stated.all(built(building, spec))
      assert_empty(records.map { |record| [record[:object].nameString, record[:values]] }, type)
    end
  end

  # The objects of a zone are named one way in an entry for its group and another in its own.
  def test_an_unchanged_spec_that_names_zones_states_nothing
    model = building
    type = 'PSZ-AC with gas coil'
    named = compose(model, type, zone_groups: false)
    assert_empty(@stated.all(built(model, named)))
    assert_empty(@stated.all(built(model, @hvac.resolve_zone_groups(model, compose(model, type)))))

    component(named, 'CoilCoolingDXSingleSpeed')[:rated_cop] = 2.6
    assert_equal([{ 'setRatedCOP' => [2.6] }], @stated.all(built(model, named)).map { |record| record[:values] })
  end

  def test_only_a_changed_value_is_stated
    model = building
    spec = compose(model, 'VAV chiller with gas boiler reheat')
    component(spec, 'BoilerHotWater')[:eff] = 0.71
    copy = built(model, spec)
    boiler = copy.getBoilerHotWaters.first
    assert_equal({ 'setNominalThermalEfficiency' => [0.71] }, @stated.of(boiler))
    assert_equal([boiler.nameString], @stated.all(copy).map { |entry| entry[:object].nameString })

    # a standard keeps the changed value and replaces the typical ones
    chiller = copy.getChillerElectricEIRs.first
    chiller.setReferenceCapacity(1_000_000.0)
    boiler.setNominalCapacity(500_000.0)
    typical_cop = chiller.referenceCOP
    standard = Standard.build('DOE Ref Pre-1980')
    standard.boiler_hot_water_apply_efficiency_and_curves(boiler)
    standard.chiller_electric_eir_apply_efficiency_and_curves(chiller, [])
    assert_in_delta(0.71, boiler.nominalThermalEfficiency, 1.0e-9)
    refute_in_delta(typical_cop, chiller.referenceCOP, 1.0e-3)
  end

  def test_a_changed_zone_group_states_the_value_for_each_zone
    model = building
    spec = compose(model, 'PSZ-AC with gas coil')
    component(spec[:air_system_info].find { |entry| entry[:zone_group] == 'office' }, 'CoilCoolingDXSingleSpeed')[:rated_cop] = 2.6
    records = @stated.all(built(model, spec))
    assert_equal(4, records.size, 'the four office zones')
    assert(records.all? { |record| record[:values] == { 'setRatedCOP' => [2.6] } })
  end

  def test_what_is_added_to_the_spec_is_stated
    model = building
    spec = compose(model, 'Baseboard electric')
    spec[:zone_info] << { zone_group: 'shop', quantities: 'per_zone',
                          zone_equipment: [{ obj_type: 'ZoneHVACUnitHeater', name: 'Door Heater', control_type: 'OnOff',
                                             components: [{ obj_type: 'FanConstantVolume', name: 'Door Fan', motor_eff: 0.66 }, { obj_type: 'CoilHeatingElectric', name: 'Door Coil' }] }] }
    values = @stated.all(built(model, spec)).map { |record| record[:values] }.reduce({}, :merge)
    assert_equal([0.66], values['setMotorEfficiency'])
  end

  def test_without_the_starting_point_every_value_is_stated
    model = building
    spec = compose(model, 'PSZ-AC with gas coil')
    spec.delete(:starting_point)
    refute_empty(@stated.all(built(model, spec)))
  end

  def test_a_starting_point_that_cannot_be_composed_is_an_error_of_the_spec
    model = building
    spec = compose(model, 'Baseboard electric')
    spec[:starting_point][:hvac_system_type] = 'Nothing'
    error = assert_raises(ArgumentError) { built(model, spec) }
    assert_match(/starting_point/, error.message)
    check = @hvac.check_hvac_spec(model, spec)
    refute(check[:valid])
    assert(check[:errors].any? { |message| message.include?('starting_point') })

    spec[:starting_point] = { template: TEMPLATE }
    refute(@hvac.check_hvac_spec(model, spec)[:valid])
  end

  # ---- any methods ----

  def test_capturing_what_the_methods_build
    model = building
    spec = @hvac.capture_hvac_spec(model) do |copy|
      hot_water = @hvac.model_add_hw_loop(copy, 'NaturalGas')
      @hvac.model_add_baseboard(copy, copy.getThermalZones, hot_water_loop: hot_water)
    end
    refute(spec.key?(:starting_point))
    assert_equal(%w[office shop], spec[:zone_info].map { |entry| entry[:zone_group] }.sort)
    copy = built(model, spec)
    assert_equal(6, copy.getZoneHVACBaseboardConvectiveWaters.size)
    refute_empty(@stated.all(copy))
  end

  def test_what_a_spec_cannot_hold_is_refused
    model = building
    error = assert_raises(ArgumentError) do
      @hvac.capture_hvac_spec(model) do |copy|
        hot_water = @hvac.model_add_hw_loop(copy, 'NaturalGas')
        @hvac.model_add_baseboard(copy, copy.getThermalZones, hot_water_loop: hot_water)
        copy.getBoilerHotWaters.first.setNominalThermalEfficiency(0.5)
      end
    end
    assert_match(/OS_Boiler_HotWater differ \(Nominal Thermal Efficiency: [\d.]+ instead of 0\.5\)/, error.message)
    assert_raises(ArgumentError) { @hvac.capture_hvac_spec(model) { |_copy| nil } }
  end

  # ---- the comparison ----

  def test_exchanged_zones_are_a_difference
    model = building
    spec = compose(model, 'VAV chiller with gas boiler reheat', zone_groups: false)
    expected = built(model, spec)
    assert_empty(@differences.between(expected, built(model, spec)))
    first, second = spec[:air_system_info].map { |entry| entry[:name] }
    moved = spec[:zone_info].select { |entry| entry[:zone_name].start_with?('Shop') }
    moved.each { |entry| entry[:air_loop_name] = entry[:air_loop_name] == first ? second : first }
    assert(@differences.between(expected, built(model, spec)).any? { |line| line.include?('OS_AirLoopHVAC ') })
  end

  # Two loops alike but for the zone whose load runs each.
  def test_loops_that_run_on_each_others_zones_are_a_difference
    model = building
    @hvac.model_add_evap_cooler(model, model.getThermalZones)
    copy = model.clone(true).to_Model
    assert_empty(@differences.between(model, copy))
    first, second = copy.getEnergyManagementSystemSensors.first(2)
    keys = [first.keyName, second.keyName]
    first.setKeyName(keys.last)
    second.setKeyName(keys.first)
    assert(@differences.between(model, copy).any? { |line| line.include?('availability control') })
  end

  def test_an_evaporative_cooler_runs_on_the_load_of_its_own_zone
    model = building
    spec = compose(model, 'Direct evap coolers with no heat')
    assert_equal(%w[office shop], spec[:air_system_info].map { |entry| entry.dig(:availability, :on_zone_load, :control_zone_name, :zone_group) }.sort)
    copy = built(model, spec)
    copy.getAirLoopHVACs.each do |air_loop|
      actuator = copy.getEnergyManagementSystemActuators.find { |candidate| candidate.actuatedComponent.get.handle == air_loop.availabilitySchedule.handle }
      program = copy.getEnergyManagementSystemPrograms.find { |candidate| candidate.body.include?(actuator.nameString) }
      sensor = copy.getEnergyManagementSystemSensors.find { |candidate| program.body.include?(candidate.nameString) }
      assert_equal(air_loop.thermalZones.first.handle.to_s, sensor.keyName, air_loop.nameString)
    end
  end

  # ---- design wet bulb sizing ----

  def test_design_wet_bulb_sizing_does_not_go_with_stated_temperatures
    loop = { name: 'CW', design_info: { loop_type: 'Condenser', size_for_design_wet_bulb: true },
             supply_inlet_components: [{ obj_type: 'PumpConstantSpeed', name: 'CW Pump' }],
             supply_branches: [[{ obj_type: 'CoolingTowerVariableSpeed', name: 'Tower' }]] }
    model = built(building, { plant_loop_info: [loop] })
    assert_in_delta(OpenStudio.convert(85.0, 'F', 'C').get, model.getPlantLoops.first.sizingPlant.designLoopExitTemperature, 1.0e-6)
    assert_equal(1, model.getSetpointManagerFollowOutdoorAirTemperatures.size)

    conflicting = [loop.merge(design_info: loop[:design_info].merge(supply_temp_f: 80.0)),
                   loop.merge(controls: [{ spm_type: 'Scheduled', spm_temp_f: 80.0 }]),
                   loop.merge(supply_branches: [[{ obj_type: 'CoolingTowerVariableSpeed', name: 'Tower', design_range_temp_r: 9.0 }]])]
    conflicting.each do |spec|
      error = assert_raises(ArgumentError) { built(building, { plant_loop_info: [spec] }) }
      assert_match(/cannot also state/, error.message)
    end
    heating = { name: 'HW', design_info: { loop_type: 'Heating', size_for_design_wet_bulb: true }, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'B' }]] }
    assert_match(/is for a Condenser loop/, assert_raises(ArgumentError) { built(building, { plant_loop_info: [heating] }) }.message)
  end
end
