require 'json'
require_relative '../../../helpers/minitest_helper'
require_relative 'spec_readback'

# The values of a spec reach the model: a spec that sets every key the readback has a reader for is
# built, and each value is read back from the model object it describes (spec_readback.rb). Read
# tracking (test_spec_audit.rb) shows a key was read; this shows what was done with it.
#
# The spec has the shape of a whole building: plants with a boiler, district heat, chillers and a
# tower, a VAV and a constant volume air handler, and zones with the usual zone equipment.
class TestHVACCreatorSpecReadback < Minitest::Test
  ZONES = ['Office', 'Corridor', 'Classroom', 'Gym', 'Server Room', 'Restroom'].freeze
  EXAMPLES_DIR = File.expand_path('../../../../lib/openstudio-standards/hvac/creator/examples', __dir__).freeze

  def new_model(zone_names = ZONES)
    model = OpenStudio::Model::Model.new
    zone_names.each do |name|
      zone = OpenStudio::Model::ThermalZone.new(model)
      zone.setName(name)
      OpenStudio::Model::Space.new(model).setThermalZone(zone)
      # the humidistat a fault of the fixture is on
      zone.setZoneControlHumidistat(OpenStudio::Model::ZoneControlHumidistat.new(model)) if name == 'Office'
    end
    model
  end

  def exhaust_fan(name, extra = {})
    { obj_type: 'FanZoneExhaust', name: name, max_airflow_cfm: 400.0, pressure_rise_inh2o: 0.5, fan_total_eff: 0.5,
      system_availability_coupling_mode: 'Decoupled' }.merge(extra)
  end

  def pump(name, extra = {})
    { obj_type: 'PumpVariableSpeed', name: name, pump_head_fth2o: 70.0, pump_flow_gpm: 420.0, motor_efficiency: 0.9,
      vsd_control_type: 'VSD DP Reset', pump_ctrl_type: 'Intermittent' }.merge(extra)
  end

  def plant_loops
    [
      { name: 'Condenser Water Loop', design_info: { loop_type: 'Condenser', supply_temp_f: 85.0, temp_delta_r: 10.0 },
        supply_inlet_components: [pump('Condenser Water Pump', vsd_control_type: 'VSD No Reset')],
        supply_branches: [[{ obj_type: 'CoolingTowerVariableSpeed', name: 'Tower', fan_power_w: 7457.0, sizing_factor: 0.5 }],
                          [{ obj_type: 'CoolingTowerSingleSpeed', name: 'Old Tower' }]],
        controls: [{ spm_type: 'FollowOutdoorAir', ref_temp: 'OutdoorAirWetBulb', offset_temp_r: 7.0, min_setpt_f: 70.0, max_setpt_f: 85.0 }] },
      { name: 'Hot Water Loop', design_info: { loop_type: 'Heating', supply_temp_f: 160.0, temp_delta_r: 30.0 },
        load_distribution_scheme: 'SequentialLoad', availability: { schedule_name: 'Occupied Hours', max_oat_f: 65.0 },
        metadata: { pages: [14, 15], system: 'HW-1' },
        # the boiler alone in the cold, the heat exchanger with it above 20 F
        operation_schemes: [{ type: 'outdoor_dry_bulb',
                              ranges: [{ upper_limit_f: 20.0, equipment: ['Boiler'] }, { equipment: ['Steam Heat Exchanger', 'Boiler'] }] }],
        supply_inlet_components: [pump('Hot Water Pump', vsd_control_type: 'Riding Curve')],
        supply_branches: [[{ obj_type: 'DistrictHeatingWater', name: 'Steam Heat Exchanger', capacity_btuh: 3_050_000.0,
                             schedule_name: 'Occupied Hours' }],
                          [{ obj_type: 'BoilerHotWater', name: 'Boiler', fuel_type: 'NaturalGas', eff: 0.805, capacity_btuh: 4_432_000.0,
                             schedule_name: 'Occupied Hours', metadata: { tags: ['B-1'], pages: [14], row: { make: 'Acme', mbh: 4432 } } }],
                          # installed and never run
                          [{ obj_type: 'BoilerHotWater', name: 'Standby Boiler', type: 'Condensing', present_but_off: true }]],
        controls: [{ spm_type: 'OutdoorAirReset', setpoint_at_oat_low_f: 160.0, oat_low_f: 35.0, setpoint_at_oat_high_f: 100.0, oat_high_f: 50.0 }] },
      { name: 'Chilled Water Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 44.0, temp_delta_r: 10.0 },
        availability: { min_oat_f: 55.0 },
        # the chiller up to 50 tons, district chilled water with it above
        operation_schemes: [{ type: 'cooling_load', schedule_name: 'Exhaust Hours',
                              ranges: [{ upper_limit_btuh: 600_000.0, equipment: ['Chiller'] }, { equipment: ['Chiller', 'District Chilled Water'] }] }],
        supply_inlet_components: [{ obj_type: 'PumpConstantSpeed', name: 'Chilled Water Pump', pump_head_fth2o: 60.0, pump_ctrl_type: 'Intermittent' }],
        supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', capacity_btuh: 1_200_000.0, cop: 4.9, condenser_type: 'WaterCooled',
                             condenser_loop_name: 'Condenser Water Loop', leaving_chw_temp_f: 44.0, entering_cw_temp_f: 85.0,
                             schedule_name: 'Occupied Hours' }],
                          [{ obj_type: 'DistrictCooling', name: 'District Chilled Water', schedule_name: 'Occupied Hours' }],
                          [{ obj_type: 'ChillerElectricEIR', name: 'Abandoned Chiller', present_but_off: true }]],
        controls: [{ spm_type: 'Scheduled', spm_temp_f: 44.0 }] },
      # a steam loop: the model holds a hot water stand-in of each of its objects, tagged
      { name: 'Steam Loop', fluid_type: 'Steam', design_info: { loop_type: 'Steam', supply_temp_f: 222.0, temp_delta_r: 45.0 },
        supply_branches: [[{ obj_type: 'BoilerSteam', name: 'Steam Boiler', fuel_type: 'FuelOilNo2', eff: 0.78, capacity_btuh: 2_000_000.0,
                             max_operating_pressure_psig: 10.0, fuel_use_plr_coefficients: [0.8, 0.1, 0.1], schedule_name: 'Occupied Hours' }],
                          [{ obj_type: 'BoilerSteam', name: 'Steam Boiler 2', max_operating_pressure_pa: 170_000.0, present_but_off: true }],
                          [{ obj_type: 'DistrictHeatingSteam', name: 'Utility Steam', capacity_btuh: 1_000_000.0, schedule_name: 'Occupied Hours' }]] }
    ]
  end

  # faults, each recorded on the object it is a fault of
  def faults
    [
      { fault_id: 'F-01', name: 'Outdoor air sensor reads high', fault_type: 'FaultModel:TemperatureSensorOffset:OutdoorAir', target_name: 'VAV AHU',
        temperature_offset_r: 5.4, availability_schedule_name: 'Occupied Hours', severity_schedule_name: 'Max OA Fraction' },
      { fault_id: 'F-02', fault_type: 'FaultModel:HumiditySensorOffset:OutdoorAir', target_name: 'VAV AHU', humidity_ratio_offset_kgpkg: 0.002 },
      { fault_id: 'F-03', fault_type: 'FaultModel:EnthalpySensorOffset:ReturnAir', target_name: 'VAV AHU', enthalpy_offset_btu_per_lb: 2.0 },
      { fault_id: 'F-04', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'Boiler', fouling_factor: 0.9,
        metadata: { finding: 'scale on the tubes', pages: [22] } },
      { fault_id: 'F-05', fault_type: 'FaultModel:Fouling:CoolingTower', target_name: 'Old Tower', ua_reduction_factor: 0.8 },
      { fault_id: 'F-06', fault_type: 'FaultModel:Fouling:Coil', target_name: 'VAV AHU Heating Coil', ua_fouled_ip: 5000.0 },
      { fault_id: 'F-07', fault_type: 'FaultModel:Fouling:Coil', target_name: 'VAV AHU Cooling Coil', ua_fouled_si: 3000.0 },
      { fault_id: 'F-08', fault_type: 'FaultModel:Fouling:Coil', target_name: 'CAV AHU Heating Coil', water_side_fouling_factor_si: 0.0002,
        air_side_fouling_factor_si: 0.0005, outside_coil_surface_area_m2: 20.0, inside_to_outside_area_ratio: 0.08 },
      { fault_id: 'F-09', fault_type: 'FaultModel:HumidistatOffset', zone_name: 'Office', humidity_offset_percent: 5.0 }
    ]
  end

  def air_systems
    [
      { name: 'VAV AHU', metadata: { tags: %w[AHU-1 AHU-2] },
        availability: { schedule_name: 'Occupied Hours', night_cycle: { control_type: 'CycleOnAny', run_time_s: 1800 } },
        design_info: { des_supply_airflow_cfm: 23_000.0, des_cool_sat_f: 55.0, des_heat_sat_f: 75.0, min_sys_airflow_ratio: 0.42,
                       sizing_option: 'NonCoincident' },
        oa_control: { ventilation: { min_oa_sch_name: 'AlwaysOn', min_oa_flow_cfm: 4700.0, dcv: true, sys_oa_method: 'ZoneSum',
                                     min_oa_frac_sch_name: 'Min OA Fraction' },
                      economizer: { type: 'DifferentialEnthalpy', max_oa_frac_sch_name: 'Max OA Fraction' } },
        supply_components: [
          { obj_type: 'CoilHeatingWater', name: 'VAV AHU Heating Coil', plant_loop_name: 'Hot Water Loop', capacity_btuh: 497_000.0,
            ewt_f: 160.0, lwt_f: 130.0 },
          { obj_type: 'CoilCoolingWater', name: 'VAV AHU Cooling Coil', plant_loop_name: 'Chilled Water Loop', capacity_btuh: 793_000.0 },
          { obj_type: 'FanVariableVolume', name: 'VAV AHU Supply Fan', fan_total_eff: 0.6, motor_eff: 0.9, pressure_rise_inh2o: 4.0 }
        ],
        return_components: [{ obj_type: 'FanVariableVolume', name: 'VAV AHU Return Fan', fan_total_eff: 0.55, motor_eff: 0.85,
                              pressure_rise_inh2o: 1.0, max_airflow_cfm: 20_000.0 }],
        controls: [{ spm_type: 'OutdoorAirReset', setpoint_at_oat_low_f: 75.0, oat_low_f: 30.0, setpoint_at_oat_high_f: 55.0, oat_high_f: 70.0 }] },
      { name: 'CAV AHU', design_info: { des_cool_sat_f: 55.0, des_heat_sat_f: 75.0, des_supply_airflow_cfm: 14_400.0 },
        oa_control: { economizer: { type: 'NoEconomizer' } },
        supply_components: [
          { obj_type: 'CoilHeatingSteam', name: 'CAV AHU Steam Preheat', plant_loop_name: 'Steam Loop', capacity_btuh: 200_000.0,
            subcooling_r: 9.0, loop_subcooling_r: 36.0 },
          { obj_type: 'CoilHeatingWater', name: 'CAV AHU Heating Coil', plant_loop_name: 'Hot Water Loop' },
          { obj_type: 'CoilCoolingDXSingleSpeed', name: 'CAV AHU DX Coil', rated_capacity_btuh: 360_000.0, rated_cop: 3.37 },
          { obj_type: 'FanConstantVolume', name: 'CAV AHU Supply Fan', fan_total_eff: 0.579, motor_eff: 0.9, pressure_rise_inh2o: 4.0 }
        ],
        controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }
    ]
  end

  def vav_terminal
    { air_terminal_type: 'AirTerminalSingleDuctVAVNoReheat', vav: { min_flow_input_method: 'Constant', min_flow_frac: 0.3 },
      metadata: { tags: ['VAV boxes'] } }
  end

  def zones
    [
      { zone_name: 'Office', air_loop_name: 'VAV AHU', air_terminal_info: vav_terminal,
        zone_equipment: [
          { obj_type: 'ZoneHVACFourPipeFanCoil', name: 'Office Fan Coil', chilled_water_loop_name: 'Chilled Water Loop',
            hot_water_loop_name: 'Hot Water Loop', capacity_ctrl_method: 'CyclingFan', no_ventilation: true, schedule_name: 'AlwaysOn' },
          exhaust_fan('Office Exhaust', system_availability_coupling_mode: 'Coupled')
        ] },
      { zone_name: 'Corridor', air_loop_name: 'VAV AHU', air_terminal_info: vav_terminal,
        zone_equipment: [
          { obj_type: 'ZoneHVACUnitHeater', name: 'Corridor Unit Heater', max_airflow_cfm: 250.0, control_type: 'OnOff',
            components: [{ obj_type: 'FanConstantVolume', name: 'Corridor Unit Heater Fan', pressure_rise_inh2o: 0.2, max_airflow_cfm: 250.0 },
                         { obj_type: 'CoilHeatingWater', name: 'Corridor Unit Heater Coil', plant_loop_name: 'Hot Water Loop', capacity_btuh: 7100.0 }] }
        ] },
      { zone_name: 'Classroom', air_loop_name: 'CAV AHU',
        air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeReheat',
                             reheat: { coil_info: { obj_type: 'CoilHeatingElectric', name: 'Classroom Reheat' } },
                             equipment_list_position: { heat_priority: 2, cool_priority: 1 } },
        zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'Classroom Radiator', hot_water_loop_name: 'Hot Water Loop',
                           coil_name: 'Classroom Radiator Coil', equipment_list_position: { heat_priority: 1, cool_priority: 2 } }] },
      { zone_name: 'Gym', air_loop_name: 'CAV AHU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' },
        zone_equipment: [{ obj_type: 'ZoneHVACUnitHeater', name: 'Gym Electric Unit Heater', heating_type: 'Electric', control_type: 'OnOff' },
                         { obj_type: 'ZoneHVACBaseboardRadiantConvectiveSteam', name: 'Gym Steam Radiator', steam_loop_name: 'Steam Loop',
                           capacity_btuh: 20_000.0, fraction_radiant: 0.3, fraction_radiant_on_people: 0.25, subcooling_r: 9.0 }] },
      { zone_name: 'Server Room',
        zone_equipment: [
          { obj_type: 'ZoneHVACUnitHeater', name: 'Server Room Unit Heater', max_airflow_cfm: 1750.0, control_type: 'OnOff',
            equipment_list_position: { heat_priority: 1, cool_priority: 2 },
            components: [{ obj_type: 'FanConstantVolume', name: 'Server Room Unit Heater Fan', pressure_rise_inh2o: 0.2, max_airflow_cfm: 1750.0 },
                         { obj_type: 'CoilHeatingWater', name: 'Server Room Unit Heater Coil', plant_loop_name: 'Hot Water Loop' }] },
          { obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'Server Room Split', no_ventilation: true,
            equipment_list_position: { heat_priority: 2, cool_priority: 1 },
            components: [{ obj_type: 'FanOnOff', name: 'Server Room Split Fan' },
                         { obj_type: 'CoilCoolingDXSingleSpeed', name: 'Server Room Split Coil', rated_capacity_btuh: 48_600.0 },
                         { obj_type: 'CoilHeatingElectric', name: 'Server Room Split Heat' }] }
        ] },
      { zone_name: 'Restroom',
        zone_equipment: [
          { obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'Restroom Radiator', hot_water_loop_name: 'Hot Water Loop',
            equipment_list_position: { heat_priority: 1, cool_priority: 2 } },
          { obj_type: 'ZoneHVACWindowAirConditioner', name: 'Restroom Window AC', equipment_list_position: { heat_priority: 2, cool_priority: 1 } },
          exhaust_fan('Restroom Exhaust', schedule_name: 'Exhaust Hours')
        ] }
    ]
  end

  def ems
    [{ sensors: [{ name: 'Readback_OAT', keyname: 'Environment', variable: 'Site Outdoor Air Drybulb Temperature' }],
       actuators: [{ name: 'Readback_HW_Avail', component_name: 'Hot Water Loop', component_type: 'Plant Loop Overall',
                     control_type: 'On/Off Supervisory' }],
       programs: [{ name: 'Readback_HW_Lockout', body: "IF Readback_OAT > 18.33\nSET Readback_HW_Avail = 0\nELSE\nSET Readback_HW_Avail = 1\nENDIF" }],
       calling_managers: [{ name: 'Readback_HW_Lockout_Manager', calling_point: 'BeginTimestepBeforePredictor',
                            program_names: ['Readback_HW_Lockout'] }] }]
  end

  def fixture_spec
    { schema_version: '0.1.0', custom_system_type: 'Readback fixture', description: 'A spec that sets every key the readback reads',
      metadata: { report: 'source.pdf', pages: [3, 4] },
      schedules: [{ name: 'Min OA Fraction', value: 0.174, type_limits: 'Fractional' },
                  { name: 'Max OA Fraction', value: 0.826, type_limits: 'Fractional' },
                  { name: 'Occupied Hours', type_limits: 'OnOff',
                    hours: { weekday: { start: 5, end: 19 }, saturday: { start: 9, end: 13 }, sunday: { start: 10, end: 12 } } },
                  { name: 'Exhaust Hours', value: 1.0, type_limits: 'OnOff', hours: { weekday: { start: 22, end: 6 } } },
                  { name: 'Heating Season Flow', value: 0.8, off_value: 0.2, type_limits: 'Fractional', hours: { weekday: { start: 6, end: 18 } },
                    season: { start_month: 10, start_day: 15, end_month: 4, end_day: 14 } }],
      plant_loop_info: plant_loops, air_system_info: air_systems, zone_info: zones, ems_info: ems, fault_info: faults }
  end

  # the fixture, built strictly, and the rows of its readback (built once)
  def self.built
    @built ||= begin
      test = new('built')
      model = test.new_model
      spec = test.fixture_spec
      OpenstudioStandards::HVAC.apply_hvac(model, JSON.parse(JSON.generate(spec)), strict: true)
      readback = SpecReadback.new(model)
      { model: model, spec: spec, readback: readback, rows: readback.check(spec) }
    end
  end

  def built
    self.class.built
  end

  def listed(rows)
    rows.map(&:to_s).join("\n")
  end

  def test_every_value_of_the_spec_is_in_the_model
    dropped = SpecReadback.dropped(built[:rows])
    assert_empty(dropped, "the model does not hold these values of its spec:\n#{listed(dropped)}")
    unchecked = SpecReadback.unchecked(built[:rows])
    assert_empty(unchecked, "the fixture sets keys the readback has no reader for:\n#{listed(unchecked)}")
    assert_operator(built[:rows].count { |row| row.status == 'ok' }, :>, 150)
  end

  # a reader the fixture never uses is a reader nothing shows to be right
  def test_every_reader_is_used_by_the_fixture
    unused = SpecReadback.reader_keys - built[:readback].used
    assert_empty(unused, "the fixture sets no key for these readers: #{unused.map { |context, key| "#{context}.#{key}" }.join(', ')}")
  end

  # Every reader tells a value from another: against the same model, a spec with every value changed
  # (and every name it is found by kept) has no value left that reads back.
  def test_no_reader_passes_a_value_the_model_does_not_hold
    changed = change_values(JSON.parse(JSON.generate(fixture_spec)))
    rows = SpecReadback.new(built[:model]).check(changed)
    passed = rows.select { |row| row.status == 'ok' }
    assert_empty(passed, "these changed values still read back as held:\n#{listed(passed)}")
    assert_equal(built[:rows].count { |row| row.status == 'ok' }, rows.count { |row| row.status == 'dropped' })
  end

  def change_values(node, key = nil)
    case node
    when Hash then node.each_with_object({}) { |(name, value), hash| hash[name] = change_values(value, name) }
    when Array then node.map { |value| change_values(value, key) }
    else SpecReadback::LOCATORS.include?(key) ? node : change_value(node)
    end
  end

  def change_value(value)
    case value
    when true, false then !value
    when Numeric then (value * 1.5) + 1
    else "#{value} changed"
    end
  end

  def test_a_changed_model_field_is_reported_by_its_key
    model = new_model
    spec = fixture_spec
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    model.getBoilerHotWaterByName('Boiler').get.setNominalThermalEfficiency(0.7)
    model.getFanZoneExhaustByName('Restroom Exhaust').get.setAvailabilitySchedule(model.alwaysOnDiscreteSchedule)
    model.getPumpVariableSpeedByName('Hot Water Pump').get.setCoefficient2ofthePartLoadPerformanceCurve(0.5)
    dropped = SpecReadback.dropped(SpecReadback.new(model).check(spec))
    assert_equal([%w[BoilerHotWater eff], %w[FanZoneExhaust schedule_name], %w[PumpVariableSpeed vsd_control_type]],
                 dropped.map { |row| [row.context, row.key] }.sort)
    assert_match(/supply_branches\[1\].*eff = 0\.805: dropped \(model: 0\.7, expected: 0\.805\)/, dropped.map(&:to_s).join("\n"))
  end

  # A schedule with a profile is read back key by key, at the times each key decides: hours or a
  # season the model moved are reported by the key that gives them, and the others pass.
  def test_changed_hours_and_a_changed_season_are_reported_by_their_keys
    model = new_model
    spec = { schedules: [{ name: 'Hours', hours: { weekday: { start: 5, end: 19 }, saturday: { start: 9, end: 13 } },
                           season: { start_month: 5, end_month: 10 } }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = -> { SpecReadback.dropped(SpecReadback.new(model).check(spec)).map { |row| [row.context, row.key] } }
    assert_empty(dropped.call)

    saturday = model.getScheduleRulesetByName('Hours').get.scheduleRules.find(&:applySaturday)
    day = saturday.daySchedule
    day.clearValues
    [[9, 0.0], [14, 1.0], [24, 0.0]].each { |hour, value| day.addValue(OpenStudio::Time.new(0, hour, 0, 0), value) }
    assert_equal([['schedules.hours.saturday', 'end']], dropped.call)

    saturday.setEndDate(model.getYearDescription.makeDate(9, 30))
    assert_equal([['schedules.hours.saturday', 'end'], ['schedules.season', 'end_month']], dropped.call)
  end

  # EnergyPlus gives a plant loop the status of the first of its availability managers that has one,
  # and a scheduled manager always has one. A temperature limit listed after the schedule, or one
  # that senses another node than the outdoor air, is in the model and does not do what its key says.
  def test_a_plant_lockout_that_would_not_take_effect_is_reported
    model = new_model
    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' },
                                 availability: { schedule_name: 'AlwaysOn', max_oat_f: 65.0, min_oat_c: -20.0 } }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = -> { SpecReadback.dropped(SpecReadback.new(model).check(spec)).map(&:key) }
    assert_empty(dropped.call)

    loop = model.getPlantLoopByName('HW').get
    high, low, scheduled = loop.availabilityManagers
    assert(loop.setAvailabilityManagers([low, scheduled, high]))
    assert_equal(%w[max_oat_f], dropped.call)

    assert(loop.setAvailabilityManagers([high, low, scheduled]))
    assert(low.to_AvailabilityManagerLowTemperatureTurnOff.get.setSensorNode(loop.supplyOutletNode))
    assert_equal(%w[min_oat_c], dropped.call)
  end

  # EnergyPlus clears a plant source's override at the start of every HVAC time step, and a value
  # above 0 loads the source outside the dispatch where Null releases it. A program called before
  # the HVAC iteration loop, or one that sets 1 for on, is in the model and leaves the source on
  # (or off) at all hours: each was seen in a run.
  def test_a_source_schedule_that_would_not_take_effect_is_reported
    model = new_model
    spec = { plant_loop_info: [{ name: 'CHW', design_info: { loop_type: 'Cooling' },
                                 supply_branches: [[{ obj_type: 'DistrictCooling', name: 'District', schedule_name: 'AlwaysOn' }]] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = -> { SpecReadback.dropped(SpecReadback.new(model).check(spec)).map(&:key) }
    assert_empty(dropped.call)

    manager = model.getEnergyManagementSystemProgramCallingManagers.first
    assert(manager.setCallingPoint('BeginTimestepBeforePredictor'))
    assert_equal(%w[schedule_name], dropped.call)

    assert(manager.setCallingPoint('InsideHVACSystemIterationLoop'))
    assert_empty(dropped.call)
    program = model.getEnergyManagementSystemPrograms.first
    # setBody returns false for a body ending in a newline
    assert(program.setBody(program.body.sub('= Null', '= 1').rstrip))
    assert_equal(%w[schedule_name], dropped.call)
  end

  # A source that is never run is kept off by a program that never releases it. One that is called
  # before the HVAC iteration loop, or that releases the source, is in the model and leaves it on.
  def test_a_source_that_would_run_after_all_is_reported
    model = new_model
    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' },
                                 supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Standby', present_but_off: true }]] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = -> { SpecReadback.dropped(SpecReadback.new(model).check(spec)).map(&:key) }
    assert_empty(dropped.call)

    manager = model.getEnergyManagementSystemProgramCallingManagers.first
    assert(manager.setCallingPoint('BeginTimestepBeforePredictor'))
    assert_equal(%w[present_but_off], dropped.call)

    assert(manager.setCallingPoint('InsideHVACSystemIterationLoop'))
    assert_empty(dropped.call)
    program = model.getEnergyManagementSystemPrograms.first
    assert(program.setBody(program.body.sub('= 0', '= Null').rstrip))
    assert_equal(%w[present_but_off], dropped.call)
  end

  # a range that offers other equipment, or ends elsewhere, than its spec says
  def test_a_changed_operation_scheme_is_reported_by_its_key
    model = new_model
    ranges = [{ upper_limit_btuh: 600_000.0, equipment: ['Chiller 1'] }, { equipment: ['Chiller 1', 'Chiller 2'] }]
    spec = { plant_loop_info: [{ name: 'CHW', design_info: { loop_type: 'Cooling' }, operation_schemes: [{ type: 'cooling_load', ranges: ranges }],
                                 supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller 1' }], [{ obj_type: 'ChillerElectricEIR', name: 'Chiller 2' }]] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = -> { SpecReadback.dropped(SpecReadback.new(model).check(spec)).map { |row| "#{row.path}.#{row.key}" } }
    assert_empty(dropped.call)

    scheme = model.getPlantLoopByName('CHW').get.plantEquipmentOperationCoolingLoad.get
    assert(scheme.removeEquipment(scheme.maximumUpperLimit, model.getChillerElectricEIRByName('Chiller 2').get))
    assert_equal(['plant_loop_info[0].operation_schemes[0].ranges[1].equipment'], dropped.call)

    limit = scheme.loadRangeUpperLimits.first
    equipment = scheme.removeLoadRange(limit)
    assert(scheme.addLoadRange(limit * 2.0, equipment))
    assert_equal(['plant_loop_info[0].operation_schemes[0].ranges[0].upper_limit_btuh', 'plant_loop_info[0].operation_schemes[0].ranges[1].equipment'],
                 dropped.call.sort)
  end

  # the capacity of a chilled water coil is its design water flow at the loop's temperature rise
  def test_a_changed_cooling_coil_water_flow_is_reported_as_its_capacity
    model = new_model
    spec = fixture_spec
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    coil = model.getCoilCoolingWaterByName('VAV AHU Cooling Coil').get
    coil.setDesignWaterFlowRate(coil.designWaterFlowRate.get * 0.8)
    dropped = SpecReadback.dropped(SpecReadback.new(model).check(spec))
    assert_equal([%w[CoilCoolingWater capacity_btuh]], dropped.map { |row| [row.context, row.key] })
  end

  def test_metadata_the_model_does_not_carry_is_reported
    model = new_model
    spec = fixture_spec
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    model.getBoilerHotWaterByName('Boiler').get.additionalProperties.setFeature('metadata', '{"tags":["B-9"]}')
    dropped = SpecReadback.dropped(SpecReadback.new(model).check(spec))
    assert_equal(['plant_loop_info[1].supply_branches[1].metadata'], dropped.map { |row| "#{row.path}.#{row.key}" })
  end

  # EnergyPlus reads a hot water coil's rated capacity only under the NominalCapacity input method,
  # so a capacity in the field under the other method is a capacity the simulation does not use
  def test_a_capacity_the_simulation_would_ignore_is_reported
    model = new_model
    spec = fixture_spec
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    coil = model.getCoilHeatingWaterByName('VAV AHU Heating Coil').get
    assert_equal('NominalCapacity', coil.performanceInputMethod)
    coil.setPerformanceInputMethod('UFactorTimesAreaAndDesignWaterFlowRate')
    dropped = SpecReadback.dropped(SpecReadback.new(model).check(spec))
    assert_equal([%w[CoilHeatingWater capacity_btuh]], dropped.map { |row| [row.context, row.key] })
  end

  def test_a_key_with_no_reader_is_unchecked_and_not_passed
    model = new_model
    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' }, common_pipe_simulation: 'None',
                                 supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', flow_mode: 'LeavingSetpointModulated' }]] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    rows = SpecReadback.new(model).check(spec)
    assert_equal([%w[BoilerHotWater flow_mode], %w[plant_loop_info common_pipe_simulation]],
                 SpecReadback.unchecked(rows).map { |row| [row.context, row.key] }.sort)
    assert_empty(SpecReadback.dropped(rows))
  end

  def test_an_object_the_model_does_not_have_is_missing
    model = new_model
    spec = { zone_info: [{ zone_name: 'Office', zone_equipment: [exhaust_fan('Office Exhaust')] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    model.getFanZoneExhausts.each(&:remove)
    rows = SpecReadback.new(model).check(spec)
    assert_equal(%w[missing], rows.select { |row| row.context == 'FanZoneExhaust' }.map(&:status).uniq)
    assert_equal(6, SpecReadback.dropped(rows).size)
  end

  # OpenStudio numbers a name that is taken, so the second object is not found by the name its spec gives
  def test_a_name_given_twice_is_reported
    model = new_model
    spec = { zone_info: [{ zone_name: 'Office', zone_equipment: [exhaust_fan('Exhaust')] },
                         { zone_name: 'Gym', zone_equipment: [exhaust_fan('Exhaust', max_airflow_cfm: 900.0)] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    dropped = SpecReadback.dropped(SpecReadback.new(model).check(spec))
    assert_equal(['zone_info[1].zone_equipment[0].name'], dropped.select { |row| row.key == 'name' }.map { |row| "#{row.path}.#{row.key}" })
    assert_match(/the object of zone_info\[0\]/, dropped.first.to_s)
  end

  def test_an_si_key_takes_the_reader_of_its_ip_spelling
    model = new_model
    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating', supply_temp_c: 70.0, temp_delta_k: 15.0 },
                                 supply_inlet_components: [{ obj_type: 'PumpConstantSpeed', name: 'Pump', pump_head_pa: 120_000.0 }],
                                 supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', capacity_w: 50_000.0 }]] }] }
    OpenstudioStandards::HVAC.apply_hvac(model, spec)
    rows = SpecReadback.new(model).check(spec)
    assert_equal(%w[capacity_w loop_type pump_head_pa supply_temp_c temp_delta_k], rows.select { |row| row.status == 'ok' }.map(&:key).sort)
    assert_empty(SpecReadback.dropped(rows) + SpecReadback.unchecked(rows))
  end

  # The shipped examples set many keys the readback has no reader for. The values it can read are
  # all in the models the examples build.
  def test_the_shipped_examples_hold_every_value_the_readback_reads
    paths = Dir.glob("#{EXAMPLES_DIR}/*.json").sort
    refute_empty(paths, 'no example specs found')
    read = 0
    paths.each do |path|
      spec = JSON.parse(File.read(path))
      model = new_model(['Zone 1', 'Zone 2'])
      OpenstudioStandards::HVAC.apply_hvac(model, spec)
      rows = SpecReadback.new(model).check(spec)
      dropped = SpecReadback.dropped(rows)
      assert_empty(dropped, "#{File.basename(path)}: the model does not hold these values:\n#{listed(dropped)}")
      read += rows.count { |row| row.status == 'ok' }
    end
    assert_operator(read, :>, 50, 'the readback should read a fair number of the values the examples set')
  end
end
