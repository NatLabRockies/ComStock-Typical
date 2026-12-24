module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:RadiantBuilder
    # Applies what a variable-flow low temperature radiant system needs from the zone it serves:
    # internal-source slab constructions on the zone's radiant surfaces ({RadiantSlab}), and the slab
    # control strategy.
    #
    # System layer: the component factory builds the radiant loop and its coils; the zone builder
    # adds it to the zone and then calls {apply}, since both the surfaces and the control strategy
    # belong to the zone.
    module RadiantBuilder
      extend CheckedSetters

      # The slab control strategies, as +control_strategy+ names them.
      CONTROL_STRATEGIES = %w[proportional_control oa_based_control constant_control none].freeze

      # The slab temperatures the control strategies can control to.
      SLAB_CONTROL_TYPES = %w[SurfaceFaceTemperature SurfaceInteriorTemperature].freeze

      # The outdoor air reset of the slab setpoint when +slab_setpoint_reset+ leaves a point out (F).
      DEFAULT_SLAB_RESET_F = { setpoint_at_oat_low: 73.0, oat_low: 65.0, setpoint_at_oat_high: 68.0, oat_high: 80.0 }.freeze

      # Apply the radiant surfaces and the control strategy for a radiant system already in its zone.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone the system serves
      # @param radiant [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @param spec [Hash] the ZoneHVACLowTempRadiantVarFlow spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply(zone, radiant, spec, context)
        RadiantSlab.apply(zone, radiant, spec, context)
        name_water_nodes(radiant)
        apply_control_strategy(zone, radiant, spec, context)
        nil
      end

      # Name the water nodes of the radiant system's coils as {HVAC.rename_plant_loop_nodes} names them.
      # A control program reads the water flow by the node's name, which that method would change later.
      #
      # @param radiant [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @return [void]
      def self.name_water_nodes(radiant)
        [radiant.heatingCoil, radiant.coolingCoil].select(&:is_initialized).each do |optional|
          coil = optional.get.to_StraightComponent.get
          { 'Inlet' => coil.inletModelObject, 'Outlet' => coil.outletModelObject }.each do |side, object|
            object.get.setName("#{coil.name} #{side} Water Node") if object.is_initialized
          end
        end
        nil
      end

      # Apply the slab control strategy +control_strategy+ names, through the shared radiant control
      # methods (see radiant_system_controls.rb):
      #
      # - 'proportional_control': the slab setpoint follows the previous day's zone temperatures
      #   (energy management system programs). It reads +use_zone_occupancy_for_control+,
      #   +occupied_percentage_threshold+, +proportional_gain+, and, when the zone's own occupancy is
      #   not used, +model_occ_hr_start+ and +model_occ_hr_end+. It gives the zone the radiant
      #   thermostat schedules (20 C heating, 26 C cooling), replacing the zone's own.
      # - 'oa_based_control': the slab setpoint follows the rolling mean outdoor temperature of the
      #   model's weather file, along +slab_setpoint_reset+.
      # - 'constant_control': a constant 22 C slab setpoint.
      # - 'none', or no +control_strategy+: the radiant system keeps its control temperature
      #   schedules.
      #
      # Every strategy reads +switch_over_time_hr+ and controls to a slab temperature, so
      # +temperature_control_type+ must be a slab temperature (SurfaceFaceTemperature when absent).
      #
      # A strategy gives the heating and cooling coils one slab setpoint, or two a hair apart.
      # EnergyPlus stops with "Overlapping heating and cooling control temps" unless the system then
      # reaches zero flow at its setpoint, so +setpoint_control_type+ is ZeroFlowPower with a
      # strategy: set when absent, and refused when the spec says HalfFlowPower.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param radiant [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @param spec [Hash] the radiant spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] for an unknown strategy, a control type the strategies cannot control
      #   to, a model-wide setting that disagrees with another radiant system's, or a strategy the
      #   model cannot support (no weather file, no occupancy)
      def self.apply_control_strategy(zone, radiant, spec, context)
        strategy = ComponentFactory.choice(spec, :control_strategy, CONTROL_STRATEGIES)
        return if strategy.nil? || strategy == 'none'

        label = "ZoneHVACLowTempRadiantVarFlow '#{spec[:name]}'"
        control_type = spec[:temperature_control_type] || SLAB_CONTROL_TYPES.first
        unless SLAB_CONTROL_TYPES.include?(control_type)
          raise ArgumentError, "#{label}: control_strategy '#{strategy}' controls a slab temperature, so temperature_control_type " \
                               "must be one of #{SLAB_CONTROL_TYPES.join(', ')}, not '#{control_type}'"
        end

        setpoint_type = spec[:setpoint_control_type] || 'ZeroFlowPower'
        unless setpoint_type == 'ZeroFlowPower'
          raise ArgumentError, "#{label}: control_strategy '#{strategy}' gives the heating and cooling coils the same slab setpoint, which " \
                               "EnergyPlus runs only with setpoint_control_type 'ZeroFlowPower' (the default with a strategy), not '#{setpoint_type}'"
        end
        checked(radiant, 'setpoint_control_type').setSetpointControlType(setpoint_type)
        
        switch_over = spec.fetch(:switch_over_time_hr, 24.0)
        claim_shared(context, 'switch_over_time_hr', switch_over, label)
        case strategy
        when 'proportional_control' then apply_proportional_control(zone, radiant, spec, context, control_type, switch_over, label)
        when 'oa_based_control' then apply_outdoor_air_control(zone, radiant, spec, context, control_type, switch_over, label)
        when 'constant_control'
          OpenstudioStandards::HVAC.model_add_radiant_basic_controls(context.model, zone, radiant,
                                                                     radiant_temperature_control_type: control_type,
                                                                     slab_setpoint_oa_control: false, switch_over_time: switch_over)
        end
        nil
      end

      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @return [Boolean] whether the zone has people, whose schedule its control can follow
      def self.people?(zone)
        zone.spaces.any? { |space| !space.people.empty? || (space.spaceType.is_initialized && !space.spaceType.get.people.empty?) }
      end

      # @return [void]
      def self.apply_proportional_control(zone, radiant, spec, context, control_type, switch_over, label)
        gain = spec.fetch(:proportional_gain, 0.3)
        claim_shared(context, 'proportional_gain', gain, label)
        use_zone_occupancy = spec.fetch(:use_zone_occupancy_for_control, true)
        options = { radiant_temperature_control_type: control_type, use_zone_occupancy_for_control: use_zone_occupancy,
                    proportional_gain: gain, switch_over_time: switch_over }
        if use_zone_occupancy
          unless people?(zone)
            raise ArgumentError, "#{label}: use_zone_occupancy_for_control needs people in zone '#{zone.name}', which has none; " \
                                 'set it to false to use model_occ_hr_start and model_occ_hr_end'
          end
          options[:occupied_percentage_threshold] = spec.fetch(:occupied_percentage_threshold, 0.10)
        else
          options[:model_occ_hr_start] = spec.fetch(:model_occ_hr_start, 6.0)
          options[:model_occ_hr_end] = spec.fetch(:model_occ_hr_end, 18.0)
          claim_shared(context, 'model_occ_hr_start', options[:model_occ_hr_start], label)
          claim_shared(context, 'model_occ_hr_end', options[:model_occ_hr_end], label)
        end
        OpenstudioStandards::HVAC.model_add_radiant_proportional_controls(context.model, zone, radiant, **options)
        nil
      end

      # @return [void]
      def self.apply_outdoor_air_control(zone, radiant, spec, context, control_type, switch_over, label)
        weather_file = context.model.weatherFile
        unless weather_file.is_initialized && weather_file.get.file.is_initialized
          raise ArgumentError, "#{label}: control_strategy 'oa_based_control' sets the slab setpoint from the rolling mean outdoor " \
                               'temperature of the weather file, and the model has none'
        end

        reset = spec[:slab_setpoint_reset] || {}
        points = DEFAULT_SLAB_RESET_F.to_h do |stem, default_f|
          celsius = Quantities.resolve(reset, stem, :temperature)
          [stem, celsius.nil? ? default_f : OpenStudio.convert(celsius, 'C', 'F').get]
        end
        claim_shared(context, 'slab_setpoint_reset', points.transform_values { |value| value.round(3) }, label)
        OpenstudioStandards::HVAC.model_add_radiant_basic_controls(context.model, zone, radiant,
                                                                   radiant_temperature_control_type: control_type,
                                                                   slab_setpoint_oa_control: true, switch_over_time: switch_over,
                                                                   slab_sp_at_oat_low: points[:setpoint_at_oat_low], slab_oat_low: points[:oat_low],
                                                                   slab_sp_at_oat_high: points[:setpoint_at_oat_high], slab_oat_high: points[:oat_high])
        nil
      end

      # Record a control setting that is one value for every radiant system in the model (the shared
      # control methods keep it in one model-wide schedule or program), and refuse a second radiant
      # system that states a different one: it would otherwise be dropped without comment.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param key [String] the spec key
      # @param value [Object] the value this radiant system uses
      # @param label [String] the radiant system, for the message
      # @return [void]
      # @raise [ArgumentError] when another radiant system in this build uses a different value
      def self.claim_shared(context, key, value, label)
        claimed = context.shared_settings["radiant.#{key}"]
        if claimed.nil?
          context.shared_settings["radiant.#{key}"] = { value: value, by: label }
        elsif claimed[:value] != value
          raise ArgumentError, "#{label}: #{key} #{value} differs from #{claimed[:value]} on #{claimed[:by]}; " \
                               'it is one value for every radiant system in the model'
        end
        nil
      end
    end
  end
end
