module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:Coefficients
    # Resolves typed coefficient sets - performance curves and named presets - from a creator spec into
    # OpenStudio objects, treating a named reference and a user-entered value identically.
    #
    # A curve reference is one of:
    # - a user-entered curve object (Hash) giving +type+ and +coefficients+ directly, or
    # - a named reference: a +[source, key]+ pair or a bare name string, resolved against the
    #   curves already in the model.
    #
    # A curve is given by coefficients or, with the type TableLookup, by the points of a table. One that
    # many components have in common is an entry of the spec's +curves+ section, which they name.
    #
    # A preset is a named set of curves and field values packaged as data under
    # +hvac/components/data/+ (+coil_presets.json+, +vrf_presets.json+). Packaged curves use the same definition shape
    # as a user-entered curve, so both go through {build_curve}.
    #
    # A curve set (+curve_sets.json+) is a named set of curves alone, selected by a spec's
    # +curve_type+. It is applied after a preset and before the curve keys of the spec itself.
    module Coefficients
      extend CheckedSetters

      # Curve type => OpenStudio class and the coefficient setters, in coefficient order.
      CURVE_TYPES = {
        'linear' => { klass: 'CurveLinear', setters: ['setCoefficient1Constant', 'setCoefficient2x'] },
        'quadratic' => { klass: 'CurveQuadratic', setters: ['setCoefficient1Constant', 'setCoefficient2x', 'setCoefficient3xPOW2'] },
        'cubic' => { klass: 'CurveCubic', setters: ['setCoefficient1Constant', 'setCoefficient2x', 'setCoefficient3xPOW2', 'setCoefficient4xPOW3'] },
        'quartic' => { klass: 'CurveQuartic',
                       setters: ['setCoefficient1Constant', 'setCoefficient2x', 'setCoefficient3xPOW2', 'setCoefficient4xPOW3', 'setCoefficient5xPOW4'] },
        'biquadratic' => { klass: 'CurveBiquadratic',
                           setters: ['setCoefficient1Constant', 'setCoefficient2x', 'setCoefficient3xPOW2',
                                     'setCoefficient4y', 'setCoefficient5yPOW2', 'setCoefficient6xTIMESY'] },
        'bicubic' => { klass: 'CurveBicubic',
                       setters: ['setCoefficient1Constant', 'setCoefficient2x', 'setCoefficient3xPOW2', 'setCoefficient4y',
                                 'setCoefficient5yPOW2', 'setCoefficient6xTIMESY', 'setCoefficient7xPOW3', 'setCoefficient8yPOW3',
                                 'setCoefficient9xPOW2TIMESY', 'setCoefficient10xTIMESYPOW2'] },
        'exponent' => { klass: 'CurveExponent', setters: ['setCoefficient1Constant', 'setCoefficient2Constant', 'setCoefficient3Constant'] },
        'quadlinear' => { klass: 'CurveQuadLinear',
                          setters: ['setCoefficient1Constant', 'setCoefficient2w', 'setCoefficient3x', 'setCoefficient4y', 'setCoefficient5z'] },
        'quintlinear' => { klass: 'CurveQuintLinear',
                           setters: ['setCoefficient1Constant', 'setCoefficient2v', 'setCoefficient3w', 'setCoefficient4x',
                                     'setCoefficient5y', 'setCoefficient6z'] }
      }.freeze

      # The curve type of a curve given by the points of a table.
      TABLE_LOOKUP = 'tablelookup'.freeze

      # The independent-variable axes a curve definition may bound with min_<axis> / max_<axis>.
      AXES = ['v', 'w', 'x', 'y', 'z'].freeze

      # Packaged preset files, by the component types they cover.
      PRESET_FILES = ['coil_presets.json', 'vrf_presets.json'].freeze

      # Packaged curve sets, by component type: what a spec's curve_type names.
      CURVE_SET_FILE = 'curve_sets.json'.freeze

      # Resolve a curve reference into an OpenStudio curve.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param reference [Hash, Array<String>, String] a user-entered curve object, a [source, key]
      #   pair, or a bare curve name
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when the reference cannot be resolved
      def self.resolve_curve(context, reference)
        return build_user_curve(context, reference) if reference.is_a?(Hash)

        context.curve_by_name(reference)
      end

      # Build a curve from a user-entered curve object. A curve the user leaves unnamed is named after
      # its type ("CurveBiquadratic"), so it reads as deliberately created rather than as a default.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param spec [Hash] the user curve object (type, coefficients, optional limits and name)
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when the type is unknown or coefficients are missing
      def self.build_user_curve(context, spec)
        spec = ComponentFactory.symbolize(spec)
        type = curve_type(spec)
        build_curve(context, spec.merge(name: spec[:name] || curve_class(type)))
      end

      # Build an entry of the +curves+ section: a curve for the components of the spec to name. A
      # curve of that name and type the model has already is the one they get.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param spec [Hash] the curves entry, a user curve object with a name
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when it has no name, or cannot be built
      def self.build_named_curve(context, spec)
        spec = ComponentFactory.symbolize(spec)
        raise ArgumentError, 'a curves entry needs a name for other sections to give' if spec[:name].nil?

        # read the whole entry, which a curve the model has leaves without effect
        existing = shared_curve(context.model, spec[:name], curve_class(curve_type(spec)))
        return build_curve(context, spec) if existing.nil?

        Metadata.plain(spec)
        existing
      end

      # Build a curve from a curve definition: the shape of a user-entered curve (type, coefficients,
      # name, min/max per axis, min_out/max_out), plus the packaged-data keys input_unit_type_x,
      # output_unit_type, and shared. A definition without a name keeps the name OpenStudio generates.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param definition [Hash] the curve definition
      # @param substitutions [Hash{String=>String}] placeholder => value replacements for the name,
      #   for example '{coil_name}' => the coil's name
      # @return [OpenStudio::Model::Curve] the curve
      # @raise [ArgumentError] when the type is unknown or the coefficient count is wrong
      def self.build_curve(context, definition, substitutions: {})
        definition = ComponentFactory.symbolize(definition)
        type = curve_type(definition)
        name = definition[:name]&.dup
        substitutions.each { |placeholder, value| name&.gsub!(placeholder, value.to_s) }

        if definition[:shared] && name
          existing = shared_curve(context.model, name, curve_class(type))
          return existing unless existing.nil?
        end
        return build_table_curve(context, definition, name) if type == TABLE_LOOKUP

        entry = CURVE_TYPES[type]

        coefficients = definition[:coefficients]
        raise ArgumentError, 'curve requires coefficients' if coefficients.nil?
        unless coefficients.size == entry[:setters].size
          raise ArgumentError, "a #{type} curve takes #{entry[:setters].size} coefficients, got #{coefficients.size}"
        end

        warn_of_default_limits(context, definition, type, name)
        curve = OpenStudio::Model.const_get(entry[:klass]).new(context.model)
        curve.setName(name) unless name.nil?
        entry[:setters].zip(coefficients).each { |setter, value| checked(curve).public_send(setter, value.to_f) }
        AXES.each do |axis|
          min = definition[:"min_#{axis}"]
          max = definition[:"max_#{axis}"]
          checked(curve).public_send("setMinimumValueof#{axis}", min.to_f) unless min.nil?
          checked(curve).public_send("setMaximumValueof#{axis}", max.to_f) unless max.nil?
        end
        checked(curve).setMinimumCurveOutput(definition[:min_out].to_f) unless definition[:min_out].nil?
        checked(curve).setMaximumCurveOutput(definition[:max_out].to_f) unless definition[:max_out].nil?
        checked(curve).setInputUnitTypeforX(definition[:input_unit_type_x]) if definition[:input_unit_type_x]
        checked(curve).setOutputUnitType(definition[:output_unit_type]) if definition[:output_unit_type]
        curve
      end

      # Warn of a curve of two variables that does not state the limits of both. OpenStudio's default
      # for each is 0 to 1. That suits a flow fraction or a part load ratio, which the curves of one
      # variable mostly take, and a curve of two temperatures would always be evaluated at its edge.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param definition [Hash] the curve definition
      # @param type [String] the curve type, as {CURVE_TYPES} has it
      # @param name [String, nil] the name of the curve
      # @return [void]
      # @raise [ArgumentError] in a strict build
      def self.warn_of_default_limits(context, definition, type, name)
        return unless %w[biquadratic bicubic].include?(type)

        missing = %w[min_x max_x min_y max_y].select { |key| definition[key.to_sym].nil? }
        return if missing.empty?

        context.warn("#{type} curve #{name.nil? ? 'without a name' : "'#{name}'"} does not state #{missing.join(', ')}: the default limits are 0 to 1, " \
                     'and a curve is evaluated at its limit beyond them')
      end

      # Build a curve given by the points of a table: the values of each independent variable, in
      # ascending order, and an output for every combination of them, the last variable changing fastest.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param definition [Hash] the curve definition, with independent_variables and output_values
      # @param name [String, nil] the name of the table
      # @return [OpenStudio::Model::TableLookup] the table
      # @raise [ArgumentError] when the points do not make a table
      def self.build_table_curve(context, definition, name)
        variables = (definition[:independent_variables] || []).map { |variable| ComponentFactory.symbolize(variable) }
        outputs = definition[:output_values] || []
        raise ArgumentError, 'a TableLookup curve requires independent_variables and output_values' if variables.empty? || outputs.empty?

        variables.each_with_index do |variable, index|
          values = variable[:values] || []
          next if !values.empty? && values.each_cons(2).all? { |lower, upper| lower < upper }

          raise ArgumentError, "independent_variables[#{index}] needs values in ascending order"
        end
        points = variables.map { |variable| variable[:values].size }.inject(:*)
        raise ArgumentError, "a table of #{variables.map { |variable| variable[:values].size }.join(' x ')} points takes #{points} output_values, got #{outputs.size}" unless outputs.size == points

        table = OpenStudio::Model::TableLookup.new(context.model)
        table.setName(name) unless name.nil?
        unless definition[:normalization_divisor].nil?
          checked(table, 'normalization_divisor').setNormalizationMethod('DivisorOnly')
          checked(table).setNormalizationDivisor(definition[:normalization_divisor].to_f)
        end
        checked(table).setOutputUnitType(definition[:output_unit_type]) if definition[:output_unit_type]
        checked(table).setMinimumOutput(definition[:min_out].to_f) unless definition[:min_out].nil?
        checked(table).setMaximumOutput(definition[:max_out].to_f) unless definition[:max_out].nil?
        outputs.each { |value| checked(table).addOutputValue(value.to_f) }
        variables.each_with_index do |variable, index|
          checked(table).addIndependentVariable(build_table_variable(context, variable, variable[:name] || (name && "#{name}_ind_#{index + 1}")))
        end
        table
      end

      # @return [OpenStudio::Model::TableIndependentVariable] one independent variable of a table
      def self.build_table_variable(context, spec, name)
        variable = OpenStudio::Model::TableIndependentVariable.new(context.model)
        variable.setName(name) unless name.nil?
        checked(variable).setInterpolationMethod(spec[:interpolation]) if spec[:interpolation]
        checked(variable).setExtrapolationMethod(spec[:extrapolation]) if spec[:extrapolation]
        checked(variable).setMinimumValue(spec[:min].to_f) unless spec[:min].nil?
        checked(variable).setMaximumValue(spec[:max].to_f) unless spec[:max].nil?
        checked(variable).setUnitType(spec[:unit_type]) if spec[:unit_type]
        spec[:values].each { |value| checked(variable).addValue(value.to_f) }
        variable
      end

      # Whether a preset name resolves for an obj_type, without applying it.
      #
      # @param obj_type [String] the component obj_type
      # @return [Boolean] true when the packaged data carries presets for the type
      def self.presets_for?(obj_type)
        preset_data.key?(obj_type.to_s)
      end

      # The name a component of this type takes from its presets when the spec gives none.
      #
      # @param obj_type [String] the component obj_type
      # @return [String, nil] the default name, or nil when the type has none
      def self.preset_default_name(obj_type)
        preset_data.dig(obj_type.to_s, 'default_name')
      end

      # Apply a named preset to a component: the type-level fields, then the set's curves and fields
      # (an extended set's first). A name the data does not list resolves to the type's fallback set,
      # with a warning, so a mistyped preset is visible rather than silently defaulted.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param object [OpenStudio::Model::ModelObject] the component, already named
      # @param obj_type [String] the component obj_type
      # @param preset [String] the preset name
      # @return [String] the name of the set applied
      # @raise [ArgumentError] when the type has no presets
      def self.apply_preset(context, object, obj_type, preset)
        type_data = preset_data[obj_type.to_s]
        raise ArgumentError, "no presets are packaged for obj_type '#{obj_type}'" if type_data.nil?

        set_name = resolve_set_name(context, type_data, obj_type, preset.to_s)
        substitutions = { '{coil_name}' => object.name.get }
        # a preset is where the values a spec leaves out come from, so a standard may replace them
        StatedValues.defaults do
          apply_fields(object, type_data['fields'])
          set_chain(type_data, set_name).each do |set|
            (set['curves'] || {}).each do |setter, definition|
              checked(object).public_send(setter, build_curve(context, definition, substitutions: substitutions))
            end
            apply_fields(object, set['fields'])
            # a curve the set's unit does not have: the reset method removes the one the constructor made
            (set['resets'] || []).each { |reset| object.public_send(reset) }
          end
        end
        set_name
      end

      # The packaged curve sets (+curve_sets.json+), parsed once per process.
      #
      # @return [Hash] obj_type => { 'sets' => { name => set } }
      def self.curve_set_data
        @curve_set_data ||= JSON.parse(File.read(File.join(__dir__, '..', 'components', 'data', CURVE_SET_FILE))).reject { |key, _value| key.start_with?('_') }
      end

      # The names a component type's +curve_type+ may take.
      #
      # @param obj_type [String] the component obj_type
      # @return [Array<String>] the packaged curve set names, empty when the type has none
      def self.curve_set_names(obj_type)
        (curve_set_data.dig(obj_type.to_s, 'sets') || {}).keys
      end

      # A packaged curve set by name, or nil with a warning when the data does not hold it. Sets may
      # be left out of the packaged data, so a name it does not list is not an error: the component
      # keeps its default curves (the constructor's, or a preset's) and the warning says so. In a
      # strict build the warning is raised, like any other.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param obj_type [String] the component obj_type
      # @param name [String] the curve set name (the spec's curve_type)
      # @param label [String] what the warning calls the component
      # @return [Hash, nil] the set: 'curves' (setter => curve definition) and, for a variable-speed
      #   coil, 'speeds' (one setter => curve definition map per speed); nil when it is not available
      def self.curve_set(context, obj_type, name, label = obj_type)
        sets = curve_set_data.dig(obj_type.to_s, 'sets') || {}
        set = sets[name.to_s]
        return set unless set.nil?

        available = sets.empty? ? "no curve sets are packaged for #{obj_type}" : "the packaged sets are #{sets.keys.join(', ')}"
        context.warn("#{label}: curve_type '#{name}' is not available (#{available}); the default curves are used instead")
        nil
      end

      # Give an object the curves of a setter => curve definition map from a curve set.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param object [OpenStudio::Model::ModelObject] the component, or one speed of it
      # @param curves [Hash, nil] setter => curve definition
      # @return [void]
      def self.apply_curves(context, object, curves)
        (curves || {}).each { |setter, definition| checked(object, 'curve_type').public_send(setter, build_curve(context, definition)) }
        nil
      end

      # The packaged preset data, parsed once per process.
      #
      # @return [Hash] obj_type => type preset data
      def self.preset_data
        @preset_data ||= PRESET_FILES.each_with_object({}) do |file, data|
          parsed = JSON.parse(File.read(File.join(__dir__, '..', 'components', 'data', file)))
          parsed.each { |key, value| data[key] = value unless key.start_with?('_') }
        end
      end

      # @return [String] the normalized curve type key
      # @raise [ArgumentError] when the type is unknown
      def self.curve_type(definition)
        type = definition[:type].to_s.downcase
        raise ArgumentError, "unknown curve type '#{definition[:type]}'" unless CURVE_TYPES.key?(type) || type == TABLE_LOOKUP

        type
      end

      # @param type [String] a normalized curve type key
      # @return [String] its OpenStudio class
      def self.curve_class(type)
        type == TABLE_LOOKUP ? 'TableLookup' : CURVE_TYPES[type][:klass]
      end

      # An existing curve of the given name and class, for a definition marked shared.
      #
      # @return [OpenStudio::Model::Curve, nil]
      def self.shared_curve(model, name, klass)
        found = model.getCurveByName(name)
        return nil unless found.is_initialized

        cast = found.get.public_send("to_#{klass}")
        cast.is_initialized ? cast.get : nil
      end

      # @return [String] the set a preset name resolves to
      def self.resolve_set_name(context, type_data, obj_type, preset)
        sets = type_data['sets']
        return preset if sets.key?(preset)

        aliased = sets.find { |_name, set| (set['aliases'] || []).include?(preset) }
        return aliased.first unless aliased.nil?

        fallback = type_data['fallback']
        raise ArgumentError, "unknown #{obj_type} preset '#{preset}'" if fallback.nil?

        context.warn("#{obj_type} preset '#{preset}' is not packaged; using the '#{fallback}' set")
        fallback
      end

      # @return [Array<Hash>] the set and the sets it extends, base first
      def self.set_chain(type_data, set_name, seen = [])
        raise ArgumentError, "preset set '#{set_name}' extends itself" if seen.include?(set_name)

        set = type_data['sets'].fetch(set_name) { raise ArgumentError, "preset set '#{set_name}' is not defined" }
        base = set['extends'] ? set_chain(type_data, set['extends'], seen + [set_name]) : []
        base + [set]
      end

      # Apply setter => value pairs to an object.
      #
      # @return [void]
      def self.apply_fields(object, fields)
        (fields || {}).each { |setter, value| checked(object).public_send(setter, value) }
        nil
      end
    end
  end
end
