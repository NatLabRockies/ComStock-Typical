require 'json'
require 'set'
require_relative '../../../helpers/minitest_helper'

# An air_system_info entry with zone_group: one air system for each zone of the group, for that zone
# alone (single zone rooftop units, one to a zone), and a zone entry that puts each zone on its own.
#
# The fixture is three office zones of one zone group, the middle one with a multiplier of two, so
# the group stands for four zones and 600 m2, and a storage zone of another group.
class TestHVACCreatorAirSystemPerZone < Minitest::Test
  HVAC = OpenstudioStandards::HVAC
  GROUPS = HVAC::ZoneGroups
  SCHEMA = JSON.parse(File.read(HVAC::ComponentFactory::SCHEMA_PATH)).freeze

  OFFICES = ['Zone Story B1 Office', 'Zone Story mid Office', 'Zone Story top Office'].freeze

  def setup
    @model = fixture_model
    @ctx = HVAC::BuildContext.new(@model)
  end

  def fixture_model
    model = OpenStudio::Model::Model.new
    [['B1', 100.0, 1], ['mid', 200.0, 2], ['top', 100.0, 1]].each do |story_name, area, multiplier|
      story = OpenStudio::Model::BuildingStory.new(model)
      story.setName("Story #{story_name}")
      add_zone(model, "Zone Story #{story_name} Office", 'Office', story, area, multiplier)
      add_zone(model, 'Zone Story top Storage', 'Storage', story, 40.0, 1) if story_name == 'top'
    end
    model
  end

  def add_zone(model, name, group, story, area, multiplier)
    zone = OpenStudio::Model::ThermalZone.new(model)
    zone.setName(name)
    zone.setMultiplier(multiplier)
    zone.additionalProperties.setFeature('zone_group', group)
    points = OpenStudio::Point3dVector.new
    [[0.0, 10.0], [area / 10.0, 10.0], [area / 10.0, 0.0], [0.0, 0.0]].each { |x, y| points << OpenStudio::Point3d.new(x, y, 0.0) }
    space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, model).get
    space.setBuildingStory(story)
    space.setThermalZone(zone)
    zone
  end

  def rooftop_units(overrides = {})
    { name: 'RTU', zone_group: 'Office',
      design_info: { des_supply_airflow_cfm: 6000.0 },
      supply_components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'RTU DX', rated_capacity_btuh: 240_000.0, rated_cop: 3.2 },
                          { obj_type: 'CoilHeatingGas', name: 'RTU Furnace', eff_percent: 80.0 },
                          { obj_type: 'FanConstantVolume', name: 'RTU Fan', max_airflow_cfm: 6000.0, pressure_rise_inh2o: 1.5 }],
      controls: [{ spm_type: 'SingleZoneReheat', control_zone_name: { zone_group: 'Office' } }] }.merge(overrides)
  end

  def zones_on_rooftop_units
    { zone_group: 'Office', air_loop_name: 'RTU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat', name: 'Diffuser' } }
  end

  def cfm(flow_m3s)
    OpenStudio.convert(flow_m3s, 'm^3/s', 'cfm').get
  end

  # --- one entry, a system for every zone of the group ------------------------------------------

  def test_an_air_system_with_a_zone_group_is_built_for_each_zone
    loops = HVAC::AirLoopBuilder.build(rooftop_units, @ctx)

    assert_equal(OFFICES.map { |zone| "RTU - #{zone}" }, loops.map(&:nameString))
    assert_equal(3, @model.getAirLoopHVACs.size)
    assert_equal(OFFICES.map { |zone| "RTU Fan - #{zone}" }, @model.getFanConstantVolumes.map(&:nameString).sort)
    assert_equal(OFFICES.map { |zone| "RTU DX - #{zone}" }, @model.getCoilCoolingDXSingleSpeeds.map(&:nameString).sort)
    loops.each do |loop|
      zone = loop.nameString.sub('RTU - ', '')
      assert_equal(["RTU DX - #{zone}", "RTU Furnace - #{zone}", "RTU Fan - #{zone}"],
                   loop.supplyComponents.reject { |component| component.to_Node.is_initialized }.map(&:nameString))
    end
  end

  # 6,000 cfm and 20 tons over 600 m2 (the middle zone's 200 m2 twice): each system is one zone's worth
  def test_the_quantities_of_the_entry_are_split_between_the_systems
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)

    flows = @model.getFanConstantVolumes.to_h { |fan| [fan.nameString, cfm(fan.maximumFlowRate.get)] }
    assert_in_delta(1000.0, flows['RTU Fan - Zone Story B1 Office'], 0.01)
    assert_in_delta(2000.0, flows['RTU Fan - Zone Story mid Office'], 0.01)
    assert_in_delta(1000.0, flows['RTU Fan - Zone Story top Office'], 0.01)
    capacities = @model.getCoilCoolingDXSingleSpeeds.to_h { |coil| [coil.nameString, OpenStudio.convert(coil.ratedTotalCoolingCapacity.get, 'W', 'Btu/h').get] }
    assert_in_delta(80_000.0, capacities['RTU DX - Zone Story mid Office'], 1.0)
    assert_in_delta(2000.0, cfm(@model.getAirLoopHVACByName('RTU - Zone Story mid Office').get.designSupplyAirFlowRate.get), 0.01)
    @model.getCoilCoolingDXSingleSpeeds.each { |coil| assert_in_delta(3.2, coil.ratedCOP, 1e-9, 'a number that is not an absolute quantity is the same in every system') }
  end

  def test_per_zone_gives_every_system_the_value_as_written
    HVAC::AirLoopBuilder.build(rooftop_units(quantities: 'per_zone'), @ctx)
    @model.getFanConstantVolumes.each { |fan| assert_in_delta(6000.0, cfm(fan.maximumFlowRate.get), 0.01) }
  end

  def test_story_filters_select_the_zones_that_get_a_system
    loops = HVAC::AirLoopBuilder.build(rooftop_units(stories_exclude: ['Story B1'], quantities: 'selection_total'), @ctx)
    assert_equal(['RTU - Zone Story mid Office', 'RTU - Zone Story top Office'], loops.map(&:nameString))
    # 6,000 cfm over the 500 m2 selected
    assert_in_delta(2400.0, cfm(@model.getFanConstantVolumeByName('RTU Fan - Zone Story mid Office').get.maximumFlowRate.get), 0.01)
  end

  # of the zones of the group, a zone's system is controlled from its own
  def test_a_control_zone_that_selects_the_group_is_the_systems_own_zone
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)
    managers = @model.getSetpointManagerSingleZoneReheats
    assert_equal(3, managers.size)
    managers.each do |manager|
      loop = manager.setpointNode.get.airLoopHVAC.get
      assert_equal(loop.nameString.sub('RTU - ', ''), manager.controlZone.get.nameString)
    end
  end

  def test_a_unitary_system_is_controlled_from_its_own_zone
    unitary = { obj_type: 'AirLoopHVACUnitarySystem', name: 'RTU Unit', control_zone_name: { zone_group: 'Office' },
                components: [{ obj_type: 'FanOnOff', name: 'RTU Unit Fan' }, { obj_type: 'CoilCoolingDXSingleSpeed', name: 'RTU Unit DX' },
                             { obj_type: 'CoilHeatingGas', name: 'RTU Unit Furnace' }] }
    HVAC::AirLoopBuilder.build({ name: 'RTU', zone_group: 'Office', supply_components: [unitary] }, @ctx)

    units = @model.getAirLoopHVACUnitarySystems
    assert_equal(OFFICES.map { |zone| "RTU Unit - #{zone}" }, units.map(&:nameString).sort)
    units.each { |unit| assert_equal(unit.nameString.sub('RTU Unit - ', ''), unit.controllingZoneorThermostatLocation.get.nameString) }
    assert_equal(OFFICES.map { |zone| "RTU Unit Fan - #{zone}" }, @model.getFanOnOffs.map(&:nameString).sort)
  end

  # a control zone that names a zone, or selects one outside the group, is as written
  def test_a_control_zone_outside_the_group_is_kept
    copies = GROUPS.expand_air_system(rooftop_units(controls: [{ spm_type: 'SingleZoneReheat', control_zone_name: { zone_group: 'Storage' } },
                                                               { spm_type: 'SingleZoneCooling', control_zone_name: 'Zone Story top Storage' }]), @model)
    copies.each_value do |copy|
      assert_equal({ zone_group: 'Storage' }, copy[:controls][0][:control_zone_name])
      assert_equal('Zone Story top Storage', copy[:controls][1][:control_zone_name])
    end
  end

  # --- what a copy takes from its entry ---------------------------------------------------------

  def test_expand_renames_what_the_entry_makes_and_keeps_what_it_refers_to
    entry = rooftop_units(
      metadata: { tags: ['RTU-1 to RTU-4'], name: 'the roof' },
      availability: { schedule_name: 'Hours' },
      oa_control: { controller_name: 'RTU OA', ventilation: { controller_mv_name: 'RTU Ventilation', min_oa_flow_cfm: 600.0, min_oa_sch_name: 'Hours' },
                    economizer: { type: 'NoEconomizer' } },
      supply_components: [{ obj_type: 'CoilCoolingWater', name: 'RTU Coil', plant_loop_name: 'CHW Loop', schedule_name: 'Hours' },
                          { obj_type: 'FanConstantVolume', name: 'RTU Fan' }],
      controls: [{ spm_type: 'Scheduled', name: 'RTU Setpoint', spm_temp_f: 55.0, spm_node: 'RTU Coil' },
                 { spm_type: 'Scheduled', spm_temp_f: 55.0, spm_node: 'OS:Fan:ConstantVolume' },
                 { spm_type: 'FollowSystemNode', reference_node: 'RTU Fan' }, { spm_type: 'FollowSystemNode', reference_node: 'CHW Loop' }]
    )
    copies = GROUPS.expand_air_system(entry, @model)

    assert_equal(OFFICES, copies.keys)
    copy = copies['Zone Story B1 Office']
    refute(GROUPS::ENTRY_KEYS.any? { |key| copy.key?(key) }, 'a copy carries no selector')
    assert_equal('RTU - Zone Story B1 Office', copy[:name])
    assert_equal('RTU OA - Zone Story B1 Office', copy[:oa_control][:controller_name])
    assert_equal('RTU Ventilation - Zone Story B1 Office', copy[:oa_control][:ventilation][:controller_mv_name])
    assert_in_delta(100.0, copy[:oa_control][:ventilation][:min_oa_flow_cfm], 1e-9)
    assert_equal('RTU Coil - Zone Story B1 Office', copy[:supply_components][0][:name])
    assert_equal('RTU Setpoint - Zone Story B1 Office', copy[:controls][0][:name])
    assert_equal('RTU Coil - Zone Story B1 Office', copy[:controls][0][:spm_node], 'a node named by a component the entry makes follows it')
    assert_equal('OS:Fan:ConstantVolume', copy[:controls][1][:spm_node], 'a node named by a type is kept')
    assert_equal('RTU Fan - Zone Story B1 Office', copy[:controls][2][:reference_node])
    assert_equal('CHW Loop', copy[:controls][3][:reference_node], 'a node of something else is kept')
    assert_equal('CHW Loop', copy[:supply_components][0][:plant_loop_name])
    assert_equal('Hours', copy[:supply_components][0][:schedule_name])
    assert_equal('Hours', copy[:availability][:schedule_name])
    assert_equal('Hours', copy[:oa_control][:ventilation][:min_oa_sch_name])
    assert_equal({ tags: ['RTU-1 to RTU-4'], name: 'the roof' }, copy[:metadata], 'metadata is as written')
    assert_equal('Office', entry[:zone_group], 'the entry is not changed')
  end

  # --- each zone on its own system ----------------------------------------------------------------

  def test_a_zone_entry_that_names_the_entry_puts_each_zone_on_its_own_system
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)
    HVAC::ZoneBuilder.build(zones_on_rooftop_units, @ctx)

    OFFICES.each do |office|
      loop = @model.getAirLoopHVACByName("RTU - #{office}").get
      assert_equal([office], loop.thermalZones.map(&:nameString))
      assert_equal(["Diffuser - #{office}"], loop.demandComponents.select { |c| c.to_AirTerminalSingleDuctConstantVolumeNoReheat.is_initialized }.map(&:nameString))
    end
  end

  def test_an_entry_that_names_its_zone_is_put_on_that_zones_system
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)
    HVAC::ZoneBuilder.build({ zone_name: 'Zone Story mid Office', air_loop_name: 'RTU',
                              air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }, @ctx)
    assert_equal(['Zone Story mid Office'], @model.getAirLoopHVACByName('RTU - Zone Story mid Office').get.thermalZones.map(&:nameString))
    assert_empty(@model.getAirLoopHVACByName('RTU - Zone Story top Office').get.thermalZones)
  end

  def test_a_zone_the_entry_built_no_system_for_is_refused
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)
    error = assert_raises(ArgumentError) do
      HVAC::ZoneBuilder.build({ zone_name: 'Zone Story top Storage', air_loop_name: 'RTU',
                                air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }, @ctx)
    end
    assert_includes(error.message, "air system 'RTU' is built once for each zone of a zone group")
    assert_includes(error.message, "zone 'Zone Story top Storage' is not one of them")
  end

  # what is not a zone has no system of its own to mean
  def test_the_name_of_the_entry_is_no_single_air_loop
    HVAC::AirLoopBuilder.build(rooftop_units, @ctx)
    error = assert_raises(ArgumentError) { @ctx.air_loop('RTU') }
    assert_includes(error.message, "name the system of one zone, as 'RTU - <zone name>'")
    assert_equal('RTU - Zone Story B1 Office', @ctx.air_loop('RTU - Zone Story B1 Office').nameString)
  end

  # --- what is refused ----------------------------------------------------------------------------

  def test_an_existing_air_loop_takes_no_zone_group
    error = assert_raises(ArgumentError) { HVAC::AirLoopBuilder.build({ name: 'RTU', zone_group: 'Office', existing: true }, @ctx) }
    assert_includes(error.message, "air system 'RTU' gives existing and zone_group 'Office'")
  end

  def test_the_keys_of_a_group_entry_need_a_zone_group
    error = assert_raises(ArgumentError) do
      HVAC::AirLoopBuilder.build({ name: 'AHU', quantities: 'per_zone', supply_components: [{ obj_type: 'FanConstantVolume', name: 'SF' }] }, @ctx)
    end
    assert_includes(error.message, "quantities belongs to an entry built for each zone of a zone group, and air system 'AHU' has no zone_group")
  end

  def test_a_group_no_zone_carries_is_refused
    error = assert_raises(ArgumentError) { HVAC::AirLoopBuilder.build(rooftop_units(zone_group: 'Lobby'), @ctx) }
    assert_includes(error.message, "no thermal zone carries the zone_group 'Lobby'")
  end

  # --- the whole spec -----------------------------------------------------------------------------

  def group_spec
    { air_system_info: [rooftop_units], zone_info: [zones_on_rooftop_units] }
  end

  def test_a_strict_build_reads_every_key
    context = HVAC.apply_hvac(@model, group_spec, strict: true)
    assert_empty(context.unread_keys)
    assert_equal(3, @model.getAirLoopHVACs.size)
    @model.getAirLoopHVACs.each { |loop| assert_equal(1, loop.thermalZones.size) }
  end

  def test_the_resolved_spec_holds_zone_names_only
    resolved = HVAC.resolve_zone_groups(@model, group_spec)

    assert_equal(OFFICES.map { |zone| "RTU - #{zone}" }, resolved[:air_system_info].map { |entry| entry[:name] })
    assert_equal(OFFICES, resolved[:air_system_info].map { |entry| entry[:controls][0][:control_zone_name] })
    assert_equal(OFFICES.map { |zone| "RTU - #{zone}" }, resolved[:zone_info].map { |entry| entry[:air_loop_name] })
    refute_match(/zone_group|stories|quantities/, JSON.generate(resolved))
    schema_errors = HVAC::Validation.schema_errors(resolved)
    assert_empty(schema_errors) unless schema_errors.nil?
  end

  def test_the_resolved_spec_builds_the_same_model
    HVAC.apply_hvac(@model, group_spec, strict: true)
    other = fixture_model
    HVAC.apply_hvac(other, HVAC.resolve_zone_groups(other, group_spec), strict: true)

    assert_equal(summary(@model), summary(other))
    refute_empty(summary(@model))
  end

  def test_resolving_refuses_a_zone_the_entry_builds_no_system_for
    spec = { air_system_info: [rooftop_units], zone_info: [{ zone_group: 'Storage', air_loop_name: 'RTU',
                                                             air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }] }
    error = assert_raises(HVAC::SpecError) { HVAC.resolve_zone_groups(@model, spec) }
    assert_equal('zone_info[0]', error.path)
    assert_includes(error.message, "zone 'Zone Story top Storage' is not one of them")
  end

  # --- the keys an air system entry can hold ------------------------------------------------------

  # Keys ending in name that refer to something the entry does not make.
  REFERENCES = %w[
    air_temp_sch_name air_velocity_sch_name availability_sch_name balanced_exhaust_fraction_sch_name chilled_water_loop_name condenser_loop_name
    construction_name control_zone_name controller_mv_sch_name cool_avail_sch_name cooling_control_temp_sch_name cu_name design_oa_name flow_fraction_sch_name heat_avail_sch_name
    heating_control_temp_sch_name heating_setpoint_sch_name hot_water_loop_name max_oa_frac_sch_name min_oa_frac_sch_name
    min_oa_sch_name op_mode_sch_name plant_loop_name schedule_name source_temp_schedule_name spm_hi_sch_name spm_lo_sch_name
    spm_sch_name steam_loop_name
  ].freeze

  # Absolute quantities an air system entry can hold that a zone entry cannot.
  SPLIT_IN_AIR_SYSTEMS_ONLY = %w[
    des_outdoor_airflow_cfm des_outdoor_airflow_m3s des_supply_airflow_cfm des_supply_airflow_m3s max_oa_flow_cfm max_oa_flow_m3s
    min_oa_flow_cfm min_oa_flow_m3s
  ].freeze

  # Numbers with a flow, capacity or power in their unit that are a rate or a property of a material, and so not split.
  RATES = %w[
    evap_fan_power_2017_w_per_m3s evap_fan_power_w_per_m3s flow_per_area_m3s ground_conductivity_w_per_mk
    grout_conductivity_w_per_mk pipe_conductivity_w_per_mk supply_fan_power_2017_w_per_m3s
    supply_fan_power_w_per_m3s vent_per_area_m3s_m2 vent_per_occupant_m3s w_per_cfm w_per_gpm
  ].freeze

  # The rename rule is a list of keys, so the schema is walked from an air system entry and every
  # key ending in name is accounted for: a new one fails here until it is put on the right side.
  def test_every_name_an_air_system_entry_can_hold_is_its_own_or_a_reference
    names = entry_keys('airLoop').keys.select { |key| key.end_with?('name') }
    own = GROUPS::AIR_OWN_NAME_KEYS.map(&:to_s) - ['unit_name']

    assert_empty(own - names, 'own-name keys the schema no longer declares')
    assert_equal(REFERENCES, (names - own).sort, 'a key ending in name is renamed for each zone, or listed here as a reference')
  end

  def test_every_quantity_an_air_system_entry_can_hold_is_split_or_known_to_be_a_rate
    numbers = ->(start) { entry_keys(start).select { |_key, types| types.intersect?(Set['number', 'integer']) }.keys }
    split = numbers.call('airLoop').select { |key| GROUPS.split_key?(key) }
    with_unit = numbers.call('airLoop').select { |key| key.match?(/(\A|_)(cfm|m3s|gpm|btuh|w|bhp|gj|ua)(_|\z)/) }

    assert_equal(SPLIT_IN_AIR_SYSTEMS_ONLY, (split - numbers.call('zoneHvac')).sort, 'the keys only an air system entry splits')
    assert_equal(RATES, (with_unit - split).sort, 'a key with a flow, capacity or power unit is split, or listed here as a rate')
  end

  private

  # each air loop with its zones, its supply components and their sizes, and its control zone
  def summary(model)
    model.getAirLoopHVACs.map do |loop|
      components = loop.supplyComponents.reject { |component| component.to_Node.is_initialized }.map(&:nameString)
      fans = model.getFanConstantVolumes.select { |fan| components.include?(fan.nameString) }.map { |fan| fan.maximumFlowRate.get.round(9) }
      control = model.getSetpointManagerSingleZoneReheats.find { |manager| manager.setpointNode.get.airLoopHVAC.get.handle == loop.handle }
      [loop.nameString, loop.thermalZones.map(&:nameString), components, fans, control.controlZone.get.nameString,
       loop.demandComponents.select { |c| c.to_AirTerminalSingleDuctConstantVolumeNoReheat.is_initialized }.map(&:nameString)]
    end.sort_by(&:to_s)
  end

  # every key the schema declares from a definition down, with the types it is declared with
  def entry_keys(start)
    defs = SCHEMA.fetch('$defs')
    seen = Set[start]
    keys = Hash.new { |hash, key| hash[key] = Set.new }
    walk = lambda do |node|
      case node
      when Hash
        if node['$ref']
          name = node['$ref'].split('/').last
          walk.call(defs.fetch(name)) if seen.add?(name)
        end
        (node['properties'] || {}).each do |key, child|
          keys[key] << child['type'].to_s
          walk.call(child)
        end
        node.each { |key, child| walk.call(child) unless %w[properties $ref].include?(key) }
      when Array then node.each { |child| walk.call(child) }
      end
    end
    walk.call(defs.fetch(start))
    keys
  end
end
