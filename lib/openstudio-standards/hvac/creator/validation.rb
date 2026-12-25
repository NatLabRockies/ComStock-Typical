module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:Validation
    # Structural checks run over a creator spec before anything is built.
    #
    # The point is to fail on the spec, naming the offending path, rather than deep inside a builder
    # with an OpenStudio-level message that says nothing about which entry was wrong. This is not a
    # JSON Schema validator: it checks the structure the factory depends on — section shapes,
    # required keys, the component/setpoint-manager discriminator, registered types, and the build
    # order's backward-reference rule.
    module Validation
      # Top-level array sections, in the order {OpenstudioStandards::HVAC.apply_hvac} builds them.
      # A name may only reference a section at or before its own rank (see the build order in the
      # schema description): a coil on an air loop may name a plant loop, never the reverse.
      SECTION_ORDER = %i[plant_loop_info vrf_info air_system_info doas_info retrofit_info zone_info ems_info fault_info].freeze

      # Keys every entry of a section must carry. An +existing+ loop is the exception: it is in the
      # model already, and its entry says only what changes. A zone entry
      # carries zone_name or zone_group (see check_zone_selection), and a retrofit entry what its
      # operation needs (see {RetrofitBuilder.problems}).
      REQUIRED_KEYS = {
        plant_loop_info: %i[name design_info],
        vrf_info: %i[name],
        air_system_info: %i[name],
        doas_info: %i[name air_loops components],
        retrofit_info: [],
        zone_info: [],
        ems_info: [],
        fault_info: %i[fault_id fault_type]
      }.freeze

      # The sections whose entries can change a system the model holds (+existing+).
      EXISTING_SECTIONS = %i[plant_loop_info air_system_info].freeze

      # What a selector selects in place of a name, by the section the name would be of.
      SELECTED_KINDS = { plant_loop_info: 'plant_loop', air_system_info: 'air_loop' }.freeze

      # Reference keys and the section whose names they may point at.
      REFERENCE_KEYS = {
        plant_loop_name: :plant_loop_info,
        hot_water_loop_name: :plant_loop_info,
        chilled_water_loop_name: :plant_loop_info,
        condenser_loop_name: :plant_loop_info,
        steam_loop_name: :plant_loop_info,
        partner_loop_name: :plant_loop_info,
        air_loop_name: :air_system_info,
        cu_name: :vrf_info
      }.freeze

      # Top-level keys that carry spec identity rather than a system to build.
      METADATA_KEYS = %i[schema_version custom_system_type description metadata apply_standard_sizing_and_controls starting_point schedules curves].freeze

      # Cross-loop passes a plant loop declares but that run in their own step, after every loop and
      # zone is built. Their references are therefore not bound by the declaring loop's position: a
      # hot water loop may name the chilled water loop it pairs with even though that loop is listed
      # after it. They are checked at the position of the deferred step itself.
      DEFERRED_PASS_KEYS = %i[two_pipe waterside_economizer supply_water_temperature_control].freeze

      # The deferred passes run after every zone entry and before ems_info.
      DEFERRED_PASS_POSITION = [SECTION_ORDER.index(:zone_info), Float::INFINITY].freeze

      # Check a spec and raise on anything that would build the wrong model or fail obscurely.
      #
      # @param spec [Hash] a deep-symbolized creator spec
      # @param model [OpenStudio::Model::Model, nil] the model the spec is for, to look names up in
      # @param allow_name_reuse [Boolean] accept a system whose name is taken in the model
      # @return [Array<String>] the warnings raised (already logged by the caller's context)
      # @raise [ArgumentError] listing every structural error found, each with its spec path
      def self.check(spec, model: nil, allow_name_reuse: false)
        errors, warnings = problems(spec, model: model, allow_name_reuse: allow_name_reuse)
        raise ArgumentError, "invalid HVAC creator spec:\n  #{errors.join("\n  ")}" if errors.any?

        warnings
      end

      # The structural errors and the warnings of a spec, each with its spec path (see {check}).
      #
      # @param spec [Hash] a deep-symbolized creator spec
      # @param model [OpenStudio::Model::Model, nil] the model the spec is for, to look names up in
      # @param allow_name_reuse [Boolean] accept a system whose name is taken in the model
      # @return [Array<Array<String>>] the errors and the warnings
      def self.problems(spec, model: nil, allow_name_reuse: false)
        errors = []
        warnings = []
        @model = model

        spec.each_key do |key|
          next if SECTION_ORDER.include?(key) || METADATA_KEYS.include?(key)

          warnings << "unrecognized top-level key '#{key}'"
        end

        standard = spec.respond_to?(:peek) ? spec.peek(:apply_standard_sizing_and_controls) : spec[:apply_standard_sizing_and_controls]
        unless [nil, true, false, 'fill'].include?(standard)
          errors << "apply_standard_sizing_and_controls #{standard.inspect} is not one of true, false, \"fill\""
        end

        start = spec.respond_to?(:peek) ? spec.peek(:starting_point) : spec[:starting_point]
        unless start.nil? || (start.is_a?(Hash) && %i[hvac_system_type template].all? { |key| start.key?(key) })
          errors << 'starting_point needs the hvac_system_type and the template of the typical system the spec started from'
        end

        declared = declared_names(spec, errors)
        SECTION_ORDER.each_with_index do |section, rank|
          entries = spec[section]
          next if entries.nil?

          unless entries.is_a?(Array)
            errors << "#{section} must be an array of entries, got #{entries.class}"
            next
          end

          entries.each_with_index do |entry, index|
            path = "#{section}[#{index}]"
            unless entry.is_a?(Hash)
              errors << "#{path} must be an object, got #{entry.class}"
              next
            end

            check_required_keys(section, entry, path, errors)
            check_selection(section, entry, path, errors)
            check_name_is_free(section, entry, path, errors) unless allow_name_reuse
            check_objects(entry, path, errors)
            check_references(entry, path, [rank, index], declared, errors, warnings)
          end
        end

        [errors, warnings]
      end

      # Validate a spec against the creator JSON Schema.
      #
      # This catches what the structural check does not: misspelled or undeclared keys anywhere in
      # the spec, values outside an enum, and wrong types. It needs the json_schemer gem, which the
      # OpenStudio CLI does not ship, so it reports nil rather than failing when the gem is missing.
      #
      # @param spec [Hash] a creator spec (symbol or string keys)
      # @return [Array<String>, nil] one message per schema error, each with its JSON pointer, or nil
      #   when json_schemer is not available
      def self.schema_errors(spec)
        begin
          require 'json_schemer'
        rescue LoadError
          return nil
        end
        @schemer ||= JSONSchemer.schema(JSON.parse(File.read(ComponentFactory::SCHEMA_PATH)))
        document = JSON.parse(JSON.generate(spec))
        @schemer.validate(document).map do |error|
          pointer = error['data_pointer'].to_s.empty? ? '/' : error['data_pointer']
          "#{pointer}: #{error['error'] || error['type']}"
        end
      end

      # Map every name a spec declares to its build position: the [section rank, entry index] pair.
      # Entries within a section build in listed order, so the index matters too - a plant loop may
      # not reference a loop listed after it. A secondary loop builds with its primary and so takes
      # the primary's position.
      #
      # @param spec [Hash] the spec
      # @param errors [Array<String>] collected errors, appended to on a duplicate name
      # @return [Hash{String => Array<Integer>}] declared name to build position
      def self.declared_names(spec, errors)
        declared = {}
        SECTION_ORDER.each_with_index do |section, rank|
          entries = spec[section]
          next unless entries.is_a?(Array)

          entries.each_with_index do |entry, index|
            next unless entry.is_a?(Hash)

            collect_names(entry, section, [rank, index], declared, errors)
          end
        end
        declared
      end

      # @return [void]
      def self.collect_names(entry, section, position, declared, errors)
        name = entry[:name]
        if name
          errors << "duplicate name '#{name}' declared in #{section}" if declared.key?(name.to_s)
          declared[name.to_s] = position
        end
        secondary = entry[:secondary_loop]
        collect_names(secondary, section, position, declared, errors) if secondary.is_a?(Hash)
        nil
      end

      # @return [void]
      def self.check_required_keys(section, entry, path, errors)
        required = REQUIRED_KEYS[section] || []
        required.each do |key|
          # An existing loop is resolved from the model, so it carries a name and nothing else.
          next if EXISTING_SECTIONS.include?(section) && entry[:existing] && (key != :name || entry[:select])

          errors << "#{path} is missing required key '#{key}'" if entry[key].nil?
        end
        check_zone_selection(entry, path, errors) if section == :zone_info
        nil
      end

      # Check what an entry selects from the model: the whole of a retrofit entry, or the loops an
      # +existing+ entry changes when it selects them rather than naming one.
      #
      # @return [void]
      def self.check_selection(section, entry, path, errors)
        if section == :retrofit_info
          errors.concat(RetrofitBuilder.problems(entry).map { |problem| "#{path}#{problem.start_with?('is ', 'gives ', 'adds ') ? '' : ':'} #{problem}" })
        elsif EXISTING_SECTIONS.include?(section) && !entry[:select].nil?
          errors << "#{path} gives select, which picks loops the model has: it needs existing: true" unless entry[:existing]
          errors << "#{path} gives both name and select; an entry names one loop or selects them" unless entry[:name].nil?
          errors.concat(Selector.problems(entry[:select], what: SELECTED_KINDS[section]).map { |problem| "#{path}.select: #{problem}" })
        end
        nil
      end

      # What a system of each section is called in an error, for the sections whose entries are systems.
      SYSTEM_KINDS = { plant_loop_info: 'a plant loop', vrf_info: 'a variable refrigerant flow condensing unit',
                       air_system_info: 'an air loop', doas_info: 'a dedicated outdoor air system' }.freeze

      # Refuse a system whose name a system of its kind in the model has already, as when a spec is
      # applied twice. An entry with zone_group is named for its zones, so its names are checked as
      # its systems are built (see {BuildContext#name_object}).
      #
      # @return [void]
      def self.check_name_is_free(section, entry, path, errors)
        kind = SYSTEM_KINDS[section]
        return if kind.nil? || entry[:existing] || entry[:zone_group]

        name = entry[:name]
        if name && named_in_model?(section, name.to_s)
          instead = EXISTING_SECTIONS.include?(section) ? 'give it another name, or existing: true to change the one in the model' : 'give it another name'
          errors << "#{path}.name '#{name}' is the name of #{kind} already in the model; #{instead}"
        end
        secondary = entry[:secondary_loop]
        check_name_is_free(section, secondary, "#{path}.secondary_loop", errors) if secondary.is_a?(Hash)
        nil
      end

      # A zone entry names its zone or selects a zone group, one or the other.
      #
      # @return [void]
      def self.check_zone_selection(entry, path, errors)
        named = !entry[:zone_name].nil?
        grouped = !entry[:zone_group].nil?
        errors << "#{path} is missing required key 'zone_name' (or 'zone_group', to select the zones of a zone group)" unless named || grouped
        errors << "#{path} gives both zone_name and zone_group; an entry names one zone or selects a zone group" if named && grouped
        nil
      end

      # Walk every nested object in an entry, checking the component/setpoint-manager discriminator
      # and that each type has a registered builder.
      #
      # @return [void]
      def self.check_objects(node, path, errors)
        case node
        when Array
          node.each_with_index { |item, index| check_objects(item, "#{path}[#{index}]", errors) }
        when Hash
          check_discriminator(node, path, errors)
          node.each { |key, value| check_objects(value, "#{path}.#{key}", errors) unless key == Metadata::KEY }
        end
        nil
      end

      # @return [void]
      def self.check_discriminator(node, path, errors)
        has_obj = node.key?(:obj_type)
        has_spm = node.key?(:spm_type)
        if has_obj && has_spm
          errors << "#{path} sets both obj_type and spm_type; an object is one or the other"
          return nil
        end

        if has_obj && !ComponentFactory::COMPONENT_BUILDERS.key?(node[:obj_type].to_s)
          errors << "#{path} has unknown obj_type '#{node[:obj_type]}'"
        end
        if has_spm && !SetpointManagerFactory::SETPOINTMANAGER_BUILDERS.key?(node[:spm_type].to_s)
          errors << "#{path} has unknown spm_type '#{node[:spm_type]}'"
        end
        nil
      end

      # Check that every name reference points backwards in the build order. A name the spec does not
      # declare is a warning, not an error: it may name an object already in the model (an +existing+
      # air loop, a plant loop added before this spec was applied).
      #
      # @return [void]
      def self.check_references(node, path, position, declared, errors, warnings)
        case node
        when Array
          node.each_with_index { |item, index| check_references(item, "#{path}[#{index}]", position, declared, errors, warnings) }
        when Hash
          node.each do |key, value|
            next if key == Metadata::KEY

            check_reference(value, "#{path}.#{key}", position, declared, errors, warnings) if REFERENCE_KEYS[key] && value.is_a?(String)
            if REFERENCE_KEYS[key] && value.is_a?(Hash)
              kind = SELECTED_KINDS[REFERENCE_KEYS[key]]
              errors.concat((kind ? Selector.problems(value, what: kind) : ['takes a name']).map { |problem| "#{path}.#{key}: #{problem}" })
              next
            end
            sub_position = DEFERRED_PASS_KEYS.include?(key) ? DEFERRED_PASS_POSITION : position
            check_references(value, "#{path}.#{key}", sub_position, declared, errors, warnings)
          end
        end
        nil
      end

      # Whether the model given to {check} holds the object a reference key names: the plant loop,
      # air loop, or variable refrigerant flow condensing unit.
      #
      # @param path [String] the spec path of the reference, ending in its key
      # @param name [String] the name referenced
      # @return [Boolean, nil] nil when {check} was given no model to look in
      def self.in_model?(path, name)
        named_in_model?(REFERENCE_KEYS[path.split('.').last.to_sym], name)
      end

      # Whether the model given to {check} holds a system of a section's kind with this name.
      #
      # @param section [Symbol] the section key
      # @param name [String] the system name
      # @return [Boolean, nil] nil when {check} was given no model to look in
      def self.named_in_model?(section, name)
        return nil if @model.nil?

        case section
        when :plant_loop_info then @model.getPlantLoopByName(name).is_initialized
        when :air_system_info then @model.getAirLoopHVACByName(name).is_initialized
        when :vrf_info then @model.getAirConditionerVariableRefrigerantFlowByName(name).is_initialized
        when :doas_info then @model.getAirLoopHVACDedicatedOutdoorAirSystemByName(name).is_initialized
        end
      end

      # @return [void]
      def self.check_reference(name, path, position, declared, errors, warnings)
        target = declared[name]
        if target.nil?
          case in_model?(path, name)
          when nil then warnings << "#{path} references '#{name}', which this spec does not declare; it must already exist in the model"
          when false then errors << "#{path} references '#{name}', which this spec does not declare and the model does not hold"
          end
        elsif (target <=> position) == 1
          errors << "#{path} references '#{name}', which this spec builds later (#{SECTION_ORDER[target.first]} " \
                    "entry #{target.last}); a reference may only point backwards in the build order"
        end
        nil
      end
    end
  end
end
