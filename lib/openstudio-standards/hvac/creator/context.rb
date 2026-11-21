module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:BuildContext
    # Shared state threaded through the HVAC creator builders.
    #
    # A BuildContext wraps the model under construction and provides:
    # - name-based lookup of loops, zones, and variable refrigerant flow condensing units,
    #   preferring objects created during this run before falling back to objects already in
    #   the model (which supports retrofit specs);
    # - schedule resolution that honors the AlwaysOn and AlwaysOff sentinels and creates a
    #   constant schedule only when an explicit fallback value is supplied;
    # - performance-curve resolution from a name or a [source, key] pair;
    # - collection of warning and error messages, also emitted to the OpenStudio log.
    class BuildContext
      # OpenStudio log channel used by the creator.
      LOG_CHANNEL = 'openstudio.HVAC.Creator'.freeze

      # @return [OpenStudio::Model::Model] the model under construction
      attr_reader :model

      # @return [Array<Hash>] collected log messages, each { level:, message: }
      attr_reader :messages

      # @return [Boolean] whether a warning raises instead of being logged (see {#warn})
      attr_reader :strict

      # @return [Array<String>] the names OpenStudio did not apply as the spec gives them (see {#name_object})
      attr_reader :renames

      # @return [OpenstudioStandards::HVAC::SpecAudit] records which spec keys the builders read
      attr_reader :audit

      # @return [Array<String>] the spec paths no builder read, set when {HVAC.apply_hvac} finishes
      attr_accessor :unread_keys

      # @return [Hash{String=>Hash}] settings that are one value for the whole model, keyed by name,
      #   each { value:, by: } with the object that first stated it (see RadiantBuilder.claim_shared)
      attr_reader :shared_settings

      # @param model [OpenStudio::Model::Model] the model under construction
      # @param strict [Boolean] raise on the first warning: something in the spec is unrecognized or
      #   cannot take effect, so the model would not be the one the spec describes
      def initialize(model, strict: false)
        @model = model
        @strict = strict
        @audit = SpecAudit.new
        @unread_keys = []
        @shared_settings = {}
        @plant_loops = {}
        @air_loops = {}
        @zone_air_loops = {}
        @vrf_units = {}
        @messages = []
        @renames = []
      end

      # Plant loops created during this run, keyed by name.
      #
      # @return [Hash{String => OpenStudio::Model::PlantLoop}] the created plant loops
      def plant_loops
        @plant_loops.dup
      end

      # Air loops created during this run, keyed by name.
      #
      # @return [Hash{String => OpenStudio::Model::AirLoopHVAC}] the created air loops
      def air_loops
        @air_loops.dup
      end

      # Variable refrigerant flow condensing units created during this run, keyed by name.
      #
      # @return [Hash{String => OpenStudio::Model::AirConditionerVariableRefrigerantFlow}] the units
      def vrf_units
        @vrf_units.dup
      end

      # Register a plant loop created during this run so later references resolve to it.
      #
      # @param name [String] the reference name
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @return [OpenStudio::Model::PlantLoop] the loop
      def register_plant_loop(name, loop)
        @plant_loops[name.to_s] = loop
      end

      # Register an air loop created during this run.
      #
      # @param name [String] the reference name
      # @param loop [OpenStudio::Model::AirLoopHVAC] the loop
      # @return [OpenStudio::Model::AirLoopHVAC] the loop
      def register_air_loop(name, loop)
        @air_loops[name.to_s] = loop
      end

      # Register a variable refrigerant flow condensing unit created during this run.
      #
      # @param name [String] the reference name
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @return [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      def register_vrf_cu(name, unit)
        @vrf_units[name.to_s] = unit
      end

      # Resolve a plant loop by name.
      #
      # @param name [String] the reference name
      # @return [OpenStudio::Model::PlantLoop] the loop
      # @raise [ArgumentError] when no loop of that name is defined this run or present in the model
      def plant_loop(name)
        resolve_reference(name, @plant_loops, 'plant loop') { |n| @model.getPlantLoopByName(n) }
      end

      # Register the air loops of an air_system_info entry built once per zone of a zone group, under
      # the name the entry gives.
      #
      # @param name [String] the entry's name
      # @param loops [Hash{String => OpenStudio::Model::AirLoopHVAC}] zone name => the zone's loop
      # @return [void]
      def register_zone_air_loops(name, loops)
        @zone_air_loops[name.to_s] = loops
        nil
      end

      # Resolve an air loop by name. The name of an entry built once per zone of a zone group stands
      # for the loop of the zone asking.
      #
      # @param name [String] the reference name
      # @param zone [OpenStudio::Model::ThermalZone, nil] the zone the loop is wanted for
      # @return [OpenStudio::Model::AirLoopHVAC] the loop
      # @raise [ArgumentError] when no loop of that name is defined this run or present in the model,
      #   or the name is that of systems built per zone and no zone of theirs asks
      def air_loop(name, zone: nil)
        per_zone = @zone_air_loops[name.to_s]
        return resolve_reference(name, @air_loops, 'air loop') { |n| @model.getAirLoopHVACByName(n) } if per_zone.nil?
        return per_zone[zone.nameString] if zone && per_zone.key?(zone.nameString)

        zones = per_zone.keys.map { |zone_name| "'#{zone_name}'" }.join(', ')
        asked = zone ? "zone '#{zone.nameString}' is not one of them" : "name the system of one zone, as '#{name} - <zone name>'"
        raise ArgumentError, "air system '#{name}' is built once for each zone of a zone group (#{zones}): #{asked}"
      end

      # Resolve a variable refrigerant flow condensing unit by name.
      #
      # @param name [String] the reference name
      # @return [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @raise [ArgumentError] when no unit of that name is defined this run or present in the model
      def vrf_cu(name)
        resolve_reference(name, @vrf_units, 'variable refrigerant flow condensing unit') do |n|
          @model.getAirConditionerVariableRefrigerantFlowByName(n)
        end
      end

      # Resolve a thermal zone from a zone name, or from a zone group selector that selects one zone
      # (see {ZoneGroups.one}). Zones pre-exist in the model geometry.
      #
      # @param reference [String, Hash] the zone name, or a selector (zone_group, stories, stories_exclude)
      # @param near [OpenStudio::Model::ThermalZone, nil] the zone being built: of several zones a
      #   selector selects, the one on its story is meant
      # @return [OpenStudio::Model::ThermalZone] the zone
      # @raise [ArgumentError] when the zone is not present in the model, or a selector does not
      #   come down to one zone
      def zone(reference, near: nil)
        return ZoneGroups.one(@model, reference, near: near) if reference.is_a?(Hash)

        result = @model.getThermalZoneByName(reference.to_s)
        return result.get if result.is_initialized

        hint = ZoneGroups.groups(@model).key?(reference.to_s) ? '; it is the name of a zone group, which zone_group selects' : ''
        raise ArgumentError, "thermal zone '#{reference}' is not present in the model#{hint}"
      end

      # Resolve a list of thermal zones, each given as a zone name or as a zone group selector, which
      # stands for every zone it selects.
      #
      # @param references [Array<String, Hash>, nil] zone names and selectors
      # @return [Array<OpenStudio::Model::ThermalZone>] the zones, in the order given
      # @raise [ArgumentError] when a zone is not present in the model or a selector selects none
      def zones(references)
        (references || []).flat_map { |reference| reference.is_a?(Hash) ? ZoneGroups.select(@model, reference).first : [zone(reference)] }
      end

      # Resolve a schedule by name, creating a constant schedule only when a fallback is given.
      #
      # The AlwaysOn and AlwaysOff sentinels resolve to the model's always-on and always-off
      # discrete schedules. Any other name must reference an existing schedule; when it does not
      # and +constant_value+ is supplied, a constant schedule of that value is created, otherwise
      # an error is raised (a missing named schedule is treated as an authoring error, not an
      # implicit request to create one).
      #
      # @param name [String] the schedule name or sentinel
      # @param constant_value [Numeric, nil] value for a created constant schedule when the name is absent
      # @param type_limits [String, nil] schedule type limits name for a created constant schedule
      # @return [OpenStudio::Model::Schedule] the schedule
      # @raise [ArgumentError] when the named schedule is absent and no constant_value fallback is given
      def schedule(name, constant_value: nil, type_limits: nil)
        return @model.alwaysOnDiscreteSchedule if name.to_s == 'AlwaysOn'
        return @model.alwaysOffDiscreteSchedule if name.to_s == 'AlwaysOff'

        existing = @model.getScheduleByName(name.to_s)
        return existing.get if existing.is_initialized

        unless constant_value.nil?
          return OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, constant_value,
                                                                                 name: name.to_s,
                                                                                 schedule_type_limit: type_limits)
        end

        raise ArgumentError, "schedule '#{name}' is not present in the model"
      end

      # Resolve a performance curve from any curve reference: a user-entered curve object, a
      # [source, key] pair, or a bare name. Delegates to the typed-coefficient resolver.
      #
      # @param reference [Hash, Array<String>, String] a curve reference
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when the curve cannot be resolved
      def curve(reference)
        Coefficients.resolve_curve(self, reference)
      end

      # Resolve a named curve (a [source, key] pair or a bare name) by looking it up in the model.
      # The packaged curve library is a future data-backed source.
      #
      # @param reference [Array<String>, String] a [source, key] pair or a bare curve name
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when the curve cannot be resolved
      def curve_by_name(reference)
        if reference.is_a?(Array)
          source, key = reference
          raise ArgumentError, "curve reference #{reference.inspect} must be a [source, key] pair" if key.nil?

          resolved = @model.getCurveByName(key.to_s)
          return resolved.get if resolved.is_initialized

          raise ArgumentError, "curve '#{key}' from source '#{source}' is not available in the model"
        end

        resolved = @model.getCurveByName(reference.to_s)
        raise ArgumentError, "curve '#{reference}' is not present in the model" unless resolved.is_initialized

        resolved.get
      end

      # Record a warning, emitting it to the OpenStudio log. In a strict context the warning is
      # raised instead, since every creator warning reports part of the spec that has no effect.
      #
      # @param message [String] the warning message
      # @return [void]
      # @raise [ArgumentError] in a strict context
      def warn(message)
        log(OpenStudio::Warn, message)
        raise ArgumentError, "strict HVAC creator spec: #{message}" if @strict
      end

      # Give an object the name its spec gives it. OpenStudio does not always apply a name as given:
      # it numbers one that is taken (among HVAC components, by a component of any type), and it
      # replaces the spaces in the name of an EnergyManagementSystem object. The object then carries
      # a name its spec does not give, and a later reference to the name finds the object that took
      # it first, or nothing. A strict build refuses that. A normal build records it in {#renames}
      # and logs it at Info: the system composers reuse some names, as the methods they replace did.
      #
      # @param object [OpenStudio::Model::ModelObject] the object to name
      # @param name [String] the name the spec gives
      # @param key [String, Symbol] the spec key the name came from
      # @return [OpenStudio::Model::ModelObject] the object
      # @raise [ArgumentError] in a strict context, when OpenStudio gave the object another name
      def name_object(object, name, key = 'name')
        object.setName(name.to_s)
        applied = object.name.get
        return object if applied == name.to_s

        type = object.iddObjectType.valueName.sub(/\AOS_/, '').delete('_')
        reason = if applied.match?(/\A#{Regexp.escape(name.to_s)} \d+\z/)
                   ', as it does when the name is taken in the model already'
                 elsif type.start_with?('EnergyManagementSystem')
                   ', as an EnergyManagementSystem name holds no spaces'
                 else
                   ''
                 end
        message = "#{key} '#{name}' was not applied to the #{type}: OpenStudio named it '#{applied}'#{reason}"
        raise ArgumentError, "strict HVAC creator spec: #{message}" if @strict

        @renames << message
        log(OpenStudio::Info, message)
        object
      end

      # Record an error, emitting it to the OpenStudio log.
      #
      # @param message [String] the error message
      # @return [void]
      def error(message)
        log(OpenStudio::Error, message)
      end

      private

      # @param name [String] the reference name
      # @param registry [Hash] objects created this run, keyed by name
      # @param label [String] a human-readable object kind for the error message
      # @yield [String] a block resolving the name in the model, returning a boost optional
      # @return [Object] the resolved object
      def resolve_reference(name, registry, label)
        key = name.to_s
        return registry[key] if registry.key?(key)

        found = yield(key)
        return found.get if found.is_initialized

        raise ArgumentError, "#{label} '#{name}' is not defined earlier in the spec or present in the model"
      end

      # @param level [OpenStudio::LogLevel] the log level
      # @param message [String] the message
      # @return [void]
      def log(level, message)
        @messages << { level: level, message: message }
        OpenStudio.logFree(level, LOG_CHANNEL, message)
        nil
      end
    end
  end
end
