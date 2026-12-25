require_relative '../../../helpers/minitest_helper'

# The VAV heat and cool air terminals, with and without reheat: their damper opens from the minimum
# for heating as it does for cooling. Both were in the schema's list of terminal types and refused by
# the builder.
class TestHVACCreatorHeatAndCoolTerminals < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    OpenStudio::Model::ThermalZone.new(@model).setName('Zone 1')
    @hvac = OpenstudioStandards::HVAC
  end

  def build(terminal, strict: true, **sections)
    spec = { schedules: [{ name: 'Turndown', value: 0.8, type_limits: 'Fraction' }],
             air_system_info: [{ name: 'RTU', supply_components: [{ obj_type: 'FanVariableVolume', name: 'RTU Fan' }],
                                 controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }],
             zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'RTU', air_terminal_info: terminal }] }.merge(sections)
    @hvac.apply_hvac(@model, spec, strict: strict)
  end

  def test_no_reheat_terminal
    build({ air_terminal_type: 'AirTerminalSingleDuctVAVHeatAndCoolNoReheat', name: 'Zone 1 Terminal', schedule_name: 'Turndown', max_airflow_cfm: 1000.0,
            vav: { min_flow_frac: 0.4, min_turndown_schedule: 'Turndown' } })
    terminal = @model.getAirTerminalSingleDuctVAVHeatAndCoolNoReheatByName('Zone 1 Terminal').get
    assert_equal('RTU', terminal.airLoopHVAC.get.name.get)
    assert_in_delta(0.4, terminal.zoneMinimumAirFlowFraction, 1e-9)
    assert_in_delta(OpenStudio.convert(1000.0, 'cfm', 'm^3/s').get, terminal.maximumAirFlowRate.get, 1e-6)
    assert_equal('Turndown', terminal.minimumAirFlowTurndownSchedule.get.name.get)
    assert_equal('Turndown', terminal.availabilitySchedule.get.name.get)
  end

  def test_reheat_terminal_with_a_hot_water_coil
    build({ air_terminal_type: 'AirTerminalSingleDuctVAVHeatAndCoolReheat', name: 'Zone 1 Terminal', vav: { min_flow_frac: 0.3, max_reheat_air_temp_f: 104.0 },
            reheat: { coil_info: { obj_type: 'CoilHeatingWater', name: 'Reheat Coil', plant_loop_name: 'HW' }, max_hw_flow_gpm: 2.0 } },
          plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' }, supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler' }]],
                              controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] }])
    terminal = @model.getAirTerminalSingleDuctVAVHeatAndCoolReheatByName('Zone 1 Terminal').get
    assert_in_delta(40.0, terminal.maximumReheatAirTemperature, 1e-6)
    assert_in_delta(OpenStudio.convert(2.0, 'gal/min', 'm^3/s').get, terminal.maximumHotWaterorSteamFlowRate.get, 1e-9)
    assert_equal('Reheat Coil', terminal.reheatCoil.name.get)
    assert_equal('HW', terminal.reheatCoil.to_CoilHeatingWater.get.plantLoop.get.name.get)
  end

  def test_a_field_the_terminal_does_not_have_is_refused
    type = 'AirTerminalSingleDuctVAVHeatAndCoolNoReheat'
    error = assert_raises(ArgumentError) { build({ air_terminal_type: type, vav: { max_reheat_air_temp_f: 104.0 } }) }
    assert_match(/zone_info\[0\]\.air_terminal_info: .*has no reheat/, error.message)
    error = assert_raises(ArgumentError) { build({ air_terminal_type: type, vav: { damper_action: 'Reverse' } }) }
    assert_match(/zone_info\[0\]\.air_terminal_info\.vav/, error.message)
  end

  # EnergyPlus input carries the terminal as stated.
  def test_the_terminals_reach_the_energyplus_input
    build({ air_terminal_type: 'AirTerminalSingleDuctVAVHeatAndCoolNoReheat', name: 'Zone 1 Terminal', vav: { min_flow_frac: 0.4 } })
    space = OpenStudio::Model::Space.new(@model)
    space.setThermalZone(@model.getThermalZoneByName('Zone 1').get)
    zone_thermostat = OpenStudio::Model::ThermostatSetpointDualSetpoint.new(@model)
    @model.getThermalZoneByName('Zone 1').get.setThermostatSetpointDualSetpoint(zone_thermostat)
    idf = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    terminals = idf.getObjectsByType('AirTerminal:SingleDuct:VAV:HeatAndCool:NoReheat'.to_IddObjectType)
    assert_equal(1, terminals.size)
    assert_equal('Zone 1 Terminal', terminals.first.name.get)
  end
end
