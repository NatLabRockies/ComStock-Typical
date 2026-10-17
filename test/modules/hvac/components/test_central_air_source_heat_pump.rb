require_relative '../../../helpers/minitest_helper'

class TestHVACCentralAirSourceHeatPump < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_central_air_source_heat_pump
    model = OpenStudio::Model::Model.new
    plant_loop = OpenStudio::Model::PlantLoop.new(model)
    plant_loop.setName('HW Loop')

    hp = @hvac.build_component(model, obj_type: 'AirSourceHeatPump', plant_loop_name: 'HW Loop').to_PlantComponentUserDefined.get
    assert(hp.is_a?(OpenStudio::Model::PlantComponentUserDefined), 'Expected hp to be an PlantComponentUserDefined object')
  end
end
