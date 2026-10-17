require_relative '../../../helpers/minitest_helper'

class TestHVACHeatExchangerAirToAir < Minitest::Test
  def setup
    @hvac = OpenstudioStandards::HVAC
  end

  def test_create_hx_air_to_air_sensible_and_latent
    model = OpenStudio::Model::Model.new

    hx = @hvac.build_component(model, obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'ERV HX', hx_type: 'Rotary',
                                      economizer_lockout: false, sa_temp_ctrl: false,
                                      frost_control_type: 'ExhaustOnly').to_HeatExchangerAirToAirSensibleAndLatent.get
    assert(hx.is_a?(OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent), 'Expected hx to be a HeatExchangerAirToAirSensibleAndLatent object')
    assert_equal('ERV HX', hx.name.to_s, "Expected hx name to be 'ERV HX'")
    assert_equal('Rotary', hx.heatExchangerType.to_s, "'Expected hx type to be 'Rotary'")
    assert_equal(false, hx.economizerLockout, 'Expected hx economizer lockout to be false')
    assert_equal(false, hx.supplyAirOutletTemperatureControl, 'Expected hx supply air outlet temperature control to be false')
    assert_equal('ExhaustOnly', hx.frostControlType.to_s, "Expected hx frost control type to be 'ExhaustOnly'")
  end
end
