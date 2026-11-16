module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ZoneBuilder
    # Applies zone-level HVAC to a thermal zone from a creator spec.
    #
    # System layer: it builds the air terminal and zone equipment via the component factory
    # (disconnected), then owns the connection — attaching the terminal to the named air loop for
    # the zone, adding zone equipment to the thermal zone, and ordering the zone equipment list.
    module ZoneBuilder
      extend CheckedSetters

      # Air terminal types this builder can create so far.
      SUPPORTED_TERMINALS = [
        'AirTerminalSingleDuctConstantVolumeNoReheat',
        'AirTerminalSingleDuctVAVNoReheat',
        'AirTerminalSingleDuctVAVReheat',
        'AirTerminalSingleDuctConstantVolumeReheat',
        'AirTerminalSingleDuctParallelPIUReheat',
        'AirTerminalSingleDuctSeriesPIUReheat'
      ].freeze

      # Apply the zone HVAC for one zone spec.
      #
      # @param spec [Hash] a zoneHvac spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ThermalZone] the zone
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        zone = context.zone(spec[:zone_name])

        attach_terminal(zone, spec, context) if spec[:air_loop_name] && spec[:air_terminal_info]
        add_zone_equipment(zone, spec[:zone_equipment] || [], context)
        apply_load_distribution(zone, spec[:load_distribution])
        apply_zone_sizing(zone, spec[:zone_sizing]) if spec[:zone_sizing]
        apply_humidistat(zone, spec[:humidistat], context) if spec[:humidistat]
        apply_air_path(zone, spec, context)

        zone
      end

      # Attach a zone control humidistat (with humidifying and/or dehumidifying relative-humidity
      # setpoint schedules) to the zone.
      #
      # Each setpoint is a schedule name or a constant percent; the schedule wins when both are
      # given. The +*_rh_sch_name+ keys are the names the legacy system composers used and are still
      # read.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param spec [Hash] the humidistat spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_humidistat(zone, spec, context)
        humidistat = OpenStudio::Model::ZoneControlHumidistat.new(context.model)
        humidifying = humidistat_schedule(zone, spec, 'humidifying', context)
        checked(humidistat).setHumidifyingRelativeHumiditySetpointSchedule(humidifying) if humidifying
        dehumidifying = humidistat_schedule(zone, spec, 'dehumidifying', context)
        checked(humidistat).setDehumidifyingRelativeHumiditySetpointSchedule(dehumidifying) if dehumidifying
        checked(zone).setZoneControlHumidistat(humidistat)
        nil
      end

      # The humidifying or dehumidifying setpoint schedule a humidistat spec asks for: the named
      # schedule, or a constant one at the given percent.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone, for naming a constant schedule
      # @param spec [Hash] the humidistat spec
      # @param side [String] 'humidifying' or 'dehumidifying'
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::Schedule, nil] the schedule, or nil when the spec sets neither
      def self.humidistat_schedule(zone, spec, side, context)
        name = spec[:"#{side}_sch_name"] || spec[:"#{side}_rh_sch_name"]
        return context.schedule(name) if name

        percent = spec[:"#{side}_rel_hum_pct"]
        return nil if percent.nil?

        OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, percent,
                                                                        name: "#{zone.name} #{side.capitalize} RH Setpoint #{percent}%")
      end

      # Apply the zone's air path: its return and supply plenums and any zone mixing.
      #
      # Plenums attach only once the zone is on an air loop, so a rejected plenum raises rather than
      # leaving the zone without one. A top-level +return_plenum_name+ is the key the legacy system
      # composers used and is still read.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param spec [Hash] the zoneHvac spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when OpenStudio rejects a plenum
      def self.apply_air_path(zone, spec, context)
        path = spec[:air_path] || {}
        return_plenum = path[:return_plenum] || spec[:return_plenum_name]
        on_loop = 'a zone takes a plenum only once it is on an air loop'
        checked(zone, 'air_path.return_plenum', hint: on_loop).setReturnPlenum(context.zone(return_plenum)) if return_plenum
        checked(zone, 'air_path.supply_plenum', hint: on_loop).setSupplyPlenum(context.zone(path[:supply_plenum])) if path[:supply_plenum]
        apply_zone_mixing(zone, path, context) if path[:mixing_source]
        nil
      end

      # Add zone mixing from a source zone into this zone, optionally with the balancing exhaust fan
      # in the source zone that removes the transferred air there (as the typical exhaust fans do for
      # makeup air).
      #
      # @param zone [OpenStudio::Model::ThermalZone] the receiving zone
      # @param path [Hash] the air_path spec (mixing_source, sch_name, flow, exhaust_from_source)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneMixing] the zone mixing object
      # @raise [ArgumentError] when exhaust_from_source is asked for without a flow
      def self.apply_zone_mixing(zone, path, context)
        source = context.zone(path[:mixing_source])
        mixing = OpenStudio::Model::ZoneMixing.new(zone)
        mixing.setName("#{zone.name} Mixing from #{source.name}")
        checked(mixing).setSourceZone(source)
        schedule = path[:sch_name] ? context.schedule(path[:sch_name]) : context.model.alwaysOnDiscreteSchedule
        checked(mixing).setSchedule(schedule)
        flow = Quantities.resolve(path, 'flow', :air_flow)
        checked(mixing).setDesignFlowRate(flow) unless flow.nil?
        if path[:exhaust_from_source]
          raise ArgumentError, "zone '#{zone.name}': exhaust_from_source needs a mixing flow" if flow.nil?

          exhaust = OpenStudio::Model::FanZoneExhaust.new(context.model)
          exhaust.setName("#{zone.name} Transfer Air Source")
          checked(exhaust).setAvailabilitySchedule(schedule)
          checked(exhaust).setMaximumFlowRate(flow)
          checked(exhaust).setFanEfficiency(1.0)
          checked(exhaust).setPressureRise(0.0)
          checked(exhaust).setEndUseSubcategory('Zone Exhaust Fans')
          checked(exhaust).addToThermalZone(source)
        end
        mixing
      end

      # Build the air terminal and attach the zone to its air loop.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param spec [Hash] the zoneHvac spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.attach_terminal(zone, spec, context)
        info = spec[:air_terminal_info]
        terminal = build_terminal(info, context)
        air_loop = context.air_loop(spec[:air_loop_name])
        checked(air_loop).addBranchForZone(zone, terminal)
        apply_terminal_zone_control(zone, terminal, info)
        nil
      end

      # Apply the zone-list controls a terminal carries once it is attached: its cooling/heating
      # priority and its sequential cooling/heating load fractions (a DOAS terminal sets priority 1
      # and sequential fractions 0 so its ventilation air is delivered first and other zone equipment
      # sees the net load).
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param terminal [OpenStudio::Model::StraightComponent] the attached terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [void]
      def self.apply_terminal_zone_control(zone, terminal, info)
        # The schema nests the placement under equipment_list_position, as zone equipment does; the
        # legacy composers set the same keys directly on the terminal spec, which is still read.
        apply_equipment_priorities(zone, terminal, info[:equipment_list_position] || info)
        # A second cooling-fraction assignment (the legacy DOAS overrides 0 with 1 when economizing);
        # the value setter creates a fresh fraction schedule each call, so both are applied in order.
        checked(zone).setSequentialCoolingFraction(terminal, info[:sequential_cooling_fraction_override]) unless info[:sequential_cooling_fraction_override].nil?
        nil
      end

      # Build an air terminal from its spec.
      #
      # @param info [Hash] the air_terminal_info spec (with air_terminal_type)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::StraightComponent] the air terminal
      # @raise [ArgumentError] when the terminal type is not yet supported
      def self.build_terminal(info, context)
        type = info[:air_terminal_type]
        raise ArgumentError, "air terminal type '#{type}' is not yet supported" unless SUPPORTED_TERMINALS.include?(type)

        schedule = info[:schedule_name] ? context.schedule(info[:schedule_name]) : context.model.alwaysOnDiscreteSchedule

        terminal =
          case type
          when 'AirTerminalSingleDuctConstantVolumeNoReheat'
            OpenStudio::Model::AirTerminalSingleDuctConstantVolumeNoReheat.new(context.model, schedule)
          when 'AirTerminalSingleDuctVAVNoReheat'
            apply_vav_fields(OpenStudio::Model::AirTerminalSingleDuctVAVNoReheat.new(context.model, schedule), info)
          when 'AirTerminalSingleDuctVAVReheat'
            apply_vav_fields(OpenStudio::Model::AirTerminalSingleDuctVAVReheat.new(context.model, schedule, reheat_coil(info, context)), info)
          when 'AirTerminalSingleDuctConstantVolumeReheat'
            OpenStudio::Model::AirTerminalSingleDuctConstantVolumeReheat.new(context.model, schedule, reheat_coil(info, context))
          when 'AirTerminalSingleDuctParallelPIUReheat'
            OpenStudio::Model::AirTerminalSingleDuctParallelPIUReheat.new(context.model, schedule, piu_fan(info, context), piu_coil(info, context))
          when 'AirTerminalSingleDuctSeriesPIUReheat'
            # unlike the parallel unit, the series unit's constructor takes no availability schedule
            series = OpenStudio::Model::AirTerminalSingleDuctSeriesPIUReheat.new(context.model, piu_fan(info, context), piu_coil(info, context))
            checked(series, 'schedule_name').setAvailabilitySchedule(schedule)
            series
          end

        apply_terminal_common(terminal, info)
        terminal
      end

      # Build the terminal fan for a fan-powered (PIU) terminal.
      #
      # @param info [Hash] the air_terminal_info spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the terminal fan
      def self.piu_fan(info, context)
        fan_spec = (info[:piu] || {})[:fan_data]
        raise ArgumentError, 'a fan-powered terminal requires piu.fan_data' if fan_spec.nil?

        ComponentFactory.build(fan_spec, context)
      end

      # Build the reheat coil for a fan-powered (PIU) terminal.
      #
      # @param info [Hash] the air_terminal_info spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the reheat coil
      def self.piu_coil(info, context)
        coil_spec = (info[:piu] || {})[:coil_data]
        raise ArgumentError, 'a fan-powered terminal requires piu.coil_data' if coil_spec.nil?

        ComponentFactory.build(coil_spec, context)
      end

      # Build the reheat coil for a reheat terminal.
      #
      # @param info [Hash] the air_terminal_info spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the reheat coil
      def self.reheat_coil(info, context)
        coil_spec = (info[:reheat] || {})[:coil_info]
        raise ArgumentError, 'reheat terminal requires reheat.coil_info' if coil_spec.nil?

        ComponentFactory.build(coil_spec, context)
      end

      # Apply the name and maximum air flow shared by all terminals.
      #
      # The maximum air flow is the most air the terminal takes from the air loop. A parallel
      # fan-powered terminal has no single maximum (its fan adds secondary air beside the primary
      # stream), so there it is the maximum primary air flow.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [OpenStudio::Model::StraightComponent] the terminal
      def self.apply_terminal_common(terminal, info)
        terminal.setName(info[:name]) if info[:name]
        max_flow = Quantities.resolve(info, 'max_airflow', :air_flow)
        return terminal if max_flow.nil?

        if terminal.respond_to?(:setMaximumAirFlowRate)
          checked(terminal, 'max_airflow').setMaximumAirFlowRate(max_flow)
        else
          checked(terminal, 'max_airflow').setMaximumPrimaryAirFlowRate(max_flow)
        end
        terminal
      end

      # Apply the VAV-specific fields (minimum flow fraction and, for reheat terminals, the damper
      # heating action) for a VAV terminal.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the VAV terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [OpenStudio::Model::StraightComponent] the terminal
      def self.apply_vav_fields(terminal, info)
        vav = info[:vav] || {}
        checked(terminal).setZoneMinimumAirFlowInputMethod(vav[:min_flow_input_method]) if vav[:min_flow_input_method] && terminal.respond_to?(:setZoneMinimumAirFlowInputMethod)
        checked(terminal).setConstantMinimumAirFlowFraction(vav[:min_flow_frac]) if vav[:min_flow_frac]
        if vav[:damper_action] && terminal.respond_to?(:setDamperHeatingAction)
          checked(terminal).setDamperHeatingAction(vav[:damper_action])
        end
        max_reheat = Quantities.resolve(vav, 'max_reheat_air_temp', :temperature)
        checked(terminal).setMaximumReheatAirTemperature(max_reheat) if !max_reheat.nil? && terminal.respond_to?(:setMaximumReheatAirTemperature)
        if vav[:max_flow_per_area_reheat_m2] && terminal.respond_to?(:setMaximumFlowPerZoneFloorAreaDuringReheat)
          checked(terminal).setMaximumFlowPerZoneFloorAreaDuringReheat(vav[:max_flow_per_area_reheat_m2])
        end
        if vav[:max_flow_frac_reheat] && terminal.respond_to?(:setMaximumFlowFractionDuringReheat)
          checked(terminal).setMaximumFlowFractionDuringReheat(vav[:max_flow_frac_reheat])
        end
        checked(terminal).setControlForOutdoorAir(true) if vav[:control_for_oa] && terminal.respond_to?(:setControlForOutdoorAir)
        terminal
      end

      # Build zone equipment and add each to the zone with its list priorities.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param specs [Array<Hash>] the zone_equipment specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.add_zone_equipment(zone, specs, context)
        specs.each do |equipment_spec|
          equipment = ComponentFactory.build(equipment_spec, context)
          checked(equipment).addToThermalZone(zone)
          apply_equipment_priorities(zone, equipment, equipment_spec[:equipment_list_position])
          # a variable-flow radiant system needs internal-source constructions on the zone floors
          apply_radiant_floor(zone, context.model) if equipment.to_ZoneHVACLowTempRadiantVarFlow.is_initialized
        end
        nil
      end

      # Assign an internal-source floor construction to the zone floor surfaces (and their adjacent
      # surfaces), so a low-temperature radiant system has radiant surfaces to condition through.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param model [OpenStudio::Model::Model] the model
      # @return [void]
      def self.apply_radiant_floor(zone, model)
        construction = radiant_floor_construction(model)
        zone.spaces.each do |space|
          space.surfaces.each do |surface|
            next unless surface.surfaceType == 'Floor'

            checked(surface).setConstruction(construction)
            checked(surface.adjacentSurface.get).setConstruction(construction) if surface.adjacentSurface.is_initialized
          end
        end
        nil
      end

      # The internal-source floor construction, created once per model and reused. The layers are
      # symmetric (concrete / source / concrete) so the same construction can be assigned to both
      # sides of an interior floor without an interzone construction mismatch.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [OpenStudio::Model::ConstructionWithInternalSource] the construction
      def self.radiant_floor_construction(model)
        existing = model.getConstructionWithInternalSourceByName('Creator Radiant Floor Slab')
        return existing.get if existing.is_initialized

        concrete = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', 0.1016, 2.31, 2322.0, 832.0)
        concrete.setName('Creator Radiant Concrete 4in')
        construction = OpenStudio::Model::ConstructionWithInternalSource.new([concrete, concrete])
        construction.setName('Creator Radiant Floor Slab')
        checked(construction).setSourcePresentAfterLayerNumber(1)
        checked(construction).setTemperatureCalculationRequestedAfterLayerNumber(1)
        checked(construction).setTubeSpacing(0.2286)
        construction
      end

      # Apply cooling/heating priorities and sequential load fractions for a zone equipment object.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param equipment [OpenStudio::Model::ZoneHVACComponent] the equipment
      # @param position [Hash, nil] the equipment_list_position spec
      # @return [void]
      def self.apply_equipment_priorities(zone, equipment, position)
        return if position.nil?

        checked(zone).setCoolingPriority(equipment, position[:cool_priority]) if position[:cool_priority]
        checked(zone).setHeatingPriority(equipment, position[:heat_priority]) if position[:heat_priority]
        # sequential_*_fraction are the schema names; sequential_*ing_fraction the legacy composers'
        # names, consulted only when the schema name is absent.
        cooling_fraction = position.fetch(:sequential_cool_fraction) { position[:sequential_cooling_fraction] }
        checked(zone).setSequentialCoolingFraction(equipment, cooling_fraction) unless cooling_fraction.nil?
        heating_fraction = position.fetch(:sequential_heat_fraction) { position[:sequential_heating_fraction] }
        checked(zone).setSequentialHeatingFraction(equipment, heating_fraction) unless heating_fraction.nil?
        nil
      end

      # Apply the zone equipment list load distribution scheme when supported by the SDK.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param scheme [String, nil] the load distribution scheme
      # @return [void]
      def self.apply_load_distribution(zone, scheme)
        return if scheme.nil?

        checked(zone).setLoadDistributionScheme(scheme) if zone.respond_to?(:setLoadDistributionScheme)
        nil
      end

      # Apply SizingZone fields from the zone_sizing spec.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param sizing_spec [Hash] the zone_sizing spec
      # @return [void]
      def self.apply_zone_sizing(zone, sizing_spec)
        sizing = zone.sizingZone
        cooling = Quantities.resolve(sizing_spec, 'clg_dsgn_sup_air_temp', :temperature)
        checked(sizing).setZoneCoolingDesignSupplyAirTemperature(cooling) unless cooling.nil?
        heating = Quantities.resolve(sizing_spec, 'htg_dsgn_sup_air_temp', :temperature)
        checked(sizing).setZoneHeatingDesignSupplyAirTemperature(heating) unless heating.nil?
        # *_kgpkg are the schema names; the unsuffixed names are the legacy composers', consulted only
        # when the schema name is absent.
        cooling_ratio = sizing_spec.fetch(:clg_dsgn_sup_air_humidity_ratio_kgpkg) { sizing_spec[:clg_dsgn_sup_air_humidity_ratio] }
        checked(sizing).setZoneCoolingDesignSupplyAirHumidityRatio(cooling_ratio) unless cooling_ratio.nil?
        heating_ratio = sizing_spec.fetch(:htg_dsgn_sup_air_humidity_ratio_kgpkg) { sizing_spec[:htg_dsgn_sup_air_humidity_ratio] }
        checked(sizing).setZoneHeatingDesignSupplyAirHumidityRatio(heating_ratio) unless heating_ratio.nil?
        checked(sizing).setHeatingMaximumAirFlowFraction(sizing_spec[:htg_max_airflow_fraction]) if sizing_spec[:htg_max_airflow_fraction]
        checked(sizing).setCoolingDesignAirFlowMethod(sizing_spec[:clg_dsgn_airflow_method]) if sizing_spec[:clg_dsgn_airflow_method]
        checked(sizing).setHeatingDesignAirFlowMethod(sizing_spec[:htg_dsgn_airflow_method]) if sizing_spec[:htg_dsgn_airflow_method]
        apply_doas_zone_sizing(sizing, sizing_spec)
        nil
      end

      # Apply the dedicated-outdoor-air-system SizingZone fields (a zone served by a DOAS accounts for
      # it in its own sizing and takes design low/high supply temperatures under a control strategy).
      #
      # @param sizing [OpenStudio::Model::SizingZone] the zone sizing object
      # @param sizing_spec [Hash] the zone_sizing spec
      # @return [void]
      def self.apply_doas_zone_sizing(sizing, sizing_spec)
        return unless sizing_spec[:account_for_doas]

        checked(sizing).setAccountforDedicatedOutdoorAirSystem(true)
        checked(sizing).setDedicatedOutdoorAirSystemControlStrategy(sizing_spec[:doas_control_strategy]) if sizing_spec[:doas_control_strategy]
        low = Quantities.resolve(sizing_spec, 'doas_low_setpoint', :temperature)
        checked(sizing).setDedicatedOutdoorAirLowSetpointTemperatureforDesign(low) unless low.nil?
        high = Quantities.resolve(sizing_spec, 'doas_high_setpoint', :temperature)
        checked(sizing).setDedicatedOutdoorAirHighSetpointTemperatureforDesign(high) unless high.nil?
        nil
      end
    end
  end
end
