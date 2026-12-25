require_relative '../../../helpers/minitest_helper'
require_relative '../../../helpers/hvac_system_test_helper'

# Integration test: build a cycling split AC per zone with the split AC composer, then run a sizing
# run and a full annual EnergyPlus simulation. The cycling system holds its FanOnOff and coils in a
# unitary system, a layout the legacy method never built (its fan was refused by the air loop and
# left off it), so this proves the layout simulates, conditions the zones, and runs its fan.
#
# Runs EnergyPlus and takes a few minutes on first run; results are cached and reused.
class TestHVACCreatorIntegrationAnnualSplitAc < Minitest::Test
  def setup
    skip_unless_simulations_enabled
  end

  def test_cycling_split_ac_runs_annual_simulation
    output_dir = "#{__dir__}/output/integration_annual_split_ac"
    FileUtils.mkdir_p(output_dir)
    standard = Standard.build('90.1-2013')

    # always build the model (fast) so the built system is checkable; run EnergyPlus only when the
    # annual results are not already cached.
    model = build_model(standard)
    unitaries = model.getAirLoopHVACUnitarySystems
    refute_empty(unitaries, 'the cycling split AC should build a unitary system')
    assert(unitaries.all? { |unitary| unitary.supplyFan.is_initialized && unitary.airLoopHVAC.is_initialized },
           'every unitary system should hold its fan and sit on an air loop')

    if rerun_simulations? || !File.exist?("#{output_dir}/AR/run/eplusout.sql")
      assert(standard.model_run_sizing_run(model, "#{output_dir}/SR"), 'sizing run failed')
      assert(standard.model_run_simulation_and_log_errors(model, "#{output_dir}/AR"), 'annual run failed')
    end
    model.setSqlFile(OpenstudioStandards::SqlFile.sql_file_safe_load("#{output_dir}/AR/run/eplusout.sql"))

    unmet_heating = OpenstudioStandards::SqlFile.model_get_annual_occupied_unmet_heating_hours(model)
    unmet_cooling = OpenstudioStandards::SqlFile.model_get_annual_occupied_unmet_cooling_hours(model)
    refute_nil(unmet_heating, 'annual simulation did not produce results')
    assert(unmet_heating <= 300.0, "too many unmet heating hours: #{unmet_heating}")
    assert(unmet_cooling <= 300.0, "too many unmet cooling hours: #{unmet_cooling}")

    sql = model.sqlFile.get
    assert(sql.totalSiteEnergy.is_initialized && sql.totalSiteEnergy.get > 0.0, 'model used no site energy')
    # the point of the unitary system: the supply fan is in the simulation
    assert(sql.electricityFans.is_initialized && sql.electricityFans.get > 0.0, 'the supply fans used no electricity')
    assert(sql.electricityCooling.is_initialized && sql.electricityCooling.get > 0.0, 'the DX cooling used no electricity')
  end

  def build_model(standard)
    model_path = "#{__dir__}/../../../os_stds_methods/models/basic_2_story_office_no_hvac_60WWR.osm"
    model = standard.safe_load_model(model_path)
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-4A')
    zones = model.getThermalZones.select do |zone|
      OpenstudioStandards::ThermalZone.thermal_zone_heated?(zone) && OpenstudioStandards::ThermalZone.thermal_zone_cooled?(zone)
    end
    # one system per zone: the unitary system is controlled from a single thermostat
    zones.each { |zone| OpenstudioStandards::HVAC.model_add_split_ac(model, [zone]) }
    model
  end
end
