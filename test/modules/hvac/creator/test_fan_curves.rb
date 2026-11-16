require_relative '../../../helpers/minitest_helper'

# The named fan power curves live in components/data/fans.json. A FanVariableVolume takes one as
# its power coefficients, a FanSystemModel as a cubic power curve, and a fan preset names one.
class TestHVACCreatorFanCurves < Minitest::Test
  SCHEMA_PATH = File.expand_path('../../../../lib/openstudio-standards/hvac/hvac_creator_schema.json', __dir__)

  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @hvac = OpenstudioStandards::HVAC
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @curves = @hvac.fan_power_curves
  end

  # --- the data ---

  def test_every_curve_is_a_cubic_or_quartic_that_reaches_design_power_at_design_flow
    assert_equal(20, @curves.size)
    @curves.each do |name, curve|
      coefficients = curve['coefficients']
      assert_includes([4, 5], coefficients.size, "#{name} needs four coefficients, or five for a quartic")
      assert(coefficients.all?(Numeric), "#{name} coefficients must be numbers")
      refute_equal(0.0, coefficients.last, "#{name}: a zero fifth coefficient should be left out") if coefficients.size == 5
      # at design flow the power fraction is the sum of the coefficients
      assert_in_delta(1.0, coefficients.sum, 0.01, "#{name} should give design power at design flow")
      assert_operator(curve['minimum_flow_fraction'], :>, 0.0, name)
      assert_operator(curve['minimum_flow_fraction'], :<, 1.0, name)
    end
  end

  # The curves merged from the modular HVAC fan_curves.csv keep that file's values.
  def test_merged_curve_values_are_the_csv_ones
    vsd = @curves.fetch('VSD')
    assert_equal([0.070429, 0.38533, -0.460864, 1.009203], vsd['coefficients'])
    assert_equal(0.084, vsd['minimum_flow_fraction'])
    rtu = @curves.fetch('advanced_rtu_vfd')
    assert_equal([0.259905264, -1.569867715, 4.819732387, -3.904544154, 1.394774218], rtu['coefficients'])
    assert_equal(0.4, rtu['minimum_flow_fraction'])
    assert_equal([0.0015, 0.0052, 1.1088, -0.1165, 5.0e-5], @curves.fetch('Equest VSD')['coefficients'])
  end

  # Eight merged curves repeat an established curve's coefficients under another name, with their
  # own minimum flow fraction. The established curves, which the fan presets name, are unchanged.
  def test_merged_curves_do_not_change_the_established_ones
    twins = { 'VSD901' => 'Multi Zone VAV with Fixed Static Pressure Setpoint',
              'VSDGoodSpReset' => 'Multi Zone VAV with Static Pressure Setpoint Reset',
              'VSDPerfSpReset' => 'Single Zone VAV',
              'AForBI' => 'Multi Zone VAV with Airfoil or Backward Incline riding the curve',
              'AForBIvanes' => 'Multi Zone VAV with Airfoil or Backward Incline with Inlet Vanes',
              'FC' => 'Multi Zone VAV with Forward Curved fans riding the curve',
              'FCVanes' => 'Multi Zone VAV with Forward Curved with Inlet Vanes',
              'VaneAxVp' => 'Multi Zone VAV with Vane-axial with Variable Pitch Blades' }
    twins.each do |merged, established|
      assert_equal(@curves.fetch(established)['coefficients'], @curves.fetch(merged)['coefficients'], merged)
      refute_equal(@curves.fetch(established)['minimum_flow_fraction'], @curves.fetch(merged)['minimum_flow_fraction'], merged)
    end
    assert_equal(0.342, @curves.fetch('VSDGoodSpReset')['minimum_flow_fraction'])
    assert_equal(0.1, @curves.fetch('Multi Zone VAV with Static Pressure Setpoint Reset')['minimum_flow_fraction'])
  end

  # The values the fan power helper held in code before they moved to the data file.
  def test_curve_values_are_the_established_ones
    reset = @curves.fetch('Multi Zone VAV with Static Pressure Setpoint Reset')
    assert_equal([0.040759894, 0.08804497, -0.07292612, 0.943739823], reset['coefficients'])
    assert_equal(0.1, reset['minimum_flow_fraction'])
    single_zone = @curves.fetch('Single Zone VAV')
    assert_equal([0.027827882, 0.026583195, -0.0870687, 1.03091975], single_zone['coefficients'])
    assert_equal(0.1, single_zone['minimum_flow_fraction'])
    dampers = @curves.fetch('Multi Zone VAV with Discharge Dampers')
    assert_equal([0.18984763, 0.31447014, 0.49568211, 0.0], dampers['coefficients'])
    assert_equal(0.25, dampers['minimum_flow_fraction'])
  end

  def test_schema_curve_types_are_the_data_curve_names
    defs = JSON.parse(File.read(SCHEMA_PATH))['$defs']
    assert_equal(@curves.keys, defs['fanBasicObj']['properties']['curve_type']['enum'])
    assert_equal(@curves.keys, defs['fanSysObj']['properties']['curve_type']['enum'])
  end

  def test_every_preset_fan_curve_is_in_the_data
    named = @factory.fan_presets.values.filter_map { |preset| preset['fan_curve'] }.uniq
    refute_empty(named)
    assert_empty(named - @curves.keys, 'a fan preset names a fan curve the data does not hold')
  end

  # --- FanVariableVolume ---

  def test_variable_volume_fan_takes_each_curve_as_its_power_coefficients
    @curves.each do |name, curve|
      fan = @factory.build({ obj_type: 'FanVariableVolume', name: "#{name} Fan", curve_type: name }, @ctx).to_FanVariableVolume.get
      actual = [fan.fanPowerCoefficient1.get, fan.fanPowerCoefficient2.get, fan.fanPowerCoefficient3.get, fan.fanPowerCoefficient4.get,
                fan.fanPowerCoefficient5.get]
      # a cubic leaves the fifth coefficient at zero
      (curve['coefficients'] + [0.0]).first(5).zip(actual).each { |expected, value| assert_in_delta(expected, value, 1e-9, name) }
      assert_equal('Fraction', fan.fanPowerMinimumFlowRateInputMethod)
      assert_in_delta(curve['minimum_flow_fraction'], fan.fanPowerMinimumFlowFraction, 1e-9, name)
    end
  end

  def test_variable_volume_fan_preset_takes_its_named_curve
    fan = @factory.build({ obj_type: 'FanVariableVolume', preset: 'VAV_System_Fan' }, @ctx).to_FanVariableVolume.get
    curve = @curves.fetch(@factory.fan_presets.fetch('VAV_System_Fan').fetch('fan_curve'))
    assert_in_delta(curve['coefficients'][3], fan.fanPowerCoefficient4.get, 1e-9)
    assert_in_delta(curve['minimum_flow_fraction'], fan.fanPowerMinimumFlowFraction, 1e-9)
  end

  # Changing a fan from a quartic curve to a cubic one must not leave the quartic term behind.
  def test_helper_clears_the_fifth_coefficient_for_a_cubic_curve
    fan = OpenStudio::Model::FanVariableVolume.new(@model)
    assert(@hvac.fan_variable_volume_set_control_type(fan, control_type: 'advanced_rtu_vfd'))
    assert_in_delta(1.394774218, fan.fanPowerCoefficient5.get, 1e-9)
    assert(@hvac.fan_variable_volume_set_control_type(fan, control_type: 'Single Zone VAV'))
    assert_in_delta(0.0, fan.fanPowerCoefficient5.get, 1e-12)
  end

  def test_helper_refuses_an_unknown_control_type_and_leaves_the_fan_alone
    fan = OpenStudio::Model::FanVariableVolume.new(@model)
    before = fan.fanPowerCoefficient1.get
    refute(@hvac.fan_variable_volume_set_control_type(fan, control_type: 'Perpetual Motion'))
    assert_in_delta(before, fan.fanPowerCoefficient1.get, 1e-12)
    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'FanVariableVolume', name: 'SF', curve_type: 'Perpetual Motion' }, @ctx) }
    assert_match(/curve_type 'Perpetual Motion'/, error.message)
  end

  # --- FanSystemModel ---

  def test_system_model_fan_takes_a_curve_as_its_power_curve
    name = 'Multi Zone VAV with Fixed Static Pressure Setpoint'
    fan = @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: name, fan_total_eff: 0.6, pressure_rise_inh2o: 4.0 }, @ctx).to_FanSystemModel.get
    assert_equal('Continuous', fan.speedControlMethod)
    assert_in_delta(@curves.fetch(name)['minimum_flow_fraction'], fan.electricPowerMinimumFlowRateFraction, 1e-9)
    curve = fan.electricPowerFunctionofFlowFractionCurve.get.to_CurveCubic.get
    assert_equal("#{name} Fan Power Curve", curve.name.get)
    actual = [curve.coefficient1Constant, curve.coefficient2x, curve.coefficient3xPOW2, curve.coefficient4xPOW3]
    @curves.fetch(name)['coefficients'].zip(actual).each { |expected, value| assert_in_delta(expected, value, 1e-9) }
    assert_in_delta(0.0, curve.minimumValueofx, 1e-9)
    assert_in_delta(1.0, curve.maximumValueofx, 1e-9)
    # the curve gives design power at design flow
    assert_in_delta(1.0, curve.evaluate(1.0), 0.01)
  end

  # A curve with five coefficients is a quartic.
  def test_system_model_fan_takes_a_five_coefficient_curve_as_a_quartic
    fan = @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: 'advanced_rtu_vfd' }, @ctx).to_FanSystemModel.get
    curve = fan.electricPowerFunctionofFlowFractionCurve.get.to_CurveQuartic.get
    actual = [curve.coefficient1Constant, curve.coefficient2x, curve.coefficient3xPOW2, curve.coefficient4xPOW3, curve.coefficient5xPOW4]
    @curves.fetch('advanced_rtu_vfd')['coefficients'].zip(actual).each { |expected, value| assert_in_delta(expected, value, 1e-9) }
    assert_in_delta(1.0, curve.evaluate(1.0), 1e-6)
    assert_in_delta(0.4, fan.electricPowerMinimumFlowRateFraction, 1e-9)
    assert_equal('Continuous', fan.speedControlMethod)
    assert_empty(@model.getCurveCubics)
  end

  def test_system_model_fans_naming_one_curve_share_the_curve_object
    name = 'Single Zone VAV'
    first = @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: name }, @ctx).to_FanSystemModel.get
    second = @factory.build({ obj_type: 'FanSystemModel', name: 'SF-2', curve_type: name }, @ctx).to_FanSystemModel.get
    assert_equal(first.electricPowerFunctionofFlowFractionCurve.get.handle.to_s, second.electricPowerFunctionofFlowFractionCurve.get.handle.to_s)
    assert_equal(1, @model.getCurveCubics.size)
  end

  def test_system_model_fan_without_a_curve_type_is_unchanged
    fan = @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1' }, @ctx).to_FanSystemModel.get
    refute(fan.electricPowerFunctionofFlowFractionCurve.is_initialized)
    assert_equal('Discrete', fan.speedControlMethod)
  end

  def test_system_model_fan_refuses_an_unknown_curve_type
    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: 'Perpetual Motion' }, @ctx) }
    assert_match(/curve_type 'Perpetual Motion' is not a recognized curve type/, error.message)
  end

  # A power curve describes a continuously variable fan; discrete speeds carry their own power fractions.
  def test_system_model_fan_refuses_a_curve_type_with_discrete_speed_control
    error = assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: 'Single Zone VAV', speed_ctrl_method: 'Discrete',
                       speeds: [[0.5, 0.2], [1.0, 1.0]] }, @ctx)
    end
    assert_match(/cannot be given with speed_ctrl_method 'Discrete'/, error.message)
  end

  # The curve reaches EnergyPlus: the fan on an air loop translates with its power curve.
  def test_system_model_fan_curve_forward_translates
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName('Zone 1')
    OpenStudio::Model::Space.new(@model).setThermalZone(zone)
    spec = {
      air_system_info: [{ name: 'AHU', supply_components: [{ obj_type: 'FanSystemModel', name: 'SF-1', curve_type: 'Single Zone VAV' }],
                          controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }],
      zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU',
                    air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }]
    }
    context = @hvac.apply_hvac(@model, spec)
    assert_empty(context.unread_keys)
    idf = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    fan = idf.getObjectsByType('Fan:SystemModel'.to_IddObjectType).first
    refute_nil(fan, 'the fan should translate')
    fields = (0...fan.numFields).map { |index| fan.getString(index).get }
    assert_includes(fields, 'Single Zone VAV Fan Power Curve')
    assert_includes(fields, 'Continuous')
    assert_equal(1, idf.getObjectsByType('Curve:Cubic'.to_IddObjectType).size)
  end
end
