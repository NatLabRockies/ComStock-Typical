require_relative '../../../helpers/minitest_helper'

# Integration test: an air system entry built once per zone of a zone group, on the two story
# office, in a one week EnergyPlus run. Every zone has a rooftop unit of its own, sized for it and
# controlled from it, and each unit cools its zone.
#
# Runs EnergyPlus once, about ten seconds.
class TestHVACCreatorIntegrationAirSystemPerZone < Minitest::Test
  def setup
    skip_unless_simulations_enabled
  end

  def test_each_zone_is_cooled_by_its_own_system
    model = Standard.build('90.1-2013').safe_load_model("#{__dir__}/../../../os_stds_methods/models/basic_2_story_office_no_hvac_60WWR.osm")
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-5A')
    zones = model.getThermalZones.select do |zone|
      OpenstudioStandards::ThermalZone.thermal_zone_heated?(zone) && OpenstudioStandards::ThermalZone.thermal_zone_cooled?(zone)
    end
    zones.each { |zone| zone.additionalProperties.setFeature('zone_group', 'Office') }
    spec = {
      air_system_info: [{ name: 'RTU', zone_group: 'Office', design_info: { des_cool_sat_f: 55.0 },
                          oa_control: { controller_name: 'RTU OA', economizer: { type: 'NoEconomizer' } },
                          supply_components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'RTU DX' },
                                              { obj_type: 'CoilHeatingGas', name: 'RTU Furnace' },
                                              { obj_type: 'FanConstantVolume', name: 'RTU Fan', pressure_rise_inh2o: 1.5 }],
                          controls: [{ spm_type: 'SingleZoneReheat', control_zone_name: { zone_group: 'Office' } }] }],
      zone_info: [{ zone_group: 'Office', air_loop_name: 'RTU',
                    air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat', name: 'Diffuser' } }]
    }
    OpenstudioStandards::HVAC.apply_hvac(model, spec, strict: true)
    assert_equal(zones.size, model.getAirLoopHVACs.size)

    period = model.getRunPeriod
    period.setBeginMonth(7)
    period.setBeginDayOfMonth(8)
    period.setEndMonth(7)
    period.setEndDayOfMonth(14)
    ['Cooling Coil Total Cooling Rate', 'Zone Mean Air Temperature'].each do |name|
      OpenStudio::Model::OutputVariable.new(name, model).setReportingFrequency('Hourly')
    end

    run_dir = "#{__dir__}/output/integration_air_system_per_zone"
    FileUtils.rm_rf(run_dir)
    assert(Standard.build('90.1-2013').model_run_simulation_and_log_errors(model, run_dir), 'the run failed')
    sql = OpenstudioStandards::SqlFile.sql_file_safe_load("#{run_dir}/run/eplusout.sql")
    period_name = sql.availableEnvPeriods.first
    zones.each do |zone|
      cooling = sql.timeSeries(period_name, 'Hourly', 'Cooling Coil Total Cooling Rate', "RTU DX - #{zone.nameString}".upcase)
      assert(cooling.is_initialized, "no cooling coil of its own for #{zone.nameString}")
      assert_operator(cooling.get.values.to_a.max, :>, 500.0, "#{zone.nameString}: its unit does not cool")
      temperature = sql.timeSeries(period_name, 'Hourly', 'Zone Mean Air Temperature', zone.nameString.upcase).get.values.to_a
      assert_operator(temperature.max, :<, 28.0, "#{zone.nameString} is not held")
    end
    sql.close
  end
end
