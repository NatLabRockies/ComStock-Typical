require_relative '../../../helpers/minitest_helper'
require_relative 'schema_key_probe'

# Every key the creator schema declares is read by a builder. A key the schema declares and nothing
# reads is a trap: a spec can set it, the spec validates, and the model ignores it.
#
# The probe (schema_key_probe.rb) builds every component, setpoint manager and spec section in
# every variant of the keys the schema declares for it, and records which keys were read. This test
# fails on a key that no build of any target read. When it fails for a key you added, either:
#
# - the builder does not read the key: read it, or take it out of the schema; or
# - the builder reads it only under a condition no generated spec meets (beside another key, with
#   a given component on the loop): teach the probe the condition with a fixup; or
# - neither is possible: put the key on ALLOWED_UNREAD with the reason.
class TestHVACCreatorSchemaKeysAreRead < Minitest::Test
  # Keys the probe never sees read and that are known to be read, as 'definition.key' => why no
  # generated spec reaches the read. Keep it short: a key on this list is not guarded.
  ALLOWED_UNREAD = {}.freeze

  # More than this and the list is no longer one a reader checks by eye.
  ALLOWED_UNREAD_LIMIT = 5

  # The probe builds some 3,800 specs, so it runs once for the class.
  def self.probe
    @probe ||= SchemaKeyProbe.new
  end

  def self.results
    @results ||= probe.run
  end

  def never_read
    self.class.probe.never_read(self.class.results)
  end

  def test_every_declared_key_is_read_by_a_builder
    unexpected = never_read - ALLOWED_UNREAD.keys
    held_by = self.class.probe.by_definition(self.class.results)
    listing = unexpected.map do |name|
      row = held_by.find { |(definition, key), _| "#{definition}.#{key}" == name }.last
      "  #{name} (set on: #{row['never_in'].uniq.join(', ')})"
    end
    assert_empty(unexpected, "#{unexpected.size} schema key(s) are read by no builder. Read the key, remove it from the schema, " \
                             "or see the comment at the top of #{File.basename(__FILE__)}:\n#{listing.join("\n")}")
  end

  # An entry for a key that is read again guards nothing and hides the next regression of that key.
  def test_the_allow_list_holds_only_keys_that_are_still_unread
    stale = ALLOWED_UNREAD.keys - never_read
    assert_empty(stale, "ALLOWED_UNREAD lists keys the probe now sees read, or that the schema no longer declares; remove them: #{stale.join(', ')}")
    assert_operator(ALLOWED_UNREAD.size, :<=, ALLOWED_UNREAD_LIMIT, 'ALLOWED_UNREAD is meant to be short; teach the probe the condition instead')
    ALLOWED_UNREAD.each { |name, reason| refute_empty(reason.to_s.strip, "ALLOWED_UNREAD['#{name}'] needs a reason") }
  end

  # The result means something only if the builds reach the builders: every kind of target is
  # probed, and no target fails in every variant (its keys would then all count as unread, but so
  # would the keys of a builder that raises on its first line).
  def test_every_target_is_built
    results = self.class.results
    hvac = OpenstudioStandards::HVAC
    schema = JSON.parse(File.read(hvac::ComponentFactory::SCHEMA_PATH))
    component_types = schema['$defs']['hvacComponent']['allOf'].flat_map do |part|
      condition = part.dig('if', 'properties', 'obj_type') or next []
      condition['const'] ? [condition['const']] : (condition['enum'] || [])
    end.uniq
    buildable = component_types.select { |type| hvac::ComponentFactory.registered?(type) }
    refute_empty(buildable)
    assert_equal(buildable.sort, results.keys.filter_map { |target| target[/\Acomponent (.+)/, 1] }.sort)
    refute_empty(results.keys.grep(/\Asetpoint manager /))
    assert_equal(SchemaKeyProbe::SECTIONS.keys.sort, results.keys.filter_map { |target| target[/\Asection (.+)/, 1] }.sort)

    dead = results.select { |_, target| target['failed'] >= target['variants'] }
    assert_empty(dead.keys, "every build of these targets raised: #{dead.map { |name, target| "#{name} (#{target['errors'].keys.first})" }.join('; ')}")
  end

  # The probe can fail: a key declared in the schema that no builder reads is reported, and only it.
  def test_a_key_no_builder_reads_is_reported
    boiler = /\Acomponent BoilerHotWater\z/
    as_packaged = SchemaKeyProbe.new
    before = as_packaged.never_read(as_packaged.run(only: boiler))

    schema = JSON.parse(File.read(OpenstudioStandards::HVAC::ComponentFactory::SCHEMA_PATH))
    schema['$defs'].fetch('boilerHWObj').fetch('properties')['probe_dead_key'] = { 'type' => 'number' }
    with_dead_key = SchemaKeyProbe.new(schema)
    results = with_dead_key.run(only: boiler)
    assert_equal(['component BoilerHotWater'], results.keys)
    assert_equal(['boilerHWObj.probe_dead_key'], with_dead_key.never_read(results) - before)
  end

  # While it runs the probe lets a refused value pass, to see the reads after it. That must not
  # outlive the run, or the tests after this one would build with unchecked setters.
  def test_the_probe_leaves_refused_values_refused
    SchemaKeyProbe.new.run(only: /\Acomponent BoilerHotWater\z/)
    boiler = OpenStudio::Model::BoilerHotWater.new(OpenStudio::Model::Model.new)
    error = assert_raises(ArgumentError) { OpenstudioStandards::HVAC::CheckedSetters.checked(boiler).setBoilerFlowMode('NoSuchMode') }
    assert_match(/OpenStudio rejected "NoSuchMode"/, error.message)
  end
end
