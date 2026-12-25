require_relative '../../../helpers/minitest_helper'

# Integration test: which source of a plant loop carries its load, in a two day EnergyPlus run of a
# loop with two sources under a stated load.
#
# - A boiler and a chiller with hours of their own (schedule_name), as a district source has.
# - A boiler and a chiller that are installed and never run (present_but_off).
# - Sources staged by the load on the loop and by the outdoor air (operation_schemes).
#
# Each is built by a program or a scheme that EnergyPlus may or may not obey, and only a run shows
# which: see test_integration_source_schedule.rb for the ways a program can be in the model and do
# nothing.
#
# Runs EnergyPlus six times, a few seconds each.
class TestHVACCreatorIntegrationPlantDispatch < Minitest::Test
  LOAD_W = 40_000.0
  FLOW_M3S = 0.002
  EVERY_DAY = { start: 6, end: 18 }.freeze
  # hours of the day by their end, 1 to 24, that lie in 6 to 18
  ON_HOURS = (7..18).freeze
  HOURS = { weekday: EVERY_DAY, saturday: EVERY_DAY, sunday: EVERY_DAY }.freeze

  BOILER = { obj_type: 'BoilerHotWater', capacity_w: 100_000.0 }.freeze
  CHILLER = { obj_type: 'ChillerElectricEIR', condenser_type: 'AirCooled', capacity_w: 100_000.0 }.freeze

  def setup
    skip_unless_simulations_enabled
  end

  def test_boiler_with_hours_passes_its_load_to_the_next_boiler
    hours = simulate('boiler_hours', 'heating',
                     [BOILER.merge(name: 'First', schedule_name: 'Hours'), BOILER.merge(name: 'Second')],
                     schedules: [{ name: 'Hours', type_limits: 'OnOff', hours: HOURS }])
    hours.each_with_index do |hour, index|
      on, off = ON_HOURS.cover?(index + 1) ? %i[first second] : %i[second first]
      assert_carries(hour, on, off, LOAD_W, index)
    end
  end

  def test_chiller_with_hours_passes_its_load_to_the_next_chiller
    hours = simulate('chiller_hours', 'cooling',
                     [CHILLER.merge(name: 'First', schedule_name: 'Hours'), CHILLER.merge(name: 'Second')],
                     schedules: [{ name: 'Hours', type_limits: 'OnOff', hours: HOURS }])
    hours.each_with_index do |hour, index|
      on, off = ON_HOURS.cover?(index + 1) ? %i[first second] : %i[second first]
      assert_carries(hour, on, off, LOAD_W, index)
    end
  end

  def test_boiler_that_is_present_but_off_never_runs
    hours = simulate('boiler_off', 'heating', [BOILER.merge(name: 'First', present_but_off: true), BOILER.merge(name: 'Second')])
    hours.each_with_index { |hour, index| assert_carries(hour, :second, :first, LOAD_W, index) }
  end

  def test_chiller_that_is_present_but_off_never_runs
    hours = simulate('chiller_off', 'cooling', [CHILLER.merge(name: 'First', present_but_off: true), CHILLER.merge(name: 'Second')])
    hours.each_with_index { |hour, index| assert_carries(hour, :second, :first, LOAD_W, index) }
  end

  # 20 kW at night and 60 kW by day, on a loop that offers the first chiller up to 40 kW and the
  # second alone above it
  def test_load_ranges_stage_the_chillers
    schemes = [{ type: 'cooling_load', ranges: [{ upper_limit_w: 40_000.0, equipment: ['First'] }, { equipment: ['Second'] }] }]
    hours = simulate('load_ranges', 'cooling', [CHILLER.merge(name: 'First'), CHILLER.merge(name: 'Second')],
                     schedules: [{ name: 'Load', hours: HOURS, value: -60_000.0, off_value: -20_000.0 }],
                     load_schedule: 'Load', loop: { operation_schemes: schemes })
    hours.each_with_index do |hour, index|
      # the hour the load steps in is shared between the two
      next if [ON_HOURS.first, ON_HOURS.last + 1].include?(index + 1)

      if ON_HOURS.cover?(index + 1)
        assert_carries(hour, :second, :first, 60_000.0, index)
      else
        assert_carries(hour, :first, :second, 20_000.0, index)
      end
    end
  end

  # the first boiler below an outdoor air temperature the two days cross, the second above it
  def test_outdoor_air_ranges_pick_the_boiler
    limit_c = 24.0
    schemes = [{ type: 'outdoor_dry_bulb', ranges: [{ upper_limit_c: limit_c, equipment: ['First'] }, { equipment: ['Second'] }] }]
    hours = simulate('outdoor_air_ranges', 'heating', [BOILER.merge(name: 'First'), BOILER.merge(name: 'Second')],
                     loop: { operation_schemes: schemes })
    below = hours.select { |hour| hour[:outdoor_c] < limit_c - 0.5 }
    above = hours.select { |hour| hour[:outdoor_c] > limit_c + 0.5 }
    assert_operator(below.size, :>=, 3, 'the run has too few hours below the limit to show anything')
    assert_operator(above.size, :>=, 3, 'the run has too few hours above the limit to show anything')
    below.each { |hour| assert_carries(hour, :first, :second, LOAD_W, hour[:outdoor_c]) }
    above.each { |hour| assert_carries(hour, :second, :first, LOAD_W, hour[:outdoor_c]) }
  end

  # one source carries the load, the other carries none, and the loop holds its setpoint
  def assert_carries(hour, on, off, load_w, at)
    label = "#{at}: #{hour}"
    assert_in_delta(load_w, hour[on], 0.05 * load_w, label)
    assert_in_delta(0.0, hour[off], 1.0, label)
    assert_in_delta(hour[:setpoint_c], hour[:supply_c], 0.3, label)
  end

  # Build the loop from a creator spec, put the load on it, run two days and read the second.
  #
  # @return [Array<Hash>] the 24 hours of the second day: the rates of the first and the second
  #   source (W), the loop's supply and setpoint temperature and the outdoor air temperature (C)
  def simulate(name, kind, sources, schedules: [], load_schedule: nil, loop: {})
    cooling = kind == 'cooling'
    setpoint_c = cooling ? 6.7 : 60.0
    loop_spec = { name: 'Loop', design_info: { loop_type: cooling ? 'Cooling' : 'Heating', supply_temp_c: setpoint_c, temp_delta_k: cooling ? 5.6 : 11.0 },
                  load_distribution_scheme: 'SequentialLoad',
                  supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'Pump', pump_flow_m3s: FLOW_M3S }],
                  supply_branches: sources.map { |source| [source] },
                  controls: [{ spm_type: 'Scheduled', spm_temp_c: setpoint_c }] }.merge(loop)
    model = OpenStudio::Model::Model.new
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-4A')
    OpenstudioStandards::HVAC.apply_hvac(model, { schedules: schedules, plant_loop_info: [loop_spec] }, strict: true)
    add_load(model, cooling ? -LOAD_W : LOAD_W, load_schedule)
    two_days_without_sizing(model)
    rate = cooling ? 'Chiller Evaporator Cooling Rate' : 'Boiler Heating Rate'
    variables = { first: [rate, 'First'], second: [rate, 'Second'], supply_c: ['Plant Supply Side Outlet Temperature', 'Loop'],
                  outdoor_c: ['Site Outdoor Air Drybulb Temperature', 'Environment'] }
    variables.each_value do |variable_name, key|
      variable = OpenStudio::Model::OutputVariable.new(variable_name, model)
      variable.setKeyValue(key)
      variable.setReportingFrequency('Hourly')
    end

    run_dir = "#{__dir__}/output/integration_plant_dispatch/#{name}"
    FileUtils.rm_rf(run_dir)
    assert(Standard.build('90.1-2013').model_run_simulation_and_log_errors(model, run_dir), "#{name} run failed")
    sql = OpenstudioStandards::SqlFile.sql_file_safe_load("#{run_dir}/run/eplusout.sql")
    period = sql.availableEnvPeriods.first
    series = variables.transform_values do |variable_name, key|
      # EnergyPlus reports an object's name in capitals, and the site as it is
      values = sql.timeSeries(period, 'Hourly', variable_name, key == 'Environment' ? key : key.upcase)
      assert(values.is_initialized, "no hourly '#{variable_name}' for '#{key}'")
      values.get.values.to_a
    end
    sql.close
    (24...48).map { |index| series.transform_values { |values| values[index] }.merge(setpoint_c: setpoint_c) }
  end

  # the loop and its sources are hard sized, so the run needs no sizing period
  def add_load(model, load_w, load_schedule)
    loop = model.getPlantLoopByName('Loop').get
    loop.setMaximumLoopFlowRate(FLOW_M3S)
    model.getChillerElectricEIRs.each { |chiller| chiller.setReferenceChilledWaterFlowRate(FLOW_M3S) }
    model.getBoilerHotWaters.each { |boiler| boiler.setDesignWaterFlowRate(FLOW_M3S) }
    load = OpenStudio::Model::LoadProfilePlant.new(model)
    schedule = load_schedule && model.getScheduleByName(load_schedule).get
    if schedule.nil?
      schedule = OpenStudio::Model::ScheduleConstant.new(model)
      schedule.setValue(load_w)
    end
    load.setLoadSchedule(schedule)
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
