require_relative '../../helpers/minitest_helper'

# create_typical_building_from_model with an HVAC creator spec (hvac_spec:) in place of a system
# type: the spec's systems are built on the zones its zone group selects, the sizes, efficiencies
# and controls it states are kept unless it asks for the standard ones, and the steps that follow
# any HVAC (infiltration schedules) still run.
class TestCreateTypicalHVACSpec < Minitest::Test
  TEMPLATE = '90.1-2013'.freeze
  CLIMATE_ZONE = 'ASHRAE 169-2013-4A'.freeze
  PSZ_AC = File.expand_path('../../../lib/openstudio-standards/hvac/creator/examples/psz_ac.json', __dir__)
  OFFICE_ZONES = ['TZ-Core_ZN', 'TZ-Perimeter_ZN_1', 'TZ-Perimeter_ZN_2', 'TZ-Perimeter_ZN_3', 'TZ-Perimeter_ZN_4'].freeze

  def setup
    @create = OpenstudioStandards::CreateTypical
    FileUtils.mkdir "#{__dir__}/output" unless Dir.exist? "#{__dir__}/output"
  end

  # The small office, with its zones tagged as the geometry tags them: the five office zones (not
  # the attic) in the 'office' zone group, or only the named ones.
  def office_model(grouped: OFFICE_ZONES)
    model = Standard.build(TEMPLATE).safe_load_model("#{__dir__}/../../models/geometry/ASHRAESmallOffice.osm")
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: CLIMATE_ZONE)
    model.getThermalZones.each do |zone|
      next unless grouped.include?(zone.name.get)

      zone.additionalProperties.setFeature('zone_group', 'office')
    end
    model
  end

  # The PSZ-AC example written for a zone group: one packaged unit for each zone of 'office'.
  def psz_ac_spec(**top)
    spec = JSON.parse(File.read(PSZ_AC))
    air = spec['air_system_info'][0]
    air['name'] = 'Office PSZ-AC'
    air['zone_group'] = 'office'
    air['supply_components'][0]['control_zone_name'] = { 'zone_group' => 'office' }
    air['controls'][0]['control_zone_name'] = { 'zone_group' => 'office' }
    zone = spec['zone_info'][0]
    zone.delete('zone_name')
    zone['zone_group'] = 'office'
    zone['air_loop_name'] = 'Office PSZ-AC'
    spec.merge(top.transform_keys(&:to_s))
  end

  def build(model, spec, method_name, **options)
    output_dir = "#{__dir__}/output/#{method_name}"
    FileUtils.mkdir_p output_dir
    @create.create_typical_building_from_model(model, TEMPLATE, climate_zone: CLIMATE_ZONE, hvac_spec: spec,
                                                                sizing_run_directory: output_dir, **options)
  end

  def dx_cops(model)
    model.getCoilCoolingDXSingleSpeeds.map { |coil| coil.ratedCOP.to_f.round(4) }.uniq
  end

  def test_spec_builds_its_systems_and_keeps_stated_values
    model = office_model
    assert(build(model, psz_ac_spec, __method__))

    assert_equal(5, model.getAirLoopHVACUnitarySystems.size, 'one PSZ-AC for each zone of the group')
    assert_equal([], @create.conditioned_zones_without_hvac(model).map { |zone| zone.name.get })
    props = model.getBuilding.additionalProperties
    assert_equal('Custom', props.getFeatureAsString('hvac_system_type').get)
    assert_equal('PSZ-AC', props.getFeatureAsString('custom_system_type').get)

    # no efficiency standard and no typical night cycle tolerance: the spec's values stand
    assert_equal([3.5], dx_cops(model))
    refute(model.getAvailabilityManagerNightCycles.any? { |nc| (nc.thermostatTolerance - 1.9999).abs < 1.0e-6 })

    # the steps after any HVAC still run
    assert(model.getScheduleByName('Infiltration HVAC On Schedule').is_initialized)
  end

  def test_standard_sizing_and_controls_when_the_spec_asks
    model = office_model
    assert(build(model, psz_ac_spec(apply_standard_sizing_and_controls: true), __method__))

    refute_equal([3.5], dx_cops(model), 'the efficiency standard replaces the stated COP')
    tolerances = model.getAvailabilityManagerNightCycles.map(&:thermostatTolerance)
    refute_empty(tolerances)
    assert(tolerances.all? { |t| (t - 1.9999).abs < 1.0e-6 })
  end

  # 'fill': the standard's values where the spec gives none, and no others.
  def test_the_standard_fills_in_what_the_spec_leaves_out
    model = office_model
    spec = psz_ac_spec(apply_standard_sizing_and_controls: 'fill')
    spec['air_system_info'][0]['availability'] = { 'night_cycle' => { 'control_type' => 'CycleOnAny', 'run_time_s' => 900 } }
    assert(build(model, spec, __method__))

    assert_equal([3.5], dx_cops(model), 'the stated COP is kept')
    assert_in_delta(1.25, model.getSizingParameters.heatingSizingFactor, 1.0e-6, 'the standard sizing is applied')
    managers = model.getAvailabilityManagerNightCycles
    refute_empty(managers)
    assert(managers.all? { |manager| (manager.thermostatTolerance - 1.9999).abs < 1.0e-6 })
    assert(managers.all? { |manager| (manager.cyclingRunTime - 900.0).abs < 1.0e-6 && manager.cyclingRunTimeControlType != 'Thermostat' }, 'the stated cycle length is used')

    # a later template change, as ComStock's set_hvac_template makes, keeps it too
    Standard.build('DOE Ref Pre-1980').model_apply_hvac_efficiency_standard(model, CLIMATE_ZONE)
    assert_equal([3.5], dx_cops(model))
  end

  # A standard names an air loop's schedules for the loop, and a zone group's loops have the zone last
  # in their name where the system type puts it first: 'PSZ-AC - Core Occ Sch' and 'Core PSZ-AC Occ
  # Sch' become the same name. Schedules nothing uses are dropped, which the build of a spec keeps.
  def compare_schedules_by_letters(model)
    model.purgeUnusedResourceObjects('OS:Schedule:Ruleset'.to_IddObjectType)
    (model.getScheduleRulesets + model.getScheduleDays).each { |schedule| schedule.setName(schedule.nameString.scan(/[A-Za-z0-9]/).sort.join) }
  end

  # The composed spec of a system type gives the building the system type gives, sizing run,
  # efficiencies and controls included.
  def test_the_spec_of_a_system_type_builds_the_same_building
    type = 'PSZ-AC with gas coil'
    bare = office_model
    assert(@create.create_typical_building_from_model(bare, TEMPLATE, climate_zone: CLIMATE_ZONE, add_hvac: false))
    spec = OpenstudioStandards::HVAC.compose_hvac_spec(bare, type, template: TEMPLATE)
    assert_equal(['office'], spec[:zone_info].map { |entry| entry[:zone_group] })

    from_type = office_model
    output_dir = "#{__dir__}/output/#{__method__}_type"
    FileUtils.mkdir_p output_dir
    assert(@create.create_typical_building_from_model(from_type, TEMPLATE, climate_zone: CLIMATE_ZONE, hvac_system_type: type, sizing_run_directory: output_dir))
    from_spec = office_model
    assert(build(from_spec, spec, __method__))
    [from_type, from_spec].each { |model| compare_schedules_by_letters(model) }
    problems = OpenstudioStandards::HVAC::ModelDifferences.between(from_type, from_spec).grep_v(/OS_AdditionalProperties/)
    assert_empty(problems, problems.join("\n"))

    # with a value changed, that value is the only one that differs
    coil = spec[:air_system_info][0][:supply_components][0][:components].find { |part| part[:obj_type] == 'CoilCoolingDXSingleSpeed' }
    coil[:rated_cop] = 2.6
    changed = office_model
    assert(build(changed, spec, "#{__method__}_changed"))
    assert_equal([2.6], dx_cops(changed))
    assert_equal(from_type.getCoilHeatingGass.map(&:gasBurnerEfficiency).uniq, changed.getCoilHeatingGass.map(&:gasBurnerEfficiency).uniq)
  end

  def test_unserved_conditioned_zones_are_reported
    grouped = ['TZ-Core_ZN', 'TZ-Perimeter_ZN_1']
    model = office_model(grouped: grouped)
    sink = OpenStudio::StringStreamLogSink.new
    sink.setLogLevel(OpenStudio::Warn)
    assert(build(model, psz_ac_spec, __method__))

    unserved = @create.conditioned_zones_without_hvac(model).map { |zone| zone.name.get }.sort
    assert_equal(OFFICE_ZONES - grouped, unserved & OFFICE_ZONES)
    assert_empty(unserved & grouped)
    message = sink.logMessages.map(&:logMessage).find { |text| text.include?('gives no system to') }
    refute_nil(message, 'a warning names the zones the spec leaves without HVAC')
    unserved.each { |name| assert_includes(message, name) }
  ensure
    sink&.disable
  end

  # A schedule the spec uses by name only (an EMS sensor's key name, as a district source's hours
  # are) or declares for its own EMS has no direct use purgeUnusedResourceObjects can see, like
  # this declared one; the remove_objects purge keeps schedules for a spec build.
  def test_schedules_used_by_name_survive_the_purge
    model = office_model
    spec = psz_ac_spec
    spec['schedules'] = [{ 'name' => 'Spec Only Hours', 'value' => 1.0, 'constant_object' => true, 'type_limits' => 'OnOff' }]
    assert(build(model, spec, __method__, remove_objects: true))
    assert(model.getScheduleByName('Spec Only Hours').is_initialized, 'the spec schedule is still in the model')
  end

  def test_spec_that_cannot_be_built_fails_the_build
    model = office_model
    spec = psz_ac_spec
    spec['zone_info'][0]['zone_group'] = 'no such group'
    refute(build(model, spec, __method__))
  end

  # A key nothing reads fails the build, unless the caller asks for one that is not strict.
  def test_the_spec_is_built_strictly_by_default
    spec = psz_ac_spec
    spec['air_system_info'][0]['design_info']['no_such_key'] = 1.0
    model = office_model
    refute(@create.add_hvac_from_spec(model, spec))
    assert_empty(model.getAirLoopHVACs, 'what the failed build added is removed')
    assert(@create.add_hvac_from_spec(model, spec, strict: false))
    assert_equal(5, model.getAirLoopHVACs.size)
  end

  def test_spec_and_user_mapping_are_exclusive
    mapping = { 'systems' => [] }
    refute(build(office_model, psz_ac_spec, __method__, user_hvac_mapping: mapping))
  end

  def test_standard_hvac_sizing_and_controls_flag
    assert(@create.standard_hvac_sizing_and_controls?('Inferred', nil))
    refute(@create.standard_hvac_sizing_and_controls?('Ideal Air Loads', nil))
    refute(@create.standard_hvac_sizing_and_controls?('Inferred', {}))
    assert(@create.standard_hvac_sizing_and_controls?('Inferred', { 'apply_standard_sizing_and_controls' => true }))
    assert(@create.standard_hvac_sizing_and_controls?('Inferred', { apply_standard_sizing_and_controls: true }))
    assert(@create.standard_hvac_sizing_and_controls?('Inferred', '{"apply_standard_sizing_and_controls": true}'))
    assert(@create.standard_hvac_sizing_and_controls?('Inferred', { 'apply_standard_sizing_and_controls' => 'fill' }))
    refute(@create.standard_hvac_sizing_and_controls?('Inferred', { 'apply_standard_sizing_and_controls' => 'true' }))
  end
end
