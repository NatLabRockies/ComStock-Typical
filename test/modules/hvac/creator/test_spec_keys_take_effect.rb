require_relative '../../../helpers/minitest_helper'

# Every key the schema declares reaches the model under its schema name, a value OpenStudio rejects
# raises instead of being dropped, and a strict build refuses a spec with any part that would not
# take effect.
class TestHVACCreatorSpecKeysTakeEffect < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @hvac = OpenstudioStandards::HVAC
    @zone = zone('Zone 1')
  end

  def zone(name)
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName(name)
    zone
  end

  def air_loop(extra = {})
    { name: 'AHU', supply_components: [{ obj_type: 'FanConstantVolume', name: 'SF' }],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }.merge(extra)
  end

  def build_air_loop(extra = {})
    @hvac::AirLoopBuilder.build(air_loop(extra), @ctx)
  end

  def oa_controller(loop)
    loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir
  end

  def schedule(name, value, type_limits)
    OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, value, name: name, schedule_type_limit: type_limits)
  end

  # --- schema names the builders now read ---

  def test_humidistat_takes_schema_names_and_constant_percents
    schedule('RH 30', 30.0, nil)
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1',
                               humidistat: { humidifying_sch_name: 'RH 30', dehumidifying_rel_hum_pct: 60.0 } }, @ctx)
    humidistat = @zone.zoneControlHumidistat.get
    assert_equal('RH 30', humidistat.humidifyingRelativeHumiditySetpointSchedule.get.name.get)
    dehumidifying = humidistat.dehumidifyingRelativeHumiditySetpointSchedule
    assert(dehumidifying.is_initialized, 'a constant percent builds a dehumidifying schedule')
    assert_in_delta(60.0, OpenstudioStandards::Schedules.schedule_get_min_max(dehumidifying.get)['max'], 0.01)
  end

  def test_humidistat_still_reads_the_legacy_names
    schedule('RH 45', 45.0, nil)
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', humidistat: { humidifying_rh_sch_name: 'RH 45' } }, @ctx)
    assert_equal('RH 45', @zone.zoneControlHumidistat.get.humidifyingRelativeHumiditySetpointSchedule.get.name.get)
  end

  def test_air_path_return_and_supply_plenums
    zone('Return Plenum')
    zone('Supply Plenum')
    build_air_loop
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', air_loop_name: 'AHU',
                               air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' },
                               air_path: { return_plenum: 'Return Plenum', supply_plenum: 'Supply Plenum' } }, @ctx)
    assert_equal(1, @model.getAirLoopHVACReturnPlenums.size)
    assert_equal('Return Plenum', @model.getAirLoopHVACReturnPlenums.first.thermalZone.get.name.get)
    assert_equal(1, @model.getAirLoopHVACSupplyPlenums.size)
  end

  def test_air_path_plenum_rejected_raises
    zone('Return Plenum')
    error = assert_raises(ArgumentError) do
      @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', air_path: { return_plenum: 'Return Plenum' } }, @ctx)
    end
    assert_match(/air_path.return_plenum/, error.message)
    assert_match(/on an air loop/, error.message)
  end

  def test_air_path_zone_mixing_with_source_exhaust
    zone('Corridor')
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', air_path: { mixing_source: 'Corridor', flow_cfm: 200.0,
                                                                 exhaust_from_source: true } }, @ctx)
    mixing = @model.getZoneMixings.first
    assert_equal('Corridor', mixing.sourceZone.get.name.get)
    assert_in_delta(OpenStudio.convert(200.0, 'cfm', 'm^3/s').get, mixing.designFlowRate.get, 1e-6)
    exhaust = @model.getFanZoneExhausts.first
    assert_equal('Corridor', exhaust.thermalZone.get.name.get)
  end

  def test_sequential_fractions_take_the_schema_names
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1',
                               zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'BB',
                                                  equipment_list_position: { heat_priority: 1, sequential_heat_fraction: 0.4 } }] }, @ctx)
    baseboard = @model.getZoneHVACBaseboardConvectiveElectrics.first
    fraction = @zone.sequentialHeatingFractionSchedule(baseboard)
    assert(fraction.is_initialized, 'sequential_heat_fraction sets the equipment fraction')
    assert_in_delta(0.4, OpenstudioStandards::Schedules.schedule_get_min_max(fraction.get)['max'], 1e-6)
  end

  def test_terminal_takes_a_nested_equipment_list_position
    build_air_loop
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', air_loop_name: 'AHU',
                               air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat',
                                                    equipment_list_position: { cool_priority: 1, sequential_cool_fraction: 0.0 } } }, @ctx)
    terminal = @model.getAirTerminalSingleDuctConstantVolumeNoReheats.first
    fraction = @zone.sequentialCoolingFractionSchedule(terminal)
    assert(fraction.is_initialized)
    assert_in_delta(0.0, OpenstudioStandards::Schedules.schedule_get_min_max(fraction.get)['max'], 1e-6)
  end

  # --- keys the schema declared that the builders ignored ---

  def test_economizer_fields_apply
    loop = build_air_loop(oa_control: { economizer: { type: 'DifferentialEnthalpy', control_action: 'MinimumFlowWithBypass',
                                                      lockout_type: 'LockoutWithHeating', min_limit_type: 'FixedMinimum',
                                                      max_enth_btu_per_lb: 28.0 } })
    controller = oa_controller(loop)
    assert_equal('MinimumFlowWithBypass', controller.getEconomizerControlActionType)
    assert_equal('LockoutWithHeating', controller.getLockoutType)
    assert_equal('FixedMinimum', controller.getMinimumLimitType)
    assert_in_delta(OpenStudio.convert(28.0, 'Btu/lb', 'J/kg').get, controller.getEconomizerMaximumLimitEnthalpy.get, 1.0)
  end

  def test_rejected_oa_fraction_schedule_raises
    schedule('Stuck Damper', 0.5, 'Dimensionless')
    error = assert_raises(ArgumentError) do
      build_air_loop(oa_control: { ventilation: { min_oa_frac_sch_name: 'Stuck Damper' } })
    end
    assert_match(/ventilation\.min_oa_frac_sch_name/, error.message)
    assert_match(/type limits/, error.message)
  end

  def test_fractional_oa_fraction_schedule_applies
    schedule('Stuck Damper', 0.5, 'Fractional')
    loop = build_air_loop(oa_control: { ventilation: { min_oa_frac_sch_name: 'Stuck Damper' },
                                        economizer: { type: 'FixedDryBulb', max_oa_frac_sch_name: 'Stuck Damper' } })
    controller = oa_controller(loop)
    assert_equal('Stuck Damper', controller.minimumFractionofOutdoorAirSchedule.get.name.get)
    assert_equal('Stuck Damper', controller.maximumFractionofOutdoorAirSchedule.get.name.get)
  end

  def test_design_info_sizing_fields_apply
    loop = build_air_loop(design_info: { des_outdoor_airflow_cfm: 1000.0, des_sys_oa_method: 'ZoneSum',
                                         des_heat_flow_ratio: 0.5, central_clg_capacity_ctrl_method: 'OnOff',
                                         clg_dsgn_airflow_method: 'FlowPerFloorArea', des_precool_sat_f: 60.0 })
    sizing = loop.sizingSystem
    assert_in_delta(OpenStudio.convert(1000.0, 'cfm', 'm^3/s').get, sizing.designOutdoorAirFlowRate.get, 1e-6)
    assert_equal('ZoneSum', sizing.systemOutdoorAirMethod)
    assert_in_delta(0.5, sizing.centralHeatingMaximumSystemAirFlowRatio.get, 1e-6)
    assert_equal('OnOff', sizing.centralCoolingCapacityControlMethod)
    assert_equal('FlowPerFloorArea', sizing.coolingDesignAirFlowMethod)
    assert_in_delta(OpenStudio.convert(60.0, 'F', 'C').get, sizing.precoolDesignTemperature, 1e-6)
  end

  def test_design_info_rejected_choice_raises
    assert_raises(ArgumentError) { build_air_loop(design_info: { load_type: 'Latent' }) }
  end

  def test_design_info_fields_apply_with_standard_sizing
    loop = build_air_loop(design_info: { use_standard_sizing: true, des_supply_airflow_cfm: 2000.0, des_outdoor_airflow_cfm: 400.0 })
    assert_in_delta(OpenStudio.convert(2000.0, 'cfm', 'm^3/s').get, loop.designSupplyAirFlowRate.get, 1e-6)
    assert_in_delta(OpenStudio.convert(400.0, 'cfm', 'm^3/s').get, loop.sizingSystem.designOutdoorAirFlowRate.get, 1e-6)
  end

  def test_plant_loop_availability_schedule
    schedule('Boiler Hours', 1.0, 'OnOff')
    loop = @hvac::PlantLoopBuilder.build({ name: 'HW', design_info: { loop_type: 'Heating' },
                                           availability: { schedule_name: 'Boiler Hours' } }, @ctx)
    manager = loop.availabilityManagers.first
    refute_nil(manager)
    assert_equal('Boiler Hours', manager.to_AvailabilityManagerScheduled.get.schedule.name.get)
  end

  def test_plant_loop_night_cycle_warns
    @hvac::PlantLoopBuilder.build({ name: 'HW', design_info: { loop_type: 'Heating' },
                                    availability: { night_cycle: { control_type: 'CycleOnAny' } } }, @ctx)
    assert(@ctx.messages.any? { |m| m[:message].include?('night_cycle') })
  end

  def test_fan_system_model_power_inputs
    by_power = @hvac::ComponentFactory.build({ obj_type: 'FanSystemModel', name: 'F1', fan_power_w: 750.0 }, @ctx)
    assert_in_delta(750.0, by_power.designElectricPowerConsumption.get, 1e-6)
    by_flow = @hvac::ComponentFactory.build({ obj_type: 'FanSystemModel', name: 'F2', w_per_cfm: 0.5 }, @ctx)
    assert_equal('PowerPerFlow', by_flow.designPowerSizingMethod)
    assert_in_delta(0.5 / OpenStudio.convert(1.0, 'cfm', 'm^3/s').get, by_flow.electricPowerPerUnitFlowRate, 1e-3)
    by_eff = @hvac::ComponentFactory.build({ obj_type: 'FanSystemModel', name: 'F3', fan_total_eff: 0.55 }, @ctx)
    assert_equal('TotalEfficiencyAndPressure', by_eff.designPowerSizingMethod)
    assert_in_delta(0.55, by_eff.fanTotalEfficiency, 1e-6)
  end

  def test_constant_speed_pump_power_per_flow
    pump = @hvac::ComponentFactory.build({ obj_type: 'PumpConstantSpeed', name: 'P', w_per_gpm: 20.0, motor_efficiency: 0.88 }, @ctx)
    assert_equal('PowerPerFlow', pump.designPowerSizingMethod)
    assert_in_delta(20.0 / OpenStudio.convert(1.0, 'gal/min', 'm^3/s').get, pump.designElectricPowerPerUnitFlowRate, 1e-3)
    assert_in_delta(0.88, pump.motorEfficiency, 1e-6)
  end

  def test_fluid_to_fluid_heat_exchanger_fields
    hx = @hvac::ComponentFactory.build({ obj_type: 'HeatExchangerFluidToFluid', name: 'HX', hx_end_use: 'FreeCooling',
                                         component_override_temp_mode: 'DryBulbTemperature' }, @ctx)
    assert_equal('FreeCooling', hx.heatTransferMeteringEndUseType)
    assert_equal('DryBulbTemperature', hx.componentOverrideCoolingControlTemperatureMode)
  end

  def test_schedule_on_equipment_without_availability_warns
    @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'B', schedule_name: 'AlwaysOn' }, @ctx)
    assert(@ctx.messages.any? { |m| m[:message].include?('has no availability schedule') })
  end

  # --- strict builds ---

  def test_strict_context_raises_on_a_warning
    strict = OpenstudioStandards::HVAC::BuildContext.new(@model, strict: true)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'B', schedule_name: 'AlwaysOn' }, strict)
    end
    assert_match(/strict/, error.message)
  end

  def test_strict_apply_raises_where_default_apply_warns
    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' },
                                 supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'B', schedule_name: 'AlwaysOn' }]] }] }
    context = @hvac.apply_hvac(OpenStudio::Model::Model.new, spec)
    assert(context.messages.any? { |m| m[:message].include?('has no availability schedule') })
    assert_raises(ArgumentError) { @hvac.apply_hvac(OpenStudio::Model::Model.new, spec, strict: true) }
  end

  def test_strict_apply_checks_the_schema
    skip('json_schemer is not installed') if @hvac::Validation.schema_errors({}).nil?

    spec = { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' }, misspelled_key: 1 }] }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(OpenStudio::Model::Model.new, spec, strict: true) }
    assert_match(/does not match the schema/, error.message)
  end
end
