require_relative '../../../helpers/minitest_helper'

# The packaged curve sets live in components/data/curve_sets.json. A component spec's curve_type
# names one: the component takes the set's curves, after a preset and before the spec's own curve
# keys. A set the data does not hold is a warning, and the component keeps its default curves.
# The VRF condensing unit's curve_type names a preset in vrf_presets.json.
class TestHVACCreatorCurveSets < Minitest::Test
  SCHEMA_PATH = File.expand_path('../../../../lib/openstudio-standards/hvac/hvac_creator_schema.json', __dir__)

  # Keys a spec of the type needs beside its obj_type and curve_type.
  REQUIRED = {
    'HeatPumpPlantLoopEIRCooling' => { condenser_type: 'AirSource' },
    'HeatPumpPlantLoopEIRHeating' => { condenser_type: 'AirSource' }
  }.freeze

  # Types that declare a curve_type and have no set in the packaged data.
  NO_SETS = %w[HeatPumpPlantLoopEIRCooling HeatPumpPlantLoopEIRHeating HeatPumpWaterToWaterEquationFitCooling HeatPumpWaterToWaterEquationFitHeating].freeze

  # Schema definition => the component types whose curve sets its curve_type may name.
  SCHEMA_DEFINITIONS = {
    'chillerEIRObj' => %w[ChillerElectricEIR],
    'dx_rated_performance' => %w[CoilCoolingDXSingleSpeed CoilHeatingDXSingleSpeed],
    'coilDXVSObj' => %w[CoilCoolingDXVariableSpeed],
    'coilDXTwoStageObj' => %w[CoilCoolingDXTwoSpeed],
    'coilCoolWAHPObj' => %w[CoilCoolingWaterToAirHeatPump],
    'coilHeatWAHPObj' => %w[CoilHeatingWaterToAirHeatPump],
    'hpPlantLoopEIRObj' => %w[HeatPumpPlantLoopEIRCooling HeatPumpPlantLoopEIRHeating],
    'hpWWEFObj' => %w[HeatPumpWaterToWaterEquationFitCooling HeatPumpWaterToWaterEquationFitHeating]
  }.freeze

  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @hvac = OpenstudioStandards::HVAC
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @data = @hvac::Coefficients.curve_set_data
  end

  # The curve an object holds in the field a setter fills.
  def curve_of(object, setter)
    getter = setter.sub(/\Aset/, '')
    value = object.public_send(getter[0].downcase + getter[1..])
    value.respond_to?(:is_initialized) ? value.get : value
  end

  def cast(object, obj_type)
    type = { 'CoilCoolingWaterToAirHeatPump' => 'CoilCoolingWaterToAirHeatPumpEquationFit',
             'CoilHeatingWaterToAirHeatPump' => 'CoilHeatingWaterToAirHeatPumpEquationFit' }.fetch(obj_type, obj_type)
    object.public_send("to_#{type}").get
  end

  def spec_for(obj_type, set_name, set)
    spec = { obj_type: obj_type, name: "#{obj_type} #{set_name}", curve_type: set_name }.merge(REQUIRED.fetch(obj_type, {}))
    spec[:speeds] = set['speeds'].map { { cop: 4.0 } } if set['speeds']
    spec
  end

  def assert_curves(object, curves, label)
    curves.each do |setter, definition|
      curve = curve_of(object, setter)
      assert_equal(definition['name'], curve.name.get, "#{label} #{setter}")
      assert_equal("OS_Curve_#{definition['type']}", curve.iddObjectType.valueName, "#{label} #{setter}")
    end
  end

  # --- the data ---

  def test_every_set_builds_and_gives_the_component_its_curves
    refute_empty(@data)
    @data.each do |obj_type, entry|
      entry['sets'].each do |set_name, set|
        object = cast(@factory.build(spec_for(obj_type, set_name, set), @ctx), obj_type)
        assert_curves(object, set['curves'], "#{obj_type} '#{set_name}'")
        next unless set['speeds']

        assert_equal(set['speeds'].size, object.speeds.size)
        set['speeds'].each_with_index { |curves, index| assert_curves(object.speeds[index], curves, "#{obj_type} '#{set_name}' speed #{index + 1}") }
      end
    end
    assert_empty(@ctx.messages)
  end

  # A curve is found by its name when it is shared, so one name must be one curve across every set.
  def test_a_curve_name_is_one_curve
    seen = {}
    each_definition = lambda do |definition|
      assert(definition['shared'], "#{definition['name']} should be shared")
      earlier = seen[definition['name']]
      assert_equal(earlier, definition, "curve name '#{definition['name']}' is given two definitions") if earlier
      seen[definition['name']] = definition
    end
    @data.each_value do |entry|
      entry['sets'].each_value do |set|
        (set['curves'] || {}).each_value(&each_definition)
        (set['speeds'] || []).each { |curves| curves.each_value(&each_definition) }
      end
    end
    @hvac::Coefficients.preset_data.fetch('AirConditionerVariableRefrigerantFlow').fetch('sets').each_value do |set|
      (set['curves'] || {}).each_value { |definition| each_definition.call(definition) if definition['shared'] }
    end
  end

  def test_components_that_take_one_set_share_its_curves
    2.times { |index| @factory.build({ obj_type: 'ChillerElectricEIR', name: "Chiller #{index}", curve_type: 'AirScrew' }, @ctx) }
    chillers = @model.getChillerElectricEIRs
    assert_equal(chillers[0].coolingCapacityFunctionOfTemperature.handle, chillers[1].coolingCapacityFunctionOfTemperature.handle)
    assert_equal(1, @model.getCurveBiquadratics.count { |curve| curve.name.get == 'AirScrew CAPfT' })
  end

  # A set may be left out of the packaged data, so the schema does not restrict curve_type to the
  # packaged names: it describes them.
  def test_the_schema_describes_the_packaged_sets
    defs = JSON.parse(File.read(SCHEMA_PATH))['$defs']
    SCHEMA_DEFINITIONS.each do |definition, obj_types|
      property = defs.fetch(definition).fetch('properties').fetch('curve_type')
      assert_nil(property['enum'], "#{definition}.curve_type should not be an enum")
      obj_types.flat_map { |obj_type| @hvac::Coefficients.curve_set_names(obj_type) }.uniq.each do |name|
        assert_includes(property['description'], name, "#{definition}.curve_type should name the packaged set '#{name}'")
      end
    end
    assert_equal(SCHEMA_DEFINITIONS.values.flatten.sort, @data.keys.sort, 'every packaged type should be reachable from a schema curve_type')
  end

  # A type whose sets are left out keeps an empty sets object, to which sets can be added.
  def test_types_with_no_packaged_set_keep_an_empty_sets_object
    NO_SETS.each do |obj_type|
      assert_equal({}, @data.fetch(obj_type).fetch('sets'), obj_type)
      assert_empty(@hvac::Coefficients.curve_set_names(obj_type))
    end
    refute_match(/trane|rtwd|mac230|wvmc/i, File.read(File.expand_path('../../../../lib/openstudio-standards/hvac/components/data/curve_sets.json', __dir__)))
  end

  # --- reading curve_type ---

  def test_a_curve_type_that_is_not_available_warns_and_keeps_the_default_curves
    plain = @factory.build({ obj_type: 'ChillerElectricEIR', name: 'Plain' }, @ctx).to_ChillerElectricEIR.get
    chiller = @factory.build({ obj_type: 'ChillerElectricEIR', name: 'CH-1', curve_type: 'AirScrol' }, @ctx).to_ChillerElectricEIR.get
    assert_equal(["ChillerElectricEIR 'CH-1': curve_type 'AirScrol' is not available (the packaged sets are AirScroll, AirScrew, AirRecip, WaterPosDispA); " \
                  'the default curves are used instead'], @ctx.messages.map { |message| message[:message] })
    assert_equal(plain.coolingCapacityFunctionOfTemperature.iddObjectType, chiller.coolingCapacityFunctionOfTemperature.iddObjectType)
    refute_match(/CAPfT/, chiller.coolingCapacityFunctionOfTemperature.name.get, 'the constructor curve stands')
  end

  # a cooling coil's set is not a heating coil's, though the definition they share describes both
  def test_a_set_of_another_component_type_is_not_available
    @factory.build({ obj_type: 'CoilHeatingDXSingleSpeed', name: 'HC', curve_type: 'Daikin 17' }, @ctx)
    assert_match(/CoilHeatingDXSingleSpeed 'HC': curve_type 'Daikin 17' is not available \(the packaged sets are Daikin VRV REYQ\)/, @ctx.messages.first[:message])
  end

  def test_a_curve_type_on_a_type_with_no_packaged_set_warns_and_builds
    heat_pump = @factory.build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'AWHP', condenser_type: 'AirSource', curve_type: 'Some Unit' }, @ctx)
    assert(heat_pump.to_HeatPumpPlantLoopEIRHeating.is_initialized)
    assert_equal(["HeatPumpPlantLoopEIRHeating 'AWHP': curve_type 'Some Unit' is not available (no curve sets are packaged for HeatPumpPlantLoopEIRHeating); " \
                  'the default curves are used instead'], @ctx.messages.map { |message| message[:message] })
    @factory.build({ obj_type: 'HeatPumpWaterToWaterEquationFitCooling', name: 'WWHP', curve_type: 'Some Unit' }, @ctx)
    assert_match(/no curve sets are packaged for HeatPumpWaterToWaterEquationFitCooling/, @ctx.messages.last[:message])
  end

  def test_a_preset_stands_when_the_curve_type_is_not_available
    coil = @factory.build({ obj_type: 'CoilHeatingDXSingleSpeed', name: 'HC', preset: 'PSZ-AC', curve_type: 'No Such Set' }, @ctx).to_CoilHeatingDXSingleSpeed.get
    with_preset = @factory.build({ obj_type: 'CoilHeatingDXSingleSpeed', name: 'HC 2', preset: 'PSZ-AC' }, @ctx).to_CoilHeatingDXSingleSpeed.get
    assert_equal(with_preset.totalHeatingCapacityFunctionofTemperatureCurve.iddObjectType, coil.totalHeatingCapacityFunctionofTemperatureCurve.iddObjectType)
    assert_in_delta(-12.2, coil.minimumOutdoorDryBulbTemperatureforCompressorOperation, 1e-9)
    assert_equal(1, @ctx.messages.size)
  end

  def test_a_variable_speed_coil_with_an_unavailable_set_keeps_its_default_curves
    coil = @factory.build({ obj_type: 'CoilCoolingDXVariableSpeed', name: 'VS', curve_type: 'No Such Unit', speeds: [{ cop: 4.0 }, { cop: 3.5 }] }, @ctx)
    assert_equal(2, coil.to_CoilCoolingDXVariableSpeed.get.speeds.size)
    assert_match(/CoilCoolingDXVariableSpeed 'VS': curve_type 'No Such Unit' is not available .*the default curves are used instead/, @ctx.messages.first[:message])
  end

  # A strict build raises every warning, this one included.
  def test_a_strict_build_refuses_a_curve_type_that_is_not_available
    strict = @hvac::BuildContext.new(@model, strict: true)
    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'ChillerElectricEIR', name: 'CH-1', curve_type: 'AirScrol' }, strict) }
    assert_match(/strict HVAC creator spec: .*curve_type 'AirScrol' is not available/, error.message)
  end

  def test_the_two_speed_coil_takes_a_curve_set
    coil = @factory.build({ obj_type: 'CoilCoolingDXTwoSpeed', name: 'CC', preset: 'default', curve_type: 'Default' }, @ctx).to_CoilCoolingDXTwoSpeed.get
    assert_equal('DXTS COOLfTEMP', coil.totalCoolingCapacityFunctionOfTemperatureCurve.name.get)
    assert_equal('DXTS LowSpeed EIRfTEMP', coil.lowSpeedEnergyInputRatioFunctionOfTemperatureCurve.name.get)
    assert_in_delta(0.69, coil.ratedLowSpeedSensibleHeatRatio.get, 1e-9, 'the preset fields stand')
    assert_empty(@ctx.messages)
  end

  def test_a_curve_type_replaces_a_presets_curves_and_keeps_its_fields
    coil = @factory.build({ obj_type: 'CoilHeatingDXSingleSpeed', name: 'HC', preset: 'PSZ-AC', curve_type: 'Daikin VRV REYQ' }, @ctx).to_CoilHeatingDXSingleSpeed.get
    assert_equal('Daikin IV REYQ HeatCapfTemp', coil.totalHeatingCapacityFunctionofTemperatureCurve.name.get)
    assert_equal('Daikin IV REYQ Heating PLF', coil.partLoadFractionCorrelationCurve.name.get)
    assert_in_delta(-12.2, coil.minimumOutdoorDryBulbTemperatureforCompressorOperation, 1e-9, 'the preset fields stand')
  end

  def test_a_curve_key_of_the_spec_overrides_the_curve_type
    own = { type: 'Biquadratic', name: 'My CapFT', coefficients: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0] }
    coil = @factory.build({ obj_type: 'CoilCoolingDXSingleSpeed', name: 'CC', curve_type: 'Daikin 17', cap_ft: own }, @ctx).to_CoilCoolingDXSingleSpeed.get
    assert_equal('My CapFT', coil.totalCoolingCapacityFunctionOfTemperatureCurve.name.get)
    assert_equal('Daikin RKB24AXVJU EIRfTEMP', coil.energyInputRatioFunctionOfTemperatureCurve.name.get)
  end

  def test_a_plant_loop_heat_pump_takes_its_curves_from_the_spec
    flat = { type: 'Biquadratic', coefficients: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0], min_x: -40.0, max_x: 100.0, min_y: -40.0, max_y: 100.0 }
    %w[HeatPumpPlantLoopEIRHeating HeatPumpPlantLoopEIRCooling].each do |obj_type|
      plain = @factory.build({ obj_type: obj_type, name: "#{obj_type} plain", condenser_type: 'AirSource' }, @ctx).public_send("to_#{obj_type}").get
      heat_pump = @factory.build({ obj_type: obj_type, name: "#{obj_type} own", condenser_type: 'AirSource', cap_ft: flat.merge(name: "#{obj_type} Cap"), eir_ft: flat.merge(name: "#{obj_type} EIR"),
                                   eir_fplr: { type: 'Quadratic', name: "#{obj_type} PLR", coefficients: [1.25, -0.25, 0.0] } }, @ctx).public_send("to_#{obj_type}").get
      curves = ->(unit) { [unit.capacityModifierFunctionofTemperatureCurve, unit.electricInputtoOutputRatioModifierFunctionofTemperatureCurve, unit.electricInputtoOutputRatioModifierFunctionofPartLoadRatioCurve] }
      assert_equal(["#{obj_type} Cap", "#{obj_type} EIR", "#{obj_type} PLR"], curves.call(heat_pump).map { |curve| curve.name.get })
      assert_empty(curves.call(plain).map { |curve| curve.name.get } & curves.call(heat_pump).map { |curve| curve.name.get })
    end
    assert_empty(@ctx.messages)
  end

  def test_no_curve_type_leaves_the_constructor_curves
    plain = @factory.build({ obj_type: 'ChillerElectricEIR', name: 'CH-1' }, @ctx).to_ChillerElectricEIR.get
    refute_match(/CAPfT/, plain.coolingCapacityFunctionOfTemperature.name.get)
  end

  # --- the variable-speed coil ---

  def test_a_variable_speed_set_is_for_a_coil_with_its_number_of_speeds
    error = assert_raises(ArgumentError) do
      @factory.build({ obj_type: 'CoilCoolingDXVariableSpeed', name: 'VS', curve_type: 'Daikin Rebel', speeds: [{ cop: 4.0 }, { cop: 3.5 }] }, @ctx)
    end
    assert_match(/curve_type 'Daikin Rebel' holds the curves of a 4-speed coil, and the spec gives 2 speeds/, error.message)
  end

  def test_the_daikin_rebel_top_speed_takes_the_full_speed_curve
    coil = @factory.build({ obj_type: 'CoilCoolingDXVariableSpeed', name: 'VS', curve_type: 'Daikin Rebel', speeds: Array.new(4) { { cop: 4.0 } } }, @ctx)
    speeds = coil.to_CoilCoolingDXVariableSpeed.get.speeds
    assert_equal(['Daikin Rebel RTU Cooling EIRFT2'] * 3 + ['Daikin Rebel RTU Cooling EIRFT'], speeds.map { |speed| speed.energyInputRatioFunctionofTemperatureCurve.name.get })
  end

  def test_the_curves_of_a_speed_override_the_set
    own = { type: 'Quadratic', name: 'My EIRFF', coefficients: [1.0, 0.0, 0.0] }
    speeds = [{ cop: 4.8 }, { cop: 4.6, curves: { eir_ff: own } }, { cop: 4.1 }]
    coil = @factory.build({ obj_type: 'CoilCoolingDXVariableSpeed', name: 'VS', curve_type: 'Carrier WeatherExpert', speeds: speeds }, @ctx)
    built = coil.to_CoilCoolingDXVariableSpeed.get.speeds
    assert_equal('My EIRFF', built[1].energyInputRatioFunctionofAirFlowFractionCurve.name.get)
    assert_equal('Carrier WeatherExpert EIRfFLOWFRAC', built[0].energyInputRatioFunctionofAirFlowFractionCurve.name.get)
    assert_equal('Carrier WeatherExpert Stage 2 EIRfTEMP', built[1].energyInputRatioFunctionofTemperatureCurve.name.get)
  end

  # --- the VRF condensing unit ---

  def vrf(curve_type)
    @factory.build_air_conditioner_vrf({ name: "VRF #{curve_type}", curve_type: curve_type }, @ctx)
  end

  def test_daikin_names_the_default_vrf_preset
    assert_equal('vrf_cool_cap_ratio_boundary', vrf('Daikin').coolingCapacityRatioBoundaryCurve.get.name.get)
    assert_empty(@ctx.messages)
  end

  # One curve of temperature covers the whole range of these units, so the boundary and
  # high-temperature curves the constructor makes are removed, not left in place.
  def test_a_single_range_vrf_set_removes_the_curves_it_does_not_have
    %w[Daikin\ TRACE\ REYQ WC_Daikin].each do |name|
      unit = vrf(name)
      refute(unit.coolingCapacityRatioBoundaryCurve.is_initialized, "#{name} cooling boundary")
      refute(unit.coolingCapacityRatioModifierFunctionofHighTemperatureCurve.is_initialized, "#{name} cooling high temperature")
      refute(unit.heatingEnergyInputRatioBoundaryCurve.is_initialized, "#{name} heating boundary")
      assert(unit.coolingCapacityRatioModifierFunctionofLowTemperatureCurve.is_initialized, "#{name} cooling low temperature")
      assert(unit.heatingCombinationRatioCorrectionFactorCurve.is_initialized, "#{name} heating combination ratio")
    end
    assert_equal('Daikin IV REYQ TRACE700 CoolCapfTemp VRF', @model.getAirConditionerVariableRefrigerantFlows.min_by { |unit| unit.name.get }
                                                                   .coolingCapacityRatioModifierFunctionofLowTemperatureCurve.get.name.get)
    assert_empty(@ctx.messages)
  end

  def test_every_vrf_set_forward_translates
    @hvac::Coefficients.preset_data.fetch('AirConditionerVariableRefrigerantFlow').fetch('sets').each_key { |name| vrf(name) }
    translator = OpenStudio::EnergyPlus::ForwardTranslator.new
    translator.translateModel(@model)
    assert_empty(translator.errors.map(&:logMessage))
  end
end
