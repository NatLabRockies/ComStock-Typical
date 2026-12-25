module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ComponentFactory
    module ComponentFactory
      # The components that can be changed in place, each with what applies the keys of its spec.
      #
      # What a changer calls is what the builder of the component calls once it has made the object,
      # and it applies only what the spec states. So a component that is changed keeps its capacity,
      # its flows, its name and its connections, which a new one in its place would not have.
      COMPONENT_CHANGERS = {
        'BoilerHotWater' => ->(boiler, spec, context) { ComponentFactory.apply_boiler_hot_water(boiler, spec, context) },
        'ChillerElectricEIR' => ->(chiller, spec, context) { ComponentFactory.apply_chiller_electric_eir(chiller, spec, context) },
        'PumpVariableSpeed' => ->(pump, spec, _context) { ComponentFactory.apply_pump_variable_speed(pump, spec) },
        'PumpConstantSpeed' => ->(pump, spec, _context) { ComponentFactory.apply_pump_constant_speed(pump, spec) },
        'HeaderedPumpsVariableSpeed' => ->(pumps, spec, _context) { ComponentFactory.apply_headered_pumps(pumps, spec) },
        'HeaderedPumpsConstantSpeed' => ->(pumps, spec, _context) { ComponentFactory.apply_headered_pumps(pumps, spec) },
        'CoolingTowerVariableSpeed' => ->(tower, spec, context) { ComponentFactory.apply_cooling_tower_variable_speed(tower, spec, context) },
        'CoolingTowerSingleSpeed' => ->(tower, spec, _context) { ComponentFactory.apply_cooling_tower_single_speed(tower, spec) },
        'CoolingTowerTwoSpeed' => ->(tower, spec, _context) { ComponentFactory.apply_cooling_tower_two_speed(tower, spec) },
        'CoilHeatingWater' => ->(coil, spec, context) { ComponentFactory.change_coil_heating_water(coil, spec, context) },
        'HeatExchangerAirToAirSensibleAndLatent' => ->(hx, spec, _context) { ComponentFactory.change_hx_air_to_air(hx, spec) },
        'FanVariableVolume' => ->(fan, spec, _context) { ComponentFactory.apply_fan_variable_volume(fan, spec) }
      }.freeze

      # The keys of a component spec that only a new component has: what it is called and where it is.
      NEW_COMPONENT_KEYS = %w[name metadata schedule_name preset role branch equipment_list_position
                              present_but_off condenser_type condenser_loop_name plant_loop_name].freeze

      # Other keys that a component in the model cannot be changed with, by its type.
      UNCHANGEABLE_KEYS = {
        'HeatExchangerAirToAirSensibleAndLatent' => (HX_EFFECTIVENESS_KEYS.values.flat_map(&:values) + HX_EFFECTIVENESS_CURVE_KEYS.values).map(&:to_s) + ['eff_max_flow_frac']
      }.freeze

      # The nominal capacity of the towers that OpenStudio has no autosize for.
      TOWER_CAPACITIES = { 'CoolingTowerSingleSpeed' => 'NominalCapacity', 'CoolingTowerTwoSpeed' => 'HighSpeedNominalCapacity' }.freeze

      # Autosize every size a component has, and drop those a spec stated from its record.
      #
      # EnergyPlus cannot size a cooling tower that is given by its nominal capacity. Such a tower goes
      # back to the input method of a new one, whose air flow and UA are sized.
      #
      # @param object [OpenStudio::Model::ModelObject] the component, as its own class
      # @return [OpenStudio::Model::ModelObject] the component
      def self.autosize(object)
        object.autosize
        capacity = TOWER_CAPACITIES[SystemRoles.type(object)]
        unless capacity.nil?
          checked(object, 'autosize', stated: false).setPerformanceInputMethod('UFactorTimesAreaAndDesignWaterFlowRate')
          object.public_send("reset#{capacity}")
        end
        StatedValues.forget(object, object.methods.filter_map { |method| method[/\Aautosize([A-Z]\w*)\z/, 1] }.map { |size| "set#{size}" })
        object
      end

      # The keys a component of the model can be changed with.
      #
      # @param obj_type [String] the OpenStudio class name
      # @return [Array<String>] empty when a component of the type cannot be changed in place
      def self.changeable_keys(obj_type)
        return [] unless COMPONENT_CHANGERS.key?(obj_type.to_s)

        (allowed_keys_for(obj_type.to_s) || []) - NEW_COMPONENT_KEYS - UNCHANGEABLE_KEYS.fetch(obj_type.to_s, []) - ['obj_type']
      end

      # Change a component the model has as a spec says, leaving what the spec does not state.
      #
      # @param object [OpenStudio::Model::ModelObject] the component, as its own class
      # @param spec [Hash] a component spec, with +obj_type+
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the component
      # @raise [ArgumentError] when a component of the type cannot be changed in place, or is of another type
      def self.change(object, spec, context)
        spec = symbolize(spec)
        obj_type = spec[:obj_type].to_s
        changer = COMPONENT_CHANGERS[obj_type]
        raise ArgumentError, "a #{obj_type} cannot be changed in place (#{COMPONENT_CHANGERS.keys.join(', ')} can); replace it" if changer.nil?

        type = SystemRoles.type(object)
        raise ArgumentError, "'#{object.nameString}' is a #{type}, and set is for a #{obj_type}; select with type '#{obj_type}'" unless type == obj_type

        SpecError.at(spec) { changer.call(object, spec, context) }
        object
      end
    end
  end
end
