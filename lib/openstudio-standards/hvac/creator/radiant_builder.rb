module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:RadiantBuilder
    # Applies what a variable-flow low temperature radiant system needs from the zone it serves:
    # internal-source slab constructions on the zone's radiant surfaces, and the slab control
    # strategy.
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

      # Carpet tile over a radiant slab when +include_carpet+ gives no thickness: 1/4 in.
      DEFAULT_CARPET_THICKNESS_MM = 6.35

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
        apply_surfaces(zone, spec, context.model)
        apply_control_strategy(zone, radiant, spec, context)
        nil
      end

      # Assign internal-source slab constructions to the zone's radiant surfaces (its floors, or its
      # ceilings for +radiant_type+ 'ceiling') and to the surfaces adjacent to them, so the radiant
      # system has surfaces to condition through.
      #
      # With +include_carpet+ a carpet tile lies on the floor side of the slab: on top of a radiant
      # floor, and on the floor above a radiant ceiling. A roof has no floor above it and takes the
      # slab without carpet.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param spec [Hash] the radiant spec (radiant_type, include_carpet, carpet_thickness_in/_mm)
      # @param model [OpenStudio::Model::Model] the model
      # @return [void]
      def self.apply_surfaces(zone, spec, model)
        ceiling = spec[:radiant_type] == 'ceiling'
        carpet_mm = carpet_thickness_mm(spec)
        zone.spaces.each do |space|
          space.surfaces.each do |surface|
            next unless surface.surfaceType == (ceiling ? 'RoofCeiling' : 'Floor')

            adjacent = surface.adjacentSurface
            if carpet_mm.nil? || (ceiling && !adjacent.is_initialized)
              # symmetric, so the same construction serves both sides of an interior slab
              plain = slab_construction(model)
              checked(surface).setConstruction(plain)
              checked(adjacent.get).setConstruction(plain) if adjacent.is_initialized
            else
              # a construction lists its layers from outside to inside: the carpet is the inside layer
              # of a floor and the outside layer of the ceiling below it
              floor_side = slab_construction(model, carpet_mm: carpet_mm, carpet_inside: true)
              ceiling_side = slab_construction(model, carpet_mm: carpet_mm, carpet_inside: false)
              checked(surface).setConstruction(ceiling ? ceiling_side : floor_side)
              checked(adjacent.get).setConstruction(ceiling ? floor_side : ceiling_side) if adjacent.is_initialized
            end
          end
        end
        nil
      end

      # @param spec [Hash] the radiant spec
      # @return [Double, nil] the carpet thickness (mm), or nil when the slab has no carpet
      def self.carpet_thickness_mm(spec)
        return nil unless spec[:include_carpet]

        Quantities.resolve(spec, 'carpet_thickness', :thickness, default: DEFAULT_CARPET_THICKNESS_MM)
      end

      # An internal-source slab construction, created once per model and reused: two 4 in. concrete
      # layers with the tubing between them, and optionally a carpet tile on one side.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param carpet_mm [Double, nil] carpet tile thickness (mm), or nil for a bare slab
      # @param carpet_inside [Boolean] whether the carpet is the inside (last) layer, as on a floor,
      #   or the outside (first) layer, as on the ceiling below that floor
      # @return [OpenStudio::Model::ConstructionWithInternalSource] the construction
      def self.slab_construction(model, carpet_mm: nil, carpet_inside: true)
        name = 'Creator Radiant Floor Slab'
        name = "Creator Radiant Slab with #{carpet_mm.round(2)} mm Carpet #{carpet_inside ? 'Inside' : 'Outside'}" unless carpet_mm.nil?
        existing = model.getConstructionWithInternalSourceByName(name)
        return existing.get if existing.is_initialized

        concrete = model.getStandardOpaqueMaterialByName('Creator Radiant Concrete 4in')
        if concrete.is_initialized
          concrete = concrete.get
        else
          concrete = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', 0.1016, 2.31, 2322.0, 832.0)
          concrete.setName('Creator Radiant Concrete 4in')
        end
        layers = [concrete, concrete]
        source_after = 1
        unless carpet_mm.nil?
          carpet = carpet_material(model, carpet_mm)
          if carpet_inside
            layers << carpet
          else
            layers.unshift(carpet)
            source_after = 2
          end
        end
        construction = OpenStudio::Model::ConstructionWithInternalSource.new(layers)
        construction.setName(name)
        checked(construction).setSourcePresentAfterLayerNumber(source_after)
        checked(construction).setTemperatureCalculationRequestedAfterLayerNumber(source_after)
        checked(construction).setTubeSpacing(0.2286)
        construction
      end

      # A thin carpet tile, created once per model and thickness.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param thickness_mm [Double] the tile thickness (mm)
      # @return [OpenStudio::Model::StandardOpaqueMaterial] the carpet material
      def self.carpet_material(model, thickness_mm)
        name = "Creator Radiant Carpet Tile #{thickness_mm.round(2)} mm"
        existing = model.getStandardOpaqueMaterialByName(name)
        return existing.get if existing.is_initialized

        carpet = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', thickness_mm / 1000.0, 0.06, 288.0, 1380.0)
        carpet.setName(name)
        checked(carpet).setThermalAbsorptance(0.9)
        checked(carpet).setSolarAbsorptance(0.7)
        checked(carpet).setVisibleAbsorptance(0.8)
        carpet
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

      # @return [void]
      def self.apply_proportional_control(zone, radiant, spec, context, control_type, switch_over, label)
        gain = spec.fetch(:proportional_gain, 0.3)
        claim_shared(context, 'proportional_gain', gain, label)
        use_zone_occupancy = spec.fetch(:use_zone_occupancy_for_control, true)
        options = { radiant_temperature_control_type: control_type, use_zone_occupancy_for_control: use_zone_occupancy,
                    proportional_gain: gain, switch_over_time: switch_over }
        if use_zone_occupancy
          if zone.spaces.all? { |space| space.people.empty? && (space.spaceType.empty? || space.spaceType.get.people.empty?) }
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
