require 'json'
require 'set'
require_relative '../../../helpers/minitest_helper'
require_relative 'spec_readback'

# Zone group selectors: a zone_info entry written once for the zones of a zone group, and a zone
# group in place of a zone name wherever a key names a zone.
#
# The fixture is three stories of one building. Offices are a zone group with a zone on each story,
# the middle one with a multiplier of two, so the group stands for four zones and 600 m2:
#
#   Story B1    Zone Story B1 Office   100 m2        Zone Story B1 Plenum
#   Story mid   Zone Story mid Office  200 m2  x 2   Zone Story mid Plenum
#   Story top   Zone Story top Office  100 m2        Zone Story top Plenum   Zone Story top Storage
class TestHVACCreatorZoneGroups < Minitest::Test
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
    stories = %w[B1 mid top].to_h do |name|
      story = OpenStudio::Model::BuildingStory.new(model)
      story.setName("Story #{name}")
      [name, story]
    end
    add_zone(model, 'Zone Story B1 Office', 'Office', stories['B1'], 100.0)
    add_zone(model, 'Zone Story mid Office', 'Office', stories['mid'], 200.0, multiplier: 2)
    add_zone(model, 'Zone Story top Office', 'Office', stories['top'], 100.0)
    %w[B1 mid top].each { |name| add_zone(model, "Zone Story #{name} Plenum", 'Plenum', stories[name], 50.0) }
    add_zone(model, 'Zone Story top Storage', 'Storage', stories['top'], 40.0)
    model
  end

  def add_zone(model, name, group, story, area, multiplier: 1)
    zone = OpenStudio::Model::ThermalZone.new(model)
    zone.setName(name)
    zone.setMultiplier(multiplier)
    zone.additionalProperties.setFeature('zone_group', group) if group
    return zone if area.nil?

    points = OpenStudio::Point3dVector.new
    [[0.0, 10.0], [area / 10.0, 10.0], [area / 10.0, 0.0], [0.0, 0.0]].each { |x, y| points << OpenStudio::Point3d.new(x, y, 0.0) }
    space = OpenStudio::Model::Space.fromFloorPrint(points, 3.0, model).get
    space.setName("#{name} Space")
    space.setBuildingStory(story) if story
    space.setThermalZone(zone)
    zone
  end

  def exhaust(overrides = {})
    { obj_type: 'FanZoneExhaust', name: 'Office Exhaust', max_airflow_cfm: 600.0, pressure_rise_inh2o: 0.5, fan_total_eff: 0.5 }.merge(overrides)
  end

  # exhaust fan name => its flow in cfm
  def exhaust_cfm(model = @model)
    model.getFanZoneExhausts.to_h { |fan| [fan.name.get, OpenStudio.convert(fan.maximumFlowRate.get, 'm^3/s', 'cfm').get] }
  end

  # the exhaust air the model moves: each fan's flow times its zone's multiplier
  def total_exhaust_cfm(model = @model)
    model.getFanZoneExhausts.sum do |fan|
      OpenStudio.convert(fan.maximumFlowRate.get, 'm^3/s', 'cfm').get * fan.thermalZone.get.multiplier
    end
  end

  # --- one entry, every zone of the group -----------------------------------------------------

  def test_a_zone_group_entry_is_built_for_each_zone_of_the_group
    zones = HVAC::ZoneBuilder.build({ zone_group: 'Office', zone_equipment: [exhaust] }, @ctx)

    assert_equal(OFFICES, zones.map { |zone| zone.name.get })
    assert_equal(OFFICES.map { |zone| "Office Exhaust - #{zone}" }.sort, exhaust_cfm.keys.sort)
    @model.getFanZoneExhausts.each { |fan| assert_equal(fan.name.get.sub('Office Exhaust - ', ''), fan.thermalZone.get.name.get) }
  end

  def test_an_absolute_quantity_is_split_by_floor_area_and_the_zone_multiplier_counts
    HVAC::ZoneBuilder.build({ zone_group: 'Office', zone_equipment: [exhaust] }, @ctx)

    flows = exhaust_cfm
    # 600 cfm over 600 m2 (the middle zone's 200 m2 twice): each zone's fan is one zone's worth
    assert_in_delta(100.0, flows['Office Exhaust - Zone Story B1 Office'], 0.01)
    assert_in_delta(200.0, flows['Office Exhaust - Zone Story mid Office'], 0.01)
    assert_in_delta(100.0, flows['Office Exhaust - Zone Story top Office'], 0.01)
    assert_in_delta(600.0, total_exhaust_cfm, 0.01, 'the group total is what the model moves, zone multipliers applied')
  end

  def test_a_number_that_is_not_an_absolute_quantity_is_the_same_in_every_zone
    HVAC::ZoneBuilder.build({ zone_group: 'Office', zone_equipment: [exhaust] }, @ctx)

    @model.getFanZoneExhausts.each do |fan|
      assert_in_delta(0.5, fan.fanEfficiency, 1e-9)
      assert_in_delta(OpenStudio.convert(0.5, 'inH_{2}O', 'Pa').get, fan.pressureRise, 1e-6)
    end
  end

  def test_story_filters_select_the_zones_on_the_stories
    HVAC::ZoneBuilder.build({ zone_group: 'Office', stories: ['Story B1', 'Story top'], zone_equipment: [exhaust] }, @ctx)
    assert_equal(['Office Exhaust - Zone Story B1 Office', 'Office Exhaust - Zone Story top Office'], exhaust_cfm.keys.sort)

    other = fixture_model
    HVAC::ZoneBuilder.build({ zone_group: 'Office', stories_exclude: ['Story B1'], zone_equipment: [exhaust] }, HVAC::BuildContext.new(other))
    assert_equal(['Office Exhaust - Zone Story mid Office', 'Office Exhaust - Zone Story top Office'], exhaust_cfm(other).keys.sort)
  end

  # The default: a quantity is the total of the whole group, whichever of its zones the entry
  # selects, so two entries that differ by story and state the same total add up to it.
  def test_group_total_entries_for_different_stories_add_up_to_the_group_total
    HVAC::ZoneBuilder.build({ zone_group: 'Office', stories: ['Story B1'], zone_equipment: [exhaust(name: 'Basement Exhaust')] }, @ctx)
    assert_in_delta(100.0, total_exhaust_cfm, 0.01)

    HVAC::ZoneBuilder.build({ zone_group: 'Office', stories_exclude: ['Story B1'], zone_equipment: [exhaust(name: 'Upper Exhaust')] }, @ctx)
    assert_in_delta(600.0, total_exhaust_cfm, 0.01)
  end

  def test_selection_total_is_the_total_of_the_zones_the_entry_selects
    HVAC::ZoneBuilder.build({ zone_group: 'Office', stories_exclude: ['Story B1'], quantities: 'selection_total', zone_equipment: [exhaust] }, @ctx)

    flows = exhaust_cfm
    # 600 cfm over the 500 m2 selected
    assert_in_delta(240.0, flows['Office Exhaust - Zone Story mid Office'], 0.01)
    assert_in_delta(120.0, flows['Office Exhaust - Zone Story top Office'], 0.01)
    assert_in_delta(600.0, total_exhaust_cfm, 0.01)
  end

  def test_per_zone_gives_every_zone_the_value_as_written
    HVAC::ZoneBuilder.build({ zone_group: 'Office', quantities: 'per_zone', zone_equipment: [exhaust] }, @ctx)
    exhaust_cfm.each_value { |flow| assert_in_delta(600.0, flow, 0.01) }
  end

  def test_a_group_with_no_floor_area_is_shared_equally
    model = OpenStudio::Model::Model.new
    add_zone(model, 'Shaft 1', 'Shafts', nil, nil)
    add_zone(model, 'Shaft 2', 'Shafts', nil, nil, multiplier: 3)
    HVAC::ZoneBuilder.build({ zone_group: 'Shafts', zone_equipment: [exhaust] }, HVAC::BuildContext.new(model))

    exhaust_cfm(model).each_value { |flow| assert_in_delta(150.0, flow, 0.01) }
    assert_in_delta(600.0, total_exhaust_cfm(model), 0.01)
  end

  # --- what a copy takes from its entry ---------------------------------------------------------

  def test_expand_renames_what_the_entry_makes_and_keeps_what_it_refers_to
    entry = { zone_group: 'Office', stories: ['Story B1'], air_loop_name: 'AHU',
              air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctInletSideMixer', name: 'Mixer', inlet_mixer: { unit_name: 'Fan Coil' } },
              zone_equipment: [{ obj_type: 'ZoneHVACFourPipeFanCoil', name: 'Fan Coil', hot_water_loop_name: 'HW Loop', schedule_name: 'Hours',
                                 components: [{ obj_type: 'FanOnOff', name: 'Fan Coil Fan' }] },
                               { obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'Radiator', coil_name: 'Radiator Coil', hot_water_loop_name: 'HW Loop' }] }
    copy, = GROUPS.expand(entry, @model)

    assert_equal('Zone Story B1 Office', copy[:zone_name])
    refute(GROUPS::ENTRY_KEYS.any? { |key| copy.key?(key) }, 'a copy carries no selector')
    assert_equal('Mixer - Zone Story B1 Office', copy[:air_terminal_info][:name])
    assert_equal('Fan Coil - Zone Story B1 Office', copy[:air_terminal_info][:inlet_mixer][:unit_name], 'the unit a mixer names is renamed with the unit')
    fan_coil, radiator = copy[:zone_equipment]
    assert_equal('Fan Coil - Zone Story B1 Office', fan_coil[:name])
    assert_equal('Fan Coil Fan - Zone Story B1 Office', fan_coil[:components][0][:name])
    assert_equal('Radiator Coil - Zone Story B1 Office', radiator[:coil_name])
    assert_equal('AHU', copy[:air_loop_name])
    assert_equal('HW Loop', fan_coil[:hot_water_loop_name])
    assert_equal('Hours', fan_coil[:schedule_name])
    assert_equal('Office', entry[:zone_group], 'the entry is not changed')
  end

  def test_expand_splits_both_units_of_a_quantity_and_leaves_rates
    entry = { zone_group: 'Office',
              zone_equipment: [{ obj_type: 'ZoneHVACUnitHeater', name: 'UH', max_airflow_cfm: 1200.0, max_airflow_m3s: 0.6,
                                 components: [{ obj_type: 'FanSystemModel', name: 'UH Fan', w_per_cfm: 0.4, fan_power_w: 300.0 },
                                              { obj_type: 'CoilHeatingWater', name: 'UH Coil', ua_si: 900.0, lwt_f: 160.0 }] }] }
    basement = GROUPS.expand(entry, @model).first[:zone_equipment][0]

    assert_in_delta(200.0, basement[:max_airflow_cfm], 1e-9)
    assert_in_delta(0.1, basement[:max_airflow_m3s], 1e-9)
    fan, coil = basement[:components]
    assert_in_delta(0.4, fan[:w_per_cfm], 1e-9, 'a rate per flow is not split')
    assert_in_delta(50.0, fan[:fan_power_w], 1e-9)
    assert_in_delta(150.0, coil[:ua_si], 1e-9)
    assert_in_delta(160.0, coil[:lwt_f], 1e-9)
  end

  # The split and rename rules are lists of keys, so the schema is walked from a zone entry and
  # every key the rules could concern is accounted for. A new schema key that ends in a unit, or in
  # name, fails here until it is put on the right side.
  SPLIT = %w[
    air_flow_cfm air_flow_m3s basin_heater_capacity_w capacity_btuh capacity_gj capacity_w chw_flow_gpm chw_flow_m3s
    clg_min_airflow_cfm clg_min_airflow_m3s
    cooling_cap_sens_btuh cooling_cap_sens_w cooling_cap_total_btuh cooling_cap_total_w cooling_cfm cooling_m3s
    crankcase_heater_capacity_w cw_flow_gpm cw_flow_m3s demand_flow_gpm demand_flow_m3s design_air_flow_cfm
    design_air_flow_m3s design_flow_cfm design_flow_gpm design_flow_m3s
    design_high_fan_speed_air_flow_cfm design_high_fan_speed_air_flow_m3s design_low_fan_speed_air_flow_cfm
    design_low_fan_speed_air_flow_m3s design_water_flow_gpm design_water_flow_m3s exhaust_flow_cfm exhaust_flow_m3s fan_power_w
    flow_cfm flow_m3s heat_flow_cfm heat_flow_m3s heater_w heating_cap_btuh heating_cap_w heating_cfm heating_m3s
    hs_rated_capacity_btuh hs_rated_capacity_w load_flow_gpm load_flow_m3s ls_rated_capacity_btuh ls_rated_capacity_w
    max_airflow_cfm max_airflow_m3s max_elec_w max_hw_flow_gpm max_hw_flow_m3s max_primary_airflow_cfm max_primary_airflow_m3s
    max_secondary_airflow_cfm max_secondary_airflow_m3s max_supply_airflow_cfm max_supply_airflow_m3s min_airflow_cfm
    min_airflow_m3s min_flow_gpm min_flow_m3s min_hw_flow_gpm min_hw_flow_m3s min_primary_airflow_cfm min_primary_airflow_m3s no_load_cfm no_load_m3s
    nom_elec_power_w nom_flow_cfm nom_flow_m3s oa_airflow_cfm oa_airflow_m3s oa_cooling_cfm oa_cooling_m3s oa_heating_cfm
    oa_heating_m3s oa_no_load_cfm oa_no_load_m3s pump_flow_gpm pump_flow_m3s pump_power_w rated_airflow_cfm rated_airflow_m3s
    rated_capacity_btuh rated_capacity_m3s rated_capacity_w rated_power_w rated_total_capacity_btuh rated_total_capacity_w
    ref_cap_btuh ref_cap_w ref_load_flow_gpm ref_load_flow_m3s ref_power_w ref_src_flow_gpm ref_src_flow_m3s sa_cfm sa_m3s
    source_flow_gpm source_flow_m3s spray_water_flow_gpm spray_water_flow_m3s supply_air_flow_cfm supply_air_flow_m3s
    supply_flow_cfm supply_flow_gpm supply_flow_m3s ua_ip ua_si water_flow_gpm water_flow_m3s water_pump_power_w
  ].freeze

  # Numbers with a flow, capacity or power in their unit that are a rate or a property of a material, and so not split.
  RATES = %w[
    clg_min_airflow_per_area_cfm_per_ft2 clg_min_airflow_per_area_m3s_per_m2
    evap_fan_power_2017_w_per_m3s evap_fan_power_w_per_m3s flow_per_area_m3s ground_conductivity_w_per_mk
    grout_conductivity_w_per_mk pipe_conductivity_w_per_mk supply_fan_power_2017_w_per_m3s
    supply_fan_power_w_per_m3s vent_per_area_m3s_m2 vent_per_occupant_m3s w_per_cfm w_per_gpm
  ].freeze

  # Keys ending in name that refer to something the entry does not make.
  REFERENCES = %w[
    air_loop_name air_temp_sch_name air_velocity_sch_name availability_sch_name balanced_exhaust_fraction_sch_name chilled_water_loop_name condenser_loop_name
    construction_name control_zone_name cool_avail_sch_name cooling_control_temp_sch_name cu_name dehumidifying_sch_name design_oa_name
    flow_fraction_sch_name heat_avail_sch_name heating_control_temp_sch_name heating_setpoint_sch_name hot_water_loop_name
    humidifying_sch_name op_mode_sch_name plant_loop_name sch_name schedule_name source_temp_schedule_name steam_loop_name
    zone_name
  ].freeze

  def test_every_quantity_a_zone_entry_can_hold_is_split_or_known_to_be_a_rate
    numbers = zone_entry_keys.select { |_key, types| types.intersect?(Set['number', 'integer']) }.keys
    with_unit = numbers.select { |key| key.match?(/(\A|_)(cfm|m3s|gpm|btuh|w|bhp|gj|ua)(_|\z)/) }

    assert_equal(SPLIT, numbers.select { |key| GROUPS.split_key?(key) }.sort, 'the keys a zone group entry splits')
    assert_equal(RATES, (with_unit - SPLIT).sort, 'a key with a flow, capacity or power unit is split, or listed here as a rate')
  end

  def test_every_name_a_zone_entry_can_hold_is_its_own_or_a_reference
    names = zone_entry_keys.keys.select { |key| key.end_with?('name') }
    own = GROUPS::OWN_NAME_KEYS.map(&:to_s)

    assert_empty(own - names, 'own-name keys the schema no longer declares')
    assert_equal(REFERENCES, (names - own).sort, 'a key ending in name is renamed for each zone, or listed here as a reference')
  end

  # --- a selector in place of a zone name ---------------------------------------------------------

  def test_a_plenum_selector_is_the_plenum_on_the_zones_story
    HVAC::AirLoopBuilder.build({ name: 'AHU', supply_components: [{ obj_type: 'FanConstantVolume', name: 'SF' }],
                                 controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }, @ctx)
    HVAC::ZoneBuilder.build({ zone_group: 'Office', air_loop_name: 'AHU',
                              air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' },
                              air_path: { return_plenum: { zone_group: 'Plenum' } } }, @ctx)

    assert_equal(3, @model.getAirLoopHVACReturnPlenums.size)
    OFFICES.each do |office|
      return_node = @model.getThermalZoneByName(office).get.returnAirModelObjects.first.to_Node.get
      plenum = return_node.outletModelObject.get.to_AirLoopHVACReturnPlenum.get
      assert_equal(office.sub('Office', 'Plenum'), plenum.thermalZone.get.name.get)
    end
  end

  def test_a_selector_names_the_one_zone_it_selects
    assert_equal('Zone Story top Storage', @ctx.zone({ zone_group: 'Storage' }).name.get)
    assert_equal('Zone Story mid Plenum', @ctx.zone({ zone_group: 'Plenum', stories: ['Story mid'] }).name.get)
    assert_equal('Zone Story top Plenum', @ctx.zone({ zone_group: 'Plenum' }, near: @model.getThermalZoneByName('Zone Story top Office').get).name.get)
  end

  def test_a_selector_of_several_zones_where_one_is_meant_is_refused
    error = assert_raises(ArgumentError) { @ctx.zone({ zone_group: 'Office' }) }
    assert_match(/zone_group 'Office' selects 3 zones \(Zone Story B1 Office, .*\) where one zone is meant; narrow it with stories/, error.message)
  end

  def test_a_selector_in_a_list_of_zones_is_every_zone_it_selects
    zones = @ctx.zones([{ zone_group: 'Office', stories_exclude: ['Story mid'] }, 'Zone Story top Storage'])
    assert_equal(['Zone Story B1 Office', 'Zone Story top Office', 'Zone Story top Storage'], zones.map { |zone| zone.name.get })
    assert_empty(@ctx.zones(nil))
  end

  # --- what is refused ----------------------------------------------------------------------------

  def test_a_group_no_zone_carries_is_refused_with_the_groups_there_are
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_group: 'Offices', zone_equipment: [exhaust] }, @ctx) }
    assert_match(/no thermal zone carries the zone_group 'Offices': the model's zone groups are Office, Plenum, Storage/, error.message)

    bare = OpenStudio::Model::Model.new
    OpenStudio::Model::ThermalZone.new(bare)
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_group: 'Office' }, HVAC::BuildContext.new(bare)) }
    assert_match(/no thermal zone of the model carries one/, error.message)
  end

  def test_a_story_the_model_does_not_have_is_refused
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_group: 'Office', stories: ['B1'] }, @ctx) }
    assert_match(/no building story named 'B1'; its stories are Story B1, Story mid, Story top/, error.message)
  end

  def test_story_filters_that_leave_no_zone_are_refused
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_group: 'Storage', stories: ['Story B1'] }, @ctx) }
    assert_match(/zone_group 'Storage' has 1 zones and the story filter leaves none/, error.message)
  end

  def test_an_entry_names_a_zone_or_selects_a_group_not_both
    both = { zone_name: 'Zone Story B1 Office', zone_group: 'Office' }
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build(both, @ctx) }
    assert_match(/names one zone or selects a zone group/, error.message)

    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, { zone_info: [both] }) }
    assert_match(/zone_info\[0\] gives both zone_name and zone_group/, error.message)
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, { zone_info: [{ zone_equipment: [] }] }) }
    assert_match(/zone_info\[0\] is missing required key 'zone_name' \(or 'zone_group'/, error.message)
  end

  def test_a_selector_key_on_an_entry_that_names_its_zone_is_refused
    %i[stories stories_exclude quantities].each do |key|
      value = key == :quantities ? 'per_zone' : ['Story B1']
      error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_name: 'Zone Story B1 Office', key => value }, @ctx) }
      assert_match(/#{key} belongs to a zone group entry/, error.message)
    end
  end

  def test_an_unknown_quantities_value_is_refused
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_group: 'Office', quantities: 'each' }, @ctx) }
    assert_match(/quantities 'each' is not one of group_total, selection_total, per_zone/, error.message)
  end

  def test_a_zone_name_that_is_a_zone_group_says_so
    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_name: 'Office' }, @ctx) }
    assert_match(/thermal zone 'Office' is not present in the model; it is the name of a zone group, which zone_group selects/, error.message)

    error = assert_raises(ArgumentError) { HVAC::ZoneBuilder.build({ zone_name: 'Nowhere' }, @ctx) }
    assert_match(/thermal zone 'Nowhere' is not present in the model\z/, error.message)
  end

  # --- a whole spec ---------------------------------------------------------------------------------

  def group_spec
    {
      'plant_loop_info' => [{ 'name' => 'HW Loop', 'design_info' => { 'loop_type' => 'Heating', 'supply_temp_f' => 180.0, 'temp_delta_r' => 20.0 },
                              'supply_branches' => [[{ 'obj_type' => 'BoilerHotWater', 'name' => 'Boiler' }]],
                              'supply_inlet_components' => [{ 'obj_type' => 'PumpVariableSpeed', 'name' => 'HW Pump' }],
                              'controls' => [{ 'spm_type' => 'Scheduled', 'spm_temp_f' => 180.0 }],
                              'supply_water_temperature_control' => { 'strategy' => 'outdoor_air', 'zone_names' => [{ 'zone_group' => 'Office' }],
                                                                      'oat_reset' => { 'setpoint_at_oat_low_f' => 180.0, 'oat_low_f' => 20.0,
                                                                                       'setpoint_at_oat_high_f' => 150.0, 'oat_high_f' => 50.0 } } }],
      'zone_info' => [
        { 'zone_group' => 'Office', 'stories' => ['Story B1'],
          'zone_equipment' => [{ 'obj_type' => 'FanZoneExhaust', 'name' => 'Office Exhaust', 'max_airflow_cfm' => 600.0, 'pressure_rise_inh2o' => 0.5 },
                               { 'obj_type' => 'ZoneHVACBaseboardConvectiveWater', 'name' => 'Basement Radiator', 'coil_name' => 'Basement Radiator Coil',
                                 'hot_water_loop_name' => 'HW Loop' }] },
        { 'zone_group' => 'Office', 'stories_exclude' => ['Story B1'],
          'zone_equipment' => [{ 'obj_type' => 'FanZoneExhaust', 'name' => 'Office Exhaust', 'max_airflow_cfm' => 600.0, 'pressure_rise_inh2o' => 0.5 }] },
        { 'zone_name' => 'Zone Story top Storage',
          'zone_equipment' => [{ 'obj_type' => 'FanZoneExhaust', 'name' => 'Storage Exhaust', 'max_airflow_cfm' => 150.0 }] }
      ]
    }
  end

  def test_a_spec_with_zone_groups_builds_strictly_with_every_key_read
    schema_errors = HVAC::Validation.schema_errors(group_spec)
    assert_empty(schema_errors, 'the schema accepts zone group entries and selectors') unless schema_errors.nil?

    context = HVAC.apply_hvac(@model, group_spec, strict: true)

    assert_empty(context.unread_keys)
    assert_empty(context.renames, 'every copy got the name its entry gives it')
    assert_equal(4, @model.getFanZoneExhausts.size)
    assert_in_delta(750.0, total_exhaust_cfm, 0.01)
    assert_equal(['Basement Radiator Coil - Zone Story B1 Office'], @model.getCoilHeatingWaterBaseboards.map { |coil| coil.name.get })
  end

  def test_the_schema_refuses_a_zone_entry_that_selects_wrongly
    skip('json_schemer is not installed') if HVAC::Validation.schema_errors(group_spec).nil?

    { 'neither a zone nor a group' => { 'zone_equipment' => [] },
      'both' => { 'zone_name' => 'Zone 1', 'zone_group' => 'Office' },
      'stories without a group' => { 'zone_name' => 'Zone 1', 'stories' => ['Story B1'] },
      'quantities without a group' => { 'zone_name' => 'Zone 1', 'quantities' => 'per_zone' },
      'an unknown quantities' => { 'zone_group' => 'Office', 'quantities' => 'each' },
      'a selector with an unknown key' => { 'zone_name' => 'Zone 1', 'air_path' => { 'return_plenum' => { 'zone_group' => 'Plenum', 'story' => 'Story B1' } } } }.each do |what, entry|
      refute_empty(HVAC::Validation.schema_errors({ 'zone_info' => [entry] }), "the schema should refuse #{what}")
    end
  end

  def test_a_key_no_build_of_any_zone_read_is_reported_once_at_the_entrys_path
    spec = group_spec
    spec['zone_info'][1]['zone_equipment'][0]['not_a_key'] = 1
    context = HVAC.apply_hvac(@model, spec)

    assert_equal(['zone_info[1].zone_equipment[0].not_a_key'], context.unread_keys)
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(fixture_model, spec, strict: true) }
    assert_match(/not_a_key/, error.message)
  end

  def test_an_error_in_a_zone_group_entry_names_the_entry
    spec = { 'zone_info' => [{ 'zone_name' => 'Zone Story top Storage' }, { 'zone_group' => 'Office', 'stories' => ['Story 9'] }] }
    error = assert_raises(HVAC::SpecError) { HVAC.apply_hvac(@model, spec) }
    assert_equal('zone_info[1]', error.path)
    assert_match(/\Azone_info\[1\]: zone_group 'Office': the model has no building story named 'Story 9'/, error.message)
  end

  # --- the resolved spec ----------------------------------------------------------------------------

  def test_the_resolved_spec_holds_zone_names_only
    resolved = HVAC.resolve_zone_groups(@model, group_spec)

    assert_equal(['Zone Story B1 Office', 'Zone Story mid Office', 'Zone Story top Office', 'Zone Story top Storage'],
                 resolved[:zone_info].map { |entry| entry[:zone_name] })
    assert_equal(OFFICES, resolved[:plant_loop_info][0][:supply_water_temperature_control][:zone_names])
    refute_match(/zone_group|stories|quantities/, JSON.generate(resolved))
    assert_equal('Office', group_spec['zone_info'][0]['zone_group'])

    flows = resolved[:zone_info].to_h { |entry| [entry[:zone_name], entry[:zone_equipment][0][:max_airflow_cfm]] }
    assert_in_delta(100.0, flows['Zone Story B1 Office'], 1e-9)
    assert_in_delta(200.0, flows['Zone Story mid Office'], 1e-9)
    assert_in_delta(150.0, flows['Zone Story top Storage'], 1e-9, 'an entry that names its zone is as written')

    schema_errors = HVAC::Validation.schema_errors(resolved)
    assert_empty(schema_errors) unless schema_errors.nil?
  end

  def test_the_resolved_spec_builds_the_same_model
    HVAC.apply_hvac(@model, group_spec, strict: true)
    other = fixture_model
    HVAC.apply_hvac(other, HVAC.resolve_zone_groups(other, group_spec), strict: true)

    assert_equal(hvac_summary(@model), hvac_summary(other))
    assert_equal(HVAC.resolve_zone_groups(@model, group_spec), HVAC.resolve_zone_groups(other, group_spec), 'the same before and after the build')
  end

  # The readback (SpecReadback) reads a spec with zone groups as the spec with zone names it stands
  # for, so each zone's share is compared with that zone's object.
  def test_a_spec_with_zone_groups_reads_back_zone_by_zone
    spec = { 'zone_info' => [{ 'zone_group' => 'Office',
                               'zone_equipment' => [{ 'obj_type' => 'FanZoneExhaust', 'name' => 'Office Exhaust', 'max_airflow_cfm' => 600.0, 'pressure_rise_inh2o' => 0.5 }] }] }
    HVAC.apply_hvac(@model, spec, strict: true)
    rows = SpecReadback.new(@model).check(spec)

    assert_empty(SpecReadback.dropped(rows).map(&:to_s))
    assert_empty(SpecReadback.unchecked(rows).map(&:to_s))
    flows = rows.select { |row| row.key == 'max_airflow_cfm' }
    assert_equal([100.0, 200.0, 100.0], flows.map { |row| row.value.round(6) })
    assert_equal(['ok'], flows.map(&:status).uniq)

    # a model that does not hold a zone's share is caught
    @model.getFanZoneExhaustByName('Office Exhaust - Zone Story mid Office').get.setMaximumFlowRate(1.0)
    assert_equal(1, SpecReadback.dropped(SpecReadback.new(@model).check(spec)).size)
  end

  def test_a_selector_in_the_air_path_resolves_to_the_plenum_on_the_zones_story
    spec = { zone_info: [{ zone_group: 'Office', air_path: { return_plenum: { zone_group: 'Plenum' }, mixing_source: { zone_group: 'Storage' } } }] }
    resolved = HVAC.resolve_zone_groups(@model, spec)

    assert_equal(['Zone Story B1 Plenum', 'Zone Story mid Plenum', 'Zone Story top Plenum'], resolved[:zone_info].map { |entry| entry[:air_path][:return_plenum] })
    assert_equal(['Zone Story top Storage'] * 3, resolved[:zone_info].map { |entry| entry[:air_path][:mixing_source] })
  end

  def test_resolving_names_the_entry_that_cannot_be_resolved
    error = assert_raises(HVAC::SpecError) { HVAC.resolve_zone_groups(@model, { zone_info: [{ zone_name: 'Zone 1' }, { zone_group: 'Lobby' }] }) }
    assert_equal('zone_info[1]', error.path)
  end

  def test_a_spec_without_selectors_resolves_to_itself
    spec = { 'zone_info' => [{ 'zone_name' => 'Zone Story top Storage', 'zone_equipment' => [{ 'obj_type' => 'FanZoneExhaust', 'max_airflow_cfm' => 150.0 }] }] }
    assert_equal(JSON.parse(JSON.generate(spec)), JSON.parse(JSON.generate(HVAC.resolve_zone_groups(@model, spec))))
  end

  # selectors: every selector a spec holds, found without a model, at the places resolve resolves.
  def test_selectors_lists_every_selector_with_its_path
    spec = {
      'zone_info' => [
        { 'zone_group' => 'Office', 'stories' => ['Story B1'], 'return_plenum' => { 'zone_group' => 'Plenum' } },
        { 'zone_name' => 'Zone Story top Storage' }
      ],
      'air_system_info' => [
        { 'name' => 'AHU', 'zone_group' => 'Office', 'stories_exclude' => ['Story top'],
          'controls' => [{ 'spm_type' => 'Warmest', 'control_zone_name' => { 'zone_group' => 'Office', 'stories' => ['Story mid'] } }] }
      ],
      'plant_loop_info' => [{ 'zone_names' => ['Zone Story top Storage', { 'zone_group' => 'Office' }] }],
      'fault_info' => [{ 'zone_group' => 'Office', 'metadata' => { 'zone_group' => 'not a selector' } }]
    }
    found = GROUPS.selectors(spec).map { |s| [s[:path], s[:zone_group], s[:stories], s[:stories_exclude]] }
    assert_equal(
      [
        ['zone_info[0]', 'Office', ['Story B1'], []],
        ['air_system_info[0]', 'Office', [], ['Story top']],
        ['fault_info[0]', 'Office', [], []],
        ['zone_info[0].return_plenum', 'Plenum', [], []],
        ['air_system_info[0].controls[0].control_zone_name', 'Office', ['Story mid'], []],
        ['plant_loop_info[0].zone_names[1]', 'Office', [], []]
      ],
      found
    )
    assert_equal(found.size, GROUPS.selectors(JSON.parse(JSON.generate(spec), symbolize_names: true)).size, 'symbol keys too')
    assert_empty(GROUPS.selectors({ 'zone_info' => [{ 'zone_name' => 'Zone 1' }] }))
  end

  # selectors and resolve find selectors by the same key lists. A schema key that takes a zone
  # reference, or a section whose entries take zone_group, that those lists lack would be a
  # selector neither finds.
  def test_selector_keys_cover_the_schema
    defs = SCHEMA.fetch('$defs')
    reference_keys = Set.new
    walk = lambda do |node, key|
      case node
      when Hash
        ref = node['$ref'].to_s
        items_ref = node['items'].is_a?(Hash) ? node['items']['$ref'].to_s : ''
        reference_keys << key if ref.end_with?('/zoneReference') || items_ref.end_with?('/zoneReference')
        node.each do |child_key, child|
          if child_key == 'properties'
            child.each { |property, schema| walk.call(schema, property) }
          else
            walk.call(child, key)
          end
        end
      when Array then node.each { |element| walk.call(element, key) }
      end
    end
    walk.call(SCHEMA, nil)
    known = (GROUPS::SINGLE_ZONE_KEYS + GROUPS::ZONE_LIST_KEYS).map(&:to_s)
    assert_empty(reference_keys.to_a - known, 'zone reference keys the selector lists do not know')

    sections = SCHEMA.fetch('properties').select do |_, schema|
      ref = schema.is_a?(Hash) && schema['items'].is_a?(Hash) ? schema['items']['$ref'].to_s : ''
      ref.start_with?('#/$defs/') && defs.fetch(ref.split('/').last).fetch('properties', {}).key?('zone_group')
    end
    assert_equal(GROUPS::ENTRY_SECTIONS.map(&:to_s).sort, sections.keys.sort)
  end

  private

  # the zone equipment of a model: each object's type, name, zone and the fields the fixture sets
  def hvac_summary(model)
    fans = model.getFanZoneExhausts.map { |fan| ['fan', fan.name.get, fan.thermalZone.get.name.get, fan.maximumFlowRate.get.round(9), fan.pressureRise.round(6)] }
    radiators = model.getZoneHVACBaseboardConvectiveWaters.map { |unit| ['radiator', unit.name.get, unit.thermalZone.get.name.get, unit.heatingCoil.name.get] }
    loops = model.getPlantLoops.map { |loop| ['loop', loop.name.get, loop.demandComponents.size] }
    (fans + radiators + loops).sort_by(&:to_s)
  end

  # Every key a zone_info entry can hold, at any depth, with the JSON types the schema gives it.
  def zone_entry_keys
    defs = SCHEMA.fetch('$defs')
    seen = Set['zoneHvac']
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
    walk.call(defs.fetch('zoneHvac'))
    keys
  end
end
