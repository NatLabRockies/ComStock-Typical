require 'json'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ComponentFactory
    # Dispatches an HVAC creator component spec to the builder registered for its +obj_type+ and
    # applies the fields shared by every component.
    #
    # This is the component layer. A builder creates and fully configures a single OpenStudio
    # object (physical parameters, efficiencies, typed coefficient sets) from the component spec,
    # and returns it disconnected: builders never place the object on a loop, node, or zone.
    # Connection and placement are owned by the system builders (air loop, plant loop, zone),
    # which call this factory and then wire the returned objects together. Builders read the spec
    # directly rather than a translated argument list.
    #
    # There is one builder per component, named build_<component>, defined in this module but
    # kept in the component's own file under hvac/components/ beside that component's query
    # methods. This file holds the dispatch, the fields common to every component, the schema
    # key index, and the few helpers more than one component file shares.
    #
    # Builders are registered in {COMPONENT_BUILDERS} (see registry.rb). Each builder is a
    # +->(spec, context)+ lambda. Common fields (+name+, +metadata+, +schedule_name+, +preset+) are
    # applied by this module after the builder runs, so builders do not repeat that logic.
    # Build one component from a creator component spec. A convenience for scripts and measures that
    # need a single configured object without assembling a whole {apply_hvac} input. Names the spec
    # uses (schedules, plant loops, curves) resolve against the model; a spec naming a plant loop
    # connects the component's water side to it, and the component is otherwise left disconnected.
    #
    # @example A packaged heat pump heating coil with an explicit COP
    #   coil = OpenstudioStandards::HVAC.build_component(model, obj_type: 'CoilHeatingDXSingleSpeed',
    #                                                           name: 'Zone 1 HP Htg Coil', preset: 'default', rated_cop: 3.6)
    #
    # @param model [OpenStudio::Model::Model] OpenStudio model object
    # @param spec [Hash] a component spec: +obj_type+ plus that type's keys (string or symbol keys)
    # @return [OpenStudio::Model::ModelObject] the component
    # @raise [ArgumentError] when the obj_type has no builder or a referenced name does not resolve
    def self.build_component(model, spec)
      ComponentFactory.build(spec, BuildContext.new(model))
    end

    module ComponentFactory
      extend CheckedSetters

      # Absolute path to the input schema, used to detect unrecognized keys at build time.
      SCHEMA_PATH = File.expand_path('../hvac_creator_schema.json', __dir__).freeze

      # Fan +obj_type+s whose +preset+ resolves through the packaged typical-fan data. The preset
      # selects the fan class (on/off, constant, or variable volume) and its packaged performance,
      # so a preset overrides the +obj_type+ dispatch.
      FAN_OBJ_TYPES = %w[FanOnOff FanConstantVolume FanVariableVolume FanSystemModel].freeze

      # +obj_type+s that consume a +preset+ (so the preset is not flagged as unresolved). Fans resolve
      # the preset in {build} (it selects the class); other listed types resolve it in their builder.
      PRESET_OBJ_TYPES = (FAN_OBJ_TYPES + %w[CoilCoolingDXSingleSpeed CoilCoolingDXTwoSpeed CoilHeatingDXSingleSpeed
                                             CoilCoolingWaterToAirHeatPump CoilHeatingWaterToAirHeatPump]).freeze

      # Build the OpenStudio object for a component spec.
      #
      # @param spec [Hash] a component spec containing +obj_type+ and type-specific fields
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param steam_loop [Boolean] the component is a supply component of a steam loop, where a
      #   type in {STEAM_LOOP_BUILDERS} is built as its hot water stand-in (see SteamLoopBuilder)
      # @return [OpenStudio::Model::ModelObject] the created object
      # @raise [ArgumentError] when +obj_type+ is missing or has no registered builder
      def self.build(spec, context, steam_loop: false)
        spec = symbolize(spec)
        obj_type = spec[:obj_type]
        raise ArgumentError, 'component spec is missing obj_type' if obj_type.nil?

        builder = (steam_loop && STEAM_LOOP_BUILDERS[obj_type.to_s]) || COMPONENT_BUILDERS[obj_type.to_s]
        raise ArgumentError, "no builder registered for obj_type '#{obj_type}'" if builder.nil?

        SpecError.at(spec) do
          warn_unknown_keys(obj_type.to_s, spec, context)
          object = if spec[:preset] && FAN_OBJ_TYPES.include?(obj_type.to_s)
                     build_fan_preset(spec, context)
                   else
                     builder.call(spec, context)
                   end
          apply_common(object, spec, context)
          object
        end
      end

      # Whether a builder is registered for an +obj_type+.
      #
      # @param obj_type [String] the OpenStudio class name
      # @return [Boolean] true when a builder exists
      def self.registered?(obj_type)
        COMPONENT_BUILDERS.key?(obj_type.to_s)
      end

      # Apply fields common to every component after the builder runs.
      #
      # @param object [OpenStudio::Model::ModelObject] the created object
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the object
      def self.apply_common(object, spec, context)
        context.name_object(object, spec[:name]) if spec[:name] && object.respond_to?(:setName)
        Metadata.record(object, spec)

        if spec[:schedule_name]
          if object.respond_to?(:setAvailabilitySchedule)
            checked(object).setAvailabilitySchedule(context.schedule(spec[:schedule_name]))
          elsif object.respond_to?(:setSchedule)
            # zone ventilation is scheduled by a plain schedule rather than an availability schedule
            checked(object).setSchedule(context.schedule(spec[:schedule_name]))
          elsif SourceSchedule.applies?(object)
            # a plant source has no availability schedule: a program takes it out of the dispatch
            SourceSchedule.apply(object, context.schedule(spec[:schedule_name]), context)
          else
            # A heat pump or a cooling tower has no availability schedule; saying so beats building it always on.
            context.warn("schedule_name '#{spec[:schedule_name]}' ignored: #{spec[:obj_type]} '#{spec[:name]}' has no availability schedule")
          end
        end
        apply_present_but_off(object, spec, context) if spec[:present_but_off]

        # Connect the component's declared secondary side to the demand side of the named loop.
        # This resolves the component's own named plant reference (analogous to schedule_name); the
        # enclosing air/zone connection remains the system builders' responsibility. plant_loop_name
        # connects a water coil's water side; condenser_loop_name connects a water-cooled chiller's
        # condenser side. OpenStudio wires the correct side based on the component type.
        # Skip when the builder already connected the component, so it is not double-branched, and
        # for a zone HVAC unit: it is not itself on a plant loop, and its builder connects its coils.
        on_plant = !object.to_ZoneHVACComponent.is_initialized
        if spec[:plant_loop_name] && on_plant && !plant_connected?(object)
          checked(context.plant_loop(spec[:plant_loop_name]), 'plant_loop_name').addDemandBranchForComponent(object)
          # A water coil's controller exists only once the coil is on a plant loop; configure it here
          # (it persists through the later air-side connection).
          setup_water_coil_controller(object, spec)
        end
        if spec[:condenser_loop_name] && on_plant
          checked(context.plant_loop(spec[:condenser_loop_name]), 'condenser_loop_name').addDemandBranchForComponent(object)
          if spec[:condenser_inlet_components]
            components = PlantLoopBuilder.build_all(spec[:condenser_inlet_components], context)
            PlantLoopBuilder.place_series_on_node(components, object.demandInletModelObject.get.to_Node.get)
          end
        end

        if spec[:preset] && !PRESET_OBJ_TYPES.include?(spec[:obj_type].to_s)
          context.warn("preset '#{spec[:preset]}' requested for #{spec[:obj_type]} but preset resolution is not yet implemented")
        end

        object
      end

      # Build a plant source that is installed and never run (see {SourceSchedule.turn_off}).
      #
      # @param object [OpenStudio::Model::ModelObject] the source
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] for a component that cannot be turned off this way, or one with a schedule too
      def self.apply_present_but_off(object, spec, context)
        label = "#{spec[:obj_type]} '#{spec[:name]}'"
        unless SourceSchedule.applies?(object)
          raise ArgumentError, "#{label}: present_but_off is for a plant source the loop dispatches (a boiler, an electric chiller, a district source)"
        end
        if spec[:schedule_name]
          raise ArgumentError, "#{label} gives present_but_off and schedule_name '#{spec[:schedule_name]}': a source that is never run has no hours"
        end

        SourceSchedule.turn_off(object, context)
        nil
      end

      # Whether a component is already connected to a plant loop (so it should not be branched again).
      #
      # @param object [OpenStudio::Model::ModelObject] the component
      # @return [Boolean] true when the component is already on a plant loop
      def self.plant_connected?(object)
        object.respond_to?(:plantLoop) && object.plantLoop.is_initialized
      end

      # Configure a water coil's controller after it has been connected to a plant loop: a name
      # derived from the coil, zero minimum actuated flow, reverse action
      # for a cooling coil, and a 0.1 convergence tolerance for a heating coil. A no-op for anything
      # that is not a water coil.
      #
      # @param object [OpenStudio::Model::ModelObject] the just-connected component
      # @param spec [Hash] the component spec (an optional controller_convergence_tolerance overrides
      #   the heating-coil default of 0.1)
      # @return [void]
      def self.setup_water_coil_controller(object, spec = {})
        cooling = object.to_CoilCoolingWater
        heating = object.to_CoilHeatingWater
        optional = cooling.is_initialized ? cooling.get.controllerWaterCoil : (heating.is_initialized ? heating.get.controllerWaterCoil : nil)
        return unless optional&.is_initialized

        controller = optional.get
        controller.setName("#{object.name.get} Controller")
        checked(controller, stated: false).setMinimumActuatedFlow(0.0)
        if cooling.is_initialized
          checked(controller, stated: false).setAction('Reverse')
          checked(controller).setControlVariable(spec[:ctrl_var]) if spec[:ctrl_var]
        else
          checked(controller, stated: !spec[:controller_convergence_tolerance].nil?).setControllerConvergenceTolerance(spec[:controller_convergence_tolerance] || 0.1)
        end
        nil
      end

      # Warn about keys in the spec that the schema does not declare for this +obj_type+.
      #
      # @param obj_type [String] the OpenStudio class name
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.warn_unknown_keys(obj_type, spec, context)
        allowed = allowed_keys_for(obj_type)
        return if allowed.nil?

        spec.each_key do |key|
          next if allowed.include?(key.to_s)

          context.warn("unrecognized key '#{key}' for #{obj_type}")
        end
        nil
      end

      # The set of keys the schema declares for a component +obj_type+ (base fields plus the
      # fields of the type-specific conditional branch and any shared sub-objects it mixes in).
      #
      # @param obj_type [String] the OpenStudio class name
      # @return [Array<String>, nil] the allowed key names, or nil when the schema is unavailable
      def self.allowed_keys_for(obj_type)
        idx = schema_key_index
        return nil if idx.nil?

        idx[obj_type]
      end

      # @return [Hash{String=>Array<String>}, nil] allowed keys per obj_type, memoized
      def self.schema_key_index
        return @schema_key_index if defined?(@schema_key_index)

        @schema_key_index =
          begin
            schema = JSON.parse(File.read(SCHEMA_PATH))
            defs = schema['$defs']
            base = defs['hvacComponent']
            base_keys = base['properties'].keys
            index = {}
            (base['allOf'] || []).each do |branch|
              cond = branch.dig('if', 'properties', 'obj_type')
              next if cond.nil?

              types = cond['const'] ? [cond['const']] : (cond['enum'] || [])
              ref = branch.dig('then', '$ref')
              branch_keys = ref ? def_keys(ref, defs) : []
              types.each { |t| index[t] = (base_keys + branch_keys).uniq }
            end
            # types with no conditional branch still allow the base keys
            base['properties']['obj_type']['enum'].each { |t| index[t] ||= base_keys.dup }
            index
          rescue StandardError
            nil
          end
      end

      # Collect the property keys of a $ref-ed definition, following any allOf-referenced defs.
      #
      # @param ref [String] a "#/$defs/name" reference
      # @param defs [Hash] the schema $defs map
      # @return [Array<String>] the property keys
      def self.def_keys(ref, defs)
        name = ref.sub('#/$defs/', '')
        definition = defs[name]
        return [] if definition.nil?

        keys = (definition['properties'] || {}).keys
        (definition['allOf'] || []).each do |entry|
          keys += def_keys(entry['$ref'], defs) if entry['$ref']
        end
        keys
      end

      # Shallow-symbolize the keys of a spec hash (the orchestrator deep-symbolizes nested specs).
      #
      # @param spec [Hash] the spec
      # @return [Hash] a hash with symbol keys
      def self.symbolize(spec)
        return spec if spec.keys.all? { |k| k.is_a?(Symbol) }

        spec.each_with_object({}) { |(k, v), h| h[k.to_sym] = v }
      end

      # Recursively convert hash keys to symbols through nested hashes and arrays. A spec that
      # apply_hvac has wrapped is already symbolized, and is returned as it is so that it keeps
      # recording which of its keys are read.
      #
      # @param object [Object] a hash, array, or scalar
      # @return [Object] the same structure with symbol keys
      def self.deep_symbolize(object)
        case object
        when SpecHash then object
        when Hash then object.each_with_object({}) { |(k, v), h| h[k.to_sym] = deep_symbolize(v) }
        when Array then object.map { |element| deep_symbolize(element) }
        else object
        end
      end

      # The value of a choice key a builder interprets itself, rather than handing to OpenStudio.
      # OpenStudio refuses an unknown value for its own choice fields; this does the same for the
      # builder's, where an unknown value would otherwise fall through to a default.
      #
      # @param spec [Hash] the component spec
      # @param key [Symbol] the choice key
      # @param allowed [Array<String>] the values the builder knows
      # @return [String, nil] the value, or nil when the spec leaves the key out
      # @raise [ArgumentError] for a value not in +allowed+
      def self.choice(spec, key, allowed)
        value = spec[key]
        return nil if value.nil?
        return value if allowed.include?(value)

        raise ArgumentError, "#{spec[:obj_type]} '#{spec[:name]}': #{key} '#{value}' is not one of #{allowed.join(', ')}"
      end

      # -------------------------------------------------------------------------------------
      # Helpers shared by builders in more than one component file. The builders themselves live
      # with the component they build, in hvac/components/<component>.rb, inside this module.
      # -------------------------------------------------------------------------------------

      # Apply a component's named preset, when the spec gives one: name the object (the spec's name, or
      # the type's packaged default name, which a preset's curve names may be derived from), then apply
      # the packaged fields and curves. Explicit spec keys are applied by the builder afterwards.
      #
      # @param object [OpenStudio::Model::ModelObject] the newly constructed component
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_coil_preset(object, spec, context)
        return unless spec[:preset]

        name = spec[:name] || Coefficients.preset_default_name(spec[:obj_type])
        object.setName(name) unless name.nil?
        Coefficients.apply_preset(context, object, spec[:obj_type], spec[:preset])
        nil
      end

      # Give a component the packaged curve set its spec names with curve_type, when it names one.
      # Called after a preset, whose curves the set replaces, and before the spec's own curve keys.
      # A set the packaged data does not hold is a warning, and the component keeps the curves it has.
      #
      # @param object [OpenStudio::Model::ModelObject] the component
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_curve_type(object, spec, context)
        return unless spec[:curve_type]

        set = Coefficients.curve_set(context, spec[:obj_type], spec[:curve_type], "#{spec[:obj_type]} '#{spec[:name]}'")
        Coefficients.apply_curves(context, object, set['curves']) unless set.nil?
        nil
      end

      # Apply crankcase heater fields to a multi-speed DX coil.
      #
      # @param coil [OpenStudio::Model::ModelObject] the coil
      # @param crankcase [Hash] the crankcase spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_crankcase(coil, crankcase, context)
        crankcase = symbolize(crankcase)
        checked(coil).setCrankcaseHeaterCapacity(crankcase[:heater_w]) if crankcase[:heater_w]
        max_oat = Quantities.resolve(crankcase, 'max_oat', :temperature)
        checked(coil).setMaximumOutdoorDryBulbTemperatureforCrankcaseHeaterOperation(max_oat) unless max_oat.nil?
        nil
      end

      # Classify a built object as a fan, cooling coil, heating coil, or other.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [Symbol] :fan, :cooling, :heating, or :other
      def self.component_kind(object)
        name = object.iddObjectType.valueName
        return :fan if name.include?('Fan')
        return :cooling if name.include?('Cooling')
        return :heating if name.include?('Heating')

        :other
      end
    end
  end
end
