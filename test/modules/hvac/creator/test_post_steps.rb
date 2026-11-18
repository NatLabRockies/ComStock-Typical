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
