require_relative '../../../helpers/minitest_helper'
require_relative '../../../helpers/hvac_system_test_helper'

# Integration tests: the chilled beam terminal, the inlet-side mixer terminal, and the radiant slab
# control strategies, each built from a creator spec via apply_hvac on a two-story office and run
# through a sizing run and a full annual EnergyPlus simulation. Building and forward-translating
# these is covered by the unit tests; this proves EnergyPlus accepts and runs them.
#
# Runs EnergyPlus and takes a few minutes per test on first run; results are cached and reused.
class TestHVACCreatorIntegrationAnnualBeamMixerRadiant < Minitest::Test
  def setup
    skip_unless_simulations_enabled
  end

  # Build the office with a spec's systems, simulate it (or reuse cached results), and return the
  # model with its results loaded.
  def simulate(name)
    output_dir = "#{__dir__}/output/#{name}"
    FileUtils.mkdir_p(output_dir)
    standard = Standard.build('90.1-2013')
    model = standard.safe_load_model("#{__dir__}/../../../os_stds_methods/models/basic_2_story_office_no_hvac_60WWR.osm")
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-4A')
    zones = model.getThermalZones.select do |zone|
      OpenstudioStandards::ThermalZone.thermal_zone_heated?(zone) && OpenstudioStandards::ThermalZone.thermal_zone_cooled?(zone)
    end
    context = OpenstudioStandards::HVAC.apply_hvac(model, yield(zones.map { |zone| zone.name.get }), strict: true)
    assert_empty(context.unread_keys)
    if rerun_simulations? || !File.exist?("#{output_dir}/AR/run/eplusout.sql")
      assert(standard.model_run_sizing_run(model, "#{output_dir}/SR"), 'sizing run failed')
      assert(standard.model_run_simulation_and_log_errors(model, "#{output_dir}/AR"), 'annual run failed')
    end
    model.setSqlFile(OpenstudioStandards::SqlFile.sql_file_safe_load("#{output_dir}/AR/run/eplusout.sql"))
    refute_nil(OpenstudioStandards::SqlFile.model_get_annual_occupied_unmet_hours(model), 'annual simulation did not produce results')
    total_energy = model.sqlFile.get.totalSiteEnergy
    assert(total_energy.is_initialized && total_energy.get > 0.0, 'model used no site energy')
    severe = File.readlines("#{output_dir}/AR/run/eplusout.err").grep(/\*\* Severe  \*\*/)
    assert_empty(severe, "EnergyPlus reported severe errors:\n#{severe.first(5).join}")
    model
  end

  # A district chilled water loop and a boiler hot water loop at the given supply temperatures (F).
  def plant_loops(chilled_water_f, hot_water_f)
    [{ name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: chilled_water_f },
       supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CHW Pump', pump_head_fth2o: 60.0 }],
       supply_branches: [[{ obj_type: 'DistrictCooling', name: 'District Cooling' }]],
       controls: [{ spm_type: 'Scheduled', spm_temp_f: chilled_water_f }] },
     { name: 'HW Loop', design_info: { loop_type: 'Heating', supply_temp_f: hot_water_f },
       supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'HW Pump', pump_head_fth2o: 60.0 }],
       supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', eff: 0.9 }]],
       controls: [{ spm_type: 'Scheduled', spm_temp_f: hot_water_f }] }]
  end

  # A dedicated outdoor air system supplying tempered ventilation air.
  def doas
    { name: 'DOAS',
      design_info: { des_cool_sat_f: 55.0, des_heat_sat_f: 60.0, all_outdoor_air: true },
      oa_control: { ventilation: { min_oa_frac_sch_name: 'AlwaysOn' } },
      supply_components: [
        { obj_type: 'CoilHeatingGas', name: 'DOAS Heating', eff_percent: 80.0 },
        { obj_type: 'CoilCoolingDXSingleSpeed', name: 'DOAS Cooling', rated_cop: 3.5 },
        { obj_type: 'FanConstantVolume', name: 'DOAS Fan', pressure_rise_inh2o: 3.0 }
      ],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 65.0 }] }
  end

  def radiant_spec(zone_names, radiant)
    { plant_loop_info: plant_loops(55.0, 120.0), air_system_info: [doas],
      zone_info: zone_names.map do |zone_name|
        { zone_name: zone_name, air_loop_name: 'DOAS',
          air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat', name: "#{zone_name} Diffuser" },
          zone_equipment: [{ obj_type: 'ZoneHVACLowTempRadiantVarFlow', name: "#{zone_name} Radiant", hot_water_loop_name: 'HW Loop',
                             chilled_water_loop_name: 'CHW Loop', radiant_type: 'floor' }.merge(radiant)] }
      end }
  end

  # A dedicated outdoor air system feeding packaged terminal air conditioners through inlet-side
  # mixers.
  def test_inlet_side_mixers_feeding_packaged_units_run_an_annual_simulation
    model = simulate('integration_annual_inlet_mixer') do |zone_names|
      { air_system_info: [doas],
        zone_info: zone_names.map do |zone_name|
          { zone_name: zone_name, air_loop_name: 'DOAS',
            air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctInletSideMixer', name: "#{zone_name} Mixer" },
            zone_equipment: [{ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: "#{zone_name} PTAC", no_ventilation: true }] }
        end }
    end
    mixers = model.getAirTerminalSingleDuctInletSideMixers
    refute_empty(mixers)
    fed = model.getZoneHVACPackagedTerminalAirConditioners.count do |unit|
      mixers.any? { |mixer| mixer.outletModelObject.get.handle == unit.inletNode.get.handle }
    end
    assert_equal(mixers.size, fed)
  end

  # Active chilled beams on a dedicated outdoor air system, with electric baseboards for heating.
  def test_chilled_beams_run_an_annual_simulation
    model = simulate('integration_annual_chilled_beam') do |zone_names|
      { plant_loop_info: [plant_loops(57.0, 140.0).first], air_system_info: [doas],
        zone_info: zone_names.map do |zone_name|
          { zone_name: zone_name, air_loop_name: 'DOAS',
            air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeChilledBeam', name: "#{zone_name} Beam",
                                 chilled_beam: { chilled_water_loop_name: 'CHW Loop', beam_type: 'Active', ewt_f: 57.0, lwt_f: 61.0 } },
            zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: "#{zone_name} Baseboard" }] }
        end }
    end
    refute_empty(model.getAirTerminalSingleDuctConstantVolumeCooledBeams)
  end

  # The proportional slab control (energy management system programs), on a carpeted slab that is
  # charged overnight.
  def test_radiant_proportional_control_runs_an_annual_simulation
    model = simulate('integration_annual_radiant_proportional') do |zone_names|
      radiant_spec(zone_names, { control_strategy: 'proportional_control', occupied_percentage_threshold: 0.1, proportional_gain: 0.3,
                                 switch_over_time_hr: 24.0, include_carpet: true, carpet_thickness_in: 0.25,
                                 radiant_availability_type: 'precool' })
    end
    refute_empty(model.getEnergyManagementSystemPrograms)
    assert(model.getConstructionWithInternalSources.any? { |construction| construction.name.get.include?('Carpet') })
  end

  # The slab setpoint following the rolling mean outdoor temperature, with an afternoon lockout.
  def test_radiant_outdoor_air_control_runs_an_annual_simulation
    model = simulate('integration_annual_radiant_outdoor_air') do |zone_names|
      radiant_spec(zone_names, { control_strategy: 'oa_based_control', radiant_lockout: true, radiant_lockout_start_time: 14.0,
                                 radiant_lockout_end_time: 20.0,
                                 slab_setpoint_reset: { setpoint_at_oat_low_f: 73.0, oat_low_f: 65.0, setpoint_at_oat_high_f: 68.0, oat_high_f: 80.0 } })
    end
    assert(model.getScheduleByName('Sch_Radiant_SlabSetP_Based_On_Rolling_Mean_OAT').is_initialized)
  end
end
