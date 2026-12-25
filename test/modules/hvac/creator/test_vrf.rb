require_relative '../../../helpers/minitest_helper'

class TestHVACCreatorVRF < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @vrf = OpenstudioStandards::HVAC::VrfBuilder
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @hvac = OpenstudioStandards::HVAC
    @zone1 = OpenStudio::Model::ThermalZone.new(@model)
    @zone1.setName('Zone 1')
    @zone2 = OpenStudio::Model::ThermalZone.new(@model)
    @zone2.setName('Zone 2')
  end

  def test_condensing_unit_built_and_registered
    cu = @vrf.build({ name: 'VRF-1', cooling_cop: 4.0, heating_cop: 4.2, condenser_type: 'AirCooled' }, @ctx)
    assert(cu.to_AirConditionerVariableRefrigerantFlow.is_initialized)
    assert_equal('VRF-1', cu.name.get)
    assert_equal(cu, @ctx.vrf_cu('VRF-1'))
  end

  def test_terminal_attaches_to_condensing_unit
    @vrf.build({ name: 'VRF-1', cooling_cop: 4.0, heating_cop: 4.2 }, @ctx)
    terminal = @factory.build({ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow',
                                cu_name: 'VRF-1', sa_cfm: 300.0 }, @ctx)
    assert(terminal.to_ZoneHVACTerminalUnitVariableRefrigerantFlow.is_initialized)
    cu = @ctx.vrf_cu('VRF-1')
    assert_equal(1, cu.terminals.size)
    assert_equal(terminal.handle.to_s, cu.terminals.first.handle.to_s)
  end

  def test_terminal_missing_cu_raises
    assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', cu_name: 'Nope' }, @ctx)
    end
  end

  def test_apply_hvac_vrf_end_to_end
    spec = {
      custom_system_type: 'Factory VRF',
      vrf_info: [{ name: 'VRF-1', cooling_cop: 4.0, heating_cop: 4.2, heat_recovery: true }],
      zone_info: [
        { zone_name: 'Zone 1',
          zone_equipment: [{ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', cu_name: 'VRF-1', sa_cfm: 300.0 }] },
        { zone_name: 'Zone 2',
          zone_equipment: [{ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', cu_name: 'VRF-1', sa_cfm: 250.0 }] }
      ]
    }
    @hvac.apply_hvac(@model, spec)
    cus = @model.getAirConditionerVariableRefrigerantFlows
    assert_equal(1, cus.size)
    assert_equal(2, cus.first.terminals.size)
    # each terminal is on its thermal zone
    terminals = @model.getZoneHVACTerminalUnitVariableRefrigerantFlows
    assert_equal(2, terminals.size)
    assert(terminals.all? { |t| t.thermalZone.is_initialized })
  end

  # a curve of an indoor (x) and an outdoor (y) temperature
  def temperature_curve(name, slope: 0.01)
    { type: 'Biquadratic', name: name, coefficients: [1.0, 0.0, 0.0, slope, 0.0, 0.0], min_x: 15.0, max_x: 24.0, min_y: -20.0, max_y: 40.0 }
  end

  def load_curve(name, slope: 1.0, max_x: 1.0)
    { type: 'Cubic', name: name, coefficients: [0.0, slope, 0.0, 0.0], min_x: 0.25, max_x: max_x }
  end

  # every curve key goes on the field it is for
  def test_curves_of_the_condensing_unit
    keys = @factory::VRF_CURVES.keys
    fields = %w[coolingCapacityRatioModifierFunctionofLowTemperatureCurve coolingCapacityRatioBoundaryCurve
                coolingCapacityRatioModifierFunctionofHighTemperatureCurve coolingEnergyInputRatioModifierFunctionofLowTemperatureCurve
                coolingEnergyInputRatioBoundaryCurve coolingEnergyInputRatioModifierFunctionofHighTemperatureCurve
                coolingEnergyInputRatioModifierFunctionofLowPartLoadRatioCurve coolingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve
                coolingCombinationRatioCorrectionFactorCurve coolingPartLoadFractionCorrelationCurve
                heatingCapacityRatioModifierFunctionofLowTemperatureCurve heatingCapacityRatioBoundaryCurve
                heatingCapacityRatioModifierFunctionofHighTemperatureCurve heatingEnergyInputRatioModifierFunctionofLowTemperatureCurve
                heatingEnergyInputRatioBoundaryCurve heatingEnergyInputRatioModifierFunctionofHighTemperatureCurve
                heatingEnergyInputRatioModifierFunctionofLowPartLoadRatioCurve heatingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve
                heatingCombinationRatioCorrectionFactorCurve heatingPartLoadFractionCorrelationCurve
                defrostEnergyInputRatioModifierFunctionofTemperatureCurve]
    assert_equal(keys.size, fields.size)
    curves = keys.to_h { |key| [key, key.to_s.match?(/_ft(_high)?\z/) ? temperature_curve(key.to_s) : load_curve(key.to_s, max_x: 30.0)] }
    unit = @vrf.build({ name: 'VRF-1', **curves }, @ctx)
    keys.zip(fields).each { |key, field| assert_equal(key.to_s, unit.public_send(field).get.nameString, field) }
    assert_empty(@ctx.messages)
  end

  # a curve for the low range alone is for the whole range, and the preset's curves for the high range go
  def test_one_curve_for_the_whole_range
    preset = @vrf.build({ name: 'Preset' }, @ctx)
    assert(preset.coolingCapacityRatioBoundaryCurve.is_initialized)
    unit = @vrf.build({ name: 'VRF-1', cooling_cap_ft: temperature_curve('CCAPFT'), heating_eir_fplr: load_curve('HEIRFPLR') }, @ctx)
    assert_equal('CCAPFT', unit.coolingCapacityRatioModifierFunctionofLowTemperatureCurve.get.nameString)
    refute(unit.coolingCapacityRatioBoundaryCurve.is_initialized)
    refute(unit.coolingCapacityRatioModifierFunctionofHighTemperatureCurve.is_initialized)
    assert_equal('HEIRFPLR', unit.heatingEnergyInputRatioModifierFunctionofLowPartLoadRatioCurve.get.nameString)
    refute(unit.heatingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve.is_initialized)
    # those the spec does not give stay the preset's
    assert(unit.coolingEnergyInputRatioBoundaryCurve.is_initialized)
    assert(unit.heatingCapacityRatioBoundaryCurve.is_initialized)
    assert(unit.coolingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve.is_initialized)
  end

  def test_part_of_the_curves_of_a_range_is_refused
    error = assert_raises(ArgumentError) { @vrf.build({ name: 'VRF-1', cooling_cap_ft: temperature_curve('Low'), cooling_cap_ft_high: temperature_curve('High') }, @ctx) }
    assert_match(/'VRF-1' gives cooling_cap_ft_high without cooling_cap_ft_boundary/, error.message)
    error = assert_raises(ArgumentError) { @vrf.build({ name: 'VRF-2', heating_eir_fplr_high: load_curve('High', max_x: 1.5) }, @ctx) }
    assert_match(/gives heating_eir_fplr_high without heating_eir_fplr/, error.message)
  end

  # the least and the most there can be are taken, and what is beyond them is refused, by the schema too.
  # A unit above its terminals has a negative height
  def test_values_that_cannot_be_meant_are_refused
    transition = ->(key, value) { { heat_recovery_transition: { key => value } } }
    good = [{ min_plr: 0.0 }, { min_plr: 1.0 }, { equivalent_pipe_length_m: 0.0 }, { vertical_pipe_height_m: -12.0 }, transition.call(:cooling_cap_fraction, 0.0),
            transition.call(:heating_energy_fraction, 1.2), transition.call(:cooling_cap_time_constant_hr, 0.0)]
    bad = { { min_plr: -0.1 } => /'min_plr' must be from 0 to 1/, { min_plr: 1.1 } => /'min_plr' must be from 0 to 1/,
            { equivalent_pipe_length_m: -1.0 } => /pipe length must not be negative/, { equivalent_pipe_length_ft: -1.0 } => /pipe length must not be negative/,
            { cooling_cap_ft_high: 'A' } => /without cooling_cap_ft and cooling_cap_ft_boundary/, { heating_eir_ft_boundary: 'A' } => /without heating_eir_ft and heating_eir_ft_high/,
            { cooling_eir_fplr_high: 'A' } => /without cooling_eir_fplr/ }
    %w[cooling heating].product(%w[cap_fraction cap_time_constant_hr energy_fraction energy_time_constant_hr]).each do |mode, what|
      bad[transition.call(:"#{mode}_#{what}", -0.1)] = /#{mode}_#{what} must not be negative/
    end
    good.each_with_index { |keys, i| assert(@vrf.build({ name: "VRF-#{i}", **keys }, @ctx), keys) }
    bad.each_with_index { |(keys, message), i| assert_match(message, assert_raises(ArgumentError, keys) { @vrf.build({ name: "Bad #{i}", **keys }, @ctx) }.message) }
    skip('json_schemer is not installed') if OpenstudioStandards::HVAC::Validation.schema_errors({}).nil?
    good.each { |keys| assert_empty(OpenstudioStandards::HVAC::Validation.schema_errors({ vrf_info: [{ name: 'VRF', **keys }] }), keys) }
    bad.each_key { |keys| refute_empty(OpenstudioStandards::HVAC::Validation.schema_errors({ vrf_info: [{ name: 'VRF', **keys }] }), keys) }
  end

  def test_settings_of_the_condensing_unit
    unit = @vrf.build({ name: 'VRF-1', max_oa_temp_cooling_c: 43.0, max_oa_temp_heating_f: 86.0, max_oa_temp_hr_c: 20.0, min_plr: 0.3,
                        equivalent_pipe_length_m: 50.0, vertical_pipe_height_ft: 10.0, heating_curve_oa_temp_type: 'DryBulbTemperature',
                        heat_recovery_transition: { cooling_cap_fraction: 0.6, cooling_cap_time_constant_hr: 0.1, cooling_energy_fraction: 0.9, cooling_energy_time_constant_hr: 0.0,
                                                    heating_cap_fraction: 0.7, heating_cap_time_constant_hr: 0.2, heating_energy_fraction: 0.8, heating_energy_time_constant_hr: 0.3 } }, @ctx)
    assert_in_delta(43.0, unit.maximumOutdoorTemperatureinCoolingMode, 1e-9)
    assert_in_delta(30.0, unit.maximumOutdoorTemperatureinHeatingMode, 1e-9)
    assert_in_delta(20.0, unit.maximumOutdoorTemperatureinHeatRecoveryMode, 1e-9)
    assert_in_delta(0.3, unit.minimumHeatPumpPartLoadRatio, 1e-9)
    assert_in_delta(50.0, unit.equivalentPipingLengthusedforPipingCorrectionFactorinCoolingMode, 1e-9)
    assert_in_delta(50.0, unit.equivalentPipingLengthusedforPipingCorrectionFactorinHeatingMode, 1e-9)
    assert_in_delta(3.048, unit.verticalHeightusedforPipingCorrectionFactor, 1e-9)
    assert_equal('DryBulbTemperature', unit.heatingPerformanceCurveOutdoorTemperatureType)
    assert_equal([0.6, 0.1, 0.9, 0.0],
                 [unit.initialHeatRecoveryCoolingCapacityFraction, unit.heatRecoveryCoolingCapacityTimeConstant, unit.initialHeatRecoveryCoolingEnergyFraction, unit.heatRecoveryCoolingEnergyTimeConstant])
    assert_equal([0.7, 0.2, 0.8, 0.3],
                 [unit.initialHeatRecoveryHeatingCapacityFraction, unit.heatRecoveryHeatingCapacityTimeConstant, unit.initialHeatRecoveryHeatingEnergyFraction, unit.heatRecoveryHeatingEnergyTimeConstant])
    # what the spec leaves out stays as the preset has it
    assert_in_delta(4.287, unit.grossRatedCoolingCOP, 1e-9)
    assert_in_delta(-15.0, unit.minimumOutdoorTemperatureinCoolingMode, 1e-9)
  end

  def test_supplemental_heating_coil_of_a_terminal
    @vrf.build({ name: 'VRF-1' }, @ctx)
    terminal = @factory.build({ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', name: 'Terminal', cu_name: 'VRF-1',
                                supplemental_heating_coil: { obj_type: 'CoilHeatingElectric', name: 'Backup', capacity_w: 2000.0 } }, @ctx).to_ZoneHVACTerminalUnitVariableRefrigerantFlow.get
    coil = terminal.supplementalHeatingCoil.get.to_CoilHeatingElectric.get
    assert_equal('Backup', coil.nameString)
    assert_in_delta(2000.0, coil.nominalCapacity.get, 1e-9)
    without = @factory.build({ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', name: 'Terminal 2', cu_name: 'VRF-1' }, @ctx).to_ZoneHVACTerminalUnitVariableRefrigerantFlow.get
    refute(without.supplementalHeatingCoil.is_initialized)
  end
end
