require_relative '../../../helpers/minitest_helper'

class TestHVACCoilHeatingDXSingleSpeed < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_coil_heating_dx_single_speed
    model = OpenStudio::Model::Model.new

    coil = @hvac.build_component(model, obj_type: 'CoilHeatingDXSingleSpeed', preset: 'default').to_CoilHeatingDXSingleSpeed.get
    assert(coil.is_a?(OpenStudio::Model::CoilHeatingDXSingleSpeed), 'Expected coil to be a CoilHeatingDXSingleSpeed object')
  end

  def test_coil_heating_dx_single_speed_get_capacity
    model = OpenStudio::Model::Model.new
    coil = @hvac.build_component(model, obj_type: 'CoilHeatingDXSingleSpeed', preset: 'default').to_CoilHeatingDXSingleSpeed.get

    # Set a nominal capacity for the coil
    coil.setRatedTotalHeatingCapacity(10000.0) # W

    # Get the capacity using the helper method
    capacity = @hvac.coil_heating_dx_single_speed_get_capacity(coil)

    assert_in_delta(10000.0, capacity, 0.01, 'Expected coil capacity to be 10000 W')
  end
end
