module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ApplyHvac
    # Orchestrates the HVAC creator: builds every system in a spec in dependency order.

    # Apply an HVAC creator spec to a model, building plant loops, air systems, and zone HVAC in
    # the order that lets name references resolve (plant loops, then air systems, then zones).
    #
    # A zone is named, or selected by the zone group the geometry tagged it with: a zone_info entry
    # with zone_group is built for each zone of the group ({resolve_zone_groups} returns the spec
    # with zone names only that this amounts to).
    #
    # A strict build is for authored specs (hand-written or generated): it refuses a spec whose
    # every value would not take effect. It validates the whole spec against the JSON Schema when
    # the json_schemer gem is available, and raises on any warning instead of logging it - an
    # unrecognized key, a schedule given to equipment that cannot take one, a night cycle on a
    # plant loop, a key no builder read. The system composers build non-strict, though their specs
    # are ones a strict build accepts (the composer tests check that).
    #
    # @param model [OpenStudio::Model::Model] the model to build into (zones must already exist)
    # @param spec [Hash] a spec conforming to the HVAC creator schema
    # @param strict [Boolean] raise instead of warning, and check the spec against the schema
    # @return [OpenstudioStandards::HVAC::BuildContext] the build context, exposing the created
    #   loops and the collected log messages
    # @raise [ArgumentError] on an invalid spec, and in strict mode on a schema error or warning
    def self.apply_hvac(model, spec, strict: false)
      context = BuildContext.new(model, strict: strict)
      # Wrapped so the build can tell which keys the builders read (see SpecAudit) and name the
      # spec path an error came from.
      spec = SpecHash.wrap(spec, context.audit)
      check_schema(spec) if strict

      # Structural check first, so a malformed spec fails naming the offending path instead of
      # deep inside a builder with an OpenStudio-level message.
      Validation.check(spec, model: model).each { |warning| context.warn(warning) }

      context.audit.recording do
        # Schedules first: any section may name one, including the loop-level setpoint managers that
        # are placed before their loop's equipment exists.
        build_section(spec, :schedules) { |schedule_spec| build_schedule(schedule_spec, context) }

        build_section(spec, :plant_loop_info) { |loop_spec| PlantLoopBuilder.build(loop_spec, context) }
        build_section(spec, :vrf_info) { |vrf_spec| VrfBuilder.build(vrf_spec, context) }
        build_section(spec, :air_system_info) { |air_spec| AirLoopBuilder.build(air_spec, context) }
        build_section(spec, :doas_info) { |doas_spec| DoasBuilder.build(doas_spec, context) }
        build_section(spec, :zone_info) { |zone_spec| ZoneBuilder.build(zone_spec, context) }

        # Deferred cross-loop passes declared on plant loops, applied after all loops and zones exist.
        PostSteps.apply(spec, context)
        # EMS after the systems, so programs may reference any HVAC object built above by name.
        build_section(spec, :ems_info) { |ems_spec| EmsBuilder.build(ems_spec, context) }
        # Faults last: each is recorded on the object it is a fault of (see EnergyPlusObjects).
        build_section(spec, :fault_info) { |fault_spec| FaultBuilder.build(fault_spec, context) }
        # What the model now carries for the EnergyPlus input has to be something that input can take.
        EnergyPlusObjects.check(model).each { |problem| context.warn(problem) }

        write_building_properties(model, spec)
      end
      report_unread(spec, context)
      context
    end

    # The spec apply_hvac builds from a spec that selects zones by zone group: every selector
    # replaced by the zones it selects in this model. Each zone_info entry with zone_group becomes
    # one entry per zone, with the names of its objects made the zone's own and its absolute
    # quantities split between the zones (see {ZoneGroups}); every other selector becomes a zone
    # name, or zone names in a list. Applying the result builds the same model. Use it to see what
    # a spec with zone groups stands for, or to hand a tool a spec that holds zone names only.
    #
    # @param model [OpenStudio::Model::Model] the model, with its zones (before or after the build)
    # @param spec [Hash] a spec conforming to the HVAC creator schema (string or symbol keys)
    # @return [Hash] the resolved spec, as plain hashes with symbol keys
    # @raise [ArgumentError] naming the zone_info entry, on a selector that cannot be resolved
    def self.resolve_zone_groups(model, spec)
      ZoneGroups.resolve(model, spec)
    end

    # Build every entry of one spec section, in listed order. An error raised while building an
    # entry names the entry's spec path.
    #
    # @param spec [Hash] the spec
    # @param section [Symbol] the section key, e.g. :plant_loop_info
    # @yield [entry] builds one entry
    # @return [void]
    def self.build_section(spec, section)
      (spec[section] || []).each { |entry| SpecError.at(entry) { yield entry } }
      nil
    end

    # Record the spec keys no builder read (see SpecAudit), and refuse them in a strict build: a key
    # nothing read has no effect on the model.
    #
    # @param spec [OpenstudioStandards::HVAC::SpecHash] the wrapped spec
    # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
    # @return [void]
    # @raise [ArgumentError] in a strict build, listing the unread keys
    def self.report_unread(spec, context)
      context.unread_keys = context.audit.unread(spec)
      return if context.unread_keys.empty?

      message = "no builder read these spec keys, so they have no effect:\n  #{context.unread_keys.join("\n  ")}"
      raise ArgumentError, "strict HVAC creator spec: #{message}" if context.strict

      OpenStudio.logFree(OpenStudio::Info, BuildContext::LOG_CHANNEL, message)
      nil
    end

    # Raise on any JSON Schema error in a spec (strict builds). Without the json_schemer gem the
    # schema check is skipped with a log message; the strict build still raises on every warning.
    #
    # @param spec [Hash] the deep-symbolized spec
    # @return [void]
    # @raise [ArgumentError] listing every schema error
    def self.check_schema(spec)
      errors = Validation.schema_errors(spec)
      if errors.nil?
        OpenStudio.logFree(OpenStudio::Info, BuildContext::LOG_CHANNEL,
                           'strict build: json_schemer is not installed, so the spec was not checked against the JSON Schema')
        return
      end
      raise ArgumentError, "HVAC creator spec does not match the schema:\n  #{errors.join("\n  ")}" if errors.any?
    end

    # The schedule type limits names OpenstudioStandards::Schedules.create_schedule_type_limits knows
    # how to create, lower case. Any other name must be that of limits already in the model.
    STANDARD_TYPE_LIMITS = ['dimensionless', 'temperature', 'humidity ratio', 'fraction', 'fractional', 'onoff', 'activity'].freeze

    # Create one schedule a spec declares: a constant one, or with hours or a season one with a
    # profile ({ProfileSchedule}).
    #
    # A Schedule:Constant is a distinct class from a schedule ruleset, and only it can be the target
    # of an EnergyManagementSystem actuator, so +constant_object+ selects which is built.
    #
    # @param spec [Hash] a schedules entry
    # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
    # @return [OpenStudio::Model::Schedule] the schedule
    def self.build_schedule(spec, context)
      return ProfileSchedule.build(spec, context) if ProfileSchedule.profile?(spec)

      value = Quantities.resolve(spec, 'value', :temperature) || spec[:value]
      raise ArgumentError, "schedule '#{spec[:name]}' needs a value, or the hours or the season of a schedule with a profile" if value.nil?
      if %i[off_value off_value_f off_value_c].any? { |key| spec.key?(key) }
        raise ArgumentError, "schedule '#{spec[:name]}' gives an off_value with no hours or season: a constant schedule holds its value all the time"
      end

      # checks the limits; the methods below make them
      schedule_type_limits(spec, context)
      if spec[:constant_object]
        OpenstudioStandards::Schedules.create_schedule_constant(context.model, value,
                                                                name: spec[:name],
                                                                schedule_type_limit: spec[:type_limits])
      else
        OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, value,
                                                                        name: spec[:name],
                                                                        schedule_type_limit: spec[:type_limits])
      end
    end

    # The schedule type limits a schedules entry names: a standard kind of limits, made when the
    # model does not hold it yet, or limits already in the model.
    #
    # @param spec [Hash] a schedules entry
    # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
    # @return [OpenStudio::Model::ScheduleTypeLimits, nil] the limits, or nil when the entry names none
    # @raise [ArgumentError] on a name that is neither
    def self.schedule_type_limits(spec, context)
      limits = spec[:type_limits]
      return nil if limits.nil?

      unless STANDARD_TYPE_LIMITS.include?(limits.to_s.downcase) || context.model.getScheduleTypeLimitsByName(limits.to_s).is_initialized
        raise ArgumentError, "schedule '#{spec[:name]}': type_limits '#{limits}' is neither a standard limit " \
                             "(#{STANDARD_TYPE_LIMITS.join(', ')}; case does not matter) nor the name of schedule type limits in the model"
      end
      OpenstudioStandards::Schedules.create_schedule_type_limits(context.model, standard_schedule_type_limit: limits.to_s)
    end

    # Record the spec identity on the Building additional properties.
    #
    # @param model [OpenStudio::Model::Model] the model
    # @param spec [Hash] the spec
    # @return [void]
    def self.write_building_properties(model, spec)
      # Only touch the Building when there is something to record, so applying a spec that carries no
      # identity metadata does not materialize a Building object that was not otherwise present.
      return if spec[:custom_system_type].nil? && spec[:description].nil? && spec[:schema_version].nil? && spec[:metadata].nil?

      Metadata.record(model.getBuilding, spec, feature: Metadata::BUILDING_FEATURE)
      properties = model.getBuilding.additionalProperties
      CheckedSetters.checked(properties).setFeature('custom_system_type', spec[:custom_system_type]) if spec[:custom_system_type]
      CheckedSetters.checked(properties).setFeature('custom_system_description', spec[:description]) if spec[:description]
      CheckedSetters.checked(properties).setFeature('hvac_schema_version', spec[:schema_version]) if spec[:schema_version]
      nil
    end
  end
end
