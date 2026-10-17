require_relative '../../../helpers/minitest_helper'

class TestHVACCoilHeatingWater < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_coil_heating_water
    model = OpenStudio::Model::Model.new
    plant_loop = OpenStudio::Model::PlantLoop.new(model)
    plant_loop.setName('Water Loop')

    coil = @hvac.build_component(model, obj_type: 'CoilHeatingWater', plant_loop_name: 'Water Loop').to_CoilHeatingWater.get
    assert(coil.is_a?(OpenStudio::Model::CoilHeatingWater), 'Expected coil to be a CoilHeatingWater object')
  end
end
