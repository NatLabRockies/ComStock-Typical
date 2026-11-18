require_relative '../../../helpers/minitest_helper'

class TestHVACCreatorPostSteps < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @hvac = OpenstudioStandards::HVAC
  end

  # A hot water + condenser + chilled water plant. The block can decorate the loop specs with
  # cross-loop declarations before the spec is applied.
  def plant_spec
    spec = {
      plant_loop_info: [
        { name: 'HW Loop',
          design_info: { loop_type: 'Heating', supply_temp_f: 180.0, temp_delta_r: 20.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'HW Pump', pump_head_fth2o: 60.0 }],
          supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', eff: 0.9 }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] },
        { name: 'Condenser Loop',
          design_info: { loop_type: 'Condenser', supply_temp_f: 70.0, temp_delta_r: 10.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CW Pump', pump_head_fth2o: 60.0 }],
          supply_branches: [[{ obj_type: 'CoolingTowerVariableSpeed', name: 'Tower' }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 70.0 }] },
        { name: 'CHW Loop',
          design_info: { loop_type: 'Cooling', supply_temp_f: 44.0, temp_delta_r: 10.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CHW Pump', pump_head_fth2o: 60.0 }],
          supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', cop: 5.5, condenser_type: 'WaterCooled', condenser_loop_name: 'Condenser Loop' }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 44.0 }] }
      ]
    }
    yield(spec[:plant_loop_info]) if block_given?
    spec
  end

  def hw_loop(spec_loops) = spec_loops.find { |l| l[:name] == 'HW Loop' }
  def chw_loop(spec_loops) = spec_loops.find { |l| l[:name] == 'CHW Loop' }

  def test_no_cross_loop_passes_when_absent
    @hvac.apply_hvac(@model, plant_spec)
    assert_equal(0, @model.getHeatExchangerFluidToFluids.size)
    chw = @model.getPlantLoopByName('CHW Loop').get
    assert(chw.availabilityManagers.empty?)
    spms = chw.loopTemperatureSetpointNode.setpointManagers
    assert(spms.first.to_SetpointManagerScheduled.is_initialized, 'scheduled setpoint manager remains without SWT control')
  end

  def test_waterside_economizer_adds_heat_exchanger
    spec = plant_spec { |loops| chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop', integrated: true } }
    @hvac.apply_hvac(@model, spec)
    assert_equal(1, @model.getHeatExchangerFluidToFluids.size)
    chw = @model.getPlantLoopByName('CHW Loop').get
    on_chw = chw.supplyComponents.any? { |c| c.to_HeatExchangerFluidToFluid.is_initialized }
    assert(on_chw, 'waterside economizer heat exchanger should be on the chilled water loop')
  end

  # A non-integrated economizer is interlocked with a chiller. On a loop without one the shared
  # method used to fail on nil; the creator now refuses the spec, naming the loop.
  def test_non_integrated_waterside_economizer_without_a_chiller_is_refused
    spec = plant_spec do |loops|
      chw_loop(loops)[:supply_branches] = [[{ obj_type: 'DistrictCooling', name: 'District Cooling' }]]
      chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop', integrated: false }
    end
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec) }
    assert_match(/plant loop 'CHW Loop': a non-integrated waterside_economizer .* the loop has none/, error.message)
    assert_equal(0, @model.getHeatExchangerFluidToFluids.size)
  end

  def test_non_integrated_waterside_economizer_with_a_chiller_builds
    spec = plant_spec { |loops| chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop', integrated: false } }
    @hvac.apply_hvac(@model, spec)
    assert_equal('Non-Integrated Waterside Economizer Heat Exchanger', @model.getHeatExchangerFluidToFluids.first.name.get)
  end

  def test_two_pipe_adds_availability_managers
    spec = plant_spec do |loops|
      hw_loop(loops)[:two_pipe] = { partner_loop_name: 'CHW Loop', control_strategy: 'outdoor_air_lockout', lockout_temperature_f: 60.0 }
    end
    @hvac.apply_hvac(@model, spec)
    hw = @model.getPlantLoopByName('HW Loop').get
    chw = @model.getPlantLoopByName('CHW Loop').get
    high = hw.availabilityManagers.first.to_AvailabilityManagerHighTemperatureTurnOff
    low = chw.availabilityManagers.first.to_AvailabilityManagerLowTemperatureTurnOff
    assert(high.is_initialized, 'hot water loop gets a high-temperature lockout manager')
    assert(low.is_initialized, 'chilled water loop gets a low-temperature lockout manager')
    assert_in_delta(15.56, high.get.temperature, 0.05, 'lockout temperature converts 60 F to C')
  end

  # A plant loop follows the first of its availability managers that has a status, and a scheduled
  # manager always has one: the changeover lockout, added after it, has to be listed before it.
  def test_two_pipe_lockout_goes_before_a_loops_availability_schedule
    spec = plant_spec do |loops|
      hw_loop(loops)[:availability] = { schedule_name: 'AlwaysOn' }
      chw_loop(loops)[:availability] = { schedule_name: 'AlwaysOn', min_oat_f: 50.0 }
      hw_loop(loops)[:two_pipe] = { partner_loop_name: 'CHW Loop', lockout_temperature_f: 60.0 }
    end
    @hvac.apply_hvac(@model, spec)
    names = ->(loop) { @model.getPlantLoopByName(loop).get.availabilityManagers.map { |manager| manager.name.get } }
    assert_equal(['HW Loop Lockout Manager', 'HW Loop Availability Manager'], names.call('HW Loop'))
    assert_equal(['CHW Loop Low Outdoor Temperature Lockout', 'CHW Loop Lockout Manager', 'CHW Loop Availability Manager'], names.call('CHW Loop'))
  end

  def test_two_pipe_by_zone_demand_refuses_a_loop_with_an_availability_schedule
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName('Zone 1')
    spec = plant_spec do |loops|
      chw_loop(loops)[:availability] = { schedule_name: 'AlwaysOn' }
      hw_loop(loops)[:two_pipe] = { partner_loop_name: 'CHW Loop', control_strategy: 'zone_demand', zone_names: ['Zone 1'] }
    end
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec) }
    assert_match(/plant loop 'HW Loop': its two_pipe changeover by zone_demand runs each loop from a schedule of its own, and plant loop 'CHW Loop' has an availability schedule/,
                 error.message)
  end

  def test_supply_water_temperature_control_installs_reset
    spec = plant_spec do |loops|
      chw_loop(loops)[:supply_water_temperature_control] = {
        strategy: 'outdoor_air',
        oat_reset: { setpoint_at_oat_low_f: 50.0, oat_low_f: 60.0, setpoint_at_oat_high_f: 44.0, oat_high_f: 80.0 }
      }
    end
    @hvac.apply_hvac(@model, spec)
    chw = @model.getPlantLoopByName('CHW Loop').get
    spm = chw.loopTemperatureSetpointNode.setpointManagers.first.to_SetpointManagerOutdoorAirReset
    assert(spm.is_initialized, 'SWT control replaces the scheduled manager with an outdoor air reset manager')
    spm = spm.get
    assert_in_delta(10.0, spm.setpointatOutdoorLowTemperature, 0.05)
    assert_in_delta(15.56, spm.outdoorLowTemperature, 0.05)
    assert_in_delta(6.67, spm.setpointatOutdoorHighTemperature, 0.05)
    assert_in_delta(26.67, spm.outdoorHighTemperature, 0.05)
  end

  def swt_error(control)
    spec = plant_spec { |loops| hw_loop(loops)[:supply_water_temperature_control] = control }
    error = assert_raises(OpenstudioStandards::HVAC::SpecError) { @hvac.apply_hvac(@model, spec) }
    assert_equal('plant_loop_info[0].supply_water_temperature_control', error.path)
    assert_empty(@model.getSetpointManagerOutdoorAirResets)
    error.message
  end

  # An outdoor air reset is its four temperatures. Without them the shared method converted nil
  # between units, and the build failed in OpenStudio with nothing about the spec.
  def test_outdoor_air_reset_without_its_temperatures_is_refused
    expected = /\Aplant_loop_info\[0\]\.supply_water_temperature_control: plant loop 'HW Loop': supply_water_temperature_control with the outdoor_air strategy .* gives no /
    all_four = 'setpoint_at_oat_low, oat_low, setpoint_at_oat_high, oat_high (each with _f or _c)'
    [{ strategy: 'outdoor_air' }, {}, { oat_reset: {} }].each do |control|
      @model = OpenStudio::Model::Model.new
      message = swt_error(control)
      assert_match(expected, message)
      assert(message.end_with?("gives no #{all_four}"), message)
    end

    @model = OpenStudio::Model::Model.new
    message = swt_error({ strategy: 'outdoor_air', oat_reset: { setpoint_at_oat_low_f: 180.0, oat_low_c: -5.0 } })
    assert(message.end_with?('gives no setpoint_at_oat_high, oat_high (each with _f or _c)'), message)
  end

  # A reset on zone demand counts the zones that call. With none the shared method wrote a program
  # that divides by zero zones.
  def test_zone_demand_reset_without_zones_is_refused
    [{ strategy: 'zone_demand' }, { strategy: 'zone_demand', zone_names: [] }].each do |control|
      @model = OpenStudio::Model::Model.new
      assert_match(/plant loop 'HW Loop': supply_water_temperature_control with the zone_demand strategy .* names none\z/, swt_error(control))
      assert_empty(@model.getEnergyManagementSystemPrograms)
    end
  end

  def test_unknown_reset_strategy_is_refused
    assert_match(/strategy 'outdoor' is not one of outdoor_air, zone_demand/, swt_error({ strategy: 'outdoor' }))
  end

  # A reset on zone demand takes no outdoor air reset: its limits have defaults.
  def test_zone_demand_reset_builds_without_an_outdoor_air_reset
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName('Zone')
    thermostat = OpenStudio::Model::ThermostatSetpointDualSetpoint.new(@model)
    thermostat.setHeatingSetpointTemperatureSchedule(OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, 20.0, name: 'Heating'))
    thermostat.setCoolingSetpointTemperatureSchedule(OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, 24.0, name: 'Cooling'))
    zone.setThermostatSetpointDualSetpoint(thermostat)
    spec = plant_spec { |loops| hw_loop(loops)[:supply_water_temperature_control] = { strategy: 'zone_demand', zone_names: ['Zone'] } }
    @hvac.apply_hvac(@model, spec, strict: true)
    manager = @model.getPlantLoopByName('HW Loop').get.loopTemperatureSetpointNode.setpointManagers.first
    assert(manager.to_SetpointManagerScheduled.is_initialized, 'the reset is a scheduled setpoint an EMS program drives')
    program = @model.getEnergyManagementSystemProgramByName('Determine_Zone_Heating_Needs').get
    assert_match(/^SET Total_Zones = 1$/, program.body)
  end

  # The schema says the same, so a spec check finds it before anything is built.
  def test_schema_requires_what_the_reset_strategy_is_made_of
    validation = OpenstudioStandards::HVAC::Validation
    skip('json_schemer is not installed') if validation.schema_errors({}).nil?

    reset = { setpoint_at_oat_low_f: 180.0, oat_low_c: -5.0, setpoint_at_oat_high_f: 150.0, oat_high_f: 50.0 }
    errors = lambda do |control|
      validation.schema_errors(plant_spec { |loops| hw_loop(loops)[:supply_water_temperature_control] = control })
    end
    [{ oat_reset: reset }, { strategy: 'outdoor_air', oat_reset: reset }, { strategy: 'zone_demand', zone_names: ['Zone'] },
     { strategy: 'zone_demand', zone_names: [{ zone_group: 'Office' }], oat_reset: { setpoint_at_oat_low_f: 140.0 } }].each do |control|
      assert_empty(errors.call(control), "#{control} should be valid")
    end
    [{}, { strategy: 'outdoor_air' }, { oat_reset: {} }, { oat_reset: reset.reject { |key, _| key == :oat_low_c } },
     { strategy: 'outdoor_air', zone_names: ['Zone'] }, { strategy: 'zone_demand' }, { strategy: 'zone_demand', zone_names: [] },
     { strategy: 'zone_demand', oat_reset: reset }].each do |control|
      refute_empty(errors.call(control), "#{control} should be a schema error")
    end
  end

  def test_all_passes_forward_translate_cleanly
    spec = plant_spec do |loops|
      chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop', integrated: true }
      chw_loop(loops)[:supply_water_temperature_control] = {
        strategy: 'outdoor_air',
        oat_reset: { setpoint_at_oat_low_f: 50.0, oat_low_f: 60.0, setpoint_at_oat_high_f: 44.0, oat_high_f: 80.0 }
      }
      hw_loop(loops)[:two_pipe] = { partner_loop_name: 'CHW Loop', control_strategy: 'outdoor_air_lockout', lockout_temperature_f: 60.0 }
    end
    @hvac.apply_hvac(@model, spec)
    ft = OpenStudio::EnergyPlus::ForwardTranslator.new
    ft.translateModel(@model)
    assert_equal(0, ft.errors.size, ft.errors.map(&:logMessage).join("\n"))
  end

  def test_flatten_plant_loops_follows_secondary_loop
    loops = [{ name: 'Primary', secondary_loop: { name: 'Secondary' } }]
    flat = OpenstudioStandards::HVAC::PostSteps.flatten_plant_loops(loops)
    assert_equal(%w[Primary Secondary], flat.map { |l| l[:name] })
  end

  def condenser_loop(spec_loops) = spec_loops.find { |l| l[:name] == 'Condenser Loop' }

  def economizer_warnings(spec)
    context = @hvac.apply_hvac(@model, spec)
    context.messages.select { |m| m[:level] == OpenStudio::Warn }.map { |m| m[:message] }.grep(/waterside_economizer/)
  end

  # The shared method sets the condenser loop's setpoint to 42 F so the tower can make water cold
  # enough to economize with. A spec that gives the condenser loop another setpoint is told so.
  def test_waterside_economizer_warns_about_a_scheduled_condenser_setpoint_it_replaces
    spec = plant_spec { |loops| chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop' } }
    warnings = economizer_warnings(spec)
    assert_equal(1, warnings.size)
    assert_match(/plant loop 'CHW Loop': its waterside_economizer sets the setpoint of condenser loop 'Condenser Loop' to 42.0 F, replacing the Scheduled manager's spm_temp/,
                 warnings.first)
    manager = @model.getPlantLoopByName('Condenser Loop').get.supplyOutletNode.setpointManagers.first.to_SetpointManagerScheduled.get
    assert_in_delta(OpenStudio.convert(42.0, 'F', 'C').get, OpenstudioStandards::Schedules.schedule_get_min_max(manager.schedule)['max'], 0.01)
  end

  def test_waterside_economizer_warns_about_a_follow_outdoor_air_minimum_it_replaces
    spec = plant_spec do |loops|
      chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop' }
      condenser_loop(loops)[:controls] = [{ spm_type: 'FollowOutdoorAir', ref_temp: 'OutdoorAirWetBulb', min_setpt_f: 70.0, max_setpt_f: 85.0 }]
    end
    warnings = economizer_warnings(spec)
    assert_equal(1, warnings.size)
    assert_match(/replacing the FollowOutdoorAir manager's min_setpt/, warnings.first)
    manager = @model.getSetpointManagerFollowOutdoorAirTemperatures.first
    assert_in_delta(OpenStudio.convert(42.0, 'F', 'C').get, manager.minimumSetpointTemperature, 0.01)
    # the maximum is not the economizer's to set
    assert_in_delta(OpenStudio.convert(85.0, 'F', 'C').get, manager.maximumSetpointTemperature, 0.01)
  end

  def test_waterside_economizer_is_silent_about_a_condenser_setpoint_it_leaves_as_given
    [[{ spm_type: 'Scheduled', spm_temp_f: 42.0 }],
     [{ spm_type: 'FollowOutdoorAir', ref_temp: 'OutdoorAirWetBulb', min_setpt_f: 42.0, max_setpt_f: 85.0 }],
     [{ spm_type: 'FollowOutdoorAir', ref_temp: 'OutdoorAirWetBulb' }]].each do |controls|
      @model = OpenStudio::Model::Model.new
      spec = plant_spec do |loops|
        chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop' }
        condenser_loop(loops)[:controls] = controls
      end
      assert_empty(economizer_warnings(spec), "controls #{controls}")
    end
  end

  def test_strict_apply_refuses_a_condenser_setpoint_the_waterside_economizer_replaces
    spec = plant_spec { |loops| chw_loop(loops)[:waterside_economizer] = { condenser_loop_name: 'Condenser Loop' } }
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec, strict: true) }
    assert_match(/strict HVAC creator spec: plant loop 'CHW Loop': its waterside_economizer sets the setpoint/, error.message)
  end
end
