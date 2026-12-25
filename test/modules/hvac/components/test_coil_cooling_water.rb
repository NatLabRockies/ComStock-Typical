require_relative '../../../helpers/minitest_helper'

class TestHVACCoilCoolingWater < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_coil_cooling_water
    model = OpenStudio::Model::Model.new
    plant_loop = OpenStudio::Model::PlantLoop.new(model)
    plant_loop.setName('Water Loop')

    coil = @hvac.build_component(model, obj_type: 'CoilCoolingWater', plant_loop_name: 'Water Loop').to_CoilCoolingWater.get
    assert(coil.is_a?(OpenStudio::Model::CoilCoolingWater), 'Expected coil to be a CoilCoolingWater object')
  end
end
