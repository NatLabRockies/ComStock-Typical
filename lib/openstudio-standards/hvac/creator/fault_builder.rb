module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:FaultBuilder
    # Records the faults of a fault_info section on the model objects they are faults of.
    #
    # EnergyPlus models a sensor that reads off and a heat exchanger that is fouled with its
    # FaultModel objects, and OpenStudio holds none of them. A fault is therefore not built here.
    # Its target is found, its magnitude is taken from the spec in the fault object's own terms, and
    # both are recorded on the target as a tag (see {EnergyPlusObjects}), from which
    # {EnergyPlusObjects.apply} writes the fault object into the EnergyPlus input.
    module FaultBuilder
      # What each fault type reads from its entry: spec key stem, the kind of quantity (nil for a
      # plain number), and the EnergyPlus field the value goes to. A magnitude listed as required
      # must be given.
      MAGNITUDES = {
        'FaultModel:TemperatureSensorOffset:OutdoorAir' => [['temperature_offset', :temperature_difference, 'Temperature Sensor Offset', :required]],
        'FaultModel:TemperatureSensorOffset:ReturnAir' => [['temperature_offset', :temperature_difference, 'Temperature Sensor Offset', :required]],
        'FaultModel:HumiditySensorOffset:OutdoorAir' => [['humidity_ratio_offset', :humidity_ratio, 'Humidity Sensor Offset', :required]],
        'FaultModel:EnthalpySensorOffset:OutdoorAir' => [['enthalpy_offset', :enthalpy, 'Enthalpy Sensor Offset', :required]],
        'FaultModel:EnthalpySensorOffset:ReturnAir' => [['enthalpy_offset', :enthalpy, 'Enthalpy Sensor Offset', :required]],
        'FaultModel:TemperatureSensorOffset:ChillerSupplyWater' => [['temperature_offset', :temperature_difference, 'Reference Sensor Offset', :required]],
        'FaultModel:TemperatureSensorOffset:CoilSupplyAir' => [['temperature_offset', :temperature_difference, 'Reference Sensor Offset', :required]],
        'FaultModel:TemperatureSensorOffset:CondenserSupplyWater' => [['temperature_offset', :temperature_difference, 'Reference Sensor Offset', :required]],
        'FaultModel:ThermostatOffset' => [['temperature_offset', :temperature_difference, 'Reference Thermostat Offset', :required]],
        'FaultModel:HumidistatOffset' => [['humidity_offset_percent', nil, 'Reference Humidistat Offset', :required]],
        'FaultModel:Fouling:Boiler' => [['fouling_factor', nil, 'Fouling Factor', :required]],
        'FaultModel:Fouling:Chiller' => [['fouling_factor', nil, 'Fouling Factor', :required]],
        'FaultModel:Fouling:EvaporativeCooler' => [['fouling_factor', nil, 'Fouling Factor', :required]],
        'FaultModel:Fouling:CoolingTower' => [['ua_reduction_factor', nil, 'Reference UA Reduction Factor', :required]],
        'FaultModel:Fouling:Coil' => [['water_side_fouling_factor_si', nil, 'Water Side Fouling Factor'],
                                      ['air_side_fouling_factor_si', nil, 'Air Side Fouling Factor'],
                                      ['outside_coil_surface_area_m2', nil, 'Outside Coil Surface Area'],
                                      ['inside_to_outside_area_ratio', nil, 'Inside to Outside Coil Surface Area Ratio']]
      }.freeze

      # Record one fault_info entry on its target, or on each of its targets for a zone group.
      #
      # @param spec [Hash] a faultEntry spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenStudio::Model::ModelObject>] the objects the fault was recorded on
      # @raise [ArgumentError] for a target the model does not hold or the fault does not take, and
      #   for a magnitude the fault needs and the entry does not give
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        type = spec[:fault_type]
        definition = EnergyPlusObjects::FAULT_TYPES[type]
        raise ArgumentError, "fault '#{spec[:fault_id]}': fault_type '#{type}' is not one of #{EnergyPlusObjects::FAULT_TYPES.keys.join(', ')}" if definition.nil?

        fields = magnitudes(spec, type)
        { availability_schedule_name: 'Availability Schedule Name', severity_schedule_name: 'Severity Schedule Name' }.each do |key, field|
          fields[field] = context.schedule(spec[key]).nameString if spec[key]
        end
        targets = targets(spec, type, definition, context)
        targets.each do |target|
          name = spec[:name] || "#{spec[:fault_id]} #{target.nameString}"
          name = "#{name} #{target.nameString}" if spec[:name] && targets.size > 1
          fault = { fault_type: type, name: name, fault_id: spec[:fault_id].to_s, fields: fields }
          fault[:metadata] = Metadata.plain(spec[:metadata]) if spec[:metadata]
          EnergyPlusObjects.tag_fault(target, fault)
        end
        targets
      end

      # The fields of the fault object the entry gives, by EnergyPlus field name, in SI units.
      #
      # @param spec [Hash] the faultEntry spec
      # @param type [String] its fault type
      # @return [Hash{String => Object}] field name to value
      # @raise [ArgumentError] for a missing magnitude
      def self.magnitudes(spec, type)
        fields = {}
        MAGNITUDES.fetch(type).each do |stem, kind, field, required|
          value = kind ? Quantities.resolve(spec, stem, kind) : spec[stem.to_sym]
          if value.nil?
            raise ArgumentError, "fault '#{spec[:fault_id]}': #{type} needs #{magnitude_keys(stem, kind).join(' or ')}" if required

            next
          end
          fields[field] = value
        end
        coil_fouling(spec, fields) if type == 'FaultModel:Fouling:Coil'
        fields
      end

      # The spec keys a magnitude can be given by.
      #
      # @param stem [String] the key without its unit suffix
      # @param kind [Symbol, nil] the kind of quantity, nil for a plain number
      # @return [Array<String>] the keys
      def self.magnitude_keys(stem, kind)
        return [stem] if kind.nil?

        Quantities::DIMENSIONS.fetch(kind).values_at(:ip, :si).compact.map { |suffix, _unit| "#{stem}#{suffix}" }
      end

      # A fouled coil is stated by the UA it is left with, or by fouling factors and the surface they
      # apply to.
      #
      # @param spec [Hash] the faultEntry spec
      # @param fields [Hash] the fields so far, added to
      # @return [void]
      # @raise [ArgumentError] when the entry gives neither, both, or factors with no surface area
      def self.coil_fouling(spec, fields)
        ua = spec[:ua_fouled_si] || (spec[:ua_fouled_ip] && OpenStudio.convert(spec[:ua_fouled_ip], 'Btu/hr*R', 'W/K').get)
        factors = fields.key?('Water Side Fouling Factor') || fields.key?('Air Side Fouling Factor')
        if ua.nil? == !factors
          raise ArgumentError, "fault '#{spec[:fault_id]}': a fouled coil is stated by ua_fouled_ip or ua_fouled_si, or by a water side or " \
                               'an air side fouling factor, one or the other'
        end
        if ua
          fields.clear
          fields['Fouling Input Method'] = 'FouledUARated'
          fields['UAFouled'] = ua
        else
          raise ArgumentError, "fault '#{spec[:fault_id]}': a fouling factor needs outside_coil_surface_area_m2" unless fields.key?('Outside Coil Surface Area')

          fields['Fouling Input Method'] = 'FoulingFactor'
        end
        nil
      end

      # The model objects a fault entry selects.
      #
      # @param spec [Hash] the faultEntry spec
      # @param type [String] its fault type
      # @param definition [Hash] the fault type's entry in EnergyPlusObjects::FAULT_TYPES
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenStudio::Model::ModelObject>] the targets
      # @raise [ArgumentError] when the entry selects nothing the fault takes
      def self.targets(spec, type, definition, context)
        id = spec[:fault_id]
        if definition[:target] == :zone
          raise ArgumentError, "fault '#{id}': #{type} is on a zone's control: give zone_name or zone_group, not target_name" if spec[:target_name]

          return zone_targets(spec, type, context)
        end
        raise ArgumentError, "fault '#{id}': #{type} takes target_name, not zone_name or zone_group" if spec[:zone_name] || spec[:zone_group]
        raise ArgumentError, "fault '#{id}': #{type} needs target_name" if spec[:target_name].nil?

        definition[:target] == :outdoor_air_controller ? [outdoor_air_controller(spec, type, context)] : [component(spec, type, definition, context)]
      end

      # The zones whose thermostat or humidistat a fault is on.
      #
      # @return [Array<OpenStudio::Model::ThermalZone>] the zones
      def self.zone_targets(spec, type, context)
        id = spec[:fault_id]
        named = [spec[:zone_name], spec[:zone_group]].compact
        raise ArgumentError, "fault '#{id}': #{type} needs zone_name or zone_group, one of them" unless named.size == 1

        zones = if spec[:zone_name]
                  zone = context.model.getThermalZoneByName(spec[:zone_name])
                  raise ArgumentError, "fault '#{id}': the model has no zone '#{spec[:zone_name]}'" unless zone.is_initialized

                  [zone.get]
                else
                  ZoneGroups.select(context.model, { zone_group: spec[:zone_group] }).first
                end

        humidistat = type == 'FaultModel:HumidistatOffset'
        without = zones.reject { |zone| humidistat ? zone.zoneControlHumidistat.is_initialized : zone.thermostat.is_initialized }
        unless without.empty?
          raise ArgumentError, "fault '#{id}': #{without.map { |zone| "'#{zone.nameString}'" }.join(', ')} " \
                               "#{without.size == 1 ? 'has' : 'have'} no #{humidistat ? 'humidistat' : 'thermostat'} for the fault to be on"
        end
        zones.sort_by(&:nameString)
      end

      # The outdoor air controller of the air system an outdoor or return air sensor fault names.
      #
      # @return [OpenStudio::Model::ControllerOutdoorAir] the controller
      def self.outdoor_air_controller(spec, type, context)
        loop = context.model.getAirLoopHVACByName(spec[:target_name])
        raise ArgumentError, "fault '#{spec[:fault_id]}': #{type} takes the name of an air system, and the model has no air loop '#{spec[:target_name]}'" unless loop.is_initialized

        system = loop.get.airLoopHVACOutdoorAirSystem
        raise ArgumentError, "fault '#{spec[:fault_id]}': air system '#{spec[:target_name]}' has no outdoor air system, so no sensor for #{type} to be on" unless system.is_initialized

        system.get.getControllerOutdoorAir
      end

      # The component a fault names: the object of that name whose EnergyPlus type the fault takes.
      # A stand-in counts as what it stands for, since that is what the fault will find.
      #
      # @return [OpenStudio::Model::ModelObject] the component
      def self.component(spec, type, definition, context)
        allowed = definition[:types] || EnergyPlusObjects.fault_target_types(type)
        named = context.model.getObjectsByName(spec[:target_name], true).filter_map { |object| context.model.getModelObject(object.handle).get }
        found = named.find { |object| allowed.any? { |allowed_type| allowed_type.casecmp?(EnergyPlusObjects.energyplus_type(object)) } }
        return found unless found.nil?

        is = named.empty? ? 'the model has no object of that name' : "it is a #{named.map { |object| EnergyPlusObjects.energyplus_type(object) }.join(' and a ')}"
        raise ArgumentError, "fault '#{spec[:fault_id]}': #{type} cannot be on '#{spec[:target_name]}': #{is}, and the fault takes #{allowed.join(', ')}"
      end
    end
  end
end
