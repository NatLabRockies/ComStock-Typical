require 'English'
require 'json'
require_relative '../../../helpers/minitest_helper'
require_relative 'legacy_reference'
require_relative 'model_parity'

# The packaged coil presets in components/data/coil_presets.json replaced the curve sets written
# into the component creators. Every packaged set, and every alias, is built here through the
# factory and compared field by field with what the creator built for the same type string at the
# hvac-creator-pre-cutover tag - so the data is checked against its source, not against itself.
class TestHVACCreatorPresets < Minitest::Test
  include ModelParity

  COMPOSERS_PATH = File.expand_path('../../../../lib/openstudio-standards/hvac/creator/composers.rb', __dir__).freeze
  COIL_NAME = 'Test Coil'.freeze

  # obj_type => how the pinned creator builds that coil for a type string (nil = its default branch)
  LEGACY_BUILDERS = {
    'CoilCoolingDXSingleSpeed' => ->(hvac, model, type) { hvac.create_coil_cooling_dx_single_speed(model, name: COIL_NAME, type: type) },
    'CoilCoolingDXTwoSpeed' => ->(hvac, model, type) { hvac.create_coil_cooling_dx_two_speed(model, name: COIL_NAME, type: type) },
    'CoilHeatingDXSingleSpeed' => ->(hvac, model, type) { hvac.create_coil_heating_dx_single_speed(model, name: COIL_NAME, type: type) },
    'CoilCoolingWaterToAirHeatPump' => lambda do |hvac, model, type|
      hvac.create_coil_cooling_water_to_air_heat_pump_equation_fit(model, model.getPlantLoopByName('Loop').get, name: COIL_NAME, type: type)
    end,
    'CoilHeatingWaterToAirHeatPump' => lambda do |hvac, model, type|
      hvac.create_coil_heating_water_to_air_heat_pump_equation_fit(model, model.getPlantLoopByName('Loop').get, name: COIL_NAME, type: type)
    end
  }.freeze

  WATER_SIDE = ['CoilCoolingWaterToAirHeatPump', 'CoilHeatingWaterToAirHeatPump'].freeze

  def legacy_hvac
    skip("pinned legacy reference unavailable: #{LegacyReference.unavailable_reason}") unless LegacyReference.available?

    LegacyReference.hvac
  end

  def preset_data
    OpenstudioStandards::HVAC::Coefficients.preset_data
  end

  def new_model(obj_type)
    model = OpenStudio::Model::Model.new
    OpenStudio::Model::PlantLoop.new(model).setName('Loop') if WATER_SIDE.include?(obj_type)
    model
  end

  # Build a coil through the factory from a preset, returning the model and the build context.
  def build_from_preset(obj_type, preset)
    model = new_model(obj_type)
    context = OpenstudioStandards::HVAC::BuildContext.new(model)
    spec = { obj_type: obj_type, name: COIL_NAME, preset: preset }
    if WATER_SIDE.include?(obj_type)
      context.register_plant_loop('Loop', model.getPlantLoopByName('Loop').get)
      spec[:plant_loop_name] = 'Loop'
    end
    OpenstudioStandards::HVAC::ComponentFactory.build(spec, context)
    [model, context]
  end

  def build_legacy(obj_type, type)
    model = new_model(obj_type)
    LEGACY_BUILDERS.fetch(obj_type).call(legacy_hvac, model, type)
    model
  end

  # The type string the creator was called with for a set: 'default' was its catch-all branch.
  def legacy_type(set_name)
    set_name == 'default' ? nil : set_name
  end

  def assert_preset_matches_creator(obj_type, preset, legacy_type_string)
    legacy = build_legacy(obj_type, legacy_type_string)
    composed, context = build_from_preset(obj_type, preset)
    # The creator built a PSZ-AC heating coil's defrost curve twice and attached the second; the
    # packaged set builds it once. Remove the stray, as test_composers does.
    if obj_type == 'CoilHeatingDXSingleSpeed' && preset == 'PSZ-AC'
      authored = "#{COIL_NAME} Defrost EIR Func of Temp Curve"
      legacy.getCurveByName(authored).get.remove
      legacy.getCurveByName("#{authored} 1").get.setName(authored)
    end
    assert_model_parity(legacy, composed)
    context
  end

  def test_every_packaged_set_matches_its_creator
    LEGACY_BUILDERS.each_key do |obj_type|
      preset_data.fetch(obj_type).fetch('sets').each_key do |set_name|
        context = assert_preset_matches_creator(obj_type, set_name, legacy_type(set_name))
        assert_empty(context.messages, "#{obj_type} '#{set_name}' should resolve without a warning")
      end
    end
  end

  # The VRF condensing unit is built from vrf_info, not the component registry; its curve_type names the set.
  # The sets the creator had are compared with it; the sets added since from curve tables have no
  # creator to compare with (test_curve_sets.rb covers them).
  def test_every_vrf_set_matches_its_creator
    sets = preset_data.fetch('AirConditionerVariableRefrigerantFlow').fetch('sets')
    assert_equal(['OS default', 'default', 'Daikin TRACE REYQ', 'WC_Daikin'], sets.keys)
    ['OS default', 'default'].each do |set_name|
      legacy = OpenStudio::Model::Model.new
      legacy_hvac.create_air_conditioner_variable_refrigerant_flow(legacy, name: 'Test VRF', type: legacy_type(set_name))
      composed = OpenStudio::Model::Model.new
      context = OpenstudioStandards::HVAC::BuildContext.new(composed)
      OpenstudioStandards::HVAC::ComponentFactory.build_air_conditioner_vrf({ name: 'Test VRF', curve_type: set_name }, context)
      assert_model_parity(legacy, composed)
      assert_empty(context.messages, "VRF set #{set_name} should resolve without a warning")
    end
  end

  def test_a_water_cooled_vrf_unit_is_refused
    context = OpenstudioStandards::HVAC::BuildContext.new(OpenStudio::Model::Model.new)
    assert_raises(ArgumentError) do
      OpenstudioStandards::HVAC::ComponentFactory.build_air_conditioner_vrf({ name: 'WC', condenser_type: 'WaterCooled' }, context)
    end
  end

  # An alias names a type string the creator sent to the same branch as its set, so it builds the same coil.
  def test_every_alias_matches_its_creator
    LEGACY_BUILDERS.each_key do |obj_type|
      preset_data.fetch(obj_type).fetch('sets').each_value do |set|
        (set['aliases'] || []).each do |alias_name|
          context = assert_preset_matches_creator(obj_type, alias_name, alias_name)
          assert_empty(context.messages, "#{obj_type} alias '#{alias_name}' should resolve without a warning")
        end
      end
    end
  end

  # The creators sent any unrecognized type string to their default branch; the data does the same,
  # but says so, so a mistyped preset is visible.
  def test_an_unpackaged_preset_falls_back_with_a_warning
    context = assert_preset_matches_creator('CoilCoolingDXSingleSpeed', 'No Such Preset', 'No Such Preset')
    assert_equal(1, context.messages.size)
    assert_match(/not packaged; using the 'default' set/, context.messages.first[:message])
  end

  def test_explicit_keys_override_the_preset
    model = OpenStudio::Model::Model.new
    context = OpenstudioStandards::HVAC::BuildContext.new(model)
    coil = OpenstudioStandards::HVAC::ComponentFactory.build(
      { obj_type: 'CoilHeatingDXSingleSpeed', name: COIL_NAME, preset: 'PSZ-AC', rated_cop: 4.1, crankcase_heater_capacity_w: 0.0 }, context
    ).to_CoilHeatingDXSingleSpeed.get
    assert_in_delta(4.1, coil.ratedCOP, 1e-9, 'rated_cop overrides the preset COP')
    assert_in_delta(0.0, coil.crankcaseHeaterCapacity, 1e-9, 'an explicit crankcase capacity overrides the PSZ-AC 50 W')
    assert_in_delta(-12.2, coil.minimumOutdoorDryBulbTemperatureforCompressorOperation, 1e-9, 'unspecified keys keep the preset value')
  end

  def test_an_unnamed_coil_takes_the_packaged_default_name
    model = OpenStudio::Model::Model.new
    context = OpenstudioStandards::HVAC::BuildContext.new(model)
    coil = OpenstudioStandards::HVAC::ComponentFactory.build({ obj_type: 'CoilHeatingDXSingleSpeed', preset: 'default' }, context)
    assert_equal('1spd DX Htg Coil', coil.name.get)
    assert(model.getCurveByName('1spd DX Htg Coil Defrost EIR Func of Temp Curve').is_initialized, 'curve names follow the coil name')
  end

  # Water-to-air heat pump curves are shared: a second coil reuses the first coil's curves.
  def test_shared_curves_are_reused
    model = new_model('CoilCoolingWaterToAirHeatPump')
    context = OpenstudioStandards::HVAC::BuildContext.new(model)
    context.register_plant_loop('Loop', model.getPlantLoopByName('Loop').get)
    2.times do |i|
      OpenstudioStandards::HVAC::ComponentFactory.build({ obj_type: 'CoilCoolingWaterToAirHeatPump', name: "Coil #{i}", preset: 'default',
                                                          plant_loop_name: 'Loop' }, context)
    end
    names = model.getCurves.map { |c| c.name.get }
    assert_equal(1, names.count('Water to Air Heat Pump Total Cooling Capacity Curve'))
  end

  # Every preset the composers name for these coil types is packaged, so none of them builds through
  # the fallback. Read from the composer source so a new composer is covered without editing here.
  def test_every_preset_the_composers_use_is_packaged
    source = File.read(COMPOSERS_PATH)
    used = source.scan(/obj_type: '(#{LEGACY_BUILDERS.keys.join('|')})'[^}]*?preset: '([^']+)'/m).uniq
    refute_empty(used)
    used.each do |obj_type, preset|
      sets = preset_data.fetch(obj_type).fetch('sets')
      known = sets.key?(preset) || sets.values.any? { |set| (set['aliases'] || []).include?(preset) }
      assert(known, "composers.rb builds #{obj_type} with preset '#{preset}', which coil_presets.json does not list")
    end
  end

  def test_curve_definitions_are_checked
    model = OpenStudio::Model::Model.new
    context = OpenstudioStandards::HVAC::BuildContext.new(model)
    coefficients = OpenstudioStandards::HVAC::Coefficients
    assert_raises(ArgumentError) { coefficients.build_curve(context, { type: 'Quadratic', coefficients: [1.0, 0.0] }) }
    assert_raises(ArgumentError) { coefficients.build_curve(context, { type: 'Quartic', coefficients: [1.0] }) }
    curve = coefficients.build_curve(context, { type: 'Linear', coefficients: [0.8, 0.2], name: '{coil_name} PLF', min_x: 0.0, max_x: 1.0 },
                                     substitutions: { '{coil_name}' => 'Coil A' })
    assert_equal('Coil A PLF', curve.name.get)
    assert_in_delta(0.2, curve.to_CurveLinear.get.coefficient2x, 1e-12)
  end
end
