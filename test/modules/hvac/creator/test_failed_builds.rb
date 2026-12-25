require_relative '../../../helpers/minitest_helper'

# What a spec that cannot be built leaves behind, and finding its errors without building it in the
# model: apply_hvac removes what a failed build added, check_hvac_spec builds in a copy and reports
# every error, and a system whose name is taken is refused.
class TestHVACCreatorFailedBuilds < Minitest::Test
  EXAMPLES_DIR = File.expand_path('../../../../lib/openstudio-standards/hvac/creator/examples', __dir__).freeze

  def setup
    @hvac = OpenstudioStandards::HVAC
    @model = OpenStudio::Model::Model.new
    ['Zone 1', 'Zone 2'].each { |name| OpenStudio::Model::ThermalZone.new(@model).setName(name) }
  end

  def hot_water_loop(name: 'HW', boiler: {})
    { name: name, design_info: { loop_type: 'Heating', supply_temp_f: 180.0 },
      supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: "#{name} Pump" }],
      supply_branches: [[{ obj_type: 'BoilerHotWater', name: "#{name} Boiler" }.merge(boiler)]],
      controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }] }
  end

  # An air loop with a hot water coil serving both zones, with a packaged unit and a baseboard in Zone 1.
  def spec
    { schedules: [{ name: 'Fan Hours', value: 1.0, type_limits: 'OnOff' }],
      plant_loop_info: [hot_water_loop],
      air_system_info: [{ name: 'AHU', oa_control: {}, controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }],
                          supply_components: [{ obj_type: 'CoilHeatingWater', name: 'AHU Coil', plant_loop_name: 'HW' },
                                              { obj_type: 'FanConstantVolume', name: 'AHU Fan', schedule_name: 'Fan Hours' }] }],
      zone_info: [{ zone_name: 'Zone 1', air_loop_name: 'AHU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' },
                    zone_equipment: [{ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC' },
                                     { obj_type: 'ZoneHVACBaseboardConvectiveWater', name: 'BB', hot_water_loop_name: 'HW' }] },
                  { zone_name: 'Zone 2', air_loop_name: 'AHU', air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeNoReheat' } }] }
  end

  # The spec with its last zone entry naming a fan efficiency OpenStudio refuses, so that everything
  # before it is built by then.
  def failing_spec
    failing = spec
    failing[:zone_info][1][:zone_equipment] = [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', fan_total_eff: 3.0 }]
    failing
  end

  def handles(model = @model)
    model.getModelObjects.map { |object| object.handle.to_s }.sort
  end

  # --- cleanup ---

  def test_a_failed_build_leaves_the_objects_the_model_had
    before = handles
    error = assert_raises(@hvac::SpecError) { @hvac.apply_hvac(@model, failing_spec) }
    assert_equal('zone_info[1].zone_equipment[0]', error.path)
    assert_equal(before, handles)
  end

  def test_the_corrected_spec_builds_under_its_own_names
    assert_raises(ArgumentError) { @hvac.apply_hvac(@model, failing_spec) }
    context = @hvac.apply_hvac(@model, spec, strict: true)
    assert_empty(context.renames)
    assert_equal(['AHU'], @model.getAirLoopHVACs.map { |loop| loop.name.get })
    assert_equal(['HW'], @model.getPlantLoops.map { |loop| loop.name.get })
  end

  # A strict build finds an unread key only when everything is built.
  def test_a_strict_build_refused_for_an_unread_key_is_cleaned_up
    before = handles
    unread = spec
    unread[:plant_loop_info][0][:not_a_loop_key] = 1
    assert_raises(ArgumentError) { @hvac.apply_hvac(@model, unread, strict: true) }
    assert_equal(before, handles)
  end

  # OpenStudio stops the process when it reads a packaged unit whose coil is gone, so the order of
  # removal matters; every example has other equipment.
  def test_every_example_can_be_taken_back
    Dir.glob("#{EXAMPLES_DIR}/*.json").each do |path|
      model = OpenStudio::Model::Model.new
      example = JSON.parse(File.read(path))
      zones = JSON.generate(example).scan(/"(?:control_zone_name|zone_name)":"([^"]+)"/).flatten.uniq
      zones.each { |name| OpenStudio::Model::ThermalZone.new(model).setName(name) }
      before = handles(model)
      example['fault_info'] = [{ 'fault_id' => 'No Fault', 'fault_type' => 'NoSuchFault' }]
      assert_raises(ArgumentError) { @hvac.apply_hvac(model, example) }
      assert_equal(before, handles(model), File.basename(path))
    end
  end

  # An object of the model that uses something the build added would be left without it.
  def test_what_the_model_now_uses_stays
    existing = OpenStudio::Model::AirLoopHVAC.new(@model)
    existing.setName('Old AHU')
    retrofit = { schedules: [{ name: 'New Hours', value: 1.0, type_limits: 'OnOff' }, { name: 'Unused Hours', value: 1.0, type_limits: 'OnOff' }],
                 air_system_info: [{ name: 'Old AHU', existing: true, availability: { schedule_name: 'New Hours' } }],
                 zone_info: [{ zone_name: 'Zone 1', zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', fan_total_eff: 3.0 }] }] }
    assert_raises(ArgumentError) { @hvac.apply_hvac(@model, retrofit) }
    assert_equal('New Hours', existing.availabilitySchedule.name.get)
    assert(@model.getScheduleByName('New Hours').is_initialized)
    refute(@model.getScheduleByName('Unused Hours').is_initialized)
  end

  # --- names that are taken ---

  def test_applying_a_spec_twice_is_refused
    @hvac.apply_hvac(@model, spec)
    before = handles
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, spec) }
    assert_match(/plant_loop_info\[0\]\.name 'HW' is the name of a plant loop already in the model/, error.message)
    assert_match(/air_system_info\[0\]\.name 'AHU' is the name of an air loop already in the model.*existing: true/, error.message)
    assert_equal(before, handles)
  end

  def test_names_can_be_reused_when_the_caller_says_so
    @hvac.apply_hvac(@model, spec)
    context = @hvac.apply_hvac(@model, spec, allow_name_reuse: true)
    assert_equal(['AHU', 'AHU 1'], @model.getAirLoopHVACs.map { |loop| loop.name.get }.sort)
    assert(context.renames.any? { |rename| rename.include?("name 'AHU' was not applied to the AirLoopHVAC") })
  end

  # The names of a group entry's systems are known once its zones are, so they are refused as built.
  def test_a_zone_group_entry_applied_twice_is_refused
    @model.getThermalZones.each { |zone| zone.additionalProperties.setFeature('zone_group', 'Office') }
    group = { air_system_info: [{ name: 'RTU', zone_group: 'Office', supply_components: [{ obj_type: 'FanConstantVolume', name: 'RTU Fan' }] }] }
    @hvac.apply_hvac(@model, group)
    before = handles
    error = assert_raises(@hvac::SpecError) { @hvac.apply_hvac(@model, group) }
    assert_match(/air_system_info\[0\]: name 'RTU - Zone 1' was not applied to the AirLoopHVAC.*Give the system a name of its own/, error.message)
    assert_equal(before, handles)
  end

  # --- check_hvac_spec ---

  def test_a_valid_spec_checks_out_and_leaves_the_model_alone
    before = @model.to_s
    check = @hvac.check_hvac_spec(@model, spec)
    assert_equal([true, [], []], check.values_at(:valid, :errors, :warnings))
    assert_equal(before, @model.to_s)
    @hvac.apply_hvac(@model, spec, strict: true)
  end

  def test_every_error_is_reported_with_its_path
    bad = spec
    bad[:plant_loop_info] << hot_water_loop(name: 'HW 2', boiler: { eff: -0.8 })
    bad[:plant_loop_info] << hot_water_loop(name: 'HW 3', boiler: { eff: -0.7 })
    components = bad[:air_system_info][0][:supply_components]
    components[1][:fan_total_eff] = 3.0
    components << { obj_type: 'CoilHeatingElectric', name: 'AHU Electric Coil', schedule_name: 'No Such Hours' }
    bad[:zone_info][0][:zone_equipment][0][:heating_type] = 'Coal'
    bad[:zone_info][1][:zone_name] = 'Zone 9'
    before = @model.to_s

    check = @hvac.check_hvac_spec(@model, bad, strict: false)
    refute(check[:valid])
    paths = check[:errors].map { |error| error[/\A[^:]+/] }
    assert_equal(['plant_loop_info[1].supply_branches[0][0]', 'plant_loop_info[2].supply_branches[0][0]',
                  'air_system_info[0].supply_components[1]', 'air_system_info[0].supply_components[2]',
                  'zone_info[0].zone_equipment[0]', 'zone_info[1]'], paths, check[:errors].join("\n"))
    assert_equal(before, @model.to_s)
  end

  # What a strict build refuses is an error in a strict check and a warning in one that is not.
  def test_what_only_a_strict_build_refuses
    unread = spec
    unread[:plant_loop_info][0][:supply_branches][0][0][:not_a_key] = 1
    strict = @hvac.check_hvac_spec(@model, unread)
    refute(strict[:valid])
    assert(strict[:errors].any? { |error| error.start_with?("plant_loop_info[0].supply_branches[0][0]: unrecognized key 'not_a_key'") }, strict[:errors].join("\n"))
    loose = @hvac.check_hvac_spec(@model, unread, strict: false)
    assert(loose[:valid])
    assert(loose[:warnings].any? { |warning| warning.include?("unrecognized key 'not_a_key'") })
  end

  def test_a_malformed_spec_reports_its_structure
    bad = spec
    bad[:plant_loop_info][0][:supply_branches][0][0][:obj_type] = 'BoilerSteamPunk'
    bad[:zone_info][0].delete(:zone_name)
    errors = @hvac.check_hvac_spec(@model, bad, strict: false)[:errors]
    assert_equal(2, errors.size, errors.join("\n"))
    assert_match(/unknown obj_type 'BoilerSteamPunk'/, errors[0])
    assert_match(/zone_info\[0\] is missing required key 'zone_name'/, errors[1])
  end

  def test_the_components_of_a_zone_group_entry_are_checked
    @model.getThermalZones.each { |zone| zone.additionalProperties.setFeature('zone_group', 'Office') }
    entry = { zone_group: 'Office', zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', fan_total_eff: 3.0 },
                                                     { obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC', fan_type: 'Variable' }] }
    errors = @hvac.check_hvac_spec(@model, { zone_info: [entry] }, strict: false)[:errors]
    assert_equal(['zone_info[0].zone_equipment[0]', 'zone_info[0].zone_equipment[1]'], errors.map { |error| error[/\A[^:]+/] })
  end
end
