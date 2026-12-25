require_relative '../../../helpers/minitest_helper'

# What it takes to replace a packaged unit by a specified one: performance curves the coils of many
# units share, tables among them; coils, fan and unit with the performance a manufacturer gives; and
# a heat recovery wheel in the outdoor air with its setpoint manager and the program that stops it.
class TestHVACCreatorUnitReplacement < Minitest::Test
  HVAC = OpenstudioStandards::HVAC

  CAP_FT = { name: 'Cap fT', type: 'TableLookup',
             independent_variables: [{ values: [15.0, 20.0], min: 15.0, max: 20.0, unit_type: 'Temperature' },
                                     { name: 'Outdoor', values: [-10.0, 0.0, 10.0], min: -10.0, max: 10.0, unit_type: 'Temperature', extrapolation: 'Linear' }],
             output_values: [0.5, 0.7, 0.9, 0.6, 0.8, 1.0], output_unit_type: 'Dimensionless' }.freeze
  CURVES = [
    CAP_FT,
    { name: 'EIR fT', type: 'Biquadratic', coefficients: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0], min_x: 0.0, max_x: 50.0, min_y: -30.0, max_y: 50.0 },
    { name: 'fF', type: 'Quadratic', coefficients: [0.8, 0.2, 0.0], min_x: 0.0, max_x: 2.0 },
    { name: 'PLF', type: 'Linear', coefficients: [0.85, 0.15], min_x: 0.0, max_x: 1.0 }
  ].freeze
  COIL_CURVES = { cap_ft: 'Cap fT', cap_ff: 'fF', eir_ft: 'EIR fT', eir_ff: 'fF', plf_fplr: 'PLF' }.freeze

  def setup
    @model = OpenStudio::Model::Model.new
  end

  def apply(spec)
    result = HVAC.check_hvac_spec(@model, spec)
    assert_empty(result[:errors])
    assert_empty(result[:warnings])
    HVAC.apply_hvac(@model, spec, strict: true)
  end

  def refute_applies(spec, message)
    error = assert_raises(ArgumentError) { HVAC.apply_hvac(@model, spec, strict: true) }
    assert_match(message, error.message)
  end

  def component(getter)
    found = @model.public_send(getter)
    assert_equal(1, found.size, getter)
    found.first
  end

  # ---- curves ----

  def test_coils_of_a_spec_share_the_curves_of_its_curves_section
    coils = %w[A B].map { |name| { obj_type: 'CoilCoolingDXSingleSpeed', name: "Coil #{name}", **COIL_CURVES } }
    apply(curves: CURVES, air_system_info: %w[A B].each_with_index.map { |name, i| { name: name, supply_components: [coils[i]] } })
    assert_equal(1, @model.getTableLookups.size)
    @model.getCoilCoolingDXSingleSpeeds.each do |coil|
      assert_equal('Cap fT', coil.totalCoolingCapacityFunctionOfTemperatureCurve.nameString)
      assert_equal('fF', coil.totalCoolingCapacityFunctionOfFlowFractionCurve.nameString)
      assert_equal('EIR fT', coil.energyInputRatioFunctionOfTemperatureCurve.nameString)
      assert_equal('fF', coil.energyInputRatioFunctionOfFlowFractionCurve.nameString)
      assert_equal('PLF', coil.partLoadFractionCorrelationCurve.nameString)
    end
  end

  def test_a_table_has_the_points_it_is_given
    apply(curves: [CAP_FT.merge(normalization_divisor: 2.0, min_out: 0.0, max_out: 3.0)])
    table = component(:getTableLookups)
    assert_equal([0.5, 0.7, 0.9, 0.6, 0.8, 1.0], table.outputValues.to_a)
    assert_equal('DivisorOnly', table.normalizationMethod)
    assert_equal([2.0, 0.0, 3.0], [table.normalizationDivisor, table.minimumOutput.get, table.maximumOutput.get])
    indoor, outdoor = table.independentVariables.to_a
    assert_equal(['Cap fT_ind_1', 'Outdoor'], [indoor.nameString, outdoor.nameString])
    assert_equal([15.0, 20.0], indoor.values.to_a)
    assert_equal([-10.0, 0.0, 10.0], outdoor.values.to_a)
    assert_equal(%w[Temperature Linear Constant], [indoor.unitType, indoor.interpolationMethod, indoor.extrapolationMethod])
    assert_equal('Linear', outdoor.extrapolationMethod)
    assert_equal([-10.0, 10.0], [outdoor.minimumValue.get, outdoor.maximumValue.get])
  end

  def test_a_table_can_be_given_on_the_component_itself
    apply(air_system_info: [{ name: 'A', supply_components: [{ obj_type: 'CoilHeatingDXSingleSpeed', name: 'Coil', cap_ft: CAP_FT }] }])
    assert_equal('Cap fT', component(:getCoilHeatingDXSingleSpeeds).totalHeatingCapacityFunctionofTemperatureCurve.nameString)
  end

  def test_a_table_whose_points_do_not_fit_is_refused
    refute_applies({ curves: [CAP_FT.merge(output_values: [1.0, 1.0])] }, /a table of 2 x 3 points takes 6 output_values, got 2/)
    unsorted = [{ values: [20.0, 15.0] }, { values: [-10.0, 0.0, 10.0] }]
    refute_applies({ curves: [CAP_FT.merge(independent_variables: unsorted)] }, /independent_variables\[0\] needs values in ascending order/)
    assert_empty(@model.getTableLookups)
  end

  def test_a_curve_the_model_has_is_used
    2.times { HVAC.apply_hvac(@model, { curves: CURVES }) }
    assert_equal([1, 1, 1, 1], [@model.getTableLookups.size, @model.getCurveBiquadratics.size, @model.getCurveQuadratics.size, @model.getCurveLinears.size])
  end

  def test_the_schema_tells_a_table_from_a_curve_by_coefficients
    skip('needs the json_schemer gem') unless HVAC.check_hvac_spec(@model, { curves: CURVES })[:schema_checked]

    errors = ->(curve) { HVAC.check_hvac_spec(@model, { curves: [curve] })[:errors] }
    assert_empty(errors.call(CAP_FT))
    refute_empty(errors.call(CAP_FT.merge(coefficients: [1.0, 0.0])))
    refute_empty(errors.call({ name: 'Curve', type: 'Linear', coefficients: [1.0, 0.0], output_values: [1.0] }))
    refute_empty(errors.call({ type: 'Linear', coefficients: [1.0, 0.0] }))
  end

  # ---- unit ----

  def cooling_stages(*flows)
    flows.map { |flow| { capacity_w: flow * 18_000.0, shr: 0.75, flow_m3s: flow, cop: 3.5, curves: COIL_CURVES } }
  end

  def unit(cooling, heating, **keys)
    { obj_type: 'AirLoopHVACUnitarySystem', name: 'Unit',
      components: [{ obj_type: 'FanVariableVolume', name: 'Fan', pressure_rise_pa: 500.0, fan_power_coefficients: [0.1, 0.2, 0.3, 0.4, 0.0], fan_power_min_flow_frac: 0.35 },
                   cooling, heating, { obj_type: 'CoilHeatingGas', name: 'Backup', capacity_w: 9000.0, fuel_type: 'Propane', eff_percent: 81.0 }],
      operating_airflows: { cooling_m3s: 1.0, heating_m3s: 0.8, no_load_m3s: 0.4 }, **keys }
  end

  def multispeed_cooling
    { obj_type: 'CoilCoolingDXMultiSpeed', name: 'Clg', stages: cooling_stages(0.5, 0.75, 1.0) }
  end

  def multispeed_heating
    { obj_type: 'CoilHeatingDXMultiSpeed', name: 'Htg', stages: [0.6, 0.8].map { |flow| { capacity_w: flow * 18_000.0, cop: 3.2, flow_m3s: flow, curves: COIL_CURVES } } }
  end

  def single_speed_heating
    { obj_type: 'CoilHeatingDXSingleSpeed', name: 'Htg', rated_capacity_w: 14_000.0, rated_airflow_m3s: 0.8, **COIL_CURVES,
      defrost: { max_oat_defrost_c: 4.444, strategy: 'ReverseCycle', control: 'OnDemand', time_period_fraction: 0.058, eir_curve: 'EIR fT' } }
  end

  def apply_unit(unit)
    apply(curves: CURVES, air_system_info: [{ name: 'A', supply_components: [unit] }])
    component(:getAirLoopHVACUnitarySystems)
  end

  def test_multispeed_performance_has_the_ratios_of_the_air_flows
    system = apply_unit(unit(multispeed_cooling, multispeed_heating, dx_heating_sizing_ratio: 1.25, multispeed_performance: { single_mode_operation: false }))
    assert_equal(1.25, system.dXHeatingCoilSizingRatio)
    performance = system.designSpecificationMultispeedObject.get.to_UnitarySystemPerformanceMultispeed.get
    assert_equal('Unit Unitary System Performance', performance.nameString)
    assert_equal(false, performance.singleModeOperation)
    # the no-load flow over the lower of the unit's air flows
    assert_in_delta(0.4 / 0.8, performance.noLoadSupplyAirflowRateRatio, 1e-9)
    ratios = performance.supplyAirflowRatioFields.map { |field| [field.heatingRatio.get, field.coolingRatio.get] }
    [[0.75, 0.5], [1.0, 0.75], [1.0, 1.0]].flatten.zip(ratios.flatten).each { |expected, actual| assert_in_delta(expected, actual, 1e-9) }
  end

  def test_multispeed_cooling_alone_has_the_no_load_flow_over_the_cooling_air_flow
    system = apply_unit(unit(multispeed_cooling, single_speed_heating, multispeed_performance: {}))
    performance = system.designSpecificationMultispeedObject.get.to_UnitarySystemPerformanceMultispeed.get
    assert_in_delta(0.4, performance.noLoadSupplyAirflowRateRatio, 1e-9)
    assert_equal([1.0, 1.0, 1.0], performance.supplyAirflowRatioFields.map { |field| field.heatingRatio.get })
  end

  def test_multispeed_performance_takes_stated_ratios_and_needs_what_it_cannot_derive
    stated = { name: 'Stated', no_load_flow_ratio: 0.3, stage_flow_ratios: [{ cooling: 0.5 }, { cooling: 1.0, heating: 0.9 }] }
    autosized = multispeed_cooling.merge(stages: [{ cop: 3.5 }, { cop: 3.4 }])
    refute_applies({ curves: CURVES, air_system_info: [{ name: 'A', supply_components: [unit(autosized, single_speed_heating, multispeed_performance: {})] }] },
                   /multispeed_performance needs stage_flow_ratios, or the air flows/)
    refute_applies({ curves: CURVES, air_system_info: [{ name: 'B', supply_components: [unit({ obj_type: 'CoilCoolingDXSingleSpeed', name: 'Clg' }, single_speed_heating, multispeed_performance: {})] }] },
                   /multispeed_performance and no multispeed DX coil/)
    @model = OpenStudio::Model::Model.new
    system = apply_unit(unit(autosized, single_speed_heating, multispeed_performance: stated))
    performance = system.designSpecificationMultispeedObject.get.to_UnitarySystemPerformanceMultispeed.get
    assert_equal(['Stated', 0.3], [performance.nameString, performance.noLoadSupplyAirflowRateRatio])
    assert_equal([[1.0, 0.5], [0.9, 1.0]], performance.supplyAirflowRatioFields.map { |field| [field.heatingRatio.get, field.coolingRatio.get] })
  end

  def test_coils_and_fan_have_the_performance_they_are_given
    apply_unit(unit({ obj_type: 'CoilCoolingDXSingleSpeed', name: 'Clg', evap_fan_power_2017_w_per_m3s: 700.0 }, single_speed_heating))
    assert_equal(700.0, component(:getCoilCoolingDXSingleSpeeds).ratedEvaporatorFanPowerPerVolumeFlowRate2017)
    heating = component(:getCoilHeatingDXSingleSpeeds)
    assert_equal(['EIR fT', 4.444, 'ReverseCycle', 'OnDemand', 0.058],
                 [heating.defrostEnergyInputRatioFunctionofTemperatureCurve.get.nameString, heating.maximumOutdoorDryBulbTemperatureforDefrostOperation,
                  heating.defrostStrategy, heating.defrostControl, heating.defrostTimePeriodFraction])
    assert_equal(['Cap fT', 'fF', 'EIR fT', 'fF', 'PLF'],
                 [heating.totalHeatingCapacityFunctionofTemperatureCurve, heating.totalHeatingCapacityFunctionofFlowFractionCurve, heating.energyInputRatioFunctionofTemperatureCurve,
                  heating.energyInputRatioFunctionofFlowFractionCurve, heating.partLoadFractionCorrelationCurve].map(&:nameString))
    gas = component(:getCoilHeatingGass)
    assert_equal([9000.0, 'Propane', 0.81], [gas.nominalCapacity.get, gas.fuelType, gas.gasBurnerEfficiency])
    fan = component(:getFanVariableVolumes)
    assert_equal([0.1, 0.2, 0.3, 0.4, 0.0], (1..5).map { |i| fan.public_send("fanPowerCoefficient#{i}").get })
    assert_equal(['Fraction', 0.35], [fan.fanPowerMinimumFlowRateInputMethod, fan.fanPowerMinimumFlowFraction])
  end

  # ---- heat recovery ----

  WHEEL = { obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'Wheel', schedule_name: 'Wheel Runs' }.freeze
  PRETREAT = { spm_type: 'OAPretreat', min_setpt_c: -99.0, max_setpt_c: 99.0, min_setpt_hr_kgpkg: 0.00001, max_setpt_hr_kgpkg: 1.0 }.freeze

  def bypass(tag, loop_name)
    { sensors: [{ name: "#{tag}_toa", variable: 'System Node Temperature', key_node: { air_loop_name: loop_name, node: 'outdoor_air' } },
                { name: "#{tag}_tra", variable: 'System Node Temperature', key_node: { air_loop_name: loop_name, node: 'return_air' } },
                { name: "#{tag}_tma", variable: 'System Node Temperature', key_node: { air_loop_name: loop_name, node: 'mixed_air' } },
                { name: "#{tag}_tsa", variable: 'System Node Temperature', key_node: { air_loop_name: loop_name, node: 'supply_outlet' } },
                { name: "#{tag}_tsp", variable: 'System Node Setpoint Temperature', key_node: { component_name: 'Wheel' } }],
      programs: [{ name: "#{tag}_program", body: "SET #{tag}_x = #{tag}_toa" }],
      calling_managers: [{ name: 'Wheel_Control', calling_point: 'AfterPredictorAfterHVACManagers', program_names: ["#{tag}_program"] }] }
  end

  def assert_pretreat_on_the_wheel
    outdoor_air = component(:getAirLoopHVACs).airLoopHVACOutdoorAirSystem.get
    wheel = component(:getHeatExchangerAirToAirSensibleAndLatents)
    manager = component(:getSetpointManagerOutdoorAirPretreats)
    mixed_air = outdoor_air.mixedAirModelObject.get.handle
    assert_equal(wheel.primaryAirOutletModelObject.get.handle, manager.setpointNode.get.handle)
    assert_equal(mixed_air, manager.referenceSetpointNode.get.handle)
    assert_equal(mixed_air, manager.mixedAirStreamNode.get.handle)
    assert_equal(outdoor_air.outboardOANode.get.handle, manager.outdoorAirStreamNode.get.handle)
    assert_equal(outdoor_air.returnAirModelObject.get.handle, manager.returnAirStreamNode.get.handle)
    assert_equal([-99.0, 99.0, 0.00001, 1.0], [manager.minimumSetpointTemperature, manager.maximumSetpointTemperature, manager.minimumSetpointHumidityRatio, manager.maximumSetpointHumidityRatio])
  end

  def test_a_wheel_of_a_new_loop_has_its_setpoint_manager_and_program
    apply(schedules: [{ name: 'Wheel Runs', value: 1.0, constant_object: true }],
          air_system_info: [{ name: 'A', oa_control: {}, oa_components: [WHEEL, PRETREAT], supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }] }],
          ems_info: [bypass('one', 'A')])
    assert_pretreat_on_the_wheel
    air_loop = component(:getAirLoopHVACs)
    outdoor_air = air_loop.airLoopHVACOutdoorAirSystem.get
    keys = @model.getEnergyManagementSystemSensors.to_h { |sensor| [sensor.nameString, sensor.keyName] }
    assert_equal({ 'one_toa' => outdoor_air.outboardOANode.get.nameString, 'one_tra' => outdoor_air.returnAirModelObject.get.nameString,
                   'one_tma' => outdoor_air.mixedAirModelObject.get.nameString, 'one_tsa' => air_loop.supplyOutletNode.nameString,
                   'one_tsp' => component(:getHeatExchangerAirToAirSensibleAndLatents).primaryAirOutletModelObject.get.nameString }, keys)
  end

  # a fan between the return air and the outdoor air system is placed after the wheel and its setpoint manager
  def test_the_setpoint_manager_of_a_wheel_reads_the_return_air_after_a_return_fan
    fan = ->(name) { { obj_type: 'FanConstantVolume', name: name } }
    %i[supply_inlet_components return_components].each do |section|
      @model = OpenStudio::Model::Model.new
      apply(schedules: [{ name: 'Wheel Runs', value: 1.0, constant_object: true }],
            air_system_info: [{ name: 'A', oa_control: {}, oa_components: [WHEEL, PRETREAT], supply_components: [fan.call('Fan')], section => [fan.call('Return Fan')] }])
      assert_pretreat_on_the_wheel
      apply(retrofit_info: [{ operation: 'add_to', select: { what: 'air_loop', name: 'A' }, section => [fan.call('Second Return Fan')] }])
      assert_pretreat_on_the_wheel
    end
  end

  def test_a_wheel_can_be_added_to_a_loop_and_a_calling_manager_takes_more_programs
    apply(air_system_info: [{ name: 'A', oa_control: {}, supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }] }],
          ems_info: [{ programs: [{ name: 'first', body: 'SET x = 1' }],
                       calling_managers: [{ name: 'Wheel_Control', calling_point: 'AfterPredictorAfterHVACManagers', program_names: ['first'] }] }])
    apply(schedules: [{ name: 'Wheel Runs', value: 1.0, constant_object: true }],
          retrofit_info: [{ operation: 'add_to', select: { what: 'air_loop', name: 'A' }, oa_components: [WHEEL, PRETREAT] }], ems_info: [bypass('two', 'A')])
    assert_pretreat_on_the_wheel
    assert_equal(%w[first two_program], component(:getEnergyManagementSystemProgramCallingManagers).programs.map(&:nameString))
    other = { calling_managers: [{ name: 'Wheel_Control', calling_point: 'BeginNewEnvironment', program_names: ['first'] }] }
    refute_applies({ ems_info: [other] }, /'Wheel_Control' is in the model, with calling point AfterPredictorAfterHVACManagers and not BeginNewEnvironment/)
  end

  def test_the_effectiveness_of_a_wheel_can_be_held_above_an_air_flow
    curves = ->(wheel) { ['sensible', 'latent'].product(['Heating', 'Cooling']).map { |type, mode| wheel.public_send("#{type}Effectivenessof#{mode}AirFlowCurve").get.to_TableLookup.get } }
    unscheduled = WHEEL.reject { |key, _| key == :schedule_name }.merge(hx_type: 'Rotary')
    limits = lambda do |keys|
      @model = OpenStudio::Model::Model.new
      apply(air_system_info: [{ name: 'A', oa_control: {}, oa_components: [unscheduled.merge(keys)], supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }] }])
      curves.call(component(:getHeatExchangerAirToAirSensibleAndLatents)).flat_map(&:independentVariables).map { |variable| variable.maximumValue.get }.uniq
    end
    assert_equal([10.0], limits.call({}))
    assert_equal([1.0], limits.call(eff_max_flow_frac: 1.0))
    refute_applies({ air_system_info: [{ name: 'B', oa_control: {}, oa_components: [unscheduled.merge(name: 'Wheel B', eff_max_flow_frac: 0.9)],
                                         supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan B' }] }] }, /eff_max_flow_frac/)
  end

  def test_outdoor_air_components_are_in_the_order_they_are_listed
    apply(air_system_info: [{ name: 'A', oa_control: {}, oa_components: %w[First Second].map { |name| { obj_type: 'CoilHeatingElectric', name: name } },
                              supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }] }])
    coils = component(:getAirLoopHVACs).airLoopHVACOutdoorAirSystem.get.oaComponents.reject { |object| object.to_Node.is_initialized }
    assert_equal(%w[First Second], coils.map(&:nameString))
  end

  def test_a_setpoint_manager_first_on_the_outdoor_air_and_an_unknown_node_are_refused
    loop_spec = { name: 'A', oa_control: {}, oa_components: [PRETREAT], supply_components: [{ obj_type: 'FanConstantVolume', name: 'Fan' }] }
    refute_applies({ air_system_info: [loop_spec] }, /OAPretreat has to follow the component whose outlet it is on/)
    sensor = { name: 's', variable: 'System Node Temperature', key_node: { component_name: 'Nothing' } }
    refute_applies({ ems_info: [{ sensors: [sensor] }] }, /key_node component 'Nothing' is not in the model/)
    refute_applies({ ems_info: [{ sensors: [sensor.merge(keyname: 'A')] }] }, /keyname|matches `not` schema/)
  end
end
