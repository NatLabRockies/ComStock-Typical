require_relative '../../../helpers/minitest_helper'

# Keys the schema declared and no builder read. They now
# reach the model, and the ones with nothing to set are out of the schema. A key the object cannot
# take as given is refused by name instead of being dropped.
class TestHVACCreatorEquipmentKeysTakeEffect < Minitest::Test
  SCHEMA_PATH = File.expand_path('../../../../lib/openstudio-standards/hvac/hvac_creator_schema.json', __dir__)

  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @hvac = OpenstudioStandards::HVAC
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @zone = zone('Zone 1')
    @defs = JSON.parse(File.read(SCHEMA_PATH))['$defs']
  end

  def zone(name)
    zone = OpenStudio::Model::ThermalZone.new(@model)
    zone.setName(name)
    zone
  end

  def plant_loop(name)
    loop = OpenStudio::Model::PlantLoop.new(@model)
    loop.setName(name)
    loop
  end

  def schedule(name, value = 1.0)
    OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, value, name: name, schedule_type_limit: 'Fractional')
  end

  # A value that OpenStudio returns as a plain number on some objects and as an optional on others.
  def value(result)
    result.respond_to?(:is_initialized) ? result.get : result
  end

  def build(spec)
    @factory.build(spec, @ctx)
  end

  # Build a zone on an air loop with the given terminal, and return the terminal.
  def terminal(info, zone_name: 'Zone 1')
    unless @model.getAirLoopHVACByName('AHU').is_initialized
      @hvac::AirLoopBuilder.build({ name: 'AHU', supply_components: [{ obj_type: 'FanVariableVolume', name: 'SF' }],
                                    controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }, @ctx)
    end
    @hvac::ZoneBuilder.build({ zone_name: zone_name, air_loop_name: 'AHU', air_terminal_info: info }, @ctx)
    @model.getThermalZoneByName(zone_name).get.airLoopHVACTerminal.get
  end

  def vav_reheat(extra = {}, coil = { obj_type: 'CoilHeatingElectric', name: 'RH' })
    terminal({ air_terminal_type: 'AirTerminalSingleDuctVAVReheat', reheat: { coil_info: coil } }.merge(extra)).to_AirTerminalSingleDuctVAVReheat.get
  end

  def piu(type, extra = {}, piu = {})
    blocks = { fan_data: { obj_type: 'FanConstantVolume', name: 'PIU Fan' }, coil_data: { obj_type: 'CoilHeatingElectric', name: 'PIU Coil' } }
    terminal({ air_terminal_type: type, piu: blocks.merge(piu) }.merge(extra)).public_send("to_#{type}").get
  end

  # --- VAV terminals ---

  def test_min_airflow_is_a_fixed_minimum_air_flow_rate
    box = vav_reheat(min_airflow_m3s: 0.05)
    assert_equal('FixedFlowRate', box.zoneMinimumAirFlowInputMethod)
    assert_in_delta(0.05, value(box.fixedMinimumAirFlowRate), 1e-9)
  end

  def test_min_airflow_is_refused_with_another_minimum_flow_method
    error = assert_raises(ArgumentError) { vav_reheat(min_airflow_m3s: 0.05, vav: { min_flow_input_method: 'Constant', min_flow_frac: 0.3 }) }
    assert_match(/min_airflow is a fixed minimum air flow rate .* also gives vav.min_flow_input_method 'Constant'/, error.message)
  end

  def test_min_airflow_is_refused_on_a_terminal_without_one
    error = assert_raises(ArgumentError) { terminal({ air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat', min_airflow_m3s: 0.05 }) }
    assert_match(/AirTerminalSingleDuctConstantVolumeNoReheat' has no minimum air flow rate/, error.message)
  end

  def test_vav_minimum_flow_and_turndown_schedules
    schedule('Min Flow', 0.4)
    schedule('Turndown', 0.8)
    box = vav_reheat(vav: { min_flowfrac_schedule: 'Min Flow', min_turndown_schedule: 'Turndown' })
    assert_equal('Scheduled', box.zoneMinimumAirFlowInputMethod)
    assert_equal('Min Flow', box.minimumAirFlowFractionSchedule.get.name.get)
    assert_equal('Turndown', box.minimumAirFlowTurndownSchedule.get.name.get)
  end

  def test_vav_minimum_flow_schedule_is_refused_with_a_method_that_does_not_use_it
    schedule('Min Flow', 0.4)
    error = assert_raises(ArgumentError) { vav_reheat(vav: { min_flowfrac_schedule: 'Min Flow', min_flow_input_method: 'Constant' }) }
    assert_match(/min_flowfrac_schedule is the schedule of the Scheduled minimum air flow input method/, error.message)
  end

  def test_vav_heat_flow_is_a_fraction_of_the_maximum_air_flow
    box = vav_reheat(max_airflow_m3s: 0.5, vav: { damper_action: 'ReverseWithLimits', heat_flow_m3s: 0.2 })
    assert_in_delta(0.4, value(box.maximumFlowFractionDuringReheat), 1e-9)
  end

  def test_vav_heat_flow_needs_the_maximum_air_flow
    error = assert_raises(ArgumentError) { vav_reheat(vav: { heat_flow_m3s: 0.2 }) }
    assert_match(/vav.heat_flow is applied as a fraction of the maximum air flow: give max_airflow/, error.message)
  end

  def test_vav_heat_flow_is_refused_without_reheat_or_with_the_fraction
    error = assert_raises(ArgumentError) { terminal({ air_terminal_type: 'AirTerminalSingleDuctVAVNoReheat', max_airflow_m3s: 0.5, vav: { heat_flow_m3s: 0.2 } }) }
    assert_match(/has no reheat/, error.message)
    zone('Zone 2')
    error = assert_raises(ArgumentError) do
      terminal({ air_terminal_type: 'AirTerminalSingleDuctVAVReheat', max_airflow_m3s: 0.5, reheat: { coil_info: { obj_type: 'CoilHeatingElectric', name: 'RH 2' } },
                 vav: { heat_flow_m3s: 0.2, max_flow_frac_reheat: 0.5 } }, zone_name: 'Zone 2')
    end
    assert_match(/both give the air flow during reheat/, error.message)
  end

  # --- reheat water flow ---

  def test_reheat_water_flow_limits_on_both_reheat_terminals
    plant_loop('HW')
    water = { obj_type: 'CoilHeatingWater', name: 'RH', plant_loop_name: 'HW' }
    box = vav_reheat({ reheat: { coil_info: water, max_hw_flow_m3s: 0.002, min_hw_flow_m3s: 0.0001 } })
    assert_in_delta(0.002, value(box.maximumHotWaterOrSteamFlowRate), 1e-12)
    assert_in_delta(0.0001, value(box.minimumHotWaterOrSteamFlowRate), 1e-12)

    zone('Zone 2')
    cav = terminal({ air_terminal_type: 'AirTerminalSingleDuctConstantVolumeReheat',
                     reheat: { coil_info: water.merge(name: 'RH 2'), max_hw_flow_gpm: 10.0 } }, zone_name: 'Zone 2').to_AirTerminalSingleDuctConstantVolumeReheat.get
    assert_in_delta(OpenStudio.convert(10.0, 'gal/min', 'm^3/s').get, value(cav.maximumHotWaterorSteamFlowRate), 1e-9)
  end

  def test_reheat_water_flow_is_refused_on_a_coil_that_is_not_hot_water
    error = assert_raises(ArgumentError) { vav_reheat({ name: 'Box', reheat: { coil_info: { obj_type: 'CoilHeatingElectric', name: 'RH' }, max_hw_flow_m3s: 0.002 } }) }
    assert_match(/reheat.max_hw_flow is a hot water flow, and the reheat coil of terminal 'Box' is not a hot water coil/, error.message)
  end

  # --- fan-powered terminals ---

  def test_parallel_fan_powered_terminal_flows
    box = piu('AirTerminalSingleDuctParallelPIUReheat', {}, { max_primary_airflow_m3s: 0.4, max_secondary_airflow_m3s: 0.2, min_primary_airflow_m3s: 0.1 })
    assert_in_delta(0.4, value(box.maximumPrimaryAirFlowRate), 1e-9)
    assert_in_delta(0.2, value(box.maximumSecondaryAirFlowRate), 1e-9)
    assert_in_delta(0.25, value(box.minimumPrimaryAirFlowFraction), 1e-9, 'the minimum flow is applied as a fraction of the maximum')
  end

  def test_the_minimum_primary_fraction_takes_priority_and_divides_by_max_airflow_on_a_parallel_unit
    box = piu('AirTerminalSingleDuctParallelPIUReheat', { max_airflow_m3s: 0.4 }, { min_primary_airflow_m3s: 0.1, min_primary_airflow_frac: 0.3 })
    assert_in_delta(0.3, value(box.minimumPrimaryAirFlowFraction), 1e-9)
    zone('Zone 2')
    other = terminal({ air_terminal_type: 'AirTerminalSingleDuctParallelPIUReheat', max_airflow_m3s: 0.4,
                       piu: { fan_data: { obj_type: 'FanConstantVolume', name: 'Fan 2' }, coil_data: { obj_type: 'CoilHeatingElectric', name: 'Coil 2' },
                              min_primary_airflow_m3s: 0.1 } }, zone_name: 'Zone 2').to_AirTerminalSingleDuctParallelPIUReheat.get
    assert_in_delta(0.25, value(other.minimumPrimaryAirFlowFraction), 1e-9)
  end

  def test_series_fan_powered_terminal_flows
    box = piu('AirTerminalSingleDuctSeriesPIUReheat', { max_airflow_m3s: 0.5 }, { max_primary_airflow_m3s: 0.4, min_primary_airflow_frac: 0.2 })
    assert_in_delta(0.5, value(box.maximumAirFlowRate), 1e-9)
    assert_in_delta(0.4, value(box.maximumPrimaryAirFlowRate), 1e-9)
    assert_in_delta(0.2, value(box.minimumPrimaryAirFlowFraction), 1e-9)
  end

  def test_fan_powered_terminal_flows_the_unit_cannot_take_are_refused
    error = assert_raises(ArgumentError) { piu('AirTerminalSingleDuctSeriesPIUReheat', {}, { max_secondary_airflow_m3s: 0.2 }) }
    assert_match(/a series fan-powered terminal's fan moves all of its air/, error.message)
    zone('Zone 2')
    zone('Zone 3')
    blocks = { fan_data: { obj_type: 'FanConstantVolume', name: 'Fan 2' }, coil_data: { obj_type: 'CoilHeatingElectric', name: 'Coil 2' } }
    error = assert_raises(ArgumentError) do
      terminal({ air_terminal_type: 'AirTerminalSingleDuctParallelPIUReheat', max_airflow_m3s: 0.4, piu: blocks.merge(max_primary_airflow_m3s: 0.4) }, zone_name: 'Zone 2')
    end
    assert_match(/max_airflow and piu.max_primary_airflow both give the maximum primary air flow/, error.message)
    error = assert_raises(ArgumentError) do
      terminal({ air_terminal_type: 'AirTerminalSingleDuctSeriesPIUReheat', piu: blocks.merge(min_primary_airflow_m3s: 0.1) }, zone_name: 'Zone 3')
    end
    assert_match(/give piu.max_primary_airflow with it, or give piu.min_primary_airflow_frac/, error.message)
  end

  # --- water-to-air heat pump coils ---

  def test_water_to_air_coils_take_their_rated_flows_and_sensible_capacity
    cooling = build({ obj_type: 'CoilCoolingWaterToAirHeatPump', name: 'CC', cooling_cap_total_w: 10_000.0, cooling_cap_sens_w: 7500.0,
                      air_flow_m3s: 0.5, water_flow_m3s: 0.0006 }).to_CoilCoolingWaterToAirHeatPumpEquationFit.get
    assert_in_delta(7500.0, value(cooling.ratedSensibleCoolingCapacity), 1e-6)
    assert_in_delta(0.5, value(cooling.ratedAirFlowRate), 1e-9)
    assert_in_delta(0.0006, value(cooling.ratedWaterFlowRate), 1e-12)
    heating = build({ obj_type: 'CoilHeatingWaterToAirHeatPump', name: 'HC', air_flow_cfm: 1000.0, water_flow_gpm: 9.0 }).to_CoilHeatingWaterToAirHeatPumpEquationFit.get
    assert_in_delta(OpenStudio.convert(1000.0, 'cfm', 'm^3/s').get, value(heating.ratedAirFlowRate), 1e-9)
    assert_in_delta(OpenStudio.convert(9.0, 'gal/min', 'm^3/s').get, value(heating.ratedWaterFlowRate), 1e-12)
  end

  def test_water_to_air_coils_take_their_curves_and_rated_temperatures
    table = lambda do |name, variables|
      { name: name, type: 'TableLookup', independent_variables: Array.new(variables) { { values: [0.9, 1.1] } }, output_values: Array.new(2**variables) { |i| i + 1.0 } }
    end
    # a curve of the spec's curves section, and curves given in place
    @hvac::Coefficients.build_named_curve(@ctx, table.call('Shared', 4))
    cooling = build({ obj_type: 'CoilCoolingWaterToAirHeatPump', name: 'CC', curve_type: 'Default', total_cap_curve: 'Shared', sens_cap_curve: table.call('Sensible', 5), power_curve: table.call('Power', 4),
                      rated_eat_db_c: 27.0, rated_eat_wb_f: 66.2, rated_ewt_c: 24.0 }).to_CoilCoolingWaterToAirHeatPumpEquationFit.get
    assert_equal(%w[Shared Sensible Power], [cooling.totalCoolingCapacityCurve, cooling.sensibleCoolingCapacityCurve, cooling.coolingPowerConsumptionCurve].map(&:nameString))
    assert_in_delta(27.0, cooling.ratedEnteringAirDryBulbTemperature, 1e-9)
    assert_in_delta(19.0, cooling.ratedEnteringAirWetBulbTemperature, 1e-9)
    assert_in_delta(24.0, cooling.ratedEnteringWaterTemperature, 1e-9)
    heating = build({ obj_type: 'CoilHeatingWaterToAirHeatPump', name: 'HC', cap_curve: 'Shared', power_curve: table.call('Heating Power', 4), rated_eat_db_f: 68.0, rated_ewt_c: 1.0 }).to_CoilHeatingWaterToAirHeatPumpEquationFit.get
    assert_equal(['Shared', 'Heating Power'], [heating.heatingCapacityCurve, heating.heatingPowerConsumptionCurve].map(&:nameString))
    assert_equal(cooling.totalCoolingCapacityCurve, heating.heatingCapacityCurve)
    assert_in_delta(20.0, heating.ratedEnteringAirDryBulbTemperature, 1e-9)
    assert_in_delta(1.0, heating.ratedEnteringWaterTemperature, 1e-9)
    # what the spec leaves out stays
    defaults = OpenStudio::Model::CoilCoolingWaterToAirHeatPumpEquationFit.new(@model)
    bare = build({ obj_type: 'CoilCoolingWaterToAirHeatPump', name: 'Bare' }).to_CoilCoolingWaterToAirHeatPumpEquationFit.get
    assert_in_delta(defaults.ratedEnteringWaterTemperature, bare.ratedEnteringWaterTemperature, 1e-9)
    assert_equal(defaults.totalCoolingCapacityCurve.iddObjectType, bare.totalCoolingCapacityCurve.iddObjectType)
    # a curve of the wrong number of variables is refused by its key
    error = assert_raises(ArgumentError) { build({ obj_type: 'CoilCoolingWaterToAirHeatPump', name: 'Wrong', sens_cap_curve: { type: 'Linear', coefficients: [1.0, 0.0] } }) }
    assert_match(/sens_cap_curve|setSensibleCoolingCapacityCurve/, error.message)
  end

  # --- DX coils ---

  def test_multi_speed_dx_stages_take_fan_power_and_latent_degradation
    stage = { capacity_w: 10_000.0, cop: 3.5, evap_fan_power_2017_w_per_m3s: 700.0, condensate_begin_s: 1000.0, init_moisture_ratio: 1.5, latent_time_constant_s: 45.0 }
    cooling = build({ obj_type: 'CoilCoolingDXMultiSpeed', name: 'CC', stages: [stage] }).to_CoilCoolingDXMultiSpeed.get.stages.first
    assert_in_delta(700.0, cooling.ratedEvaporatorFanPowerPerVolumeFlowRate2017, 1e-9)
    assert_in_delta(1000.0, cooling.nominalTimeforCondensateRemovaltoBegin, 1e-9)
    assert_in_delta(1.5, cooling.ratioofInitialMoistureEvaporationRateandSteadyStateLatentCapacity, 1e-9)
    assert_in_delta(45.0, cooling.latentCapacityTimeConstant, 1e-9)
    heating = build({ obj_type: 'CoilHeatingDXMultiSpeed', name: 'HC', stages: [{ capacity_w: 9000.0, cop: 3.2, supply_fan_power_2017_w_per_m3s: 650.0 }] })
    assert_in_delta(650.0, heating.to_CoilHeatingDXMultiSpeed.get.stages.first.ratedSupplyAirFanPowerPerVolumeFlowRate2017, 1e-9)
  end

  def test_two_speed_dx_coil_takes_its_sensible_heat_ratios
    coil = build({ obj_type: 'CoilCoolingDXTwoSpeed', name: 'CC', hs_shr: 0.72, ls_shr: 0.68 }).to_CoilCoolingDXTwoSpeed.get
    assert_in_delta(0.72, value(coil.ratedHighSpeedSensibleHeatRatio), 1e-9)
    assert_in_delta(0.68, value(coil.ratedLowSpeedSensibleHeatRatio), 1e-9)
  end

  # --- plant equipment ---

  def test_plant_loop_heat_pump_takes_its_flows_and_sizing_factor
    heat_pump = build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'HP', condenser_type: 'AirSource', sizing_factor: 1.15,
                        load_flow_gpm: 100.0, source_flow_m3s: 4.0 }).to_HeatPumpPlantLoopEIRHeating.get
    assert_in_delta(1.15, heat_pump.sizingFactor, 1e-9)
    assert_in_delta(OpenStudio.convert(100.0, 'gal/min', 'm^3/s').get, value(heat_pump.loadSideReferenceFlowRate), 1e-9)
    assert_in_delta(4.0, value(heat_pump.sourceSideReferenceFlowRate), 1e-9)
  end

  def test_plant_loop_heat_pump_takes_its_curves_and_flow_mode
    curve = ->(name, first) { { name: name, type: 'Biquadratic', coefficients: [first, 0.01, 0.0, 0.02, 0.0, 0.0] } }
    %w[Heating Cooling].each do |side|
      heat_pump = build({ obj_type: "HeatPumpPlantLoopEIR#{side}", name: side, condenser_type: 'AirSource', flow_mode: 'VariableSpeedPumping',
                          cap_ft: curve.call("#{side} Cap", 0.8), eir_ft: curve.call("#{side} EIR", 1.2),
                          eir_fplr: { name: "#{side} PLR", type: 'Quadratic', coefficients: [1.25, -0.25, 0.0] } })
      heat_pump = heat_pump.public_send("to_HeatPumpPlantLoopEIR#{side}").get
      assert_equal('VariableSpeedPumping', heat_pump.flowMode)
      assert_equal("#{side} Cap", heat_pump.capacityModifierFunctionofTemperatureCurve.nameString)
      assert_equal("#{side} EIR", heat_pump.electricInputtoOutputRatioModifierFunctionofTemperatureCurve.nameString)
      assert_in_delta(1.125, heat_pump.electricInputtoOutputRatioModifierFunctionofPartLoadRatioCurve.evaluate(0.5), 1e-9)
    end
  end

  def test_heat_pump_has_components_ahead_of_its_source_side
    source = plant_loop('Source')
    pump = ->(name) { { obj_type: 'PumpVariableSpeed', name: name } }
    build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'HP 0', condenser_type: 'WaterSource', condenser_loop_name: 'Source' })
    heat_pump = build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'HP', condenser_type: 'WaterSource', condenser_loop_name: 'Source',
                        condenser_inlet_components: [pump.call('First'), pump.call('Second')] }).to_HeatPumpPlantLoopEIRHeating.get
    second = heat_pump.demandInletModelObject.get.to_Node.get.inletModelObject.get
    assert_equal('Second', second.nameString)
    first = second.to_PumpVariableSpeed.get.inletModelObject.get.to_Node.get.inletModelObject.get
    assert_equal('First', first.nameString)
    # on the branch of this heat pump, not on the loop
    assert_equal(source.demandSplitter.handle, first.to_PumpVariableSpeed.get.inletModelObject.get.to_Node.get.inletModelObject.get.handle)
    error = assert_raises(ArgumentError) do
      build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'Air', condenser_type: 'AirSource', condenser_inlet_components: [pump.call('Third')] })
    end
    assert_match(/heat pump 'Air': condenser_inlet_components needs a condenser_loop_name/, error.message)
  end

  def test_fluid_heat_exchanger_takes_its_flows_and_temperature_limit
    exchanger = build({ obj_type: 'HeatExchangerFluidToFluid', name: 'HX', min_operation_temp_f: -40.0, supply_flow_m3s: 0.02, demand_flow_gpm: 100.0 }).to_HeatExchangerFluidToFluid.get
    assert_in_delta(-40.0, value(exchanger.operationMinimumTemperatureLimit), 1e-6)
    assert_in_delta(0.02, value(exchanger.loopSupplySideDesignFlowRate), 1e-9)
    assert_in_delta(OpenStudio.convert(100.0, 'gal/min', 'm^3/s').get, value(exchanger.loopDemandSideDesignFlowRate), 1e-9)
    default = build({ obj_type: 'HeatExchangerFluidToFluid', name: 'HX 2' }).to_HeatExchangerFluidToFluid.get
    assert(default.isLoopSupplySideDesignFlowRateAutosized && default.isLoopDemandSideDesignFlowRateAutosized)
  end

  def test_variable_speed_pump_takes_its_minimum_flow
    pump = build({ obj_type: 'PumpVariableSpeed', name: 'P', pump_flow_m3s: 0.01, min_flow_m3s: 0.003 }).to_PumpVariableSpeed.get
    assert_in_delta(0.003, value(pump.minimumFlowRate), 1e-9)
    # an existing one as well
    @factory.change(pump, { obj_type: 'PumpVariableSpeed', min_flow_gpm: 10.0 }, @ctx)
    assert_in_delta(OpenStudio.convert(10.0, 'gal/min', 'm^3/s').get, value(pump.minimumFlowRate), 1e-9)
    assert_in_delta(0.01, value(pump.ratedFlowRate), 1e-9)
  end

  def test_ground_heat_exchanger_takes_the_design_of_a_borefield
    ghx = build({ obj_type: 'GroundHeatExchangerVertical', name: 'Borefield', design_flow_m3s: 0.012, num_boreholes: 48, borehole_length_ft: 400.0,
                  ground_conductivity_w_per_mk: 2.1, ground_heat_capacity_j_per_m3k: 2.3e6, ground_temp_f: 55.4, grout_conductivity_w_per_mk: 1.1, pipe_conductivity_w_per_mk: 0.4,
                  pipe_outer_diameter_in: 1.5, pipe_thickness_m: 0.004, u_tube_distance_m: 0.033, g_function_reference_ratio: 0.0006,
                  g_functions: [[-8.5, 1.5], [-4.0, 3.25], [1, 6.75]] }).to_GroundHeatExchangerVertical.get
    assert_equal(48, value(ghx.numberofBoreHoles))
    { designFlowRate: 0.012, boreHoleLength: 121.92, groundThermalConductivity: 2.1, groundThermalHeatCapacity: 2.3e6, groutThermalConductivity: 1.1, pipeThermalConductivity: 0.4,
      pipeOutDiameter: 0.0381, pipeThickness: 0.004, uTubeDistance: 0.033, gFunctionReferenceRatio: 0.0006, groundTemperature: 13.0 }.each do |reader, expected|
      assert_in_delta(expected, value(ghx.public_send(reader)), 1e-6 * [1.0, expected].max, reader)
    end
    # the one EnergyPlus reads
    assert_in_delta(13.0, ghx.undisturbedGroundTemperatureModel.to_SiteGroundTemperatureUndisturbedKusudaAchenbach.get.averageSoilSurfaceTemperature.get, 1e-6)
    assert_equal([[-8.5, 1.5], [-4.0, 3.25], [1.0, 6.75]], ghx.gFunctions.map { |pair| [pair.lnValue, pair.gValue] })
    error = assert_raises(ArgumentError) { build({ obj_type: 'GroundHeatExchangerVertical', name: 'Bad', g_functions: [[-8.5]] }) }
    assert_match(/ground heat exchanger 'Bad': g_functions has \[-8.5\], which is not a pair/, error.message)
    error = assert_raises(ArgumentError) { build({ obj_type: 'GroundHeatExchangerVertical', name: 'Bad', g_functions: [] }) }
    assert_match(/ground heat exchanger 'Bad': g_functions is empty/, error.message)
    build({ obj_type: 'GroundHeatExchangerVertical', name: 'Full', g_functions: (1..100).map { |i| [i, 1.0] } })
    error = assert_raises(ArgumentError) { build({ obj_type: 'GroundHeatExchangerVertical', name: 'Bad', g_functions: (1..101).map { |i| [i, 1.0] } }) }
    assert_match(/ground heat exchanger 'Bad': g_functions has 101 pairs, and OpenStudio takes no more than 100/, error.message)
  end

  def test_pump_minimum_flow_above_its_rated_flow_is_refused
    build({ obj_type: 'PumpVariableSpeed', name: 'Same', pump_flow_m3s: 0.01, min_flow_m3s: 0.01 })
    build({ obj_type: 'PumpVariableSpeed', name: 'Autosized', min_flow_m3s: 0.01 })
    error = assert_raises(ArgumentError) { build({ obj_type: 'PumpVariableSpeed', name: 'Bad', pump_flow_m3s: 0.01, min_flow_m3s: 0.02 }) }
    assert_match(%r{pump 'Bad': min_flow 0.02 m3/s is more than its pump_flow 0.01 m3/s}, error.message)
  end

  def test_water_to_water_heat_pump_takes_its_rated_power
    cooling = build({ obj_type: 'HeatPumpWaterToWaterEquationFitCooling', name: 'HP C', ref_power_w: 12_000.0 }).to_HeatPumpWaterToWaterEquationFitCooling.get
    assert_in_delta(12_000.0, value(cooling.ratedCoolingPowerConsumption), 1e-6)
    heating = build({ obj_type: 'HeatPumpWaterToWaterEquationFitHeating', name: 'HP H', ref_power_w: 15_000.0 }).to_HeatPumpWaterToWaterEquationFitHeating.get
    assert_in_delta(15_000.0, value(heating.ratedHeatingPowerConsumption), 1e-6)
  end

  def test_air_to_air_heat_exchanger_takes_curves_of_air_flow
    table = { type: 'TableLookup', name: 'Eff of Flow', independent_variables: [{ values: [0.5, 1.0], min: 0.0, max: 1.0, extrapolation: 'Linear' }],
              output_values: [1.2, 1.0], min_out: 0.0, max_out: 2.0 }
    wheel = { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'HX', hx_type: 'Rotary', sens_eff_heat_100: 0.8, sens_eff_heat_ff: table,
              lat_eff_heat_100: 0.6, lat_eff_heat_75: 0.65 }
    hx = build(wheel).to_HeatExchangerAirToAirSensibleAndLatent.get
    assert_equal('Eff of Flow', hx.sensibleEffectivenessofHeatingAirFlowCurve.get.nameString)
    assert_equal([1.2, 1.0], hx.sensibleEffectivenessofHeatingAirFlowCurve.get.to_TableLookup.get.outputValues.to_a)
    assert_in_delta(0.8, hx.sensibleEffectivenessat100HeatingAirFlow, 1e-9)
    # the others are as without the curve
    assert_equal([0.65, 0.6], hx.latentEffectivenessofHeatingAirFlowCurve.get.to_TableLookup.get.outputValues.to_a)
    refute(hx.sensibleEffectivenessofCoolingAirFlowCurve.is_initialized)
    assert_equal(2, hx.model.getTableLookups.size)
    { { sens_eff_heat_100: nil } => /'sens_eff_heat_ff' needs 'sens_eff_heat_100'/, { sens_eff_heat_75: 0.8 } => /or 'sens_eff_heat_75', not both/,
      { eff_max_flow_frac: 1.0 } => /'eff_max_flow_frac' does not go with it/ }.each do |change, message|
      error = assert_raises(ArgumentError) { build(wheel.merge(change)) }
      assert_match(message, error.message)
    end
  end

  def test_air_to_air_heat_exchanger_takes_its_nominal_electric_power
    hx = build({ obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'HX', nom_elec_power_w: 250.0 }).to_HeatExchangerAirToAirSensibleAndLatent.get
    assert_in_delta(250.0, hx.nominalElectricPower, 1e-9)
  end

  def test_follow_system_node_follows_the_named_loop_or_component
    other = plant_loop('Condenser Loop')
    manager = @hvac::SetpointManagerFactory.build({ spm_type: 'FollowSystemNode', reference_node: 'Condenser Loop' }, @ctx).to_SetpointManagerFollowSystemNodeTemperature.get
    assert_equal(other.supplyOutletNode.handle, manager.referenceNode.get.handle)

    pump = OpenStudio::Model::PumpVariableSpeed.new(@model)
    pump.setName('CW Pump')
    pump.addToNode(other.supplyInletNode)
    by_component = @hvac::SetpointManagerFactory.build({ spm_type: 'FollowSystemNode', reference_node: 'CW Pump' }, @ctx).to_SetpointManagerFollowSystemNodeTemperature.get
    assert_equal(pump.outletModelObject.get.handle, by_component.referenceNode.get.handle)

    error = assert_raises(ArgumentError) { @hvac::SetpointManagerFactory.build({ spm_type: 'FollowSystemNode', reference_node: 'No Such Loop' }, @ctx) }
    assert_match(/reference_node 'No Such Loop' is not a plant loop, an air loop, a node, or a component/, error.message)
  end

  # --- zone units ---

  def test_electric_radiant_panel_takes_its_control_type_and_throttling_range
    panel = build({ obj_type: 'ZoneHVACLowTemperatureRadiantElectric', name: 'Panel', surface_type: 'Ceilings', temp_control_type: 'OperativeTemperature',
                    heat_throt_range_r: 3.6 }).to_ZoneHVACLowTemperatureRadiantElectric.get
    assert_equal('OperativeTemperature', panel.temperatureControlType)
    assert_in_delta(2.0, panel.heatingThrottlingRange, 1e-9)
    assert_equal(OpenStudio::Model::ZoneHVACLowTemperatureRadiantElectric.temperatureControlTypeValues.sort,
                 @defs['ltreObj']['properties']['temp_control_type']['enum'].sort)
  end

  def test_fan_coil_takes_its_outdoor_air_flow_fan_schedule_and_coil_leaving_air_temperature
    plant_loop('CHW')
    plant_loop('HW')
    schedule('Fan Mode')
    fan_coil = build({ obj_type: 'ZoneHVACFourPipeFanCoil', name: 'FCU', chilled_water_loop_name: 'CHW', hot_water_loop_name: 'HW',
                       oa_airflow_m3s: 0.03, htg_coil_lat_c: 35.0, fan_operation: { op_mode_sch_name: 'Fan Mode' } }).to_ZoneHVACFourPipeFanCoil.get
    assert_in_delta(0.03, value(fan_coil.maximumOutdoorAirFlowRate), 1e-9)
    assert_equal('Fan Mode', fan_coil.supplyAirFanOperatingModeSchedule.get.name.get)
    assert_in_delta(35.0, fan_coil.heatingCoil.to_CoilHeatingWater.get.ratedOutletAirTemperature, 1e-9)
  end

  def test_fan_coil_refuses_what_it_cannot_take
    plant_loop('CHW')
    base = { obj_type: 'ZoneHVACFourPipeFanCoil', name: 'FCU', chilled_water_loop_name: 'CHW' }
    error = assert_raises(ArgumentError) { build(base.merge(fan_operation: { placement: 'DrawThrough' })) }
    assert_match(/fan_operation.placement cannot apply/, error.message)
    error = assert_raises(ArgumentError) { build(base.merge(htg_coil_lat_c: 35.0)) }
    assert_match(/with no hot_water_loop_name the fan coil has an electric one/, error.message)
    error = assert_raises(ArgumentError) { build(base.merge(oa_airflow_m3s: 0.03, no_ventilation: true)) }
    assert_match(/gives an oa_airflow with no_ventilation/, error.message)
  end

  def test_zone_heat_pump_takes_its_fan_operation_and_airflows
    plant_loop('Condenser')
    schedule('Fan Mode')
    heat_pump = build({ obj_type: 'ZoneHVACWaterToAirHeatPump', name: 'WAHP', condenser_loop_name: 'Condenser',
                        fan_operation: { placement: 'BlowThrough', op_mode_sch_name: 'Fan Mode' },
                        operating_airflows: { cooling_m3s: 0.5, heating_m3s: 0.45, no_load_m3s: 0.2, oa_cooling_m3s: 0.05, oa_heating_m3s: 0.04, oa_no_load_m3s: 0.03 } })
    heat_pump = heat_pump.to_ZoneHVACWaterToAirHeatPump.get
    assert_equal('BlowThrough', heat_pump.fanPlacement)
    assert_equal('Fan Mode', heat_pump.supplyAirFanOperatingModeSchedule.get.name.get)
    assert_in_delta(0.5, value(heat_pump.supplyAirFlowRateDuringCoolingOperation), 1e-9)
    assert_in_delta(0.45, value(heat_pump.supplyAirFlowRateDuringHeatingOperation), 1e-9)
    assert_in_delta(0.2, value(heat_pump.supplyAirFlowRateWhenNoCoolingorHeatingisNeeded), 1e-9)
    assert_in_delta(0.05, value(heat_pump.outdoorAirFlowRateDuringCoolingOperation), 1e-9)
    assert_in_delta(0.04, value(heat_pump.outdoorAirFlowRateDuringHeatingOperation), 1e-9)
    assert_in_delta(0.03, value(heat_pump.outdoorAirFlowRateWhenNoCoolingorHeatingisNeeded), 1e-9)
  end

  def test_zone_heat_pump_refuses_outdoor_air_with_no_ventilation
    plant_loop('Condenser')
    error = assert_raises(ArgumentError) do
      build({ obj_type: 'ZoneHVACWaterToAirHeatPump', name: 'WAHP', condenser_loop_name: 'Condenser', no_ventilation: true, operating_airflows: { oa_cooling_m3s: 0.05 } })
    end
    assert_match(/gives an outdoor air flow in operating_airflows with no_ventilation/, error.message)
  end

  # --- VRF terminals ---

  def vrf_terminal(extra = {})
    @hvac::VrfBuilder.build({ name: 'VRF-1' }, @ctx) unless @model.getAirConditionerVariableRefrigerantFlowByName('VRF-1').is_initialized
    build({ obj_type: 'ZoneHVACTerminalUnitVariableRefrigerantFlow', name: 'Terminal', cu_name: 'VRF-1' }.merge(extra)).to_ZoneHVACTerminalUnitVariableRefrigerantFlow.get
  end

  def test_vrf_terminal_takes_its_coil_capacities_and_fan_placement
    unit = vrf_terminal(cooling_cap_total_w: 8000.0, cooling_cap_sens_w: 6000.0, heating_cap_btuh: 30_000.0, fan_placement: 'BlowThrough')
    cooling = unit.coolingCoil.get.to_CoilCoolingDXVariableRefrigerantFlow.get
    assert_in_delta(8000.0, value(cooling.ratedTotalCoolingCapacity), 1e-6)
    assert_in_delta(0.75, value(cooling.ratedSensibleHeatRatio), 1e-9)
    heating = unit.heatingCoil.get.to_CoilHeatingDXVariableRefrigerantFlow.get
    assert_in_delta(OpenStudio.convert(30_000.0, 'Btu/h', 'W').get, value(heating.ratedTotalHeatingCapacity), 1e-6)
    assert_equal('BlowThrough', unit.supplyAirFanPlacement)
  end

  def test_vrf_terminal_with_a_system_model_fan
    unit = vrf_terminal(fan_type: 'SystemModel', fan_data: { name: 'Terminal Fan', pressure_rise_pa: 120.0 })
    fan = unit.supplyAirFan.to_FanSystemModel
    assert(fan.is_initialized, 'fan_type SystemModel builds a FanSystemModel')
    assert_equal('Terminal Fan', fan.get.name.get)
    assert_in_delta(120.0, fan.get.designPressureRise, 1e-9)
    assert(unit.coolingCoil.is_initialized && unit.heatingCoil.is_initialized)
  end

  def test_vrf_terminal_cooling_only_and_heating_only
    refute(vrf_terminal(name: 'Cooling Only', cooling_only: true).heatingCoil.is_initialized)
    heating_only = vrf_terminal(name: 'Heating Only', heating_only: true)
    refute(heating_only.coolingCoil.is_initialized)
    assert(heating_only.heatingCoil.is_initialized)
  end

  def test_vrf_terminal_refuses_keys_that_contradict_each_other
    { { cooling_only: true, heating_only: true } => /leave the terminal no coil/,
      { cooling_only: true, heating_cap_w: 5000.0 } => /heating_cap is given for a cooling_only terminal/,
      { heating_only: true, cooling_cap_total_w: 5000.0 } => /a cooling capacity is given for a heating_only terminal/,
      { cooling_cap_sens_w: 5000.0 } => /give cooling_cap_total with it/,
      { fan_data: { pressure_rise_pa: 120.0 } } => /give fan_type 'SystemModel' with it/,
      { fan_type: 'SystemModel', fan: { name: 'Fan' } } => /describe the fan in fan_data/ }.each do |extra, message|
      error = assert_raises(ArgumentError) { vrf_terminal(extra) }
      assert_match(message, error.message)
    end
  end

  # --- unitary systems ---

  def test_unitary_system_takes_its_dehumidification_and_latent_control
    unitary = build({ obj_type: 'AirLoopHVACUnitarySystem', name: 'Unitary', dehum_ctrl_type: 'CoolReheat', latent_ctrl: 'LatentOrSensibleLoadControl',
                      components: [{ obj_type: 'FanOnOff', name: 'Fan' }, { obj_type: 'CoilCoolingDXSingleSpeed', name: 'CC' }] }).to_AirLoopHVACUnitarySystem.get
    assert_equal('CoolReheat', unitary.dehumidificationControlType)
    assert_equal('LatentOrSensibleLoadControl', unitary.latentLoadControl)
  end

  def test_changeover_bypass_unit_takes_its_controls_and_airflows
    schedule('Fan Mode')
    unit = build({ obj_type: 'AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass', name: 'CB', dehum_ctrl_type: 'Multimode',
                   fan_operation: { placement: 'BlowThrough', op_mode_sch_name: 'Fan Mode' },
                   operating_airflows: { cooling_m3s: 1.0, heating_cfm: 1800.0, no_load_m3s: 0.4, oa_cooling_m3s: 0.2, oa_heating_m3s: 0.2, oa_no_load_m3s: 0.1 },
                   components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }, { obj_type: 'CoilCoolingDXSingleSpeed', name: 'CC' },
                                { obj_type: 'CoilHeatingGas', name: 'HC' }] }).to_AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass.get
    assert_equal('Multimode', unit.dehumidificationControlType)
    assert_equal('Fan Mode', unit.supplyAirFanOperatingModeSchedule.get.name.get)
    assert_in_delta(1.0, value(unit.systemAirFlowRateDuringCoolingOperation), 1e-9)
    assert_in_delta(OpenStudio.convert(1800.0, 'cfm', 'm^3/s').get, value(unit.systemAirFlowRateDuringHeatingOperation), 1e-9)
    assert_in_delta(0.4, value(unit.systemAirFlowRateWhenNoCoolingorHeatingisNeeded), 1e-9)
    assert_in_delta(0.2, value(unit.outdoorAirFlowRateDuringCoolingOperation), 1e-9)
    assert_in_delta(0.1, value(unit.outdoorAirFlowRateWhenNoCoolingorHeatingisNeeded), 1e-9)
  end

  # --- keys with nothing to set are gone ---

  REMOVED = {
    'ptacObj' => %w[cooling_type],
    'zoneErvObj' => %w[erv_preset],
    'unitVentilatorObj' => %w[min_oa_flow_m3_per_s_per_m2],
    'vrfTerminalObj' => %w[motor_w fan_operation zone_name],
    'operating_airflows' => %w[oa_cooling_cfm oa_cooling_m3s oa_heating_cfm oa_heating_m3s oa_no_load_cfm oa_no_load_m3s]
  }.freeze

  def test_keys_with_nothing_to_set_are_not_declared
    REMOVED.each do |definition, keys|
      declared = @defs.fetch(definition).fetch('properties').keys
      keys.each { |key| refute_includes(declared, key, "#{definition}.#{key}") }
    end
    assert_equal('#/$defs/operating_airflows', @defs['unitarySystemObj']['properties']['operating_airflows']['$ref'], 'a unitary system has no outdoor air flows by mode')
    %w[unitaryCBObj zoneWAHPObj].each do |definition|
      assert_equal('#/$defs/unit_operating_airflows', @defs[definition]['properties']['operating_airflows']['$ref'], definition)
    end
  end

  def test_a_removed_key_is_reported_as_unrecognized
    build({ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC', cooling_type: 'Two Speed DX AC' })
    assert(@ctx.messages.any? { |message| message[:message].include?("unrecognized key 'cooling_type'") })
  end

  # --- the whole thing, strict ---

  def test_a_spec_using_the_keys_builds_strict
    spec = {
      schedules: [{ name: 'Fan Mode', value: 1.0, type_limits: 'OnOff' }, { name: 'Min Flow', value: 0.4, type_limits: 'Fractional' }],
      plant_loop_info: [
        { name: 'HW Loop', design_info: { loop_type: 'Heating', supply_temp_f: 140.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'HW Pump' }],
          supply_branches: [[{ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'AWHP', condenser_type: 'AirSource',
                               sizing_factor: 1.1, load_flow_gpm: 80.0 }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 140.0 }] },
        { name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 44.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CHW Pump' }],
          supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', curve_type: 'AirScroll' }]],
          controls: [{ spm_type: 'FollowSystemNode', reference_node: 'HW Loop' }] }
      ],
      air_system_info: [{ name: 'AHU', supply_components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'CC', curve_type: 'Carrier_stage3' },
                                                           { obj_type: 'FanVariableVolume', name: 'SF' }],
                          controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }],
      zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU',
                    air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVReheat', name: 'Box', max_airflow_cfm: 1000.0,
                                         vav: { min_flowfrac_schedule: 'Min Flow', damper_action: 'ReverseWithLimits', heat_flow_cfm: 500.0 },
                                         reheat: { coil_info: { obj_type: 'CoilHeatingWater', name: 'Box Coil', plant_loop_name: 'HW Loop' }, max_hw_flow_gpm: 2.0 } },
                    zone_equipment: [{ obj_type: 'ZoneHVACFourPipeFanCoil', name: 'FCU', chilled_water_loop_name: 'CHW Loop', hot_water_loop_name: 'HW Loop',
                                       oa_airflow_cfm: 50.0, htg_coil_lat_f: 95.0, fan_operation: { op_mode_sch_name: 'Fan Mode' } }] }]
    }
    context = @hvac.apply_hvac(@model, spec, strict: true)
    assert_empty(context.unread_keys)
    assert_equal('AirScroll EIRfPLR', @model.getChillerElectricEIRs.first.electricInputToCoolingOutputRatioFunctionOfPLR.name.get)
    assert_in_delta(1.1, @model.getHeatPumpPlantLoopEIRHeatings.first.sizingFactor, 1e-9)
    translator = OpenStudio::EnergyPlus::ForwardTranslator.new
    translator.translateModel(@model)
    assert_empty(translator.errors.map(&:logMessage))
  end
end
