require_relative '../../helpers/minitest_helper'

# Direct evaporative coolers deliver much warmer air than a cooling coil, so their zones need
# several times the air flow for the same load.
class TestEvapCoolerSizing < Minitest::Test
  def test_zone_air_flow_is_sized_for_the_air_the_cooler_delivers
    std = Standard.build('90.1-2013')
    model = OpenStudio::Model::Model.new
    polygon = OpenStudio::Point3dVector.new
    [[0, 0], [0, 10], [10, 10], [10, 0]].each { |x, y| polygon << OpenStudio::Point3d.new(x, y, 0) }
    space = OpenStudio::Model::Space.fromFloorPrint(polygon, 3.0, model).get
    zone = OpenStudio::Model::ThermalZone.new(model)
    space.setThermalZone(zone)

    std.model_add_evap_cooler(model, [zone])

    air_loop = model.getAirLoopHVACs.first
    supply_temp_c = OpenStudio.convert(70.0, 'F', 'C').get
    assert_in_delta(supply_temp_c, air_loop.sizingSystem.centralCoolingDesignSupplyAirTemperature, 0.01)
    assert_equal('SupplyAirTemperature', zone.sizingZone.zoneCoolingDesignSupplyAirTemperatureInputMethod)
    assert_in_delta(supply_temp_c, zone.sizingZone.zoneCoolingDesignSupplyAirTemperature, 0.01)

    # the cooler cannot be asked for air colder than the zone was sized on
    setpoint_manager = model.getSetpointManagerFollowOutdoorAirTemperatures.first
    assert_operator(setpoint_manager.minimumSetpointTemperature, :>=, zone.sizingZone.zoneCoolingDesignSupplyAirTemperature - 0.01)
  end
end
