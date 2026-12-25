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
                                                      max_enth_btu_per_lb: 28.0, max_dewpoint_f: 55.0 } })
    controller = oa_controller(loop)
    assert_equal('MinimumFlowWithBypass', controller.getEconomizerControlActionType)
    assert_equal('LockoutWithHeating', controller.getLockoutType)
    assert_equal('FixedMinimum', controller.getMinimumLimitType)
    assert_in_delta(OpenStudio.convert(28.0, 'Btu/lb', 'J/kg').get, controller.getEconomizerMaximumLimitEnthalpy.get, 1.0)
    assert_in_delta(12.778, controller.getEconomizerMaximumLimitDewpointTemperature.get, 0.001)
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

  def test_design_return_air_flow_fraction
    assert_in_delta(1.0, build_air_loop(design_info: { des_cool_sat_f: 55.0 }).designReturnAirFlowFractionofSupplyAirFlow, 1e-9)
    assert_in_delta(0.9, build_air_loop(name: 'AHU-2', design_info: { des_return_airflow_frac: 0.9 }).designReturnAirFlowFractionofSupplyAirFlow, 1e-9)
    assert_in_delta(0.0, build_air_loop(name: 'AHU-3', design_info: { des_return_airflow_frac: 0.0 }).designReturnAirFlowFractionofSupplyAirFlow, 1e-9)
    [-0.1, 1.1].each do |fraction|
      error = assert_raises(ArgumentError) { build_air_loop(name: "AHU #{fraction}", design_info: { des_return_airflow_frac: fraction }) }
      assert_match(/'des_return_airflow_frac' must be from 0 to 1, not #{fraction}/, error.message)
    end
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

  def test_indoor_pipe_fields
    wall = OpenStudio::Model::Construction.new(@model)
    wall.setName('Pipe Wall')
    assert(wall.insertLayer(0, OpenStudio::Model::StandardOpaqueMaterial.new(@model)))
    schedule('Room Temperature', 21.0, 'Temperature')
    schedule('Air Velocity', 0.3, nil)
    spec = { obj_type: 'PipeIndoor', name: 'Pipe', construction_name: 'Pipe Wall', air_temp_sch_name: 'Room Temperature', air_velocity_sch_name: 'Air Velocity' }
    pipe = @hvac::ComponentFactory.build(spec.merge(inside_diameter_in: 2.0, length_ft: 100.0), @ctx).to_PipeIndoor.get
    assert_equal(['Pipe', 'Pipe Wall', 'Schedule'], [pipe.nameString, pipe.construction.get.nameString, pipe.environmentType])
    assert_equal(['Room Temperature', 'Air Velocity'], [pipe.ambientTemperatureSchedule, pipe.ambientAirVelocitySchedule].map { |found| found.get.nameString })
    assert_in_delta(0.0508, pipe.pipeInsideDiameter, 1e-9)
    assert_in_delta(30.48, pipe.pipeLength, 1e-9)
    %i[construction_name air_temp_sch_name air_velocity_sch_name].each do |key|
      assert_match(/'Nothing' is not present in the model/, assert_raises(ArgumentError) { @hvac::ComponentFactory.build(spec.merge(key => 'Nothing'), @ctx) }.message)
    end

    # on a loop
    loop = @hvac::PlantLoopBuilder.build({ name: 'HP', design_info: { loop_type: 'Heating' }, demand_inlet_components: [spec.merge(name: 'Pipe 2')] }, @ctx)
    assert_equal(['Pipe 2'], loop.demandComponents('OS:Pipe:Indoor'.to_IddObjectType).map(&:nameString))
  end

  def test_a_loop_has_the_pipes_its_spec_gives_when_it_opts_out_of_the_usual_ones
    loop = @hvac::PlantLoopBuilder.build({ name: 'HP', loop_pipes: false, design_info: { loop_type: 'Heating' },
                                           supply_branches: [[{ obj_type: 'PipeAdiabatic', name: 'Supply Bypass' }], [{ obj_type: 'BoilerHotWater', name: 'Boiler' }]],
                                           demand_components: [{ obj_type: 'PipeAdiabatic', name: 'Demand Bypass' }] }, @ctx)
    pipes = 'OS:Pipe:Adiabatic'.to_IddObjectType
    assert_equal([['Supply Bypass'], ['Demand Bypass']], [loop.supplyComponents(pipes), loop.demandComponents(pipes)].map { |found| found.map(&:nameString) })
    assert_equal(loop.supplySplitter.outletModelObjects.first.handle, @model.getPipeAdiabaticByName('Supply Bypass').get.inletModelObject.get.handle)
  end

  def test_schedule_on_equipment_without_availability_warns
    @hvac::ComponentFactory.build({ obj_type: 'CoolingTowerSingleSpeed', name: 'T', schedule_name: 'AlwaysOn' }, @ctx)
    assert(@ctx.messages.any? { |m| m[:message].include?('has no availability schedule') })
  end

  # --- keys the system creators use, now declared ---

  def test_zone_sizing_takes_the_schema_humidity_ratio_names
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', zone_sizing: { clg_dsgn_sup_air_humidity_ratio_kgpkg: 0.009,
                                                                   htg_dsgn_sup_air_humidity_ratio_kgpkg: 0.007 } }, @ctx)
    sizing = @zone.sizingZone
    assert_in_delta(0.009, sizing.zoneCoolingDesignSupplyAirHumidityRatio, 1e-9)
    assert_in_delta(0.007, sizing.zoneHeatingDesignSupplyAirHumidityRatio, 1e-9)
  end

  def test_zone_sizing_still_reads_the_legacy_humidity_ratio_names
    @hvac::ZoneBuilder.build({ zone_name: 'Zone 1', zone_sizing: { clg_dsgn_sup_air_humidity_ratio: 0.0095 } }, @ctx)
    assert_in_delta(0.0095, @zone.sizingZone.zoneCoolingDesignSupplyAirHumidityRatio, 1e-9)
  end

  # Zone ventilation is scheduled by a plain schedule, which the common schedule_name handling now
  # sets; it used to be set by the builder and then reported as ignored.
  def test_zone_ventilation_schedule_applies_without_a_warning
    schedule('Exhaust Hours', 1.0, 'OnOff')
    ventilation = @hvac::ComponentFactory.build({ obj_type: 'ZoneVentilationDesignFlowRate', name: 'Exhaust', ventilation_type: 'Exhaust',
                                                  design_flow_cfm: 100.0, schedule_name: 'Exhaust Hours' }, @ctx)
    assert_equal('Exhaust Hours', ventilation.to_ZoneVentilationDesignFlowRate.get.schedule.name.get)
    assert_empty(@ctx.messages.select { |m| m[:level] == OpenStudio::Warn })
  end

  # A reference to a loop the model already holds is settled by looking, so it no longer warns.
  def test_reference_to_a_loop_already_in_the_model_does_not_warn
    model = OpenStudio::Model::Model.new
    OpenStudio::Model::PlantLoop.new(model).setName('Existing HW')
    zone = OpenStudio::Model::ThermalZone.new(model)
    zone.setName('Zone 1')
    spec = { zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'BB',
                                                                  hot_water_loop_name: 'Existing HW' }] }] }
    context = @hvac.apply_hvac(model, spec, strict: true)
    assert_empty(context.messages.select { |m| m[:level] == OpenStudio::Warn })
    assert_equal(1, model.getZoneHVACBaseboardConvectiveWaters.size)
  end

  def test_reference_to_a_loop_neither_declared_nor_in_the_model_is_an_error
    spec = { zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'BB',
                                                                  hot_water_loop_name: 'Missing HW' }] }] }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec) }
    assert_match(/hot_water_loop_name references 'Missing HW', which this spec does not declare and the model does not hold/, error.message)
  end

  # --- keys and shapes that used to crash or be dropped ---

  # The builders called a setter OpenStudio does not have, so setting the key raised NoMethodError.
  def test_multi_speed_dx_coils_take_apply_plf_to_speeds_above_1
    [true, false].each do |value|
      cooling = @hvac::ComponentFactory.build({ obj_type: 'CoilCoolingDXMultiSpeed', name: "Clg #{value}", apply_plf_to_speeds_above_1: value }, @ctx)
      assert_equal(value, cooling.to_CoilCoolingDXMultiSpeed.get.applyPartLoadFractiontoSpeedsGreaterthan1)
      heating = @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingDXMultiSpeed', name: "Htg #{value}", apply_plf_to_speeds_above_1: value }, @ctx)
      assert_equal(value, heating.to_CoilHeatingDXMultiSpeed.get.applyPartLoadFractiontoSpeedsGreaterthan1)
    end
  end

  # all_outdoor_air was read only without use_standard_sizing, so a spec setting both got the
  # standard sizing and none of the outdoor-air sizing.
  def test_all_outdoor_air_applies_with_standard_sizing
    [{ all_outdoor_air: true }, { all_outdoor_air: true, use_standard_sizing: true }].each_with_index do |design, index|
      loop = @hvac::AirLoopBuilder.build(air_loop(name: "AHU #{index}", design_info: design), @ctx)
      sizing = loop.sizingSystem
      assert_equal('VentilationRequirement', sizing.typeofLoadtoSizeOn, design.inspect)
      assert(sizing.allOutdoorAirinCooling, design.inspect)
      assert(sizing.allOutdoorAirinHeating, design.inspect)
      assert_equal('ZoneSum', sizing.systemOutdoorAirMethod, design.inspect)
    end
  end

  def test_standard_sizing_alone_is_not_all_outdoor_air
    sizing = build_air_loop(design_info: { use_standard_sizing: true }).sizingSystem
    refute(sizing.allOutdoorAirinCooling)
    refute_equal('VentilationRequirement', sizing.typeofLoadtoSizeOn)
  end

  def test_erv_with_a_heat_exchanger_and_no_fans_is_refused_by_name
    spec = { obj_type: 'ZoneHVACEnergyRecoveryVentilator', name: 'ERV', hx: { name: 'ERV HX' },
             supply_fan: { obj_type: 'FanOnOff', name: 'ERV SF' } }
    error = assert_raises(ArgumentError) { @hvac::ComponentFactory.build(spec, @ctx) }
    assert_match(/'ERV' gives hx without exhaust_fan: an explicit ERV needs hx, supply_fan and exhaust_fan together/, error.message)
  end

  def test_unknown_schedule_type_limits_are_refused_by_name
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, { schedules: [{ name: 'Sched', value: 1.0, type_limits: 'Fractionl' }] }) }
    assert_match(/schedule 'Sched': type_limits 'Fractionl' is neither a standard limit/, error.message)
  end

  def test_standard_and_existing_schedule_type_limits_are_accepted
    OpenStudio::Model::ScheduleTypeLimits.new(@model).setName('Site Limits')
    @hvac.apply_hvac(@model, { schedules: [{ name: 'Standard', value: 1.0, type_limits: 'fraction' },
                                           { name: 'Existing', value: 1.0, type_limits: 'Site Limits' },
                                           { name: 'Constant', value: 1.0, type_limits: 'OnOff', constant_object: true }] })
    assert(@model.getScheduleRulesetByName('Standard').get.scheduleTypeLimits.is_initialized)
    assert_equal('Site Limits', @model.getScheduleRulesetByName('Existing').get.scheduleTypeLimits.get.name.get)
    assert(@model.getScheduleConstantByName('Constant').get.scheduleTypeLimits.is_initialized)
  end

  # The schema typed a fan-powered terminal's fan_data as fan overrides, with no obj_type, though the
  # builder builds a whole fan from it; a spec that followed the schema could not build.
  def test_fan_powered_terminal_fan_data_is_a_fan_component
    terminal = { air_terminal_type: 'AirTerminalSingleDuctSeriesPIUReheat',
                 piu: { fan_data: { obj_type: 'FanConstantVolume', name: 'PIU Fan' },
                        coil_data: { obj_type: 'CoilHeatingElectric', name: 'PIU Coil' } } }
    spec = { air_system_info: [air_loop], zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU', air_terminal_info: terminal }] }
    errors = @hvac::Validation.schema_errors(spec)
    @hvac.apply_hvac(@model, spec)
    assert_equal('PIU Fan', @model.getAirTerminalSingleDuctSeriesPIUReheats.first.fan.name.get)
    skip('json_schemer is not installed') if errors.nil?

    assert_empty(errors)
    terminal[:piu][:fan_data] = { name: 'PIU Fan' }
    refute_empty(@hvac::Validation.schema_errors(spec), 'fan_data without an obj_type should be a schema error')
  end

  # A parallel fan-powered terminal has no setMaximumAirFlowRate, so max_airflow raised
  # NoMethodError on it. It sets the maximum primary air flow there.
  def test_fan_powered_terminals_take_a_maximum_airflow
    terminal = lambda do |type|
      { air_terminal_type: type, max_airflow_m3s: 0.25,
        piu: { fan_data: { obj_type: 'FanConstantVolume', name: "#{type} Fan" }, coil_data: { obj_type: 'CoilHeatingElectric', name: "#{type} Coil" } } }
    end
    zone('Zone 2')
    spec = { air_system_info: [air_loop],
             zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU', air_terminal_info: terminal.call('AirTerminalSingleDuctParallelPIUReheat') },
                         { zone_name: 'Zone 2', air_loop_name: 'AHU', air_terminal_info: terminal.call('AirTerminalSingleDuctSeriesPIUReheat') }] }
    context = @hvac.apply_hvac(@model, spec)
    assert_empty(context.unread_keys)
    assert_in_delta(0.25, @model.getAirTerminalSingleDuctParallelPIUReheats.first.maximumPrimaryAirFlowRate.get, 1e-9)
    assert_in_delta(0.25, @model.getAirTerminalSingleDuctSeriesPIUReheats.first.maximumAirFlowRate.get, 1e-9)
  end

  def test_schema_requires_the_fans_of_an_explicit_erv
    skip('json_schemer is not installed') if @hvac::Validation.schema_errors({}).nil?

    erv = { obj_type: 'ZoneHVACEnergyRecoveryVentilator', name: 'ERV',
            hx: { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'HX' } }
    spec = { zone_info: [{ zone_name: 'Zone 1', zone_equipment: [erv] }] }
    refute_empty(@hvac::Validation.schema_errors(spec))
    erv[:supply_fan] = { obj_type: 'FanOnOff', name: 'SF' }
    erv[:exhaust_fan] = { obj_type: 'FanOnOff', name: 'EF' }
    assert_empty(@hvac::Validation.schema_errors(spec))
    erv.delete(:hx)
    erv.delete(:supply_fan)
    erv.delete(:exhaust_fan)
    assert_empty(@hvac::Validation.schema_errors(spec), 'a default ERV needs none of the three')
  end

  # --- second names ---

  # Each key on the left was declared beside the differently named key on the right, which the
  # builder reads, and was itself read by nothing. They are no longer declared.
  SECOND_NAMES = {
    'HeatExchangerAirToAirSensibleAndLatent' => { 'econ_lockout' => 'economizer_lockout', 'frost_ctrl_type' => 'frost_control_type' },
    'ZoneHVACIdealLoadsAirSystem' => { 'dehum_ctrl_type' => 'dehumid_limit_type', 'enable_dcv' => 'dcv_type',
                                       'hvac_op_sch_name' => 'schedule_name', 'include_outdoor_air' => 'design_oa_name' },
    'ZoneHVACLowTempRadiantVarFlow' => { 'radiant_temperature_control_type' => 'temperature_control_type',
                                         'radiant_setpoint_control_type' => 'setpoint_control_type' },
    'EvaporativeCoolerDirectResearchSpecial' => { 'pump_power_sizing_factor' => 'water_pump_power_sizing_factor' },
    'ThermalStorageIceDetailed' => { 'capacity_mbtu' => 'capacity_gj' },
    'ZoneHVACEnergyRecoveryVentilator' => { 'min_oa_flow_m3_per_s_per_m2' => 'vent_per_area_m3s_m2' },
    'ZoneHVACFourPipeFanCoil' => { 'ventilation' => 'no_ventilation' },
    'ZoneHVACPackagedTerminalAirConditioner' => { 'ventilation' => 'no_ventilation' },
    'ZoneHVACPackagedTerminalHeatPump' => { 'ventilation' => 'no_ventilation' },
    'ZoneHVACWaterToAirHeatPump' => { 'ventilation' => 'no_ventilation' }
  }.freeze

  def test_second_names_are_not_declared
    SECOND_NAMES.each do |obj_type, names|
      allowed = @hvac::ComponentFactory.allowed_keys_for(obj_type)
      names.each do |second_name, read_name|
        refute_includes(allowed, second_name, "#{obj_type} still declares #{second_name}")
        assert_includes(allowed, read_name, "#{obj_type} should declare #{read_name}")
      end
    end
  end

  def test_a_second_name_is_reported_as_unrecognized
    @hvac::ComponentFactory.build({ obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'HX', econ_lockout: true }, @ctx)
    assert(@ctx.messages.any? { |m| m[:level] == OpenStudio::Warn && m[:message].include?("unrecognized key 'econ_lockout'") })
  end

  # The reheat block's own limits were second names for the coil's controller_convergence_tolerance
  # and for vav.max_reheat_air_temp_*.
  def test_reheat_second_names_are_schema_errors
    skip('json_schemer is not installed') if @hvac::Validation.schema_errors({}).nil?

    terminal = { air_terminal_type: 'AirTerminalSingleDuctVAVReheat', vav: { max_reheat_air_temp_f: 95.0 },
                 reheat: { coil_info: { obj_type: 'CoilHeatingElectric', name: 'Reheat' } } }
    spec = { air_system_info: [air_loop], zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU', air_terminal_info: terminal }] }
    assert_empty(@hvac::Validation.schema_errors(spec))
    { max_reheat_temp_f: 95.0, max_reheat_temp_c: 35.0, convergence_tolerance: 0.001 }.each do |key, value|
      terminal[:reheat][key] = value
      refute_empty(@hvac::Validation.schema_errors(spec), "reheat.#{key} should not be declared")
      terminal[:reheat].delete(key)
    end
  end

  # throttling_range_r was declared and only throttling_range_k was read; the pair is now read as
  # a unit pair, like the low temperature radiant system's.
  def test_high_temperature_radiant_takes_the_throttling_range_in_either_unit
    si = @hvac::ComponentFactory.build({ obj_type: 'ZoneHVACHighTemperatureRadiant', name: 'SI', throttling_range_k: 3.0 }, @ctx)
    assert_in_delta(3.0, si.to_ZoneHVACHighTemperatureRadiant.get.heatingThrottlingRange, 1e-9)
    ip = @hvac::ComponentFactory.build({ obj_type: 'ZoneHVACHighTemperatureRadiant', name: 'IP', throttling_range_r: 3.6 }, @ctx)
    assert_in_delta(2.0, ip.to_ZoneHVACHighTemperatureRadiant.get.heatingThrottlingRange, 1e-9)
  end

  # --- strict builds ---

  def test_strict_context_raises_on_a_warning
    strict = OpenstudioStandards::HVAC::BuildContext.new(@model, strict: true)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'CoolingTowerSingleSpeed', name: 'T', schedule_name: 'AlwaysOn' }, strict)
    end
    assert_match(/strict/, error.message)
  end

  def test_strict_apply_raises_where_default_apply_warns
    spec = { plant_loop_info: [{ name: 'CW', design_info: { loop_type: 'Condenser' },
                                 supply_branches: [[{ obj_type: 'CoolingTowerSingleSpeed', name: 'T', schedule_name: 'AlwaysOn' }]] }] }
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

  # Specs of the shapes the system creators build validate against the schema.
  def test_system_creator_shapes_are_schema_valid
    skip('json_schemer is not installed') if @hvac::Validation.schema_errors({}).nil?

    spec = {
      air_system_info: [{ name: 'AHU', supply_inlet_components: [{ obj_type: 'FanConstantVolume', name: 'Return Fan' }],
                          supply_components: [{ obj_type: 'CoilCoolingDXVariableSpeed', name: 'DX', speeds: [{}] },
                                              { obj_type: 'FanConstantVolume', name: 'SF' }] }],
      zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU',
                    air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVNoReheat', sequential_cooling_fraction_override: 1.0,
                                         vav: { min_flow_input_method: 'Constant', control_for_oa: true } },
                    zone_sizing: { clg_dsgn_sup_air_humidity_ratio_kgpkg: 0.008 },
                    zone_equipment: [{ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', name: 'VRF', cu_name: 'CU',
                                       fan: { name: 'VRF Fan', pressure_rise_pa: 300.0, motor_eff: 0.8, fan_total_eff: 0.6 } }] }]
    }
    assert_empty(@hvac::Validation.schema_errors(spec))
    # a choice key is an enum: a mistyped value is a schema error
    spec[:zone_info][0][:load_distribution] = 'SequentialLoads'
    assert_equal(1, @hvac::Validation.schema_errors(spec).size)
  end

  # --- values that were in the model and not in effect (found by the readback, test_spec_readback.rb) ---

  # EnergyPlus reads a hot water coil's rated capacity only under the NominalCapacity input method.
  # Under the object's default method it sizes the coil itself, so the capacity used to do nothing.
  def test_hot_water_coil_capacity_sets_the_nominal_capacity_input_method
    coil = @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingWater', name: 'HC', capacity_btuh: 100_000.0, ewt_f: 160.0, lwt_f: 130.0 }, @ctx)
    coil = coil.to_CoilHeatingWater.get
    assert_equal('NominalCapacity', coil.performanceInputMethod)
    assert_in_delta(OpenStudio.convert(100_000.0, 'Btu/h', 'W').get, coil.ratedCapacity.get, 0.01)
    assert_in_delta(OpenStudio.convert(160.0, 'F', 'C').get, coil.ratedInletWaterTemperature, 1e-6)
  end

  def test_hot_water_coil_without_a_capacity_keeps_the_ua_and_flow_input_method
    coil = @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingWater', name: 'HC', ua_si: 500.0, water_flow_gpm: 10.0 }, @ctx)
    coil = coil.to_CoilHeatingWater.get
    assert_equal('UFactorTimesAreaAndDesignWaterFlowRate', coil.performanceInputMethod)
    assert_in_delta(500.0, coil.uFactorTimesAreaValue.get, 1e-6)
    assert(coil.isRatedCapacityAutosized)
  end

  # With a capacity EnergyPlus derives the UA and the water flow, and ignores the ones given.
  def test_hot_water_coil_capacity_is_refused_beside_a_ua_or_a_water_flow
    [{ ua_si: 500.0 }, { ua_ip: 900.0 }, { water_flow_gpm: 10.0 }].each do |extra|
      error = assert_raises(ArgumentError) do
        @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingWater', name: "HC #{extra.keys.first}", capacity_w: 30_000.0 }.merge(extra), @ctx)
      end
      assert_match(/takes capacity or (ua|water_flow), not both/, error.message)
    end
  end

  # OpenStudio numbers a name that is taken (by any HVAC component, not only one of the same type),
  # so the object would carry a name its spec does not give, and a reference to the name would find
  # the object that took it first.
  # A normal build records it and carries on, since the system composers reuse some names.
  def test_a_name_that_is_taken_is_recorded
    2.times { @hvac::ComponentFactory.build({ obj_type: 'FanZoneExhaust', name: 'Exhaust' }, @ctx) }
    assert_equal(['Exhaust', 'Exhaust 1'], @model.getFanZoneExhausts.map { |fan| fan.name.get }.sort)
    assert_equal(["name 'Exhaust' was not applied to the FanZoneExhaust: OpenStudio named it 'Exhaust 1', as it does when the name is taken in the model already"],
                 @ctx.renames)
    assert_empty(@ctx.messages.select { |m| m[:level] == OpenStudio::Warn })
  end

  # a fan and a boiler cannot share a name either
  def test_a_name_is_taken_by_a_component_of_any_type
    @hvac::ComponentFactory.build({ obj_type: 'FanZoneExhaust', name: 'Unit' }, @ctx)
    @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'Unit' }, @ctx)
    assert_match(/name 'Unit' was not applied to the BoilerHotWater: OpenStudio named it 'Unit 1'/, @ctx.renames.first)
  end

  def test_a_name_that_is_free_is_not_recorded
    @hvac::ComponentFactory.build({ obj_type: 'FanZoneExhaust', name: 'Exhaust' }, @ctx)
    @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'Boiler' }, @ctx)
    assert_empty(@ctx.renames)
  end

  def test_an_ems_name_with_spaces_is_recorded
    spec = { ems_info: [{ programs: [{ name: 'Lockout Program', body: 'SET x = 1' }] }] }
    context = @hvac.apply_hvac(@model, spec)
    assert_equal(["name 'Lockout Program' was not applied to the EnergyManagementSystemProgram: OpenStudio named it 'Lockout_Program', " \
                  'as an EnergyManagementSystem name holds no spaces'], context.renames)
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(OpenStudio::Model::Model.new, spec, strict: true) }
    assert_match(/strict HVAC creator spec: name 'Lockout Program' was not applied/, error.message)
  end

  def test_strict_apply_refuses_a_name_given_twice
    zone('Zone 2')
    OpenStudio::Model::PlantLoop.new(@model).setName('HW')
    equipment = ->(name) { [{ obj_type: 'ZoneHVACBaseboardConvectiveWater', name: name, hot_water_loop_name: 'HW', coil_name: 'Radiator Coil' }] }
    spec = { zone_info: [{ zone_name: 'Zone 1', zone_equipment: equipment.call('Radiator 1') },
                         { zone_name: 'Zone 2', zone_equipment: equipment.call('Radiator 2') }] }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec, strict: true) }
    assert_match(/zone_info\[1\].*coil_name 'Radiator Coil' was not applied to the CoilHeatingWaterBaseboard: OpenStudio named it 'Radiator Coil 1'/,
                 error.message)
  end
end
