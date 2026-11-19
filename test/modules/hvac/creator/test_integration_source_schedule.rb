require_relative '../../../helpers/minitest_helper'

# Integration test: a district source with hours of its own, listed before a second source on a
# loop under a constant load, in a two day EnergyPlus run. While the district source's schedule is 0
# the second source carries the load and the loop holds its setpoint; while it is on the district
# source carries it.
#
# This is the only test that shows the program does what its key says. Three other ways to state
# the same thing build without complaint and fail in the run: a program called before the HVAC
# iteration loop (the source runs at all hours), a program that sets 1 for on (the source never
# runs), and a capacity fraction schedule (the loop leaves its setpoint by 10 K).
#
# Runs EnergyPlus twice, a few seconds each.
class TestHVACCreatorIntegrationSourceSchedule < Minitest::Test
  LOAD_W = 40_000.0
  FLOW_M3S = 0.002
  # the district source is available from 6 to 18; hours of the day by their end, 1 to 24
  ON_HOURS = (7..18).freeze

  def setup
    skip_unless_simulations_enabled
  end

  def test_district_cooling_off_schedule_passes_its_load_to_the_chiller
    hours = simulate('cooling', 'DistrictCooling', { obj_type: 'ChillerElectricEIR', name: 'Second Source', condenser_type: 'AirCooled', capacity_w: 100_000.0 },
                     'District Cooling Water Rate', 'Chiller Evaporator Cooling Rate', 6.7)
    assert_sources_take_turns(hours, 6.7)
  end

  def test_district_heating_off_schedule_passes_its_load_to_the_boiler
    hours = simulate('heating', 'DistrictHeatingWater', { obj_type: 'BoilerHotWater', name: 'Second Source', capacity_w: 100_000.0 },
                     'District Heating Water Rate', 'Boiler Heating Rate', 60.0)
    assert_sources_take_turns(hours, 60.0)
  end

  # @param hours [Array<Hash>] the 24 hours of the second day: district and second source rates (W), loop supply temperature (C)
  # @param setpoint_c [Float] the loop setpoint
  def assert_sources_take_turns(hours, setpoint_c)
    assert_equal(24, hours.size)
    hours.each_with_index do |hour, index|
      on, off = ON_HOURS.cover?(index + 1) ? %i[district second] : %i[second district]
      label = "hour ending #{index + 1}: #{hour}"
      assert_in_delta(LOAD_W, hour[on], 0.05 * LOAD_W, label)
      assert_in_delta(0.0, hour[off], 1.0, label)
      assert_in_delta(setpoint_c, hour[:supply_c], 0.2, label)
    end
  end

  # Build the loop from a creator spec, put a constant load on it, run two days and read the second.
  def simulate(kind, district_type, second_source, district_rate, second_rate, setpoint_c)
    cooling = kind == 'cooling'
    every_day = { start: 6, end: 18 }
    spec = {
      schedules: [{ name: 'District Hours', type_limits: 'OnOff', hours: { weekday: every_day, saturday: every_day, sunday: every_day } }],
      plant_loop_info: [
        { name: 'Loop', design_info: { loop_type: cooling ? 'Cooling' : 'Heating', supply_temp_c: setpoint_c, temp_delta_k: cooling ? 5.6 : 11.0 },
          load_distribution_scheme: 'SequentialLoad',
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'Pump', pump_flow_m3s: FLOW_M3S }],
          supply_branches: [[{ obj_type: district_type, name: 'District Source', capacity_w: 100_000.0, schedule_name: 'District Hours' }], [second_source]],
          controls: [{ spm_type: 'Scheduled', spm_temp_c: setpoint_c }] }
      ]
    }
    model = OpenStudio::Model::Model.new
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-4A')
    OpenstudioStandards::HVAC.apply_hvac(model, spec, strict: true)
    add_constant_load(model, cooling ? -LOAD_W : LOAD_W)
    two_days_without_sizing(model)
    variables = { district: [district_rate, 'District Source'], second: [second_rate, 'Second Source'], supply_c: ['Plant Supply Side Outlet Temperature', 'Loop'] }
    variables.each_value do |name, key|
      variable = OpenStudio::Model::OutputVariable.new(name, model)
      variable.setKeyValue(key)
      variable.setReportingFrequency('Hourly')
    end

    run_dir = "#{__dir__}/output/integration_source_schedule/#{kind}"
    FileUtils.rm_rf(run_dir)
    assert(Standard.build('90.1-2013').model_run_simulation_and_log_errors(model, run_dir), "#{kind} run failed")
    sql = OpenstudioStandards::SqlFile.sql_file_safe_load("#{run_dir}/run/eplusout.sql")
    period = sql.availableEnvPeriods.first
    series = variables.transform_values do |name, key|
      values = sql.timeSeries(period, 'Hourly', name, key.upcase)
      assert(values.is_initialized, "no hourly '#{name}' for '#{key}'")
      values.get.values.to_a
    end
    sql.close
    (24...48).map { |index| series.transform_values { |values| values[index] } }
  end

  # the loop and its sources are hard sized, so the run needs no sizing period
  def add_constant_load(model, load_w)
    loop = model.getPlantLoopByName('Loop').get
    loop.setMaximumLoopFlowRate(FLOW_M3S)
    model.getChillerElectricEIRs.each { |chiller| chiller.setReferenceChilledWaterFlowRate(FLOW_M3S) }
    model.getBoilerHotWaters.each { |boiler| boiler.setDesignWaterFlowRate(FLOW_M3S) }
    load = OpenStudio::Model::LoadProfilePlant.new(model)
    load_schedule = OpenStudio::Model::ScheduleConstant.new(model)
    load_schedule.setValue(load_w)
    load.setLoadSchedule(load_schedule)
    load.setPeakFlowRate(FLOW_M3S)
    flow_schedule = OpenStudio::Model::ScheduleConstant.new(model)
    flow_schedule.setValue(1.0)
    load.setFlowRateFractionSchedule(flow_schedule)
    loop.addDemandBranchForComponent(load)
  end

  def two_days_without_sizing(model)
    control = model.getSimulationControl
    control.setRunSimulationforSizingPeriods(false)
    control.setDoZoneSizingCalculation(false)
    control.setDoSystemSizingCalculation(false)
    control.setDoPlantSizingCalculation(false)
    period = model.getRunPeriod
    period.setBeginMonth(7)
    period.setBeginDayOfMonth(1)
    period.setEndMonth(7)
    period.setEndDayOfMonth(2)
    model.getTimestep.setNumberOfTimestepsPerHour(4)
  end
end
