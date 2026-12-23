require_relative '../../../helpers/minitest_helper'

# apply_hvac records which spec keys the builders read, lists the keys nothing read (they have no
# effect on the model), and names the spec path an error came from.
class TestHVACCreatorSpecAudit < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @hvac = OpenstudioStandards::HVAC
    @audit = @hvac::SpecAudit.new
  end

  def wrap(spec)
    @hvac::SpecHash.wrap(spec, @audit)
  end

  def hot_water_loop(extra = {}, boiler = {})
    { name: 'HW', design_info: { loop_type: 'Heating' },
      supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler 1' }.merge(boiler)]] }.merge(extra)
  end

  # --- SpecHash ---

  def test_wrap_symbolizes_keys_and_gives_every_object_its_path
    spec = wrap('plant_loop_info' => [{ 'name' => 'HW', 'supply_branches' => [[{ 'obj_type' => 'BoilerHotWater' }]] }])
    loop = spec.peek(:plant_loop_info).first
    assert_equal('', spec.path)
    assert_equal('plant_loop_info[0]', loop.path)
    assert_equal('plant_loop_info[0].supply_branches[0][0]', loop.peek(:supply_branches)[0][0].path)
    assert_equal('plant_loop_info[0].name', loop.path_to(:name))
    assert_kind_of(Hash, loop)
  end

  def test_every_way_a_builder_reads_a_key_counts
    spec = wrap(a: 1, b: 2, c: { d: 3 }, e: 4, f: 5, g: 6)
    @audit.recording do
      spec[:a]
      spec.fetch(:b)
      spec.dig(:c, :d)
      spec.key?(:e)
      spec.values_at(:f)
    end
    assert_equal(['g'], @audit.unread(spec))
  end

  def test_iterating_pairs_or_values_reads_every_key
    pairs = wrap(a: 1, b: 2)
    values = wrap(c: 3, d: 4)
    mapped = wrap(e: 5)
    @audit.recording do
      pairs.each { |_key, _value| nil }
      values.each_value { |_value| nil }
      mapped.map { |key, value| [key, value] }
    end
    assert_empty(@audit.unread(pairs) + @audit.unread(values) + @audit.unread(mapped))
  end

  def test_listing_keys_or_peeking_is_not_a_read
    spec = wrap(a: 1, b: 2)
    @audit.recording do
      spec.keys
      spec.each_key { |_key| nil }
      spec.peek(:a)
      spec.size
    end
    assert_equal(%w[a b], @audit.unread(spec))
  end

  def test_reads_outside_the_recording_block_are_not_counted
    spec = wrap(a: 1)
    spec[:a]
    assert_equal(['a'], @audit.unread(spec))
  end

  def test_merge_and_dup_keep_recording_under_the_same_path
    spec = wrap(coil: { capacity_w: 1000.0, cop: 3.0 })
    @audit.recording do
      merged = spec[:coil].merge(obj_type: 'CoilCoolingDXSingleSpeed')
      assert_instance_of(@hvac::SpecHash, merged)
      assert_equal('coil', merged.path)
      merged[:capacity_w]
      spec[:coil].dup[:cop]
    end
    assert_empty(@audit.unread(spec))
  end

  # --- SpecAudit#unread ---

  def test_an_object_nothing_read_is_listed_once_by_its_own_path
    spec = wrap(zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'ZoneHVACUnitHeater', name: 'UH' }] }])
    @audit.recording do
      zone = spec[:zone_info].first
      zone[:zone_name]
      zone[:zone_equipment]
    end
    assert_equal(['zone_info[0].zone_equipment[0]'], @audit.unread(spec))
  end

  def test_an_unread_key_holding_an_object_is_listed_without_its_contents
    spec = wrap(name: 'AHU', design_info: { des_cool_sat_f: 55.0, sizing_option: 'Coincident' })
    @audit.recording { spec[:name] }
    assert_equal(['design_info'], @audit.unread(spec))
  end

  def test_null_values_and_caller_keys_are_not_listed
    spec = wrap(apply_standard_sizing_and_controls: true, description: nil, schedules: [])
    assert_equal(['schedules'], @audit.unread(spec))
  end

  # --- apply_hvac ---

  def test_apply_hvac_lists_a_key_no_builder_read
    context = @hvac.apply_hvac(@model, { plant_loop_info: [hot_water_loop(not_a_loop_key: 1)] })
    assert_equal(['plant_loop_info[0].not_a_loop_key'], context.unread_keys)
    warnings = context.messages.select { |message| message[:level] == OpenStudio::Warn }
    assert_equal(1, warnings.size, 'an ignored key is a warning')
    assert_match(/no effect:\n  plant_loop_info\[0\]\.not_a_loop_key/, warnings.first[:message])
  end

  def test_apply_hvac_reads_every_key_of_a_spec_that_takes_effect
    context = @hvac.apply_hvac(@model, { plant_loop_info: [hot_water_loop({}, eff: 0.9, capacity_btuh: 500_000.0)] })
    assert_empty(context.unread_keys)
  end

  def test_string_keyed_spec_is_tracked_too
    spec = JSON.parse(JSON.generate(plant_loop_info: [hot_water_loop(not_a_loop_key: 1)]))
    assert_equal(['plant_loop_info[0].not_a_loop_key'], @hvac.apply_hvac(@model, spec).unread_keys)
  end

  # The legacy name is consulted only when the schema name is absent, so given both it has no effect.
  def test_a_key_shadowed_by_its_alias_is_listed
    OpenStudio::Model::ThermalZone.new(@model).setName('Zone 1')
    position = { sequential_cool_fraction: 0.5, sequential_cooling_fraction: 0.25 }
    zone = { zone_name: 'Zone 1',
             zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'BB', equipment_list_position: position }] }
    context = @hvac.apply_hvac(@model, { zone_info: [zone] })
    assert_equal(['zone_info[0].zone_equipment[0].equipment_list_position.sequential_cooling_fraction'], context.unread_keys)
  end

  def test_strict_build_refuses_a_key_no_builder_read
    error = assert_raises(ArgumentError) do
      @hvac.apply_hvac(@model, { plant_loop_info: [hot_water_loop(not_a_loop_key: 1)] }, strict: true)
    end
    # With json_schemer installed the schema check refuses the key first, by its JSON pointer.
    assert_match(%r{plant_loop_info\[0\]\.not_a_loop_key|/plant_loop_info/0}, error.message)
  end

  # --- error location ---

  def test_an_error_names_the_spec_path_of_the_component_it_came_from
    error = assert_raises(@hvac::SpecError) do
      @hvac.apply_hvac(@model, { plant_loop_info: [hot_water_loop({}, eff: -0.8)] })
    end
    assert_equal('plant_loop_info[0].supply_branches[0][0]', error.path)
    assert_match(/\Aplant_loop_info\[0\]\.supply_branches\[0\]\[0\]: OpenStudio rejected -0\.8/, error.message)
    assert_kind_of(ArgumentError, error)
  end

  def test_a_loop_level_error_names_the_loop_entry
    loop = hot_water_loop(design_info: { loop_type: 'Lukewarm' })
    error = assert_raises(@hvac::SpecError) { @hvac.apply_hvac(@model, { plant_loop_info: [loop] }) }
    assert_equal('plant_loop_info[0]', error.path)
  end

  def test_a_builder_called_directly_with_a_plain_hash_raises_unchanged
    context = @hvac::BuildContext.new(@model)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', eff: -0.8 }, context)
    end
    refute_kind_of(@hvac::SpecError, error)
  end
end
