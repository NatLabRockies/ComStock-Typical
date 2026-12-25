require_relative '../../../helpers/minitest_helper'

class TestHVACFan < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_fan_on_off
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanOnOff', name: 'Unleash The Archers Fan', fan_total_eff: 0.5, pressure_rise_pa: 1.2,
                                       motor_eff: 0.8, motor_airstream_frac: 0.9, enduse_subcat: 'Power Metal Fans').to_FanOnOff.get
    assert(fan.is_a?(OpenStudio::Model::FanOnOff), 'Expected fan to be a FanOnOff object')
    assert_equal('Unleash The Archers Fan', fan.name.get)
    assert_in_delta(0.5, fan.fanEfficiency, 0.001)
    assert_in_delta(1.2, fan.pressureRise, 0.001)
    assert_in_delta(0.8, fan.motorEfficiency, 0.001)
    assert_in_delta(0.9, fan.motorInAirstreamFraction.get, 0.001)
    assert_equal('Power Metal Fans', fan.endUseSubcategory)
  end

  def test_build_fan_constant_volume
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanConstantVolume', name: 'Gloryhammer Fan', fan_total_eff: 0.5, pressure_rise_pa: 1.2,
                                       motor_eff: 0.8, motor_airstream_frac: 0.9, enduse_subcat: 'Power Metal Fans').to_FanConstantVolume.get
    assert(fan.is_a?(OpenStudio::Model::FanConstantVolume), 'Expected fan to be a FanConstantVolume object')
    assert_equal('Gloryhammer Fan', fan.name.get)
    assert_in_delta(0.5, fan.fanEfficiency, 0.001)
    assert_in_delta(1.2, fan.pressureRise, 0.001)
    assert_in_delta(0.8, fan.motorEfficiency, 0.001)
    assert_in_delta(0.9, fan.motorInAirstreamFraction, 0.001)
    assert_equal('Power Metal Fans', fan.endUseSubcategory)
  end

  def test_build_fan_variable_volume
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanVariableVolume', name: 'DragonForce Fan', fan_total_eff: 0.5, pressure_rise_pa: 1.2,
                                       motor_eff: 0.8, motor_airstream_frac: 0.9, enduse_subcat: 'Power Metal Fans',
                                       curve_type: 'Multi Zone VAV with Static Pressure Setpoint Reset').to_FanVariableVolume.get
    assert(fan.is_a?(OpenStudio::Model::FanVariableVolume), 'Expected fan to be a FanVariableVolume object')
    assert_equal('DragonForce Fan', fan.name.get)
    assert_in_delta(0.5, fan.fanEfficiency, 0.001)
    assert_in_delta(1.2, fan.pressureRise, 0.001)
    assert_in_delta(0.8, fan.motorEfficiency, 0.001)
    assert_in_delta(0.9, fan.motorInAirstreamFraction, 0.001)
    assert_equal('Power Metal Fans', fan.endUseSubcategory)
    assert_in_delta(0.1, fan.fanPowerMinimumFlowFraction, 0.001)
    assert_in_delta(0.040759894, fan.fanPowerCoefficient1.get, 0.001)
    assert_in_delta(0.08804497, fan.fanPowerCoefficient2.get, 0.001)
    assert_in_delta(-0.07292612, fan.fanPowerCoefficient3.get, 0.001)
    assert_in_delta(0.943739823, fan.fanPowerCoefficient4.get, 0.001)
  end

  def test_build_fan_zone_exhaust
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanZoneExhaust', name: 'Wind Rose Fan', fan_total_eff: 0.5, pressure_rise_pa: 1.2,
                                       system_availability_coupling_mode: 'Decoupled', enduse_subcat: 'Power Metal Fans').to_FanZoneExhaust.get
    assert(fan.is_a?(OpenStudio::Model::FanZoneExhaust), 'Expected fan to be a FanZoneExhaust object')
    assert_equal('Wind Rose Fan', fan.name.get)
    assert_in_delta(0.5, fan.fanEfficiency, 0.001)
    assert_in_delta(1.2, fan.pressureRise, 0.001)
    assert_equal('Decoupled', fan.systemAvailabilityManagerCouplingMode.to_s)
    assert_equal('Power Metal Fans', fan.endUseSubcategory)
  end

  def test_build_fan_system_model
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanSystemModel', name: 'Helion Prime Fan', pressure_rise_pa: 1.2, motor_eff: 0.8,
                                       motor_airstream_frac: 0.9, enduse_subcat: 'Power Metal Fans', speed_ctrl_method: 'Discrete',
                                       speeds: [[0.5, 0.25], [0.75, 0.65], [1.0, 1.0]]).to_FanSystemModel.get
    assert(fan.is_a?(OpenStudio::Model::FanSystemModel), 'Expected fan to be a FanSystemModel object')
    assert_equal('Helion Prime Fan', fan.name.get)
    assert_in_delta(1.2, fan.designPressureRise, 0.001)
    assert_in_delta(0.8, fan.motorEfficiency, 0.001)
    assert_in_delta(0.9, fan.motorInAirStreamFraction, 0.001)
    assert_equal('Power Metal Fans', fan.endUseSubcategory)
    assert_equal('Discrete', fan.speedControlMethod.to_s)
    assert_equal(3, fan.speeds.size, 'Expected 3 speed points')
  end

  # A fan preset selects the fan class, whatever obj_type the spec names.
  def test_fan_preset_selects_the_class
    model = OpenStudio::Model::Model.new
    { 'CRAC_CAV_fan' => 'FanConstantVolume', 'Constant_DOAS_Fan' => 'FanConstantVolume',
      'Fan_Coil_Fan' => 'FanOnOff', 'PSZ_VAV_Fan' => 'FanVariableVolume' }.each do |preset, klass|
      fan = @hvac.build_component(model, obj_type: 'FanOnOff', preset: preset)
      assert(fan.public_send("to_#{klass}").is_initialized, "Expected #{preset} to be a #{klass} object")
    end
  end

  def test_fan_variable_volume_set_control_type
    model = OpenStudio::Model::Model.new
    fan = @hvac.build_component(model, obj_type: 'FanVariableVolume').to_FanVariableVolume.get

    @hvac.fan_variable_volume_set_control_type(fan, control_type: 'Multi Zone VAV with Static Pressure Setpoint Reset')
    assert_in_delta(0.1, fan.fanPowerMinimumFlowFraction, 0.001)
    assert_in_delta(0.040759894, fan.fanPowerCoefficient1.get, 0.001)
    assert_in_delta(0.08804497, fan.fanPowerCoefficient2.get, 0.001)
    assert_in_delta(-0.07292612, fan.fanPowerCoefficient3.get, 0.001)
    assert_in_delta(0.943739823, fan.fanPowerCoefficient4.get, 0.001)

    @hvac.fan_variable_volume_set_control_type(fan, control_type: 'Multi Zone VAV with Fixed Static Pressure Setpoint')
    assert_in_delta(0.2, fan.fanPowerMinimumFlowFraction, 0.001)
    assert_in_delta(0.0013, fan.fanPowerCoefficient1.get, 0.001)
    assert_in_delta(0.1470, fan.fanPowerCoefficient2.get, 0.001)
    assert_in_delta(0.9506, fan.fanPowerCoefficient3.get, 0.001)
    assert_in_delta(-0.0998, fan.fanPowerCoefficient4.get, 0.001)

    @hvac.fan_variable_volume_set_control_type(fan, control_type: 'Single Zone VAV')
    assert_in_delta(0.1, fan.fanPowerMinimumFlowFraction, 0.001)
    assert_in_delta(0.027827882, fan.fanPowerCoefficient1.get, 0.001)
    assert_in_delta(0.026583195, fan.fanPowerCoefficient2.get, 0.001)
    assert_in_delta(-0.0870687, fan.fanPowerCoefficient3.get, 0.001)
    assert_in_delta(1.03091975, fan.fanPowerCoefficient4.get, 0.001)
  end
end
