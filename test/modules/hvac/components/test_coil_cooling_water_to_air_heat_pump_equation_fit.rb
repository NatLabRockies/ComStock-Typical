require_relative '../../../helpers/minitest_helper'

class TestHVACCoilCoolingWaterToAirHeatPumpEquationFit < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_build_coil_cooling_water_to_air_heat_pump_equation_fit
    model = OpenStudio::Model::Model.new
    OpenStudio::Model::PlantLoop.new(model).setName('Condenser Loop')

    coil = @hvac.build_component(model, obj_type: 'CoilCoolingWaterToAirHeatPump', preset: 'default', plant_loop_name: 'Condenser Loop').to_CoilCoolingWaterToAirHeatPumpEquationFit.get
    assert(coil.is_a?(OpenStudio::Model::CoilCoolingWaterToAirHeatPumpEquationFit), 'Expected coil to be a CoilCoolingWaterToAirHeatPumpEquationFit object')
    assert_equal('Water-to-Air HP Clg Coil', coil.name.to_s, "Expected coil name to be 'Water-to-Air HP Clg Coil'")
  end

  def test_coil_cooling_water_to_air_heat_pump_get_capacity
    model = OpenStudio::Model::Model.new
    OpenStudio::Model::PlantLoop.new(model).setName('Condenser Loop')

    coil = @hvac.build_component(model, obj_type: 'CoilCoolingWaterToAirHeatPump', preset: 'default', plant_loop_name: 'Condenser Loop').to_CoilCoolingWaterToAirHeatPumpEquationFit.get
    coil.setRatedTotalCoolingCapacity(15000.0) # Set a nominal capacity for the coil

    # Get the capacity using the helper method
    capacity = @hvac.coil_cooling_water_to_air_heat_pump_get_capacity(coil)

    assert_in_delta(15000.0, capacity, 0.01, 'Expected coil capacity to be 15000 W')
  end
end
