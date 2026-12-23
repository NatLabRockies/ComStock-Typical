require_relative '../../../helpers/minitest_helper'

# A standard applied to systems built from a spec keeps the values the spec states and fills in the
# others (see StatedValues).
class TestHVACCreatorStatedValues < Minitest::Test
  CLIMATE_ZONE = 'ASHRAE 169-2013-5A'.freeze

  def setup
    @hvac = OpenstudioStandards::HVAC
    @stated = OpenstudioStandards::HVAC::StatedValues
    @model = OpenStudio::Model::Model.new
    (1..5).each do |number|
      points = OpenStudio::Point3dVector.new
      [[0, 0], [0, 20], [20, 20], [20, 0]].each { |x, y| points << OpenStudio::Point3d.new(x, y + (30 * number), 0) }
      zone = OpenStudio::Model::ThermalZone.new(@model)
      zone.setName("Zone #{number}")
      OpenStudio::Model::Space.fromFloorPrint(points, 3.0, @model).get.setThermalZone(zone)
    end
  end

  def fan(name, type = 'FanConstantVolume', **values)
    { obj_type: type, name: name, fan_total_eff: 0.41, motor_eff: 0.71, pressure_rise_pa: 611.0, max_airflow_cfm: 4000.0 }.merge(values)
  end

  def pump(name)
    { obj_type: 'PumpVariableSpeed', name: name, motor_efficiency: 0.61, pump_head_fth2o: 33.0, pump_flow_gpm: 300.0 }
  end

  # One of most kinds of equipment, each with the values a standard replaces stated and sized so that
  # the standard can be applied without a sizing run.
  def full_spec
    vav = lambda do |zone|
      { zone_name: zone, air_loop_name: 'VAV',
        air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVReheat', name: "#{zone} VAV", max_airflow_cfm: 5000.0,
                             vav: { min_flow_frac: 0.11, damper_action: 'Normal', max_flow_frac_reheat: 0.4 },
                             reheat: { coil_info: { obj_type: 'CoilHeatingWater', name: "#{zone} Reheat", plant_loop_name: 'HW' } } } }
    end
    { schedules: [{ name: 'Hours', value: 1.0, type_limits: 'OnOff' }, { name: 'Minimum OA', value: 0.5, type_limits: 'Fraction' }],
      plant_loop_info: [
        { name: 'CW', design_info: { loop_type: 'Condenser' }, supply_inlet_components: [pump('CW Pump')],
          supply_branches: [[{ obj_type: 'CoolingTowerVariableSpeed', name: 'Tower', fan_power_w: 9999.0, water_flow_gpm: 600.0, air_flow_cfm: 50_000.0 }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 85.0 }] },
        { name: 'CHW', design_info: { loop_type: 'Cooling' }, supply_inlet_components: [pump('CHW Pump')],
          supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', cop: 4.1, capacity_btuh: 2_400_000.0, condenser_loop_name: 'CW' }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 44.0 }] },
        { name: 'HW', design_info: { loop_type: 'Heating' }, supply_inlet_components: [pump('HW Pump')],
          supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler', eff: 0.77, capacity_btuh: 900_000.0 }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] }
      ],
      air_system_info: [
        { name: 'RTU', availability: { schedule_name: 'Hours', night_cycle: { control_type: 'StayOff' } }, controls: [{ spm_type: 'SingleZoneReheat', control_zone_name: 'Zone 1' }],
          oa_control: { ventilation: { min_oa_flow_cfm: 500.0, min_oa_sch_name: 'Minimum OA', dcv: false }, economizer: { type: 'NoEconomizer', lockout_type: 'NoLockout' } },
          supply_components: [{ obj_type: 'CoilCoolingDXSingleSpeed', name: 'RTU DX', rated_cop: 2.6, rated_capacity_btuh: 120_000.0 },
                              { obj_type: 'CoilHeatingElectric', name: 'RTU Heat' }, fan('RTU Fan')] },
        { name: 'VAV', design_info: { des_supply_airflow_cfm: 20_000.0, des_outdoor_airflow_cfm: 4000.0 }, controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }],
          oa_control: { ventilation: { min_limit_type: 'FixedMinimum' }, economizer: { type: 'FixedDryBulb' } },
          oa_components: [{ obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'Wheel', hx_type: 'Rotary', sens_eff_heat_100: 0.5, sens_eff_heat_75: 0.55 }],
          supply_components: [{ obj_type: 'CoilCoolingWater', name: 'VAV Cool', plant_loop_name: 'CHW' }, { obj_type: 'CoilHeatingWater', name: 'VAV Heat', plant_loop_name: 'HW' },
                              fan('VAV Fan', 'FanVariableVolume', max_airflow_cfm: 20_000.0, curve_type: 'Multi Zone VAV with Airfoil or Backward Incline riding the curve')] }
      ],
      zone_info: [
        { zone_name: 'Zone 1', air_loop_name: 'RTU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }, vav.call('Zone 2'), vav.call('Zone 3'),
        { zone_name: 'Zone 4', zone_equipment: [
          { obj_type: 'ZoneHVACPackagedTerminalHeatPump', name: 'PTHP', components: [
            fan('PTHP Fan', 'FanOnOff', max_airflow_cfm: 400.0), { obj_type: 'CoilCoolingDXSingleSpeed', name: 'PTHP DX', rated_cop: 2.7, rated_capacity_btuh: 12_000.0 },
            { obj_type: 'CoilHeatingDXSingleSpeed', name: 'PTHP HP', rated_cop: 2.2, rated_capacity_btuh: 12_000.0 }, { obj_type: 'CoilHeatingElectric', name: 'PTHP Backup' }
          ] }
        ] },
        { zone_name: 'Zone 5', zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', fan_total_eff: 0.33, pressure_rise_pa: 99.0, max_airflow_cfm: 500.0 }] }
      ] }
  end

  # The steps of create_typical that need no sizing run.
  def apply_standard(template, model = @model)
    standard = Standard.build(template)
    standard.model_apply_vav_terminal_minimum_outdoor_air(model)
    standard.model_apply_prototype_hvac_assumptions(model, 'SmallOffice', CLIMATE_ZONE)
    standard.model_apply_hvac_efficiency_standard(model, CLIMATE_ZONE)
  end

  # What the model holds for each value full_spec states that a standard would replace.
  def stated_in_model(model = @model)
    values = {}
    fans = model.getFanConstantVolumes + model.getFanVariableVolumes + model.getFanOnOffs
    fans.each { |fan| values[fan.handle.to_s] = [fan.nameString, fan.fanEfficiency, fan.motorEfficiency, fan.pressureRise.round(6)] }
    model.getFanVariableVolumes.each { |fan| values["#{fan.handle} curve"] = [fan.fanPowerCoefficient1.get, fan.fanPowerCoefficient2.get, fan.fanPowerMinimumFlowFraction] }
    model.getFanZoneExhausts.each { |fan| values[fan.handle.to_s] = [fan.nameString, fan.fanEfficiency, fan.pressureRise.round(6)] }
    model.getPumpVariableSpeeds.each { |pump| values[pump.handle.to_s] = [pump.nameString, pump.motorEfficiency] }
    model.getCoolingTowerVariableSpeeds.each { |tower| values[tower.handle.to_s] = [tower.nameString, tower.designFanPower.get] }
    model.getChillerElectricEIRs.each { |chiller| values[chiller.handle.to_s] = [chiller.nameString, chiller.referenceCOP] }
    model.getBoilerHotWaters.each { |boiler| values[boiler.handle.to_s] = [boiler.nameString, boiler.nominalThermalEfficiency] }
    model.getCoilCoolingDXSingleSpeeds.each { |coil| values[coil.handle.to_s] = [coil.nameString, coil.ratedCOP] }
    model.getCoilHeatingDXSingleSpeeds.each { |coil| values[coil.handle.to_s] = [coil.nameString, coil.ratedCOP] }
    model.getHeatExchangerAirToAirSensibleAndLatents.each do |hx|
      values[hx.handle.to_s] = [hx.sensibleEffectivenessat100HeatingAirFlow, hx.sensibleEffectivenessofHeatingAirFlowCurve.get.handle.to_s]
    end
    model.getAirTerminalSingleDuctVAVReheats.each do |terminal|
      values[terminal.handle.to_s] = [terminal.constantMinimumAirFlowFraction.get, terminal.damperHeatingAction, terminal.maximumFlowFractionDuringReheat.get]
    end
    values.merge(controls_in_model(model))
  end

  def controls_in_model(model)
    rtu = model.getAirLoopHVACByName('RTU').get
    vav = model.getAirLoopHVACByName('VAV').get
    rtu_oa, vav_oa = [rtu, vav].map { |loop| loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir }
    { rtu: [rtu.availabilitySchedule.nameString, rtu.nightCycleControlType, rtu_oa.getEconomizerControlType, rtu_oa.getLockoutType, rtu_oa.minimumOutdoorAirSchedule.get.nameString,
            rtu_oa.minimumOutdoorAirFlowRate.get.round(6), rtu_oa.controllerMechanicalVentilation.demandControlledVentilation],
      vav: [vav_oa.getMinimumLimitType, vav_oa.getEconomizerControlType, vav.supplyOutletNode.setpointManagers.map(&:nameString)] }
  end

  # --- what is recorded ---

  def test_stated_values_are_recorded_and_defaults_are_not
    @hvac.apply_hvac(@model, { plant_loop_info: [{ name: 'HW', design_info: { loop_type: 'Heating' }, supply_branches: [
      [{ obj_type: 'BoilerHotWater', name: 'Stated', eff: 0.8, max_plr: 1.1 }], [{ obj_type: 'BoilerHotWater', name: 'Default' }]
    ] }] })
    stated = @stated.of(@model.getBoilerHotWaterByName('Stated').get)
    # 0.8 is the default too, and still stated
    assert_equal({ 'setNominalThermalEfficiency' => [0.8], 'setMaximumPartLoadRatio' => [1.1], 'setName' => ['Stated'] }, stated)
    assert_equal({ 'setName' => ['Default'] }, @stated.of(@model.getBoilerHotWaterByName('Default').get))
    assert_equal(%w[Default Stated], @stated.all(@model).map { |entry| entry[:object].nameString } & %w[Default Stated])
  end

  # A component spec that gives an obj_type and nothing else states no values: every value its builder
  # sets is a default. A builder whose default is recorded as stated would keep it from the standard.
  def test_a_component_with_nothing_stated_has_no_record
    factory = @hvac::ComponentFactory
    checked = 0
    factory::COMPONENT_BUILDERS.each_key do |type|
      model = OpenStudio::Model::Model.new
      begin
        @stated.recording(model) { factory.build({ obj_type: type }, @hvac::BuildContext.new(model)) }
      rescue ArgumentError
        next # needs more than its type to be built
      end
      checked += 1
      recorded = @stated.all(model).to_h { |entry| [entry[:object].iddObjectType.valueName, entry[:values]] }
      assert_empty(recorded, "#{type}: pass stated: false where its builder sets a default")
    end
    assert_operator(checked, :>, 40)
  end

  def test_the_values_of_a_preset_are_not_stated
    { 'FanVariableVolume' => 'VAV_System_Fan', 'CoilCoolingDXSingleSpeed' => 'PSZ-AC' }.each do |type, preset|
      model = OpenStudio::Model::Model.new
      object = nil
      @stated.recording(model) { object = @hvac::ComponentFactory.build({ obj_type: type, preset: preset, name: 'A' }, @hvac::BuildContext.new(model)) }
      assert_equal({ 'setName' => ['A'] }, @stated.of(object), type)
    end
  end

  def test_nothing_is_recorded_when_the_standard_is_to_replace_the_values
    @hvac.apply_hvac(@model, full_spec.merge(apply_standard_sizing_and_controls: true))
    assert_empty(@stated.all(@model))
  end

  def test_the_system_composers_record_nothing
    @hvac.model_add_hw_loop(@model, 'NaturalGas')
    @hvac.model_add_unitheater(@model, @model.getThermalZones, heating_type: 'NaturalGas')
    assert_empty(@stated.all(@model))
  end

  def test_a_failed_build_records_nothing_on_what_was_there
    loop = OpenStudio::Model::AirLoopHVAC.new(@model)
    loop.setName('AHU')
    spec = { air_system_info: [{ name: 'AHU', existing: true, design_info: { des_cool_sat_f: 57.0 } }],
             zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', fan_total_eff: 3.0 }] }] }
    assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec) }
    assert_empty(@stated.all(@model))
  end

  # --- a standard applied afterwards ---

  def test_a_standard_keeps_stated_values_and_fills_in_the_others
    ['90.1-2019', 'DOE Ref Pre-1980'].each do |template|
      setup
      @hvac.apply_hvac(@model, full_spec, strict: true)
      before = stated_in_model
      boiler = @model.getBoilerHotWaters.first
      refute(boiler.normalizedBoilerEfficiencyCurve.is_initialized)
      coil_curve = @model.getCoilCoolingDXSingleSpeedByName('RTU DX').get.totalCoolingCapacityFunctionOfTemperatureCurve.handle

      apply_standard(template)
      after = stated_in_model
      before.each { |what, values| assert_equal(values, after[what], "#{template}: #{what}") }
      assert(boiler.normalizedBoilerEfficiencyCurve.is_initialized, "#{template}: the boiler curve is the standard's")
      refute_equal(coil_curve, @model.getCoilCoolingDXSingleSpeedByName('RTU DX').get.totalCoolingCapacityFunctionOfTemperatureCurve.handle)
    end
  end

  # The test above would pass if the standard changed nothing, so: it changes all of it.
  def test_without_the_record_the_standard_replaces_the_values
    @hvac.apply_hvac(@model, full_spec, strict: true, keep_stated: false)
    before = stated_in_model
    apply_standard('DOE Ref Pre-1980')
    after = stated_in_model
    unchanged = before.keys.select { |what| before[what] == after[what] }
    # this template leaves the terminals' minimum flow and damper action alone
    terminals = @model.getAirTerminalSingleDuctVAVReheats.map { |terminal| terminal.handle.to_s }
    assert_empty(unchanged - terminals)
  end

  def test_the_record_is_saved_with_the_model
    @hvac.apply_hvac(@model, full_spec, strict: true)
    before = stated_in_model
    path = "#{__dir__}/output/stated_values.osm"
    FileUtils.mkdir_p(File.dirname(path))
    @model.save(path, true)
    reopened = OpenStudio::OSVersion::VersionTranslator.new.loadModel(path).get
    apply_standard('DOE Ref Pre-1980', reopened)
    after = stated_in_model(reopened)
    before.each { |what, values| assert_equal(values, after[what], what.to_s) }
  end

  def test_a_forgotten_value_is_the_standards
    @hvac.apply_hvac(@model, full_spec, strict: true)
    boiler = @model.getBoilerHotWaterByName('Boiler').get
    @stated.forget(boiler)
    assert_empty(@stated.of(boiler))
    apply_standard('DOE Ref Pre-1980')
    refute_in_delta(0.77, boiler.nominalThermalEfficiency, 1e-6)
    assert_equal('Chiller', @model.getChillerElectricEIRs.first.nameString)
  end

  # A fan's total efficiency is its impeller's times its motor's.
  def test_an_unstated_total_fan_efficiency_follows_the_stated_motor
    spec = full_spec
    spec[:air_system_info][0][:supply_components][2].delete(:fan_total_eff)
    @hvac.apply_hvac(@model, spec, strict: true)
    plain = OpenStudio::Model::FanConstantVolume.new(@model)
    plain.setMaximumFlowRate(OpenStudio.convert(4000.0, 'cfm', 'm^3/s').get)
    apply_standard('90.1-2013')
    fan = @model.getFanConstantVolumeByName('RTU Fan').get
    assert_in_delta(0.71, fan.motorEfficiency, 1e-9)
    impeller = plain.fanEfficiency / plain.motorEfficiency
    assert_in_delta(impeller * 0.71, fan.fanEfficiency, 1e-6)
  end

  def test_a_stated_schedule_that_is_gone_is_a_warning
    @hvac.apply_hvac(@model, full_spec, strict: true)
    loop = @model.getAirLoopHVACByName('RTU').get
    loop.setAvailabilitySchedule(@model.alwaysOnDiscreteSchedule)
    @model.getScheduleByName('Hours').get.remove
    sink = OpenStudio::StringStreamLogSink.new
    sink.setLogLevel(OpenStudio::Warn)
    @stated.restore(loop)
    assert(sink.logMessages.any? { |message| message.logMessage.include?("RTU: the spec's setAvailabilitySchedule Hours is no longer in the model") })
    assert_equal('StayOff', loop.nightCycleControlType, 'the other values are still put back')
  ensure
    sink&.disable
  end

  def test_a_value_openstudio_refuses_is_a_warning
    @hvac.apply_hvac(@model, full_spec, strict: true)
    coil = @model.getCoilCoolingDXSingleSpeedByName('RTU DX').get
    record = JSON.parse(coil.additionalProperties.getFeatureAsString('hvac_stated_values').get)
    record['values'] = { 'setAvailabilitySchedule' => { 'on' => 'CoilCoolingDXSingleSpeed', 'args' => [1.0] } }.merge(record['values'])
    coil.additionalProperties.setFeature('hvac_stated_values', record.to_json)
    coil.setRatedCOP(4.0)
    sink = OpenStudio::StringStreamLogSink.new
    sink.setLogLevel(OpenStudio::Warn)
    @stated.restore(coil)
    assert(sink.logMessages.any? { |message| message.logMessage.include?('RTU DX: a value the spec states was not put back') })
    assert_in_delta(2.6, coil.ratedCOP, 1e-9, 'the other values are still put back')
  ensure
    sink&.disable
  end

  # --- what a standard adds ---

  # A standard that requires everything of every air loop.
  class DemandingStandard < ASHRAE9012013
    def air_loop_hvac_energy_recovery_ventilator_required?(_air_loop, _climate_zone) = true
    def air_loop_hvac_demand_control_ventilation_required?(_air_loop, _climate_zone) = true
    def air_loop_hvac_supply_air_temperature_reset_required?(_air_loop, _climate_zone) = true
  end

  def requirements(name)
    standard = DemandingStandard.new.extend(@stated::Keeper)
    loop = @model.getAirLoopHVACByName(name).get
    %i[air_loop_hvac_energy_recovery_ventilator_required? air_loop_hvac_demand_control_ventilation_required?
       air_loop_hvac_supply_air_temperature_reset_required?].map { |method| standard.public_send(method, loop, CLIMATE_ZONE) }
  end

  def test_a_standard_adds_no_equipment_and_no_control_the_spec_settles
    oa = { obj_type: 'FanConstantVolume', name: 'Fan' }
    @hvac.apply_hvac(@model, { air_system_info: [
      { name: 'Settled', supply_components: [oa], oa_control: { ventilation: { dcv: true } }, controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] },
      { name: 'Open', supply_components: [oa.merge(name: 'Fan B')], oa_control: {} }
    ] })
    OpenStudio::Model::AirLoopHVAC.new(@model).setName('Not from a spec')
    assert_equal([false, false, false], requirements('Settled'))
    assert_equal([false, true, true], requirements('Open'), 'only equipment is settled by leaving it out')
    assert_equal([true, true, true], requirements('Not from a spec'))
  end

  # A new efficiency method on Standard has to be one the stated values are kept from.
  def test_every_efficiency_method_of_a_standard_is_covered
    methods = Standard.instance_methods.grep(/_apply_efficiency_and_curves\z|_apply_prototype_fan_pressure_rise\z|_apply_standard_minimum_motor_efficiency\z/)
    assert_operator(methods.size, :>, 15)
    assert_empty(methods - @stated::Keeper::EQUIPMENT_METHODS)
    (@stated::Keeper::EQUIPMENT_METHODS + @stated::Keeper::AIR_LOOP_METHODS).each { |name| assert(Standard.method_defined?(name), "Standard has no #{name}") }
  end

  def test_the_flag_takes_true_false_or_fill
    assert_empty(@hvac.check_hvac_spec(@model, { apply_standard_sizing_and_controls: 'fill' })[:errors])
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, { apply_standard_sizing_and_controls: 'Fill' }) }
    assert_match(/apply_standard_sizing_and_controls "Fill" is not one of true, false, "fill"/, error.message)
  end

  def test_a_pump_keeps_the_control_type_stated_beside_a_named_curve
    pump = @hvac.build_component(@model, obj_type: 'PumpVariableSpeed', name: 'P', vsd_control_type: 'VSD No Reset', pump_ctrl_type: 'Continuous')
    assert_equal('Continuous', pump.pumpControlType)
  end
end
