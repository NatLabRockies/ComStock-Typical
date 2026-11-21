module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:OperationSchemes
    # Which of a plant loop's sources run, by the load on the loop or by the outdoor air: the
    # staging an operator or a control sequence describes ("the small chiller up to 100 tons, both
    # above", "the heat pump above 35 F, the boiler below").
    #
    # A plant loop with no operation_schemes offers every source at every load, and its
    # load_distribution_scheme shares the load between them. An operation scheme says which
    # sources are offered in each range of the load or of the outdoor air temperature; the
    # load_distribution_scheme then shares the load between those.
    #
    #   "operation_schemes": [
    #     { "type": "cooling_load",
    #       "ranges": [ { "upper_limit_btuh": 1200000, "equipment": ["Chiller 1"] },
    #                   { "equipment": ["Chiller 1", "Chiller 2"] } ] } ]
    #
    # The ranges are listed from the lowest up. Each runs from the upper limit of the one before it
    # (from zero load, or from the coldest outdoor air) to its own upper limit, and the last may
    # leave its limit out and so has none. Above the last limit given, and in a range with no
    # equipment, nothing is offered.
    #
    # A loop that states a scheme has only the schemes it states: a source no range lists never
    # runs.
    module OperationSchemes
      extend CheckedSetters

      # type => [OpenStudio class, the dimension of an upper limit, the loop's setter, its schedule setter]
      TYPES = {
        'cooling_load' => %i[PlantEquipmentOperationCoolingLoad capacity setPlantEquipmentOperationCoolingLoad setPlantEquipmentOperationCoolingLoadSchedule],
        'heating_load' => %i[PlantEquipmentOperationHeatingLoad capacity setPlantEquipmentOperationHeatingLoad setPlantEquipmentOperationHeatingLoadSchedule],
        'outdoor_dry_bulb' => %i[PlantEquipmentOperationOutdoorDryBulb temperature setPrimaryPlantEquipmentOperationScheme
                                 setPrimaryPlantEquipmentOperationSchemeSchedule],
        'outdoor_wet_bulb' => %i[PlantEquipmentOperationOutdoorWetBulb temperature setPrimaryPlantEquipmentOperationScheme
                                 setPrimaryPlantEquipmentOperationSchemeSchedule]
      }.freeze

      # The limit keys of each dimension, for messages.
      LIMIT_KEYS = { capacity: 'upper_limit_btuh or upper_limit_w', temperature: 'upper_limit_f or upper_limit_c' }.freeze

      # Apply the operation schemes of a plant loop.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop, with its supply components placed
      # @param schemes [Array<Hash>, nil] the operation_schemes of the plantLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenStudio::Model::ModelObject>] the schemes built
      # @raise [ArgumentError] naming the loop, on a scheme that cannot be applied
      def self.apply(loop, schemes, context)
        taken = {}
        (schemes || []).map do |scheme_spec|
          SpecError.at(scheme_spec) do
            type = scheme_spec[:type].to_s
            class_name, dimension, setter, schedule_setter = TYPES.fetch(type) do
              raise ArgumentError, "plant loop '#{loop.nameString}': operation scheme type '#{type}' is not one of #{TYPES.keys.join(', ')}"
            end
            if taken.key?(setter)
              raise ArgumentError, "plant loop '#{loop.nameString}' has two operation schemes that take each other's place (#{taken[setter]} and #{type}): " \
                                   'a loop takes one cooling_load scheme, one heating_load scheme and one outdoor air scheme'
            end
            taken[setter] = type

            scheme = OpenStudio::Model.const_get(class_name).new(context.model)
            scheme.setName("#{loop.nameString} #{type.split('_').map(&:capitalize).join(' ')} Operation")
            add_ranges(scheme, scheme_spec, dimension, loop, type)
            checked(loop, 'operation_schemes').public_send(setter, scheme)
            checked(loop, 'schedule_name').public_send(schedule_setter, context.schedule(scheme_spec[:schedule_name])) if scheme_spec[:schedule_name]
            scheme
          end
        end
      end

      # Give a scheme its ranges.
      #
      # @param scheme [OpenStudio::Model::ModelObject] the scheme
      # @param scheme_spec [Hash] its spec
      # @param dimension [Symbol] the dimension of an upper limit: capacity or temperature
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param type [String] the scheme type, for messages
      # @return [void]
      # @raise [ArgumentError] on ranges that are not in order, or equipment the loop does not have
      def self.add_ranges(scheme, scheme_spec, dimension, loop, type)
        label = "plant loop '#{loop.nameString}', #{type} operation scheme"
        ranges = scheme_spec[:ranges].to_a
        raise ArgumentError, "#{label}: no ranges" if ranges.empty?

        other = (LIMIT_KEYS.keys - [dimension]).first
        previous = scheme.minimumLowerLimit
        ranges.each_with_index do |range, index|
          SpecError.at(range) do
            unless Quantities.resolve(range, 'upper_limit', other).nil?
              raise ArgumentError, "#{label}: a range of it is bounded by #{LIMIT_KEYS[dimension]}, not by #{LIMIT_KEYS[other]}"
            end
            limit = Quantities.resolve(range, 'upper_limit', dimension)
            last = index == ranges.size - 1
            raise ArgumentError, "#{label}: range #{index + 1} of #{ranges.size} has no upper limit (#{LIMIT_KEYS[dimension]}); only the last may leave it out" if limit.nil? && !last
            if limit && (limit <= previous || limit >= scheme.maximumUpperLimit)
              raise ArgumentError, "#{label}: the upper limit of range #{index + 1} (#{limit.round(2)} in SI units) is not above #{previous.round(2)}, " \
                                   "where the range starts, and below #{scheme.maximumUpperLimit}"
            end

            equipment = range[:equipment].to_a.map { |name| supply_component(loop, name, label) }
            if limit
              checked(scheme, 'upper_limit').addLoadRange(limit, equipment)
              previous = limit
            else
              # the range above the last limit is the one a scheme starts with
              equipment.each { |component| checked(scheme, 'equipment').addEquipment(component) }
            end
          end
        end
        nil
      end

      # A supply component of the loop, by name.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param name [String] the name a range lists
      # @param label [String] the loop and scheme, for the message
      # @return [OpenStudio::Model::HVACComponent] the component
      # @raise [ArgumentError] listing the loop's supply equipment, when the name is not among it
      def self.supply_component(loop, name, label)
        components = loop.supplyComponents.reject { |component| component.to_Node.is_initialized || component.to_Mixer.is_initialized || component.to_Splitter.is_initialized }
        found = components.find { |component| component.nameString == name.to_s }
        return found.to_HVACComponent.get unless found.nil?

        raise ArgumentError, "#{label}: '#{name}' is not on the loop's supply side, which has #{components.map { |component| "'#{component.nameString}'" }.join(', ')}"
      end
    end
  end
end
