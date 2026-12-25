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

      # Air terminal types this builder can create, which are those the schema lists.
      SUPPORTED_TERMINALS = [
        'AirTerminalSingleDuctConstantVolumeNoReheat',
        'AirTerminalSingleDuctVAVNoReheat',
        'AirTerminalSingleDuctVAVReheat',
        'AirTerminalSingleDuctVAVHeatAndCoolNoReheat',
        'AirTerminalSingleDuctVAVHeatAndCoolReheat',
        'AirTerminalSingleDuctConstantVolumeReheat',
        'AirTerminalSingleDuctParallelPIUReheat',
        'AirTerminalSingleDuctSeriesPIUReheat',
        'AirTerminalSingleDuctConstantVolumeChilledBeam',
        'AirTerminalSingleDuctInletSideMixer'
      ].freeze

      # The zone units an inlet-side mixer can feed: the types EnergyPlus accepts as the unit of an
      # AirTerminal:SingleDuct:Mixer.
      MIXER_UNITS = [
        'ZoneHVACFourPipeFanCoil',
        'ZoneHVACWaterToAirHeatPump',
        'ZoneHVACPackagedTerminalAirConditioner',
        'ZoneHVACPackagedTerminalHeatPump',
        'ZoneHVACTerminalUnitVariableRefrigerantFlow',
        'ZoneHVACUnitVentilator',
        'AirLoopHVACUnitarySystem'
      ].freeze

      # Apply the zone HVAC for one zone spec: to the zone it names, or to each zone of the zone
      # group it selects (see {build_group}).
      #
      # @param spec [Hash] a zoneHvac spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ThermalZone, Array<OpenStudio::Model::ThermalZone>] the zone, or
      #   the zones of a zone group entry
      # @raise [ArgumentError] when a key that belongs to a zone group selector is given without one
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        return build_group(spec, context) if spec.key?(:zone_group)

        (ZoneGroups::ENTRY_KEYS - [:zone_group]).each do |key|
          next unless spec.key?(key)

          raise ArgumentError, "#{key} belongs to a zone group entry, and this entry names the zone '#{spec[:zone_name]}'; select its zones with zone_group"
        end
        zone = context.zone(spec[:zone_name])

        terminal = attach_terminal(zone, spec, context) if spec[:air_loop_name] && spec[:air_terminal_info]
        equipment = add_zone_equipment(zone, spec[:zone_equipment] || [], context)
        connect_inlet_mixer(terminal, spec[:air_terminal_info], equipment) if terminal && terminal.to_AirTerminalSingleDuctInletSideMixer.is_initialized
        apply_load_distribution(zone, spec[:load_distribution])
        apply_zone_sizing(zone, spec[:zone_sizing]) if spec[:zone_sizing]
        apply_humidistat(zone, spec[:humidistat], context) if spec[:humidistat]
        apply_air_path(zone, spec, context)

        zone
      end

      # Apply a zone group entry: build its copy for each zone the group selects (see
      # {ZoneGroups.expand} for what a copy takes from the entry). A copy is read at the entry's own
      # spec path, so a key counts as read when the build of any zone read it.
      #
      # @param spec [Hash] a zoneHvac spec with zone_group
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenStudio::Model::ThermalZone>] the zones, in zone name order
      def self.build_group(spec, context)
        ZoneGroups.expand(spec, context.model).map do |zone_spec|
          build(spec.respond_to?(:rewrap) ? spec.rewrap(zone_spec) : zone_spec, context)
        end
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
      # composers used and is still read. A plenum or mixing source given as a zone group selector
      # that selects several zones is the one on this zone's story.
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
        checked(zone, 'air_path.return_plenum', hint: on_loop).setReturnPlenum(context.zone(return_plenum, near: zone)) if return_plenum
        checked(zone, 'air_path.supply_plenum', hint: on_loop).setSupplyPlenum(context.zone(path[:supply_plenum], near: zone)) if path[:supply_plenum]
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
        source = context.zone(path[:mixing_source], near: zone)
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
      # @return [OpenStudio::Model::StraightComponent] the terminal
      def self.attach_terminal(zone, spec, context)
        info = spec[:air_terminal_info]
        terminal = SpecError.at(info) { build_terminal(info, context) }
        Metadata.record(terminal, info)
        air_loop = context.air_loop(spec[:air_loop_name], zone: zone)
        if spec[:keep_air_loops]
          checked(air_loop).multiAddBranchForZone(zone, terminal)
        else
          checked(air_loop).addBranchForZone(zone, terminal)
        end
        apply_terminal_zone_control(zone, terminal, info)
        terminal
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

        return apply_terminal_common(build_inlet_mixer(info, context), info) if type == 'AirTerminalSingleDuctInletSideMixer'

        schedule = info[:schedule_name] ? context.schedule(info[:schedule_name]) : context.model.alwaysOnDiscreteSchedule

        terminal =
          case type
          when 'AirTerminalSingleDuctConstantVolumeNoReheat'
            OpenStudio::Model::AirTerminalSingleDuctConstantVolumeNoReheat.new(context.model, schedule)
          when 'AirTerminalSingleDuctVAVNoReheat'
            apply_vav_fields(OpenStudio::Model::AirTerminalSingleDuctVAVNoReheat.new(context.model, schedule), info, context)
          when 'AirTerminalSingleDuctVAVReheat'
            apply_vav_fields(OpenStudio::Model::AirTerminalSingleDuctVAVReheat.new(context.model, schedule, reheat_coil(info, context)), info, context)
          when 'AirTerminalSingleDuctVAVHeatAndCoolNoReheat'
            apply_heat_and_cool_fields(OpenStudio::Model::AirTerminalSingleDuctVAVHeatAndCoolNoReheat.new(context.model), schedule, info, context)
          when 'AirTerminalSingleDuctVAVHeatAndCoolReheat'
            apply_heat_and_cool_fields(OpenStudio::Model::AirTerminalSingleDuctVAVHeatAndCoolReheat.new(context.model, reheat_coil(info, context)), schedule, info, context)
          when 'AirTerminalSingleDuctConstantVolumeReheat'
            OpenStudio::Model::AirTerminalSingleDuctConstantVolumeReheat.new(context.model, schedule, reheat_coil(info, context))
          when 'AirTerminalSingleDuctParallelPIUReheat'
            OpenStudio::Model::AirTerminalSingleDuctParallelPIUReheat.new(context.model, schedule, piu_fan(info, context), piu_coil(info, context))
          when 'AirTerminalSingleDuctSeriesPIUReheat'
            # unlike the parallel unit, the series unit's constructor takes no availability schedule
            series = OpenStudio::Model::AirTerminalSingleDuctSeriesPIUReheat.new(context.model, piu_fan(info, context), piu_coil(info, context))
            checked(series, 'schedule_name').setAvailabilitySchedule(schedule)
            series
          when 'AirTerminalSingleDuctConstantVolumeChilledBeam'
            build_chilled_beam(info, schedule, context)
          end

        apply_terminal_common(terminal, info)
        apply_minimum_airflow(terminal, info)
        apply_reheat_water_flows(terminal, info) if %w[AirTerminalSingleDuctVAVReheat AirTerminalSingleDuctVAVHeatAndCoolReheat AirTerminalSingleDuctConstantVolumeReheat].include?(type)
        apply_piu_flows(terminal, info) if type.end_with?('PIUReheat')
        terminal
      end

      # Build a chilled beam terminal (the cooled beam object: supply air passes through, and the
      # beam's coil, on the chilled water loop, cools the zone by convection) with its coil.
      #
      # @param info [Hash] the air_terminal_info spec, with its chilled_beam block
      # @param schedule [OpenStudio::Model::Schedule] the availability schedule
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirTerminalSingleDuctConstantVolumeCooledBeam] the terminal
      # @raise [ArgumentError] when the chilled_beam block or its chilled water loop is missing
      def self.build_chilled_beam(info, schedule, context)
        beam = info[:chilled_beam]
        raise ArgumentError, 'a chilled beam terminal requires chilled_beam, with its chilled_water_loop_name' if beam.nil? || beam[:chilled_water_loop_name].nil?

        coil = OpenStudio::Model::CoilCoolingCooledBeam.new(context.model)
        coil.setName("#{info[:name]} Coil") if info[:name]
        surface_area = Quantities.resolve(beam, 'coil_surf_area', :area_per_length)
        checked(coil, 'chilled_beam.coil_surf_area').setCoilSurfaceAreaperCoilLength(surface_area) unless surface_area.nil?
        pipe_diameter = Quantities.resolve(beam, 'pipe_diam', :diameter)
        checked(coil, 'chilled_beam.pipe_diam').setLeavingPipeInsideDiameter(pipe_diameter) unless pipe_diameter.nil?

        terminal = OpenStudio::Model::AirTerminalSingleDuctConstantVolumeCooledBeam.new(context.model, schedule, coil)
        checked(terminal, 'chilled_beam.beam_type').setCooledBeamType(beam[:beam_type]) if beam[:beam_type]
        air_flow = Quantities.resolve(beam, 'supply_air_flow', :air_flow)
        checked(terminal, 'chilled_beam.supply_air_flow').setSupplyAirVolumetricFlowRate(air_flow) unless air_flow.nil?
        water_flow = Quantities.resolve(beam, 'chw_flow', :water_flow)
        checked(terminal, 'chilled_beam.chw_flow').setMaximumTotalChilledWaterVolumetricFlowRate(water_flow) unless water_flow.nil?
        checked(terminal, 'chilled_beam.num_beams').setNumberofBeams(beam[:num_beams]) if beam[:num_beams]
        length = Quantities.resolve(beam, 'beam_len', :length)
        checked(terminal, 'chilled_beam.beam_len').setBeamLength(length) unless length.nil?
        entering = Quantities.resolve(beam, 'ewt', :temperature)
        checked(terminal, 'chilled_beam.ewt').setDesignInletWaterTemperature(entering) unless entering.nil?
        leaving = Quantities.resolve(beam, 'lwt', :temperature)
        checked(terminal, 'chilled_beam.lwt').setDesignOutletWaterTemperature(leaving) unless leaving.nil?
        checked(terminal, 'chilled_beam.induc_coeff').setCoefficientofInductionKin(beam[:induc_coeff]) if beam[:induc_coeff]

        checked(context.plant_loop(beam[:chilled_water_loop_name]), 'chilled_beam.chilled_water_loop_name').addDemandBranchForComponent(coil)
        terminal
      end

      # Build an inlet-side mixer terminal: it mixes the air loop's supply (typically a dedicated
      # outdoor air system's) with the zone air ahead of a zone unit, which {connect_inlet_mixer}
      # attaches once the zone equipment is built.
      #
      # @param info [Hash] the air_terminal_info spec, with its optional inlet_mixer block
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirTerminalSingleDuctInletSideMixer] the terminal
      # @raise [ArgumentError] when a schedule is given: the mixer has no availability schedule
      def self.build_inlet_mixer(info, context)
        if info[:schedule_name]
          raise ArgumentError, "an inlet-side mixer has no availability schedule, so schedule_name '#{info[:schedule_name]}' cannot apply; " \
                               'schedule the zone unit it feeds'
        end

        mixer = OpenStudio::Model::AirTerminalSingleDuctInletSideMixer.new(context.model)
        options = info[:inlet_mixer] || {}
        checked(mixer, 'inlet_mixer.per_vent_rate_mode').setPerPersonVentilationRateMode(options[:per_vent_rate_mode]) if options[:per_vent_rate_mode]
        checked(mixer, 'oa_ctrl').setControlForOutdoorAir(info[:oa_ctrl]) unless info[:oa_ctrl].nil?
        mixer
      end

      # Put a zone unit on the outlet of the zone's inlet-side mixer, so the unit draws the mixed
      # air. The unit is the one +inlet_mixer.unit_name+ names, or the zone's only unit of a type a
      # mixer can feed.
      #
      # @param mixer [OpenStudio::Model::StraightComponent] the attached inlet-side mixer
      # @param info [Hash] the air_terminal_info spec
      # @param equipment [Array<Array>] the zone's built equipment, as [object, spec] pairs
      # @return [void]
      # @raise [ArgumentError] when no unit, or more than one, could be the mixer's
      def self.connect_inlet_mixer(mixer, info, equipment)
        wanted = (info[:inlet_mixer] || {})[:unit_name]
        candidates = equipment.select { |_object, unit_spec| MIXER_UNITS.include?(unit_spec[:obj_type].to_s) }
        candidates = candidates.select { |_object, unit_spec| unit_spec[:name] == wanted } if wanted
        if candidates.size != 1
          problem = if wanted then "inlet_mixer.unit_name '#{wanted}' is not a zone unit a mixer can feed"
                    elsif candidates.empty? then 'the zone has no unit a mixer can feed'
                    else "the zone has #{candidates.size} units a mixer can feed (#{candidates.map { |_object, unit_spec| unit_spec[:name] }.join(', ')}); name one with inlet_mixer.unit_name"
                    end
          raise ArgumentError, "an inlet-side mixer feeds one zone unit in zone_equipment, of type #{MIXER_UNITS.join(', ')}: #{problem}"
        end

        checked(candidates.first.first, 'inlet_mixer').addToNode(mixer.outletModelObject.get.to_Node.get)
        nil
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
      # stream), so there it is the maximum primary air flow. A chilled beam's air flow is its
      # chilled_beam.supply_air_flow, and an inlet-side mixer passes whatever its zone unit draws,
      # so neither takes a maximum.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [OpenStudio::Model::StraightComponent] the terminal
      # @raise [ArgumentError] when a maximum air flow is given to a terminal that has none
      def self.apply_terminal_common(terminal, info)
        terminal.setName(info[:name]) if info[:name]
        max_flow = Quantities.resolve(info, 'max_airflow', :air_flow)
        return terminal if max_flow.nil?

        if terminal.respond_to?(:setMaximumAirFlowRate)
          checked(terminal, 'max_airflow').setMaximumAirFlowRate(max_flow)
        elsif terminal.respond_to?(:setMaximumPrimaryAirFlowRate)
          checked(terminal, 'max_airflow').setMaximumPrimaryAirFlowRate(max_flow)
        else
          instead = info[:air_terminal_type] == 'AirTerminalSingleDuctConstantVolumeChilledBeam' ? 'give chilled_beam.supply_air_flow instead' : 'size the zone unit it feeds instead'
          raise ArgumentError, "air terminal type '#{info[:air_terminal_type]}' has no maximum air flow, so max_airflow cannot apply; #{instead}"
        end
        terminal
      end

      # The terminal-level min_airflow: a fixed minimum air flow rate, which only a VAV terminal has.
      # It selects the FixedFlowRate minimum air flow input method, so it cannot be given with
      # another method or with the schedule another method uses.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [void]
      # @raise [ArgumentError] when the terminal has no minimum air flow rate, or the spec asks for
      #   another minimum air flow input method
      def self.apply_minimum_airflow(terminal, info)
        min_flow = Quantities.resolve(info, 'min_airflow', :air_flow)
        return if min_flow.nil?

        unless terminal.respond_to?(:setFixedMinimumAirFlowRate)
          raise ArgumentError, "air terminal type '#{info[:air_terminal_type]}' has no minimum air flow rate, so min_airflow cannot apply"
        end

        vav = info[:vav] || {}
        method = vav[:min_flow_input_method]
        if (method && method != 'FixedFlowRate') || vav[:min_flowfrac_schedule]
          other = method ? "vav.min_flow_input_method '#{method}'" : 'vav.min_flowfrac_schedule'
          raise ArgumentError, "min_airflow is a fixed minimum air flow rate (the FixedFlowRate input method), and the spec also gives #{other}; give one"
        end
        checked(terminal, 'min_airflow').setZoneMinimumAirFlowInputMethod('FixedFlowRate')
        checked(terminal, 'min_airflow').setFixedMinimumAirFlowRate(min_flow)
        nil
      end

      # The hot water flow limits of a reheat terminal's coil (reheat.max_hw_flow, reheat.min_hw_flow).
      #
      # @param terminal [OpenStudio::Model::StraightComponent] a VAV or constant volume reheat terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [void]
      # @raise [ArgumentError] when a water flow is given and the reheat coil is not a hot water coil
      def self.apply_reheat_water_flows(terminal, info)
        reheat = info[:reheat] || {}
        # OpenStudio spells these setters differently on the two reheat terminals
        { 'max_hw_flow' => %i[setMaximumHotWaterOrSteamFlowRate setMaximumHotWaterorSteamFlowRate],
          'min_hw_flow' => %i[setMinimumHotWaterOrStreamFlowRate setMinimumHotWaterorSteamFlowRate] }.each do |stem, setters|
          flow = Quantities.resolve(reheat, stem, :water_flow)
          next if flow.nil?

          unless terminal.reheatCoil.to_CoilHeatingWater.is_initialized
            raise ArgumentError, "reheat.#{stem} is a hot water flow, and the reheat coil of terminal '#{info[:name]}' is not a hot water coil"
          end
          checked(terminal, "reheat.#{stem}").public_send(setters.find { |setter| terminal.respond_to?(setter) }, flow)
        end
        nil
      end

      # The air flows of a fan-powered terminal (the piu block). The primary air comes from the air
      # loop and the secondary air is zone air the unit's fan draws in. A parallel unit's fan moves
      # the secondary air only; a series unit's fan moves all the air, so it has no secondary maximum
      # (its total is the terminal's max_airflow).
      #
      # The minimum primary air flow is a fraction of the maximum: piu.min_primary_airflow_frac, or
      # piu.min_primary_airflow as a flow, which is divided by the maximum primary air flow.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] a series or parallel fan-powered terminal
      # @param info [Hash] the air_terminal_info spec
      # @return [void]
      # @raise [ArgumentError] when the spec gives a flow the unit does not have, gives the maximum
      #   primary air flow twice, or gives a minimum primary flow with no maximum to divide it by
      def self.apply_piu_flows(terminal, info)
        piu = info[:piu] || {}
        parallel = terminal.respond_to?(:setMaximumSecondaryAirFlowRate)
        max_primary = Quantities.resolve(piu, 'max_primary_airflow', :air_flow)
        # on a parallel unit the terminal's max_airflow is the maximum primary air flow
        parallel_max = parallel ? Quantities.resolve(info, 'max_airflow', :air_flow) : nil
        if max_primary && parallel_max
          raise ArgumentError, 'max_airflow and piu.max_primary_airflow both give the maximum primary air flow of a parallel fan-powered terminal; give one'
        end

        checked(terminal, 'piu.max_primary_airflow').setMaximumPrimaryAirFlowRate(max_primary) unless max_primary.nil?
        max_secondary = Quantities.resolve(piu, 'max_secondary_airflow', :air_flow)
        unless max_secondary.nil?
          unless parallel
            raise ArgumentError, "piu.max_secondary_airflow is the air flow of a parallel unit's fan; a series fan-powered terminal's fan moves all of its air, which max_airflow gives"
          end

          checked(terminal, 'piu.max_secondary_airflow').setMaximumSecondaryAirFlowRate(max_secondary)
        end

        fraction = piu[:min_primary_airflow_frac]
        min_primary = Quantities.resolve(piu, 'min_primary_airflow', :air_flow)
        if fraction.nil? && !min_primary.nil?
          primary = max_primary || parallel_max
          if primary.nil?
            raise ArgumentError, 'piu.min_primary_airflow is applied as a fraction of the maximum primary air flow: give piu.max_primary_airflow with it, or give piu.min_primary_airflow_frac'
          end

          fraction = min_primary / primary
        end
        checked(terminal, 'piu.min_primary_airflow').setMinimumPrimaryAirFlowFraction(fraction) unless fraction.nil?
        nil
      end

      # Apply the VAV-specific fields (minimum flow fraction or schedule, turndown schedule and, for
      # reheat terminals, the damper heating action and the air flow during reheat) for a VAV terminal.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the VAV terminal
      # @param info [Hash] the air_terminal_info spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::StraightComponent] the terminal
      # @raise [ArgumentError] when the minimum flow schedule is given with a method that does not use
      #   it, or the air flow during reheat cannot be applied
      def self.apply_vav_fields(terminal, info, context)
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
        if vav[:min_flowfrac_schedule]
          method = vav[:min_flow_input_method]
          if method && method != 'Scheduled'
            raise ArgumentError, "vav.min_flowfrac_schedule is the schedule of the Scheduled minimum air flow input method, and the spec gives vav.min_flow_input_method '#{method}'"
          end

          checked(terminal, 'vav.min_flowfrac_schedule').setZoneMinimumAirFlowInputMethod('Scheduled')
          checked(terminal, 'vav.min_flowfrac_schedule').setMinimumAirFlowFractionSchedule(context.schedule(vav[:min_flowfrac_schedule]))
        end
        checked(terminal, 'vav.min_turndown_schedule').setMinimumAirFlowTurndownSchedule(context.schedule(vav[:min_turndown_schedule])) if vav[:min_turndown_schedule]
        apply_vav_heating_flow(terminal, info, vav)
        terminal
      end

      # Apply the availability schedule and the VAV fields of a heat and cool terminal, whose damper
      # opens from the minimum for heating as it does for cooling. It has fewer fields than the other
      # VAV terminals: the minimum air flow fraction, its turndown schedule and, with reheat, the
      # maximum reheat air temperature. Any other key of the vav block is left unread, so the build
      # reports it.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the heat and cool terminal
      # @param schedule [OpenStudio::Model::Schedule] the availability schedule
      # @param info [Hash] the air_terminal_info spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::StraightComponent] the terminal
      # @raise [ArgumentError] when the maximum reheat air temperature is given without reheat
      def self.apply_heat_and_cool_fields(terminal, schedule, info, context)
        checked(terminal, 'schedule_name').setAvailabilitySchedule(schedule)
        vav = info[:vav] || {}
        checked(terminal, 'vav.min_flow_frac').setZoneMinimumAirFlowFraction(vav[:min_flow_frac]) if vav[:min_flow_frac]
        checked(terminal, 'vav.min_turndown_schedule').setMinimumAirFlowTurndownSchedule(context.schedule(vav[:min_turndown_schedule])) if vav[:min_turndown_schedule]
        max_reheat = Quantities.resolve(vav, 'max_reheat_air_temp', :temperature)
        return terminal if max_reheat.nil?

        unless terminal.respond_to?(:setMaximumReheatAirTemperature)
          raise ArgumentError, "vav.max_reheat_air_temp cannot apply: air terminal type '#{info[:air_terminal_type]}' has no reheat"
        end

        checked(terminal, 'vav.max_reheat_air_temp').setMaximumReheatAirTemperature(max_reheat)
        terminal
      end

      # The air flow during reheat (vav.heat_flow). A VAV reheat terminal takes it as a fraction of its
      # maximum air flow, so the spec must give max_airflow too.
      #
      # @param terminal [OpenStudio::Model::StraightComponent] the VAV terminal
      # @param info [Hash] the air_terminal_info spec
      # @param vav [Hash] its vav block
      # @return [void]
      # @raise [ArgumentError] when the terminal has no reheat, the spec gives no max_airflow, or it
      #   also gives vav.max_flow_frac_reheat
      def self.apply_vav_heating_flow(terminal, info, vav)
        heat_flow = Quantities.resolve(vav, 'heat_flow', :air_flow)
        return if heat_flow.nil?

        unless terminal.respond_to?(:setMaximumFlowFractionDuringReheat)
          raise ArgumentError, "vav.heat_flow is the air flow during reheat, and air terminal type '#{info[:air_terminal_type]}' has no reheat"
        end
        raise ArgumentError, 'vav.heat_flow and vav.max_flow_frac_reheat both give the air flow during reheat; give one' if vav[:max_flow_frac_reheat]

        max_flow = Quantities.resolve(info, 'max_airflow', :air_flow)
        if max_flow.nil?
          raise ArgumentError, 'vav.heat_flow is applied as a fraction of the maximum air flow: give max_airflow with it, or give vav.max_flow_frac_reheat'
        end

        checked(terminal, 'vav.heat_flow').setMaximumFlowFractionDuringReheat(heat_flow / max_flow)
        nil
      end

      # Build zone equipment and add each to the zone with its list priorities.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param specs [Array<Hash>] the zone_equipment specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<Array>] the built equipment, as [object, spec] pairs in spec order
      def self.add_zone_equipment(zone, specs, context)
        specs.map do |equipment_spec|
          equipment = ComponentFactory.build(equipment_spec, context)
          checked(equipment).addToThermalZone(zone)
          apply_equipment_priorities(zone, equipment, equipment_spec[:equipment_list_position])
          # a variable-flow radiant system takes its slab constructions and control strategy from its zone
          radiant = equipment.to_ZoneHVACLowTempRadiantVarFlow
          SpecError.at(equipment_spec) { RadiantBuilder.apply(zone, radiant.get, equipment_spec, context) } if radiant.is_initialized
          [equipment, equipment_spec]
        end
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

      # Apply SizingZone fields from the zone_sizing spec. A design supply air temperature is also made the
      # input the zone is sized with, in place of a temperature difference.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @param sizing_spec [Hash] the zone_sizing spec
      # @return [void]
      def self.apply_zone_sizing(zone, sizing_spec)
        sizing = zone.sizingZone
        cooling = Quantities.resolve(sizing_spec, 'clg_dsgn_sup_air_temp', :temperature)
        unless cooling.nil?
          checked(sizing).setZoneCoolingDesignSupplyAirTemperatureInputMethod('SupplyAirTemperature')
          checked(sizing).setZoneCoolingDesignSupplyAirTemperature(cooling)
        end
        heating = Quantities.resolve(sizing_spec, 'htg_dsgn_sup_air_temp', :temperature)
        unless heating.nil?
          checked(sizing).setZoneHeatingDesignSupplyAirTemperatureInputMethod('SupplyAirTemperature')
          checked(sizing).setZoneHeatingDesignSupplyAirTemperature(heating)
        end
        # *_kgpkg are the schema names; the unsuffixed names are the legacy composers', consulted only
        # when the schema name is absent.
        cooling_ratio = sizing_spec.fetch(:clg_dsgn_sup_air_humidity_ratio_kgpkg) { sizing_spec[:clg_dsgn_sup_air_humidity_ratio] }
        checked(sizing).setZoneCoolingDesignSupplyAirHumidityRatio(cooling_ratio) unless cooling_ratio.nil?
        heating_ratio = sizing_spec.fetch(:htg_dsgn_sup_air_humidity_ratio_kgpkg) { sizing_spec[:htg_dsgn_sup_air_humidity_ratio] }
        checked(sizing).setZoneHeatingDesignSupplyAirHumidityRatio(heating_ratio) unless heating_ratio.nil?
        checked(sizing).setCoolingMinimumAirFlowFraction(sizing_spec[:clg_min_airflow_fraction]) if sizing_spec[:clg_min_airflow_fraction]
        checked(sizing).setHeatingMaximumAirFlowFraction(sizing_spec[:htg_max_airflow_fraction]) if sizing_spec[:htg_max_airflow_fraction]
        checked(sizing).setCoolingDesignAirFlowMethod(sizing_spec[:clg_dsgn_airflow_method]) if sizing_spec[:clg_dsgn_airflow_method]
        checked(sizing).setHeatingDesignAirFlowMethod(sizing_spec[:htg_dsgn_airflow_method]) if sizing_spec[:htg_dsgn_airflow_method]
        apply_minimum_cooling_airflow(sizing, sizing_spec)
        apply_doas_zone_sizing(sizing, sizing_spec)
        nil
      end

      # Set the limits EnergyPlus holds the cooling design air flow to: the largest of the three applies.
      #
      # @param sizing [OpenStudio::Model::SizingZone] the zone's sizing object
      # @param sizing_spec [Hash] the zone_sizing block
      # @raise [ArgumentError] when the cooling design air flow method does not read them
      # @return [void]
      def self.apply_minimum_cooling_airflow(sizing, sizing_spec)
        limits = { setCoolingMinimumAirFlow: Quantities.resolve(sizing_spec, 'clg_min_airflow', :air_flow),
                   setCoolingMinimumAirFlowperZoneFloorArea: Quantities.resolve(sizing_spec, 'clg_min_airflow_per_area', :air_flow_per_area),
                   setCoolingMinimumAirFlowFraction: sizing_spec[:clg_min_airflow_fraction] }.compact
        return if limits.empty?

        unless sizing.coolingDesignAirFlowMethod == 'DesignDayWithLimit'
          raise ArgumentError, "a minimum cooling design air flow (clg_min_airflow) has no effect with the cooling design air flow method '#{sizing.coolingDesignAirFlowMethod}': " \
                               "give clg_dsgn_airflow_method 'DesignDayWithLimit' with it"
        end
        limits.each { |setter, value| checked(sizing, 'zone_sizing.clg_min_airflow').public_send(setter, value) }
        nil
      end
      private_class_method :apply_minimum_cooling_airflow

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
