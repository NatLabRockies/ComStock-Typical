require_relative '../../../helpers/minitest_helper'

class TestHVACCoilCoolingDXTwoSpeed < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_coil_cooling_dx_two_speed
    model = OpenStudio::Model::Model.new

    coil = @hvac.build_component(model, obj_type: 'CoilCoolingDXTwoSpeed', preset: 'default').to_CoilCoolingDXTwoSpeed.get
    assert(coil.is_a?(OpenStudio::Model::CoilCoolingDXTwoSpeed), 'Expected coil to be a CoilCoolingDXTwoSpeed object')
  end

  def test_coil_cooling_dx_two_speed_get_capacity
    model = OpenStudio::Model::Model.new
    coil = @hvac.build_component(model, obj_type: 'CoilCoolingDXTwoSpeed', preset: 'default').to_CoilCoolingDXTwoSpeed.get

    # Set a nominal capacity for the coil
    coil.setRatedHighSpeedTotalCoolingCapacity(10000.0) # W

    # Get the capacity using the helper method
    capacity = @hvac.coil_cooling_dx_two_speed_get_capacity(coil)

    assert_in_delta(10000.0, capacity, 0.01, 'Expected coil capacity to be 10000 W')
  end
end
