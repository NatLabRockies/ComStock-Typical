require 'json'
require 'set'

# Which keys of the HVAC creator schema does no builder ever read?
#
# The creator's read tracking (SpecAudit) reports the keys of one spec that no builder read. This
# probe asks the same question of the schema itself. For every buildable definition (each component
# obj_type, each setpoint manager spm_type, and each spec section) it generates specs that set every
# key the schema declares, builds them, and records which keys were read. One spec is not enough,
# because builders read keys conditionally, so each target is built in many variants:
#
#   all      every declared key, IP-unit flavor (the SI twin of each IP key left out)
#   all-si   the same with the SI twins instead
#   minus:k  every key but k    (finds a key read only when another is absent, as in a || b)
#   only:k   the required keys plus k alone
#   k=v      every other value of each enum
#   k=false  each boolean set false
#   preset   components that take a preset, with one
#   pair:k+j the required keys plus k and one other key j, for each k still unread after the
#            variants above (finds a key read only alongside another)
#
# A key is reported with how many variants held it and in how many it was read. A key no variant of
# any target read is one the builders ignore, or one they read only under a condition no variant
# meets. The second kind is taught to the probe with a fixup (see #component_fixups), which makes a
# generated spec one the builder accepts.
#
# Values OpenStudio would refuse do not stop a build here: CheckedSetters.rejected is disabled while
# the probe runs, so a builder runs on past a refused value and its later reads are seen.
#
# test_schema_keys_are_read.rb runs the probe and fails on a key that is never read. To see the
# whole result:
#
#   probe = SchemaKeyProbe.new
#   results = probe.run(log: $stderr)          # target => variants, failures, and each key's reads
#   probe.never_read(results)                  # => ['definition.key', ...]
class SchemaKeyProbe
  HVAC = OpenstudioStandards::HVAC

  UNIT_PAIRS = HVAC::Quantities::DIMENSIONS.values.filter_map { |d| d[:ip] && [d[:ip][0], d[:si][0], d[:ip][1], d[:si][1]] }.uniq

  COMPONENT_HINTS = [
    [/fan/, %w[FanOnOff FanConstantVolume FanVariableVolume]],
    [/hx|heat_exchanger/, %w[HeatExchangerAirToAirSensibleAndLatent HeatExchangerFluidToFluid]],
    [/cool|clg/, %w[CoilCoolingDXSingleSpeed CoilCoolingWater]],
    [/heat|htg|coil/, %w[CoilHeatingElectric CoilHeatingGas CoilHeatingWater]],
    [/pump|inlet/, %w[PumpVariableSpeed PumpConstantSpeed]],
    [/branch|supply|demand/, %w[BoilerHotWater CoilHeatingElectric FanConstantVolume]],
    [/equipment/, %w[ZoneHVACBaseboardConvectiveElectric]]
  ].freeze

  # The fan and coils each composite needs in its components list, by the composite's obj_type.
  SUB_COMPONENTS = {
    'default' => [{ 'obj_type' => 'FanOnOff', 'name' => 'Probe Fan' }, { 'obj_type' => 'CoilCoolingDXSingleSpeed', 'name' => 'Probe Clg' },
                  { 'obj_type' => 'CoilHeatingElectric', 'name' => 'Probe Htg' }],
    'ZoneHVACFourPipeFanCoil' => [{ 'obj_type' => 'FanOnOff', 'name' => 'Probe Fan' },
                                  { 'obj_type' => 'CoilCoolingWater', 'name' => 'Probe Clg', 'plant_loop_name' => 'Loop B' },
                                  { 'obj_type' => 'CoilHeatingWater', 'name' => 'Probe Htg', 'plant_loop_name' => 'Loop A' }],
    'ZoneHVACWaterToAirHeatPump' => [{ 'obj_type' => 'FanOnOff', 'name' => 'Probe Fan' },
                                     { 'obj_type' => 'CoilCoolingWaterToAirHeatPump', 'name' => 'Probe Clg', 'plant_loop_name' => 'Loop C' },
                                     { 'obj_type' => 'CoilHeatingWaterToAirHeatPump', 'name' => 'Probe Htg', 'plant_loop_name' => 'Loop C' },
                                     { 'obj_type' => 'CoilHeatingElectric', 'name' => 'Probe Sup' }],
    'ZoneHVACPackagedTerminalHeatPump' => [{ 'obj_type' => 'FanOnOff', 'name' => 'Probe Fan' },
                                           { 'obj_type' => 'CoilCoolingDXSingleSpeed', 'name' => 'Probe Clg' },
                                           { 'obj_type' => 'CoilHeatingDXSingleSpeed', 'name' => 'Probe Htg' },
                                           { 'obj_type' => 'CoilHeatingElectric', 'name' => 'Probe Sup' }],
    'AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass' => [{ 'obj_type' => 'FanConstantVolume', 'name' => 'Probe Fan' },
                                                        { 'obj_type' => 'CoilCoolingDXSingleSpeed', 'name' => 'Probe Clg' },
                                                        { 'obj_type' => 'CoilHeatingElectric', 'name' => 'Probe Htg' }]
  }.freeze

  USER_CURVE = { 'type' => 'Quadratic', 'coefficients' => [1.0, 0.0, 0.0] }.freeze

  # Keys every component takes that a container reads, not the component's own builder.
  CONTAINER_KEYS = %w[role branch equipment_list_position preset].freeze

  # Zone equipment whose zone builds part of it: the target is built through the zone builder, so
  # the keys the zone reads from the equipment spec are seen.
  ZONE_BUILT = %w[ZoneHVACLowTempRadiantVarFlow].freeze

  # Spec section => [the definition of its entries, the keys every variant keeps].
  SECTIONS = {
    'schedules' => ['scheduleDef', %w[name]],
    'curves' => ['namedCurve', %w[name]],
    'plant_loop_info' => ['plantLoop', %w[name design_info]],
    'vrf_info' => ['vrfSystem', %w[name]],
    'air_system_info' => ['airLoop', %w[name supply_components]],
    'doas_info' => ['doas', %w[name]],
    'retrofit_info' => ['retrofitOperation', []],
    'zone_info' => ['zoneHvac', %w[zone_name air_loop_name]],
    'ems_info' => ['emsEntry', []]
  }.freeze

  # @param schema [Hash] the creator schema, parsed; the packaged one by default
  def initialize(schema = JSON.parse(File.read(HVAC::ComponentFactory::SCHEMA_PATH)))
    @schema = schema
    @defs = schema.fetch('$defs')
    # set while probing a target whose builder reads the model's weather file
    @fixture_weather = false
  end

  # Build every variant of every target.
  #
  # @param only [Regexp, nil] probe only the targets whose name matches ('component BoilerHotWater',
  #   'setpoint manager Scheduled', 'section zone_info')
  # @param log [IO, nil] where to write a line per target
  # @return [Hash{String=>Hash}] target name => 'variants' (builds), 'failed' (builds that raised),
  #   'errors' (the commonest messages) and 'keys': key path => 'present' and 'read' (numbers of
  #   variants), 'unread_in' and 'read_in' (sample variant names)
  def run(only: nil, log: nil)
    @log = log
    results = {}
    quietly do
      without_refusals do
        component_targets(only, results)
        setpoint_manager_targets(only, results)
        section_targets(only, results)
      end
    end
    results
  end

  # The probe's result by the schema definition that declares each key, since several targets share
  # a definition (a fan's keys are those of every fan type).
  #
  # @param results [Hash] the result of #run
  # @return [Hash{Array<String>=>Hash}] [definition, key path] => 'never_in', 'read_in' and
  #   'partly_in': the targets that never, always and sometimes read the key
  def by_definition(results)
    rows = Hash.new { |hash, key| hash[key] = { 'never_in' => [], 'read_in' => [], 'partly_in' => [] } }
    results.each do |target, data|
      kind, _, name = target.partition(' ')
      name = name.sub(/\Amanager /, '') if kind == 'setpoint'
      start = case kind
              when 'component' then branch_definitions(@defs['hvacComponent'], 'obj_type', name) + ['hvacComponent']
              when 'setpoint' then branch_definitions(@defs['setpointManager'], 'spm_type', name) + ['setpointManager']
              else [SECTIONS.fetch(name).first]
              end
      data['keys'].each do |path, entry|
        bucket = if entry['read'].zero? then 'never_in'
                 elsif entry['read'] == entry['present'] then 'read_in'
                 else 'partly_in'
                 end
        rows[declared_by(start, path)][bucket] << name
      end
    end
    rows
  end

  # @param results [Hash] the result of #run
  # @return [Array<String>] the keys no variant of any target read, as 'definition.key', sorted
  def never_read(results)
    by_definition(results).select { |_, row| !row['never_in'].empty? && row['read_in'].empty? && row['partly_in'].empty? }
                          .keys.map { |definition, key| "#{definition}.#{key}" }.sort
  end

  private

  # The generated specs are odd on purpose, and what OpenStudio and the creator log about several
  # thousand of them says nothing: the standard output log is off while the probe runs.
  def quietly
    logger = OpenStudio::Logger.instance.standardOutLogger
    enabled = logger.isEnabled
    logger.disable
    yield
  ensure
    logger.enable if enabled
  end

  # A refused value must not end a build: the question is what gets read, not what is valid.
  def without_refusals
    setters = HVAC::CheckedSetters
    original = setters.method(:rejected)
    setters.define_singleton_method(:rejected) { |*_args| nil }
    yield
  ensure
    setters.define_singleton_method(:rejected, original)
  end

  # ---------------------------------------------------------------------------------------------
  # Schema access
  # ---------------------------------------------------------------------------------------------

  def resolve(node)
    return node unless node.is_a?(Hash) && node['$ref']

    target = resolve(@defs.fetch(node['$ref'].split('/').last))
    target.merge(node.reject { |key, _| key == '$ref' })
  end

  def def_name(node)
    node.is_a?(Hash) && node['$ref'] ? node['$ref'].split('/').last : nil
  end

  # The properties a node declares, with those of its unconditional allOf parts.
  def properties_of(node)
    node = resolve(node)
    properties = {}
    (node['allOf'] || []).each { |part| properties.merge!(properties_of(part)) unless part['if'] }
    properties.merge(node['properties'] || {})
  end

  # The allOf branches a discriminator value selects.
  def branches(node, discriminator, value)
    (resolve(node)['allOf'] || []).select do |part|
      condition = part.dig('if', 'properties', discriminator)
      condition && part['then'] && (condition['const'] == value || (condition['enum'] || []).include?(value))
    end
  end

  def branch_properties(node, discriminator, value)
    branches(node, discriminator, value).each_with_object({}) { |part, properties| properties.merge!(properties_of(part['then'])) }
  end

  def branch_definitions(node, discriminator, value)
    branches(node, discriminator, value).filter_map { |part| def_name(part['then']) }
  end

  # Every value of a discriminator that an allOf branch of the node selects on.
  def branch_values(node, discriminator)
    (resolve(node)['allOf'] || []).flat_map do |part|
      condition = part.dig('if', 'properties', discriminator) or next []
      condition['const'] ? [condition['const']] : (condition['enum'] || [])
    end.uniq
  end

  def required_of(node)
    node = resolve(node)
    (node['required'] || []) + (node['allOf'] || []).flat_map { |part| part['if'] ? [] : required_of(part) }
  end

  # The definition that declares a key path met in a target, and the path inside that definition.
  #
  # @param start [Array<String>] the definitions the target's spec is made of
  # @param path [String] the key path, dotted
  # @return [Array<String>] [definition name, key path inside it]
  def declared_by(start, path)
    segments = path.split('.')
    start.each do |name|
      found = declaration(name, @defs.fetch(name), segments)
      return found if found
    end
    [start.first, path]
  end

  def declaration(name, node, segments, inner = [])
    node = @defs.fetch(node['$ref'].split('/').last) if node['$ref']
    parts = [[name, node]] + (node['allOf'] || []).reject { |part| part['if'] }.map do |part|
      part['$ref'] ? [part['$ref'].split('/').last, @defs.fetch(part['$ref'].split('/').last)] : [name, part]
    end
    parts.each do |part_name, part|
      child = (part['properties'] || {})[segments.first] or next
      here = part_name == name ? inner : []
      return [part_name, (here + [segments.first]).join('.')] if segments.size == 1

      target = child
      target = target['items'] while target.is_a?(Hash) && target['items']
      alternatives = target['oneOf'] || target['anyOf']
      if alternatives
        # an alternative's keys count as the keys of the definition that offers it
        target = alternatives.map { |a| a['$ref'] ? @defs.fetch(a['$ref'].split('/').last) : a }.find { |a| (a['properties'] || {}).key?(segments[1]) } || target
      end
      found = if target['$ref']
                declaration(target['$ref'].split('/').last, target, segments.drop(1))
              else
                declaration(part_name, target, segments.drop(1), here + [segments.first])
              end
      return found if found
    end
    nil
  end

  # ---------------------------------------------------------------------------------------------
  # Value generation
  # ---------------------------------------------------------------------------------------------

  # @return [Array, nil] [ip_key, si_key, ip_unit, si_unit] when key is half of a unit pair in properties
  def unit_pair(key, properties)
    UNIT_PAIRS.each do |ip_suffix, si_suffix, ip_unit, si_unit|
      [[ip_suffix, si_suffix], [si_suffix, ip_suffix]].each do |mine, other|
        next unless key.end_with?(mine)

        twin = key[0...-mine.size] + other
        next unless properties.key?(twin)

        return key.end_with?(ip_suffix) ? [key, twin, ip_unit, si_unit] : [twin, key, ip_unit, si_unit]
      end
    end
    nil
  end

  def string_for(key, parent)
    case key
    when 'zone_name' then parent == 'zone_info' ? 'Zone 1' : 'Zone 2'
    when 'zone_group' then 'Group 1'
    when 'stories' then 'Story 1'
    when 'stories_exclude' then 'Story 2'
    when /zone_names?\z/, /control_zone/, /plenum/, 'mixing_source' then 'Zone 2'
    when /air_loop/ then 'Air Loop 1'
    when 'cu_name' then 'CU 1'
    when 'construction_name' then 'Construction 1'
    when 'air_velocity_sch_name' then 'Velocity Sched 1'
    when /chilled_water_loop|chw_loop/ then 'Loop B'
    when /condenser_loop/ then 'Loop C'
    when /loop_name\z/ then 'Loop A'
    when /program_name/ then 'Probe_programs'
    when /sch(_|\z)|schedule/ then 'Sched 1'
    when 'name' then "Probe_#{parent}"
    when 'type_limits' then 'Fractional'
    else 'Probe'
    end
  end

  def number_for(key, node)
    low = node['minimum']
    high = node['maximum']
    return (low + high) / 2.0 if low && high

    value = case key
            when /_f\z/ then 60.0
            when /_c\z/ then 15.0
            when /_r\z|_k\z/ then 10.0
            when /cop|eer/ then 3.0
            when /cfm/ then 1000.0
            when /gpm/ then 50.0
            when /btuh/ then 50_000.0
            when /_w\z|_w_/ then 5000.0
            when /_pa\z/ then 250.0
            when /fth2o/ then 50.0
            when /priority|speed_level|num_|number/ then 1.0
            else 0.5
            end
    value = low if low && value < low
    value = high if high && value > high
    value
  end

  # The obj_type values a component node allows.
  def allowed_types(node)
    type = properties_of(node)['obj_type'] or return []
    type = resolve(type)
    alternatives = type['anyOf'] || type['oneOf'] || [type]
    alternatives.flat_map { |alternative| resolve(alternative)['enum'] || [] }
  end

  def component_for(node, key)
    allowed = allowed_types(node)
    wanted = COMPONENT_HINTS.flat_map { |pattern, types| key =~ pattern ? types : [] }
    type = wanted.find { |candidate| allowed.include?(candidate) } || allowed.first
    { 'obj_type' => type, 'name' => "Probe #{key}" }
  end

  # Generate a value for a schema node. +meta+ collects, by key path, the enums and booleans met, for
  # the variants. +flavor+ is :ip or :si: of a unit pair only that half is generated.
  def generate(node, key, path, meta, flavor, parent: nil, stack: [])
    name = def_name(node)
    node = resolve(node)
    return node['const'] if node.key?('const')

    if node['enum']
      meta[:enums][path] = node['enum']
      return node['enum'].first
    end
    if (alternatives = node['oneOf'] || node['anyOf'])
      alternatives = alternatives.map { |alternative| resolve(alternative) }
      return USER_CURVE.dup if name == 'curveRef' || alternatives.any? { |a| (a['properties'] || {}).key?('coefficients') }

      pick = alternatives.find { |a| properties_of(a).key?('obj_type') } || alternatives.find { |a| a['type'] != 'object' } || alternatives.first
      return generate(pick, key, path, meta, flavor, parent: parent, stack: stack)
    end

    properties = properties_of(node)
    if node['type'] == 'object' || !properties.empty?
      return component_for(node, key) if properties.key?('obj_type') && !stack.empty?
      return { 'spm_type' => 'Scheduled', 'spm_temp_f' => 55.0 } if properties.key?('spm_type') && !stack.empty?
      # a definition inside itself (a plant loop's secondary loop): the least that builds
      return { 'name' => "Probe #{key}", 'design_info' => { 'loop_type' => 'Heating' } } if name && stack.include?(name)

      return generate_object(properties, key, path, meta, flavor, stack: stack + [name || key])
    end

    case node['type']
    when 'array'
      item = node['items'] || {}
      return deep_copy(SUB_COMPONENTS.fetch(stack.first, SUB_COMPONENTS['default'])) if key == 'components'

      [generate(item, key, path, meta, flavor, parent: key, stack: stack + [key])].compact
    when 'number' then number_for(key, node)
    when 'integer' then 1
    when 'boolean'
      meta[:bools] << path
      key != 'existing'
    when 'string' then string_for(key, parent)
    else 1.0
    end
  end

  def generate_object(properties, key, path, meta, flavor, stack:)
    properties.each_with_object({}) do |(child, child_node), object|
      pair = unit_pair(child, properties)
      if pair
        ip_key, si_key, = pair
        next if child == (flavor == :ip ? si_key : ip_key)
      end
      child_path = path.empty? ? child : "#{path}.#{child}"
      value = generate(child_node, child, child_path, meta, flavor, parent: key, stack: stack)
      object[child] = value unless value.nil?
    end
  end

  # ---------------------------------------------------------------------------------------------
  # Spec editing by key path (paths skip array indices: an edit applies to every element)
  # ---------------------------------------------------------------------------------------------

  def deep_copy(object)
    Marshal.load(Marshal.dump(object))
  end

  def each_container(node, path, &block)
    case node
    when Hash
      yield node, path
      node.each { |key, value| each_container(value, path.empty? ? key : "#{path}.#{key}", &block) }
    when Array
      node.each { |element| each_container(element, path, &block) }
    end
  end

  def key_paths(spec)
    paths = []
    each_container(spec, '') { |hash, path| hash.each_key { |key| paths << (path.empty? ? key : "#{path}.#{key}") } }
    paths.uniq
  end

  # The type paths of the user curves in a spec, which stand or fall with their coefficients.
  def curve_type_paths(spec)
    found = []
    each_container(spec, '') { |hash, path| found << "#{path}.type" if hash.key?('coefficients') && hash.key?('type') }
    found
  end

  def edit_path(spec, path)
    parent, _, key = path.rpartition('.')
    each_container(spec, '') { |hash, at| yield hash, key if at == parent && hash.key?(key) }
    spec
  end

  # ---------------------------------------------------------------------------------------------
  # Building
  # ---------------------------------------------------------------------------------------------

  # A model with what the generated names refer to: two zones (the first the one zone of a zone
  # group, on the first of two stories), three plant loops, an air loop with an outdoor air system,
  # a VRF condensing unit, a construction and a schedule.
  def fixture_model
    model = OpenStudio::Model::Model.new
    stories = ['Story 1', 'Story 2'].map { |name| OpenStudio::Model::BuildingStory.new(model).tap { |story| story.setName(name) } }
    ['Zone 1', 'Zone 2'].each do |name|
      zone = OpenStudio::Model::ThermalZone.new(model)
      zone.setName(name)
      space = OpenStudio::Model::Space.new(model)
      space.setThermalZone(zone)
      if name == 'Zone 1'
        zone.additionalProperties.setFeature('zone_group', 'Group 1')
        space.setBuildingStory(stories.first)
      end
      # occupancy, for controls that follow it
      people = OpenStudio::Model::People.new(OpenStudio::Model::PeopleDefinition.new(model))
      people.setSpace(space)
      people.setNumberofPeopleSchedule(model.alwaysOnDiscreteSchedule)
    end
    if @fixture_weather
      path = OpenstudioStandards::Weather.climate_zone_representative_weather_file_path('ASHRAE 169-2013-4A')
      OpenStudio::Model::WeatherFile.setWeatherFile(model, OpenStudio::EpwFile.new(path))
    end
    ['Loop A', 'Loop B', 'Loop C'].each { |name| OpenStudio::Model::PlantLoop.new(model).setName(name) }
    air_loop = OpenStudio::Model::AirLoopHVAC.new(model)
    air_loop.setName('Air Loop 1')
    OpenStudio::Model::AirConditionerVariableRefrigerantFlow.new(model).setName('CU 1')
    OpenStudio::Model::AirLoopHVACOutdoorAirSystem.new(model, OpenStudio::Model::ControllerOutdoorAir.new(model)).addToNode(air_loop.supplyInletNode)
    OpenStudio::Model::Construction.new(model).setName('Construction 1')
    # a schedule with no type limits fits any schedule field
    OpenStudio::Model::ScheduleRuleset.new(model).setName('Sched 1')
    # the first use of a schedule gives it type limits, so one that is a velocity is of its own
    OpenStudio::Model::ScheduleRuleset.new(model).setName('Velocity Sched 1')
    model
  end

  # Build one spec and return [read paths, error]. +build+ takes the wrapped root and the context.
  def build_spec(spec, build)
    model = fixture_model
    context = HVAC::BuildContext.new(model)
    root = HVAC::SpecHash.wrap(spec, context.audit)
    error = nil
    begin
      context.audit.recording { build.call(root, context) }
    rescue StandardError, NotImplementedError => e
      error = "#{e.class}: #{e.message.lines.first.to_s.strip}"[0, 160]
    end
    reads = context.audit.instance_variable_get(:@reads).map { |path| path.gsub(/\[\d+\]/, '') }.to_set
    [reads, error]
  end

  # Build every variant of a target and tally, per key path, how often it was present and read.
  #
  # @param label [String] the target's name
  # @param properties [Hash] the schema properties to generate from
  # @param required [Array<String>] keys every variant keeps
  # @param prefix [String] the path of the target inside the built root ('' or 'plant_loop_info')
  # @param wrap [Proc] turns the generated target spec into the root spec
  # @param build [Proc] builds the wrapped root
  # @param fixup [Proc, nil] adjusts a variant spec before it is built
  # @param extra [Hash{String=>Hash}] further named variants: label => keys to merge into the spec
  def probe_target(label, properties, required:, prefix:, wrap:, build:, fixup: nil, extra: {})
    stats = Hash.new { |hash, key| hash[key] = { present: 0, read: 0, unread_in: [], read_in: [] } }
    errors = Hash.new(0)
    error_in = Hash.new { |hash, key| hash[key] = [] }
    variants = 0
    bases = {}
    metas = {}
    %i[ip si].each do |flavor|
      metas[flavor] = { enums: {}, bools: [] }
      bases[flavor] = generate_object(properties, label, '', metas[flavor], flavor, stack: [label])
    end

    build_variant = lambda do |name, spec|
      fixup&.call(spec)
      reads, error = build_spec(wrap.call(spec), build)
      variants += 1
      if error
        errors[error] += 1
        error_in[error] << name if error_in[error].size < 3
      end
      key_paths(spec).each do |path|
        full = prefix.empty? ? path : "#{prefix}.#{path}"
        entry = stats[path]
        entry[:present] += 1
        if reads.include?(full)
          entry[:read] += 1
          entry[:read_in] << name if entry[:read_in].size < 4
        elsif entry[:unread_in].size < 4
          entry[:unread_in] << name
        end
      end
    end

    build_variant.call('all', deep_copy(bases[:ip]))
    build_variant.call('all-si', deep_copy(bases[:si]))
    { ip: '', si: '-si' }.each do |flavor, suffix|
      base = bases[flavor]
      paths = key_paths(base)
      paths -= key_paths(bases[:ip]) if flavor == :si
      paths.each do |path|
        next if required.include?(path) || path =~ /(\A|\.)(obj_type|spm_type|coefficients)\z/
        next if curve_type_paths(base).include?(path)

        build_variant.call("minus:#{path}#{suffix}", edit_path(deep_copy(base), path) { |hash, key| hash.delete(key) })
      end
      top = flavor == :ip ? base.keys : base.keys - bases[:ip].keys
      top.each do |key|
        next if required.include?(key)

        build_variant.call("only:#{key}#{suffix}", deep_copy(base.slice(*required, key)))
      end
    end
    # in both unit flavors, so an SI key read only under one enum value is seen
    { ip: '', si: '-si' }.each do |flavor, suffix|
      metas[flavor][:enums].each do |path, values|
        values.drop(1).each do |value|
          build_variant.call("#{path}=#{value}#{suffix}", edit_path(deep_copy(bases[flavor]), path) { |hash, key| hash[key] = value })
        end
      end
      metas[flavor][:bools].each do |path|
        build_variant.call("#{path}=flipped#{suffix}", edit_path(deep_copy(bases[flavor]), path) { |hash, key| hash[key] = !hash[key] })
      end
    end
    extra.each { |name, keys| build_variant.call(name, deep_copy(bases[:ip]).merge(keys)) }
    # and in SI units: a path such as a preset's may read a unit pair's two keys separately
    extra.each { |name, keys| build_variant.call("#{name}-si", deep_copy(bases[:si]).merge(keys)) }
    both = bases[:ip].merge(bases[:si])
    both.each_key do |key|
      next unless stats[key][:read].zero?

      both.each_key do |other|
        next if other == key || required.include?(other) || unit_pair(key, both)&.include?(other)

        build_variant.call("pair:#{key}+#{other}", deep_copy(both.slice(*required, key, other)))
      end
    end
    @log&.puts("  #{label}: #{variants} builds, #{errors.values.sum} failed")

    { 'variants' => variants, 'failed' => errors.values.sum,
      'errors' => errors.sort_by { |_, count| -count }.first(8).to_h { |message, count| [message, { 'count' => count, 'in' => error_in[message] }] },
      'keys' => stats.sort.to_h do |path, entry|
        [path, { 'present' => entry[:present], 'read' => entry[:read], 'unread_in' => entry[:unread_in], 'read_in' => entry[:read_in] }]
      end }
  end

  # ---------------------------------------------------------------------------------------------
  # Fixups: what makes a generated spec one the builder accepts
  # ---------------------------------------------------------------------------------------------

  # A chiller or heat pump is water cooled exactly when it names a condenser loop; a spec where the
  # two disagree is refused, so each variant is made to agree.
  def water_cooled(water_value, air_value)
    lambda do |spec|
      if spec['condenser_loop_name']
        spec['condenser_type'] = water_value if spec.key?('condenser_type')
      elsif spec['condenser_type'] == water_value
        spec['condenser_type'] = air_value
      end
    end
  end

  # What is ahead of the source side of a heat pump is on its condenser loop, so only a water source one has it.
  def plant_heat_pump
    lambda do |spec|
      water_cooled('WaterSource', 'AirSource').call(spec)
      spec.delete('condenser_inlet_components') unless spec['condenser_loop_name']
    end
  end

  # A curve_type is a free string in the schema; a set the packaged data does not hold only warns. So
  # that the curves are really applied, a variant names a set packaged for the component's type, when
  # there is one.
  def own_curve_type(obj_type)
    names = HVAC::Coefficients.curve_set_names(obj_type)
    ->(spec) { spec['curve_type'] = names.first if spec.key?('curve_type') && !names.empty? && !names.include?(spec['curve_type']) }
  end

  # The effectiveness of a heat exchanger at other air flows is a value at 75% or a curve. A curve goes with
  # the value at 100%, and has limits of its own.
  #
  # @return [Boolean] whether the spec has a curve
  def heat_exchanger_fixup(spec)
    curves = %w[sens_eff_cool sens_eff_heat lat_eff_cool lat_eff_heat].select { |type| spec.key?("#{type}_ff") }
    dropped, kept = curves.partition { |type| spec.key?("#{type}_75") || !spec.key?("#{type}_100") }
    dropped.each { |type| spec.delete("#{type}_ff") }
    spec.delete('eff_max_flow_frac') unless kept.empty?
    !kept.empty?
  end

  def component_fixups
    @component_fixups ||= {
      'ZoneHVACLowTempRadiantVarFlow' => lambda do |spec|
        spec.delete('schedule_name') if spec['radiant_availability_type'] || spec['radiant_lockout']
        strategy = spec['control_strategy']
        if strategy && strategy != 'none' && spec.key?('temperature_control_type') && spec['temperature_control_type'] !~ /\ASurface/
          spec['temperature_control_type'] = 'SurfaceFaceTemperature'
        end
        # insulation and carpet are of a new slab
        slab = spec['slab'] || {}
        %w[ground exposed].each do |boundary|
          %w[in mm].each { |unit| slab.delete("#{boundary}_insulation_#{unit}") } unless slab.fetch(boundary, 'new') == 'new'
        end
        spec.delete('include_carpet') if %w[ground exposed interior].none? { |boundary| slab.fetch(boundary, 'new') == 'new' }
      end,
      'ChillerElectricEIR' => lambda do |spec|
        water_cooled('WaterCooled', 'AirCooled').call(spec)
        own_curve_type('ChillerElectricEIR').call(spec)
      end,
      'HeatPumpPlantLoopEIRCooling' => plant_heat_pump,
      'HeatPumpPlantLoopEIRHeating' => plant_heat_pump,
      'CoilCoolingDXSingleSpeed' => own_curve_type('CoilCoolingDXSingleSpeed'),
      'CoilHeatingDXSingleSpeed' => own_curve_type('CoilHeatingDXSingleSpeed'),
      'CoilCoolingDXTwoSpeed' => own_curve_type('CoilCoolingDXTwoSpeed'),
      'CoilCoolingWaterToAirHeatPump' => own_curve_type('CoilCoolingWaterToAirHeatPump'),
      'CoilHeatingWaterToAirHeatPump' => own_curve_type('CoilHeatingWaterToAirHeatPump'),
      # a variable-speed curve set is for a coil with as many speeds as the set
      'CoilCoolingDXVariableSpeed' => lambda do |spec|
        own_curve_type('CoilCoolingDXVariableSpeed').call(spec)
        set = HVAC::Coefficients.curve_set_data.dig('CoilCoolingDXVariableSpeed', 'sets', spec['curve_type'].to_s)
        next unless set && spec['speeds'].is_a?(Array) && !spec['speeds'].empty?

        spec['speeds'] = Array.new(set['speeds'].size) { deep_copy(spec['speeds'].first) }
      end,
      'HeatExchangerAirToAirSensibleAndLatent' => ->(spec) { heat_exchanger_fixup(spec) },
      'CoilSystemCoolingWaterHXAssist' => lambda do |spec|
        # the inputs of the coil hold a capacity and a water flow, which is refused, so they are left out where a curve is to be read
        spec.delete('coil_inputs') if spec['hx_inputs'].is_a?(Hash) && heat_exchanger_fixup(spec['hx_inputs'])
      end,
      # a fan's power is a polynomial of five coefficients
      'FanVariableVolume' => ->(spec) { spec['fan_power_coefficients'] = [0.0, 0.5, 0.5, 0.0, 0.0] if spec.key?('fan_power_coefficients') },
      # a fan with discrete speeds takes no part-load power curve, which is of a continuous fan
      'FanSystemModel' => ->(spec) { spec.delete('curve_type') if spec['speed_ctrl_method'] == 'Discrete' },
      # no_ventilation zeroes the outdoor air flows, so it is refused beside an outdoor air flow
      'ZoneHVACFourPipeFanCoil' => lambda do |spec|
        spec['fan_operation']&.delete('placement') # a fan coil has no fan placement
        spec.delete('no_ventilation') if spec.key?('oa_airflow_cfm') || spec.key?('oa_airflow_m3s')
      end,
      'ZoneHVACWaterToAirHeatPump' => lambda do |spec|
        spec.delete('no_ventilation') if (spec['operating_airflows'] || {}).keys.any? { |key| key.start_with?('oa_') }
      end,
      # the multispeed performance of a unit is that of its multispeed coil
      'AirLoopHVACUnitarySystem' => lambda do |spec|
        next unless spec.key?('multispeed_performance') && spec['components'].is_a?(Array)

        spec['components'] = [{ 'obj_type' => 'CoilCoolingDXMultiSpeed', 'name' => 'Probe Clg', 'stages' => [{ 'flow_m3s' => 0.5 }] }]
        spec['multispeed_performance']['stage_flow_ratios'] ||= [{ 'cooling' => 0.5 }]
        spec['multispeed_performance']['no_load_flow_ratio'] ||= 0.3
      end,
      # a VRF terminal's fan keys go with its fan type, and a capacity with a coil the spec keeps
      'ZoneHVACTerminalUnitVariableRefrigerantFlow' => lambda do |spec|
        spec.delete(spec['fan_type'] == 'SystemModel' ? 'fan' : 'fan_data')
        spec['heating_only'] = false if spec['cooling_only'] && spec['heating_only']
        %w[heating_cap_btuh heating_cap_w].each { |key| spec.delete(key) } if spec['cooling_only']
        %w[cooling_cap_total_btuh cooling_cap_total_w cooling_cap_sens_btuh cooling_cap_sens_w].each { |key| spec.delete(key) } if spec['heating_only']
      end
    }
  end

  # A FollowSystemNode manager follows a loop, a component or a node the model holds.
  def spm_fixups
    { 'FollowSystemNode' => ->(spec) { spec['reference_node'] = 'Loop A' if spec.key?('reference_node') } }
  end

  # What an operation of a retrofit replaces, put into the fixture model.
  def retrofit_fixture(model)
    boiler = OpenStudio::Model::BoilerHotWater.new(model)
    boiler.setName('Boiler 1')
    model.getPlantLoopByName('Loop A').get.addSupplyBranchForComponent(boiler)
    fan = OpenStudio::Model::FanConstantVolume.new(model)
    fan.setName('Fan 1')
    fan.addToNode(model.getAirLoopHVACByName('Air Loop 1').get.supplyOutletNode)
    unit = OpenStudio::Model::AirLoopHVACUnitarySystem.new(model)
    unit.setName('Unit 1')
    unit.setHeatingCoil(OpenStudio::Model::CoilHeatingElectric.new(model))
    unit.setCoolingCoil(OpenStudio::Model::CoilCoolingDXSingleSpeed.new(model))
    unit.addToNode(model.getAirLoopHVACByName('Air Loop 1').get.supplyOutletNode)
  end

  RETROFIT_COMMON = %w[operation select optional metadata].freeze
  RETROFIT_ADDS = {
    'air_loop' => ['Air Loop 1', %w[supply_components oa_components relief_components return_components supply_inlet_components before after]],
    'plant_loop' => ['Loop A', %w[supply_branches supply_outlet_components demand_components demand_inlet_components]],
    'zone' => ['Zone 1', %w[air_loop_name keep_air_loops air_terminal_info zone_equipment load_distribution zone_sizing humidistat air_path]]
  }.freeze

  # An operation has the keys of its kind only, and selects what the fixture model has. A variant with
  # one key of its own is of the operation that key belongs to.
  def retrofit_fixup(spec)
    lead_with_component(spec)
    own = spec.keys - RETROFIT_COMMON
    adds = RETROFIT_ADDS.find { |_, (_, keys)| own.any? && (own - keys).empty? } || RETROFIT_ADDS.first
    if own.size == 1
      spec['operation'] = own.first == 'only_unused' ? 'remove' : ({ 'with' => 'replace', 'one_per' => 'replace', 'keep' => 'replace', 'set' => 'change', 'autosize' => 'change' }[own.first] || 'add_to')
    end
    case spec['operation']
    when 'remove'
      spec['select'] = { 'what' => 'plant_loop', 'name' => 'Loop B' }
      spec.delete_if { |key, _| !(RETROFIT_COMMON + ['only_unused']).include?(key) }
    when 'replace'
      spec['select'] = { 'what' => 'component', 'role' => 'boiler' }
      spec['with'] = { 'obj_type' => 'BoilerHotWater' }
      if spec.key?('keep')
        spec['select'] = { 'what' => 'component', 'name' => 'Unit 1' }
        spec['with'] = { 'obj_type' => 'AirLoopHVACUnitarySystem', 'components' => [{ 'obj_type' => 'FanOnOff', 'name' => 'Probe Fan' }] }
      end
      spec.delete_if { |key, _| !(RETROFIT_COMMON + %w[with one_per keep]).include?(key) }
    when 'change'
      spec['select'] = { 'what' => 'space', 'of' => { 'what' => 'zone', 'name' => 'Zone 1' } }
      spec['set'] = { 'outdoor_air' => { 'method' => 'Sum', 'per_person_cfm' => 5.0, 'per_area_m3s_per_m2' => 0.0003, 'schedule_name' => 'Sched 1' } }
      if spec.key?('autosize')
        spec['select'] = { 'what' => 'component', 'role' => 'boiler' }
        spec['set'] = { 'obj_type' => 'BoilerHotWater', 'eff' => 0.9 }
      end
      spec.delete_if { |key, _| !(RETROFIT_COMMON + %w[set autosize]).include?(key) }
    else
      kind, (name, keys) = adds
      spec['select'] = { 'what' => kind, 'name' => name }
      spec.delete_if { |key, _| !(RETROFIT_COMMON + keys).include?(key) }
      %w[before after].select { |key| spec.key?(key) }.each { |key| spec[key] = { 'name' => 'Fan 1' } }
      spec.delete('after') if spec.key?('before')
      spec['supply_components'] ||= [{ 'obj_type' => 'CoilHeatingElectric', 'name' => 'Probe Coil' }] if spec.key?('before') || spec.key?('after')
      minimum_airflow_fixup(spec['zone_sizing'])
      if %w[air_terminal_info air_loop_name keep_air_loops].any? { |key| spec.key?(key) }
        spec['air_loop_name'] = 'Air Loop 1'
        spec['air_terminal_info'] = { 'air_terminal_type' => 'AirTerminalSingleDuctVAVReheat',
                                      'reheat' => { 'coil_info' => { 'obj_type' => 'CoilHeatingWater', 'name' => 'Probe Reheat', 'plant_loop_name' => 'Loop A' } } }
      end
    end
  end

  # A setpoint manager on the outdoor air stream follows the component whose outlet it is on.
  def lead_with_component(spec)
    list = spec['oa_components']
    return unless list.is_a?(Array) && list.first.is_a?(Hash) && list.first.key?('spm_type')

    list.unshift('obj_type' => 'CoilHeatingElectric', 'name' => 'Probe OA Coil')
  end

  # The keys of a curve by coefficients, and of one by the points of a table.
  COEFFICIENT_KEYS = %w[coefficients min_x max_x min_y max_y].freeze
  TABLE_KEYS = %w[independent_variables output_values normalization_divisor output_unit_type].freeze

  # A curve takes the keys of its type, and as many coefficients as it has.
  def curve_fixup(spec)
    table = (spec.keys & TABLE_KEYS).any? && (spec.keys & COEFFICIENT_KEYS).empty?
    table ||= spec['type'] == 'TableLookup'
    if table
      spec['type'] = 'TableLookup'
      COEFFICIENT_KEYS.each { |key| spec.delete(key) }
      spec['independent_variables'] ||= [{ 'values' => [1.0] }]
      spec['independent_variables'].each { |variable| variable['values'] = [1.0] }
      spec['output_values'] = [1.0]
    else
      TABLE_KEYS.each { |key| spec.delete(key) }
      spec['type'] = 'Biquadratic' if spec['type'].nil? || (spec.key?('min_y') || spec.key?('max_y')) && !spec['type'].start_with?('Bi')
      spec['coefficients'] = Array.new(HVAC::Coefficients::CURVE_TYPES.fetch(spec['type'].downcase)[:setters].size, 0.5)
    end
  end

  # An entry selects loops the model holds only when it changes them.
  def selected_loops(spec, name)
    unless spec.key?('select') && (spec['existing'] || !spec.key?('existing'))
      %w[select optional].each { |key| spec.delete(key) }
      return
    end
    spec['existing'] = true
    spec['select'] = { 'name' => name }
  end

  def section_fixups
    {
      # a Schedule:Constant takes no hours or season
      'schedules' => ->(spec) { spec['constant_object'] = false if spec.key?('constant_object') && (spec.key?('hours') || spec.key?('season')) },
      'curves' => ->(spec) { curve_fixup(spec) },
      # a sensor reads a named key or a node, and a node is of an air loop or of a component
      'ems_info' => lambda do |spec|
        (spec['sensors'] || []).each do |sensor|
          next unless sensor.key?('key_node')

          sensor.delete('keyname')
          node = sensor['key_node']
          whole = node.key?('air_loop_name') || node.key?('node')
          sensor['key_node'] = whole ? { 'air_loop_name' => 'Air Loop 1', 'node' => node['node'] || 'supply_outlet' } : { 'component_name' => 'Fan 1' }
        end
      end,
      'air_system_info' => lambda do |spec|
        lead_with_component(spec)
        # the story filters and quantities belong to an entry built for each zone of a zone group,
        # which is not one for an existing loop
        spec['zone_group'] ||= 'Group 1' if %w[stories stories_exclude quantities].any? { |key| spec.key?(key) }
        if spec.key?('zone_group')
          %w[existing select optional autosize].each { |key| spec.delete(key) }
          next
        end
        # to autosize is for a loop the model holds
        spec['existing'] = true if spec.key?('autosize') && !spec.key?('existing')
        selected_loops(spec, 'Air Loop 1')
        # a retrofit air loop entry must name a loop the model holds, or select it
        next unless spec['existing']

        spec.key?('select') ? spec.delete('name') : spec['name'] = 'Air Loop 1'
      end,
      # a ground heat exchanger loop is driven through the temperature source on its supply side
      'plant_loop_info' => lambda do |spec|
        # an entry for a loop the model holds changes it, and builds no equipment
        spec['existing'] = true if spec.key?('autosize_flows') && !spec.key?('existing')
        selected_loops(spec, 'Loop A')
        if spec['existing']
          spec.key?('select') ? spec.delete('name') : spec['name'] = 'Loop A'
          spec.select! { |key, _| %w[name existing select optional role autosize_flows design_info controls metadata].include?(key) }
          spec['design_info']&.delete('size_for_design_wet_bulb') # of a new condenser loop
          next
        end
        spec.delete('autosize_flows')
        # sizing for the design wet bulb is for a condenser loop that states no temperature of its own
        [spec, spec['secondary_loop']].each do |loop|
          design = loop.is_a?(Hash) ? loop['design_info'] : nil
          next unless design.is_a?(Hash) && design.key?('size_for_design_wet_bulb')

          if (design.keys - %w[loop_type size_for_design_wet_bulb]).empty?
            design['loop_type'] = 'Condenser'
            loop.delete('controls')
          else
            design.delete('size_for_design_wet_bulb')
          end
        end
        # the outdoor air temperature below which a loop is off is below the one above which it is off
        [spec, spec['secondary_loop']].each do |loop|
          availability = loop.is_a?(Hash) ? loop['availability'] : nil
          next unless availability.is_a?(Hash)

          availability['min_oat_f'] = 41.0 if availability.key?('min_oat_f')
          availability['min_oat_c'] = 5.0 if availability.key?('min_oat_c')
        end
        # an operation scheme lists equipment of its loop, in ranges bounded in its own unit: a load
        # for a load scheme, a temperature for an outdoor air scheme
        [spec, spec['secondary_loop']].each do |loop|
          next unless loop.is_a?(Hash) && loop['operation_schemes'].is_a?(Array)

          supply = Array(loop['supply_inlet_components']) + Array(loop['supply_branches']).flatten + Array(loop['supply_outlet_components'])
          names = supply.filter_map { |component| component['name'] if component.is_a?(Hash) }
          loop['operation_schemes'].each do |scheme|
            not_its_unit = scheme['type'].to_s.end_with?('_load') ? %w[upper_limit_f upper_limit_c] : %w[upper_limit_btuh upper_limit_w]
            Array(scheme['ranges']).each do |range|
              # the secondary loop's components are generated under the names of the primary's, which
              # OpenStudio then numbers: its ranges offer nothing
              range['equipment'] = loop.equal?(spec) ? names.first(1) : [] if range.key?('equipment')
              not_its_unit.each { |key| range.delete(key) }
            end
          end
          # one scheme of a kind
          loop['operation_schemes'] = loop['operation_schemes'].first(1)
        end
        next unless spec['ground_hx_loop'] && spec['supply_branches'].is_a?(Array)

        spec['supply_branches'] << [{ 'obj_type' => 'PlantComponentTemperatureSource', 'name' => 'Probe Ground Source' }]
      end,
      'retrofit_info' => ->(spec) { retrofit_fixup(spec) },
      'zone_info' => lambda do |spec|
        # the story filters and quantities belong to a zone group entry, which names no zone
        spec['zone_group'] ||= 'Group 1' if %w[stories stories_exclude quantities].any? { |key| spec.key?(key) }
        spec.delete('zone_name') if spec.key?('zone_group')
        minimum_airflow_fixup(spec['zone_sizing'])
        if spec.key?('keep_air_loops')
          spec['air_loop_name'] ||= 'Air Loop 1'
          spec['air_terminal_info'] ||= { 'air_terminal_type' => 'AirTerminalSingleDuctConstantVolumeNoReheat' }
        end
        terminal = spec['air_terminal_info'] or next
        type = terminal['air_terminal_type'].to_s
        terminal_fixup(terminal)
        next unless type.end_with?('InletSideMixer', 'ChilledBeam')

        terminal.delete('max_airflow_cfm')
        terminal.delete('max_airflow_m3s')
        next unless type.end_with?('InletSideMixer')

        terminal.delete('schedule_name')
        spec['zone_equipment'] = [{ 'obj_type' => 'ZoneHVACPackagedTerminalAirConditioner', 'name' => 'Probe PTAC' }] if spec.key?('zone_equipment')
        terminal['inlet_mixer']['unit_name'] = 'Probe PTAC' if terminal.dig('inlet_mixer', 'unit_name') && spec.key?('zone_equipment')
      end
    }
  end

  # The least cooling design air flows are read with one design air flow method.
  def minimum_airflow_fixup(sizing)
    sizing['clg_dsgn_airflow_method'] = 'DesignDayWithLimit' if sizing&.keys&.any? { |key| key.start_with?('clg_min_airflow') }
  end

  # The air terminal keys that exclude each other, or that only some terminal types take.
  def terminal_fixup(terminal)
    type = terminal['air_terminal_type'].to_s
    vav = terminal['vav'] || {}
    flows = %w[min_airflow_cfm min_airflow_m3s]
    if type.include?('VAV')
      # The three minimum air flow input methods each have their own key, and a variant changes one
      # enum at a time, so the method follows the terminal type: a fixed flow on the reheat terminal
      # and a scheduled fraction on the one without reheat.
      if type.end_with?('VAVReheat')
        vav['min_flow_input_method'] = 'FixedFlowRate' if vav.key?('min_flow_input_method') && flows.any? { |key| terminal.key?(key) }
        vav.delete('min_flowfrac_schedule')
      else
        vav['min_flow_input_method'] = 'Scheduled' if vav.key?('min_flow_input_method') && vav.key?('min_flowfrac_schedule')
        flows.each { |key| terminal.delete(key) }
      end
    else
      flows.each { |key| terminal.delete(key) }
    end
    if type.end_with?('VAVReheat')
      # the air flow during reheat is given as a flow or as a fraction: the flow in the IP variants
      vav.delete(vav.key?('heat_flow_cfm') ? 'max_flow_frac_reheat' : 'heat_flow_m3s') if vav.key?('max_flow_frac_reheat')
    else
      vav.delete('heat_flow_cfm')
      vav.delete('heat_flow_m3s')
    end
    reheat = terminal['reheat']
    if reheat && reheat.keys.any? { |key| key.include?('hw_flow') } && reheat.key?('coil_info')
      reheat['coil_info'] = { 'obj_type' => 'CoilHeatingWater', 'name' => 'Probe Reheat', 'plant_loop_name' => 'Loop A' }
    end
    piu = terminal['piu'] || {}
    if type.end_with?('ParallelPIUReheat') && (piu.key?('max_primary_airflow_cfm') || piu.key?('max_primary_airflow_m3s'))
      terminal.delete('max_airflow_cfm')
      terminal.delete('max_airflow_m3s')
    end
    %w[max_secondary_airflow_cfm max_secondary_airflow_m3s].each { |key| piu.delete(key) } if type.end_with?('SeriesPIUReheat')
  end

  # ---------------------------------------------------------------------------------------------
  # Targets
  # ---------------------------------------------------------------------------------------------

  # Each component obj_type the schema has a branch for and the factory has a builder for.
  def component_targets(only, results)
    root = @defs['hvacComponent']
    branch_values(root, 'obj_type').select { |type| HVAC::ComponentFactory.registered?(type) }.each do |obj_type|
      target = "component #{obj_type}"
      next if only && target !~ only

      properties = properties_of(root).merge(branch_properties(root, 'obj_type', obj_type))
      properties = properties.reject { |key, _| CONTAINER_KEYS.include?(key) || key == 'obj_type' }
      required = (%w[name] + branches(root, 'obj_type', obj_type).flat_map { |part| required_of(part['then']) }).uniq
      if ZONE_BUILT.include?(obj_type)
        @fixture_weather = true
        results[target] = probe_target(
          obj_type, properties, required: required, prefix: 'zone_equipment', fixup: component_fixups[obj_type], extra: preset_variant(obj_type),
                                wrap: ->(spec) { { 'zone_name' => 'Zone 1', 'zone_equipment' => [spec.merge('obj_type' => obj_type)] } },
                                build: ->(spec, context) { HVAC::ZoneBuilder.build(spec, context) }
        )
        @fixture_weather = false
      else
        results[target] = probe_target(
          obj_type, properties, required: required, prefix: '', fixup: component_fixups[obj_type], extra: preset_variant(obj_type),
                                wrap: ->(spec) { spec.merge('obj_type' => obj_type) },
                                build: ->(spec, context) { HVAC::ComponentFactory.build(spec, context) }
        )
      end
    end
  end

  # The extra variant of a component that takes a preset: the spec with one.
  def preset_variant(obj_type)
    return {} unless HVAC::ComponentFactory::PRESET_OBJ_TYPES.include?(obj_type)
    return {} if obj_type == 'FanSystemModel'

    fan_class = { 'FanOnOff' => 'OnOff', 'FanConstantVolume' => 'ConstantVolume', 'FanVariableVolume' => 'VariableVolume' }[obj_type]
    preset = fan_class ? HVAC::ComponentFactory.fan_presets.values.find { |fan| fan['type'] == fan_class }&.fetch('name') : 'default'
    preset ? { 'preset' => { 'preset' => preset } } : {}
  end

  def setpoint_manager_targets(only, results)
    root = @defs['setpointManager']
    branch_values(root, 'spm_type').each do |spm_type|
      target = "setpoint manager #{spm_type}"
      next if only && target !~ only

      # spm_node is read by the loop builder that places the setpoint manager, not by its own builder
      properties = properties_of(root).merge(branch_properties(root, 'spm_type', spm_type)).reject { |key, _| %w[spm_type spm_node].include?(key) }
      results[target] = probe_target(
        spm_type, properties, required: [], prefix: '', fixup: spm_fixups[spm_type],
                              wrap: ->(spec) { spec.merge('spm_type' => spm_type) },
                              build: ->(spec, context) { HVAC::SetpointManagerFactory.build(spec, context) }
      )
    end
  end

  # The builder of each spec section's entries.
  def section_builders
    {
      'schedules' => ->(entry, context) { HVAC.send(:build_schedule, entry, context) },
      'curves' => ->(entry, context) { HVAC::Coefficients.build_named_curve(context, entry) },
      'plant_loop_info' => ->(entry, context) { HVAC::PlantLoopBuilder.build(entry, context) },
      'vrf_info' => ->(entry, context) { HVAC::VrfBuilder.build(entry, context) },
      'air_system_info' => ->(entry, context) { HVAC::AirLoopBuilder.build(entry, context) },
      'doas_info' => ->(entry, context) { HVAC::DoasBuilder.build(entry, context) },
      'retrofit_info' => ->(entry, context) { HVAC::RetrofitBuilder.build(entry, context) },
      'zone_info' => ->(entry, context) { HVAC::ZoneBuilder.build(entry, context) },
      'ems_info' => ->(entry, context) { HVAC::EmsBuilder.build(entry, context) }
    }
  end

  def section_targets(only, results)
    SECTIONS.each do |key, (definition, required)|
      target = "section #{key}"
      next if only && target !~ only

      node = @defs.fetch(definition)
      builder = section_builders.fetch(key)
      build = lambda do |root, context|
        retrofit_fixture(context.model) if key == 'retrofit_info'
        # what the selectors of a retrofit select is found before anything is built
        HVAC::RetrofitBuilder.prepare(root, context)
        root[key.to_sym].each { |entry| builder.call(entry, context) }
        # the post steps read keys of the plant loops
        HVAC::PostSteps.apply(root, context) if key == 'plant_loop_info'
      end
      results[target] = probe_target(key, properties_of(node), required: (required + required_of(node)).uniq, prefix: key,
                                                               wrap: ->(spec) { { key => [spec] } }, build: build, fixup: section_fixups[key])
    end
  end
end
