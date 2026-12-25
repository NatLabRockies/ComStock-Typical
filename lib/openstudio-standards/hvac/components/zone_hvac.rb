module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:ZoneHVAC
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a ZoneHVACBaseboardConvectiveElectric spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACBaseboardConvectiveElectric] the baseboard (unconnected)
      def self.build_baseboard_convective_electric(spec, context)
        OpenStudio::Model::ZoneHVACBaseboardConvectiveElectric.new(context.model)
      end

      # @param spec [Hash] a ZoneHVACBaseboardConvectiveWater spec (requires hot_water_loop_name;
      #   +coil_name+ names the baseboard heating coil)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACBaseboardConvectiveWater] the baseboard
      def self.build_baseboard_convective_water(spec, context)
        coil = OpenStudio::Model::CoilHeatingWaterBaseboard.new(context.model)
        context.name_object(coil, spec[:coil_name], 'coil_name') if spec[:coil_name]
        checked(context.plant_loop(spec[:hot_water_loop_name])).addDemandBranchForComponent(coil)
        OpenStudio::Model::ZoneHVACBaseboardConvectiveWater.new(context.model, context.model.alwaysOnDiscreteSchedule, coil)
      end

      # A steam radiator, as the hot water convective baseboard that stands in for it. OpenStudio has
      # no steam radiator, so the model holds this baseboard on the hot water equivalent of its steam
      # loop, and the EnergyPlus input takes ZoneHVAC:Baseboard:RadiantConvective:Steam in its place
      # (see EnergyPlusObjects).
      #
      # @param spec [Hash] a ZoneHVACBaseboardRadiantConvectiveSteam spec (requires steam_loop_name)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACBaseboardConvectiveWater] the stand-in, tagged
      # @raise [ArgumentError] for a fraction of the radiation on people with no radiant fraction
      def self.build_baseboard_steam(spec, context)
        if spec[:fraction_radiant_on_people] && !spec[:fraction_radiant].to_f.positive?
          raise ArgumentError, "ZoneHVACBaseboardRadiantConvectiveSteam '#{spec[:name]}' gives fraction_radiant_on_people with no fraction_radiant: " \
                               'with no radiation, none falls on people'
        end

        coil = OpenStudio::Model::CoilHeatingWaterBaseboard.new(context.model)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        unless capacity.nil?
          checked(coil, 'capacity').setHeatingDesignCapacityMethod('HeatingDesignCapacity')
          checked(coil, 'capacity').setHeatingDesignCapacity(capacity)
        end
        checked(context.plant_loop(spec[:steam_loop_name]), 'steam_loop_name').addDemandBranchForComponent(coil)
        baseboard = OpenStudio::Model::ZoneHVACBaseboardConvectiveWater.new(context.model, context.model.alwaysOnDiscreteSchedule, coil)
        EnergyPlusObjects.tag_stand_in(baseboard, 'ZoneHVAC:Baseboard:RadiantConvective:Steam',
                                       fraction_radiant: spec[:fraction_radiant], fraction_radiant_on_people: spec[:fraction_radiant_on_people],
                                       subcooling_k: Quantities.resolve(spec, 'subcooling', :temperature_difference))
        baseboard
      end

      # @param spec [Hash] a ZoneHVACFourPipeFanCoil spec. Either an explicit +components+ list (fan,
      #   cooling coil, heating coil) or the synthesized form (from the loop names).
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACFourPipeFanCoil] the fan coil
      def self.build_four_pipe_fan_coil(spec, context)
        schedule = spec[:schedule_name] ? context.schedule(spec[:schedule_name]) : context.model.alwaysOnDiscreteSchedule
        fan, cooling, heating = fcu_subcomponents(spec, context)

        fcu = OpenStudio::Model::ZoneHVACFourPipeFanCoil.new(context.model, schedule, fan, cooling, heating)
        checked(fcu).setCapacityControlMethod(spec[:capacity_ctrl_method]) if spec[:capacity_ctrl_method]
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        max_flow.nil? ? fcu.autosizeMaximumSupplyAirFlowRate : checked(fcu).setMaximumSupplyAirFlowRate(max_flow)
        oa_flow = Quantities.resolve(spec, 'oa_airflow', :air_flow)
        if spec[:no_ventilation] && oa_flow && oa_flow.positive?
          raise ArgumentError, "ZoneHVACFourPipeFanCoil '#{spec[:name]}' gives an oa_airflow with no_ventilation, which zeroes the outdoor air flow; give one"
        end
        checked(fcu).setMaximumOutdoorAirFlowRate(0.0) if spec[:no_ventilation]
        checked(fcu).setMaximumOutdoorAirFlowRate(oa_flow) unless oa_flow.nil?
        fan_operation = spec[:fan_operation] || {}
        if fan_operation[:placement]
          raise ArgumentError, "ZoneHVACFourPipeFanCoil '#{spec[:name]}': fan_operation.placement cannot apply, a fan coil's fan is always ahead of its coils"
        end
        checked(fcu, 'fan_operation.op_mode_sch_name').setSupplyAirFanOperatingModeSchedule(context.schedule(fan_operation[:op_mode_sch_name])) if fan_operation[:op_mode_sch_name]
        fcu
      end

      # Resolve a fan coil's [fan, cooling coil, heating coil] from a +components+ list or synthesized.
      #
      # @param spec [Hash] the fan coil spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array(OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject)] fan, cooling, heating
      def self.fcu_subcomponents(spec, context)
        return classify_zone_hvac_components(spec[:components], context) if spec[:components]

        fan = build({ obj_type: 'FanOnOff' }, context)
        cooling = build({ obj_type: 'CoilCoolingWater', plant_loop_name: spec[:chilled_water_loop_name] }, context)
        # htg_coil_lat is the rated leaving air temperature of the synthesized hot water coil
        leaving_air = Quantities.resolve(spec, 'htg_coil_lat', :temperature)
        heating =
          if spec[:hot_water_loop_name]
            coil = { obj_type: 'CoilHeatingWater', plant_loop_name: spec[:hot_water_loop_name] }
            coil[:lat_c] = leaving_air unless leaving_air.nil?
            build(coil, context)
          elsif leaving_air
            raise ArgumentError, "ZoneHVACFourPipeFanCoil '#{spec[:name]}': htg_coil_lat is the rated leaving air temperature of a hot water heating coil, " \
                                 'and with no hot_water_loop_name the fan coil has an electric one'
          else
            build({ obj_type: 'CoilHeatingElectric' }, context)
          end
        [fan, cooling, heating]
      end

      # @param spec [Hash] a ZoneHVACUnitHeater spec. Either an explicit +components+ list (fan and
      #   heating coil) or the synthesized form: a constant-volume fan taking +fan_pressure_rise+ and
      #   +max_airflow+, and a heating coil from +heating_type+ (a hot-water coil when a
      #   +hot_water_loop_name+ is given and no fuel is named). +schedule_name+ sets the unit
      #   availability schedule.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACUnitHeater] the unit heater
      def self.build_unit_heater(spec, context)
        schedule = spec[:schedule_name] ? context.schedule(spec[:schedule_name]) : context.model.alwaysOnDiscreteSchedule
        fan, _cooling, heating =
          if spec[:components]
            classify_zone_hvac_components(spec[:components], context)
          else
            [build(unit_heater_fan_spec(spec), context), nil, build_zone_heating_coil(spec, context)]
          end
        unit_heater = OpenStudio::Model::ZoneHVACUnitHeater.new(context.model, schedule, fan, heating)
        checked(unit_heater).setFanControlType(spec[:control_type]) if spec[:control_type]
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        checked(unit_heater).setMaximumSupplyAirFlowRate(max_flow) unless max_flow.nil?
        unit_heater
      end

      # The spec for a unit heater's synthesized constant-volume fan, carrying the unit's
      # +fan_pressure_rise+ and +max_airflow+ when given.
      #
      # @param spec [Hash] the unit heater spec
      # @return [Hash] a FanConstantVolume component spec
      def self.unit_heater_fan_spec(spec)
        fan = { obj_type: 'FanConstantVolume' }
        pressure = Quantities.resolve(spec, 'fan_pressure_rise', :pressure)
        fan[:pressure_rise_pa] = pressure unless pressure.nil?
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        fan[:max_airflow_m3s] = max_flow unless max_flow.nil?
        fan
      end

      # @param spec [Hash] a ZoneHVACPackagedTerminalAirConditioner spec. Either an explicit
      #   +components+ list (a fan, a cooling coil, and a heating coil, classified by kind) fully
      #   specifying the unit, or the synthesized form (+fan_type+/+heating_type+ with default coils).
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACPackagedTerminalAirConditioner] the PTAC
      def self.build_ptac(spec, context)
        fan, cooling, heating = ptac_subcomponents(spec, context)
        ptac = OpenStudio::Model::ZoneHVACPackagedTerminalAirConditioner.new(context.model, context.model.alwaysOnDiscreteSchedule, fan, heating, cooling)
        checked(ptac, stated: !spec[:fan_placement].nil?).setFanPlacement(spec[:fan_placement] || 'DrawThrough')
        checked(ptac).setSupplyAirFanOperatingModeSchedule(context.schedule(spec[:op_mode_sch_name])) if spec[:op_mode_sch_name]
        apply_zone_hvac_no_ventilation(ptac, spec)
        ptac
      end

      # Resolve a PTAC's [fan, cooling coil, heating coil] from either an explicit +components+ list
      # (classified by kind) or the synthesized +fan_type+/+heating_type+ form.
      #
      # @param spec [Hash] the PTAC spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array(OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject)] fan, cooling, heating
      def self.ptac_subcomponents(spec, context)
        return classify_zone_hvac_components(spec[:components], context) if spec[:components]

        fan_type = choice(spec, :fan_type, %w[Cycling ConstantVolume]) == 'ConstantVolume' ? 'FanConstantVolume' : 'FanOnOff'
        [build({ obj_type: fan_type }, context),
         build({ obj_type: 'CoilCoolingDXSingleSpeed' }, context),
         build_zone_heating_coil(spec, context)]
      end

      # Build a list of sub-component specs and classify them into [fan, cooling coil, heating coil,
      # supplemental heating coil]. The first heating coil is the main heating coil; a later heating
      # coil, or one tagged +role: 'supplemental'+, is the supplemental coil.
      #
      # @param specs [Array<Hash>] the sub-component specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array(OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject)] fan, cooling, heating, supplemental
      def self.classify_zone_hvac_components(specs, context)
        fan = cooling = heating = supplemental = nil
        specs.each do |raw|
          sub = symbolize(raw)
          object = build(sub, context)
          case component_kind(object)
          when :fan then fan = object
          when :cooling then cooling = object
          when :heating
            if sub[:role] == 'supplemental' || heating
              supplemental = object
            else
              heating = object
            end
          end
        end
        [fan, cooling, heating, supplemental]
      end

      # Zero the outdoor air flow rates of a packaged terminal unit when it provides no ventilation.
      #
      # @param equipment [OpenStudio::Model::ModelObject] the packaged terminal unit
      # @param spec [Hash] the unit spec
      # @return [void]
      def self.apply_zone_hvac_no_ventilation(equipment, spec)
        return unless spec[:no_ventilation]

        checked(equipment).setOutdoorAirFlowRateDuringCoolingOperation(0.0)
        checked(equipment).setOutdoorAirFlowRateDuringHeatingOperation(0.0)
        checked(equipment).setOutdoorAirFlowRateWhenNoCoolingorHeatingisNeeded(0.0)
        nil
      end

      # Build a zone-equipment heating coil from the spec heating_type: a hot-water coil for +Water+
      # or a district-heating type (a +hot_water_loop_name+ is then required), gas for +NaturalGas+ /
      # +Gas+, otherwise electric. With no heating_type, a hot_water_loop_name alone selects a
      # hot-water coil.
      #
      # @param spec [Hash] the zone equipment spec (heating_type, hot_water_loop_name)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the heating coil
      # @raise [ArgumentError] when a hot-water coil is requested without a hot water loop
      def self.build_zone_heating_coil(spec, context)
        fuels = %w[Water DistrictHeating DistrictHeatingWater DistrictHeatingSteam NaturalGas Gas Electricity Electric]
        heating_type = choice(spec, :heating_type, fuels).to_s
        loop_name = spec[:hot_water_loop_name]
        # with no heating_type, a hot water loop means hot-water heat and no loop means electric
        water = heating_type == 'Water' || heating_type.include?('DistrictHeating') || (heating_type.empty? && loop_name)
        if water
          raise ArgumentError, "#{spec[:obj_type]} '#{spec[:name]}' asks for hot-water heat (heating_type '#{heating_type}') but names no hot_water_loop_name" unless loop_name

          build({ obj_type: 'CoilHeatingWater', plant_loop_name: loop_name }, context)
        elsif %w[NaturalGas Gas].include?(heating_type)
          build({ obj_type: 'CoilHeatingGas' }, context)
        else
          build({ obj_type: 'CoilHeatingElectric' }, context)
        end
      end

      # @param spec [Hash] a ZoneHVACWaterToAirHeatPump spec. Either an explicit +components+ list
      #   (fan, cooling coil, heating coil, supplemental coil) or the synthesized form (from the loop name).
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACWaterToAirHeatPump] the zone water-to-air heat pump
      def self.build_zone_wahp(spec, context)
        fan, cooling, heating, supplemental =
          if spec[:components]
            classify_zone_hvac_components(spec[:components], context)
          else
            loop_name = spec[:condenser_loop_name] || spec[:plant_loop_name]
            [build({ obj_type: 'FanOnOff' }, context),
             build({ obj_type: 'CoilCoolingWaterToAirHeatPump', plant_loop_name: loop_name }, context),
             build({ obj_type: 'CoilHeatingWaterToAirHeatPump', plant_loop_name: loop_name }, context),
             build({ obj_type: 'CoilHeatingElectric' }, context)]
          end
        wahp = OpenStudio::Model::ZoneHVACWaterToAirHeatPump.new(context.model, context.model.alwaysOnDiscreteSchedule, fan, heating, cooling, supplemental)
        fan_operation = spec[:fan_operation] || {}
        checked(wahp, 'fan_operation.placement').setFanPlacement(fan_operation[:placement]) if fan_operation[:placement]
        checked(wahp, 'fan_operation.op_mode_sch_name').setSupplyAirFanOperatingModeSchedule(context.schedule(fan_operation[:op_mode_sch_name])) if fan_operation[:op_mode_sch_name]
        apply_zone_hvac_no_ventilation(wahp, spec)
        if spec[:operating_airflows]
          airflows = symbolize(spec[:operating_airflows])
          if spec[:no_ventilation] && %w[oa_cooling oa_heating oa_no_load].any? { |stem| (Quantities.resolve(airflows, stem, :air_flow) || 0.0).positive? }
            raise ArgumentError, "ZoneHVACWaterToAirHeatPump '#{spec[:name]}' gives an outdoor air flow in operating_airflows with no_ventilation, which zeroes them; give one"
          end
          apply_operating_airflows(wahp, airflows, no_load: 'WhenNoCoolingorHeatingisNeeded', outdoor_air: true)
        end
        wahp
      end

      # @param spec [Hash] a ZoneHVACPackagedTerminalHeatPump spec. Either an explicit +components+
      #   list (fan, cooling coil, heating coil, and supplemental heating coil) or the synthesized form.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACPackagedTerminalHeatPump] the PTHP
      def self.build_pthp(spec, context)
        fan, cooling, heating, supplemental = pthp_subcomponents(spec, context)
        pthp = OpenStudio::Model::ZoneHVACPackagedTerminalHeatPump.new(context.model, context.model.alwaysOnDiscreteSchedule, fan, heating, cooling, supplemental)
        checked(pthp, stated: !spec[:fan_placement].nil?).setFanPlacement(spec[:fan_placement] || 'DrawThrough')
        checked(pthp).setSupplyAirFanOperatingModeSchedule(context.schedule(spec[:op_mode_sch_name])) if spec[:op_mode_sch_name]
        apply_zone_hvac_no_ventilation(pthp, spec)
        pthp
      end

      # Resolve a PTHP's [fan, cooling, heating, supplemental] from a +components+ list or synthesized.
      #
      # @param spec [Hash] the PTHP spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array(OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject, OpenStudio::Model::ModelObject)] fan, cooling, heating, supplemental
      def self.pthp_subcomponents(spec, context)
        return classify_zone_hvac_components(spec[:components], context) if spec[:components]

        fan_type = choice(spec, :fan_type, %w[Cycling ConstantVolume]) == 'ConstantVolume' ? 'FanConstantVolume' : 'FanOnOff'
        [build({ obj_type: fan_type }, context),
         build({ obj_type: 'CoilCoolingDXSingleSpeed' }, context),
         build({ obj_type: 'CoilHeatingDXSingleSpeed' }, context),
         build({ obj_type: 'CoilHeatingElectric' }, context)]
      end

      # @return [OpenStudio::Model::ZoneHVACIdealLoadsAirSystem] the ideal loads system
      def self.build_ideal_loads(spec, context)
        ideal = OpenStudio::Model::ZoneHVACIdealLoadsAirSystem.new(context.model)
        max_heat = Quantities.resolve(spec, 'max_heat', :temperature)
        checked(ideal).setMaximumHeatingSupplyAirTemperature(max_heat) unless max_heat.nil?
        min_cool = Quantities.resolve(spec, 'min_cool', :temperature)
        checked(ideal).setMinimumCoolingSupplyAirTemperature(min_cool) unless min_cool.nil?
        checked(ideal).setAvailabilitySchedule(context.schedule(spec[:schedule_name])) if spec[:schedule_name]
        checked(ideal).setHeatingAvailabilitySchedule(context.schedule(spec[:heat_avail_sch_name])) if spec[:heat_avail_sch_name]
        checked(ideal).setCoolingAvailabilitySchedule(context.schedule(spec[:cool_avail_sch_name])) if spec[:cool_avail_sch_name]
        checked(ideal).setHeatingLimit(spec[:heat_limit_type]) if spec[:heat_limit_type]
        checked(ideal).setCoolingLimit(spec[:cool_limit_type]) if spec[:cool_limit_type]
        checked(ideal).setDehumidificationControlType(spec[:dehumid_limit_type]) if spec[:dehumid_limit_type]
        checked(ideal).setCoolingSensibleHeatRatio(spec[:cool_sensible_heat_ratio]) if spec[:cool_sensible_heat_ratio]
        checked(ideal).setHumidificationControlType(spec[:humid_ctrl_type]) if spec[:humid_ctrl_type]
        checked(ideal).setDemandControlledVentilationType(spec[:dcv_type]) if spec[:dcv_type]
        checked(ideal).setOutdoorAirEconomizerType(spec[:econo_ctrl_mthd]) if spec[:econo_ctrl_mthd]
        checked(ideal).setHeatRecoveryType(spec[:heat_recovery_type]) if spec[:heat_recovery_type]
        checked(ideal).setSensibleHeatRecoveryEffectiveness(spec[:heat_recovery_sensible_eff]) if spec[:heat_recovery_sensible_eff]
        checked(ideal).setLatentHeatRecoveryEffectiveness(spec[:heat_recovery_latent_eff]) if spec[:heat_recovery_latent_eff]
        # Reference the largest space's design outdoor air object by name, resolved from the model.
        if spec[:design_oa_name]
          dsn_oa = context.model.getDesignSpecificationOutdoorAirByName(spec[:design_oa_name])
          checked(ideal).setDesignSpecificationOutdoorAirObject(dsn_oa.get) if dsn_oa.is_initialized
        end
        ideal
      end

      # @return [OpenStudio::Model::ZoneVentilationDesignFlowRate] the zone ventilation object
      def self.build_zone_ventilation(spec, context)
        ventilation = OpenStudio::Model::ZoneVentilationDesignFlowRate.new(context.model)
        # The flow is given either absolutely or per unit floor area; the ventilation type selects
        # which, and each type carries its own fan and control-temperature envelope.
        design_flow = Quantities.resolve(spec, 'design_flow', :air_flow)
        checked(ventilation).setDesignFlowRate(design_flow) unless design_flow.nil?
        checked(ventilation).setFlowRateperZoneFloorArea(spec[:flow_per_area_m3s]) if spec[:flow_per_area_m3s]
        pressure = Quantities.resolve(spec, 'fan_pressure_rise', :pressure)
        checked(ventilation).setFanPressureRise(pressure) unless pressure.nil?
        checked(ventilation).setFanTotalEfficiency(spec[:fan_total_eff]) if spec[:fan_total_eff]
        checked(ventilation).setConstantTermCoefficient(spec[:constant_term_coeff]) if spec[:constant_term_coeff]
        checked(ventilation).setVelocityTermCoefficient(spec[:velocity_term_coeff]) if spec[:velocity_term_coeff]
        checked(ventilation).setTemperatureTermCoefficient(spec[:temperature_term_coeff]) if spec[:temperature_term_coeff]

        apply_zone_ventilation_limits(ventilation, spec)
        checked(ventilation).setVentilationType(spec[:ventilation_type]) if spec[:ventilation_type]
        ventilation
      end

      # The indoor / outdoor temperature and wind-speed envelope outside which the ventilation stops.
      #
      # @param ventilation [OpenStudio::Model::ZoneVentilationDesignFlowRate] the ventilation object
      # @param spec [Hash] the spec
      # @return [void]
      def self.apply_zone_ventilation_limits(ventilation, spec)
        min_indoor = Quantities.resolve(spec, 'min_indoor_temp', :temperature)
        checked(ventilation).setMinimumIndoorTemperature(min_indoor) unless min_indoor.nil?
        max_indoor = Quantities.resolve(spec, 'max_indoor_temp', :temperature)
        checked(ventilation).setMaximumIndoorTemperature(max_indoor) unless max_indoor.nil?
        min_outdoor = Quantities.resolve(spec, 'min_outdoor_temp', :temperature)
        checked(ventilation).setMinimumOutdoorTemperature(min_outdoor) unless min_outdoor.nil?
        max_outdoor = Quantities.resolve(spec, 'max_outdoor_temp', :temperature)
        checked(ventilation).setMaximumOutdoorTemperature(max_outdoor) unless max_outdoor.nil?
        delta = Quantities.resolve(spec, 'delta_temp', :temperature_difference)
        checked(ventilation).setDeltaTemperature(delta) unless delta.nil?
        checked(ventilation).setMaximumWindSpeed(spec[:max_wind_speed_m_per_s]) if spec[:max_wind_speed_m_per_s]
        nil
      end

      # @param spec [Hash] a ZoneHVACTerminalUnitVariableRefrigerantFlow spec (requires cu_name). An
      #   +availability_sch_name+ sets the terminal availability, +op_mode_sch_name+ the supply fan
      #   operating mode, +fan_placement+ the fan's side of the coils, and +no_ventilation+ zeroes the
      #   outdoor air flows. The supply fan is the built-in on/off fan, whose name, pressure rise and
      #   efficiencies a +fan+ sub-hash overrides, or with +fan_type+ 'SystemModel' a FanSystemModel
      #   described by +fan_data+. The coils take +cooling_cap_total+, +cooling_cap_sens+ and
      #   +heating_cap+; +cooling_only+ and +heating_only+ leave the other coil out. A
      #   +supplemental_heating_coil+ heats what the heating coil cannot.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow] the terminal
      def self.build_vrf_terminal(spec, context)
        terminal = new_vrf_terminal(spec, context)
        apply_vrf_terminal_coils(terminal, spec)
        checked(terminal).setSupplyAirFanPlacement(spec[:fan_placement]) if spec[:fan_placement]
        supply_air = Quantities.resolve(spec, 'sa', :air_flow)
        unless supply_air.nil?
          checked(terminal).setSupplyAirFlowRateDuringCoolingOperation(supply_air)
          checked(terminal).setSupplyAirFlowRateDuringHeatingOperation(supply_air)
        end
        checked(terminal).setTerminalUnitAvailabilityschedule(context.schedule(spec[:availability_sch_name])) if spec[:availability_sch_name]
        checked(terminal).setSupplyAirFanOperatingModeSchedule(context.schedule(spec[:op_mode_sch_name])) if spec[:op_mode_sch_name]
        apply_zone_hvac_no_ventilation(terminal, spec)
        apply_vrf_terminal_fan(terminal, ComponentFactory.symbolize(spec[:fan])) if spec[:fan]
        checked(terminal).setSupplementalHeatingCoil(build(symbolize(spec[:supplemental_heating_coil]), context)) if spec[:supplemental_heating_coil]
        # attach the terminal to its condensing unit (built earlier, resolved by name)
        checked(context.vrf_cu(spec[:cu_name])).addTerminal(terminal)
        terminal
      end

      # Construct a VRF terminal with the supply fan its spec asks for: the on/off fan OpenStudio
      # builds into it, or a FanSystemModel built from fan_data.
      #
      # @param spec [Hash] the terminal spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow] the terminal
      # @raise [ArgumentError] when the fan keys given are not those of the fan type
      def self.new_vrf_terminal(spec, context)
        label = "ZoneHVACTerminalUnitVariableRefrigerantFlow '#{spec[:name]}'"
        if (choice(spec, :fan_type, %w[OnOff SystemModel]) || 'OnOff') == 'OnOff'
          raise ArgumentError, "#{label}: fan_data describes a FanSystemModel; give fan_type 'SystemModel' with it, or use fan for the built-in on/off fan" if spec[:fan_data]

          return OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow.new(context.model)
        end
        raise ArgumentError, "#{label}: fan overrides the built-in on/off fan; with fan_type 'SystemModel' describe the fan in fan_data" if spec[:fan]

        fan = build(symbolize(spec[:fan_data] || {}).merge(obj_type: 'FanSystemModel'), context)
        OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow.new(
          context.model, OpenStudio::Model::CoilCoolingDXVariableRefrigerantFlow.new(context.model),
          OpenStudio::Model::CoilHeatingDXVariableRefrigerantFlow.new(context.model), fan
        )
      end

      # Size a VRF terminal's coils, or leave one out. The cooling coil takes its sensible capacity as
      # a ratio of the total, so cooling_cap_sens needs cooling_cap_total.
      #
      # @param terminal [OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow] the terminal
      # @param spec [Hash] the terminal spec
      # @return [void]
      # @raise [ArgumentError] when a capacity is given for a coil the spec leaves out, or the
      #   sensible capacity is given without the total
      def self.apply_vrf_terminal_coils(terminal, spec)
        label = "ZoneHVACTerminalUnitVariableRefrigerantFlow '#{spec[:name]}'"
        total = Quantities.resolve(spec, 'cooling_cap_total', :capacity)
        sensible = Quantities.resolve(spec, 'cooling_cap_sens', :capacity)
        heating = Quantities.resolve(spec, 'heating_cap', :capacity)
        raise ArgumentError, "#{label}: cooling_only and heating_only together leave the terminal no coil" if spec[:cooling_only] && spec[:heating_only]

        if spec[:heating_only]
          raise ArgumentError, "#{label}: a cooling capacity is given for a heating_only terminal, which has no cooling coil" if total || sensible

          terminal.coolingCoil.get.remove
        else
          coil = terminal.coolingCoil.get.to_CoilCoolingDXVariableRefrigerantFlow.get
          checked(coil, 'cooling_cap_total').setRatedTotalCoolingCapacity(total) unless total.nil?
          unless sensible.nil?
            raise ArgumentError, "#{label}: cooling_cap_sens is applied as a ratio of the total capacity; give cooling_cap_total with it" if total.nil?

            checked(coil, 'cooling_cap_sens').setRatedSensibleHeatRatio(sensible / total)
          end
        end

        if spec[:cooling_only]
          raise ArgumentError, "#{label}: heating_cap is given for a cooling_only terminal, which has no heating coil" if heating

          terminal.heatingCoil.get.remove
        elsif heating
          checked(terminal.heatingCoil.get.to_CoilHeatingDXVariableRefrigerantFlow.get, 'heating_cap').setRatedTotalHeatingCapacity(heating)
        end
        nil
      end

      # Override the built-in on/off supply fan of a VRF terminal (name, pressure rise, efficiencies).
      #
      # @param terminal [OpenStudio::Model::ZoneHVACTerminalUnitVariableRefrigerantFlow] the terminal
      # @param fan_spec [Hash] the fan override spec
      # @return [void]
      def self.apply_vrf_terminal_fan(terminal, fan_spec)
        fan = terminal.supplyAirFan.to_FanOnOff
        return unless fan.is_initialized

        fan = fan.get
        fan.setName(fan_spec[:name]) if fan_spec[:name]
        pressure = Quantities.resolve(fan_spec, 'pressure_rise', :pressure)
        checked(fan).setPressureRise(pressure) unless pressure.nil?
        checked(fan).setMotorEfficiency(fan_spec[:motor_eff]) if fan_spec[:motor_eff]
        checked(fan).setFanEfficiency(fan_spec[:fan_total_eff]) if fan_spec[:fan_total_eff]
        nil
      end

      # @param spec [Hash] a ZoneHVACUnitVentilator spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACUnitVentilator] the unit ventilator
      def self.build_unit_ventilator(spec, context)
        fan = spec[:components] ? classify_zone_hvac_components(spec[:components], context)[0] : build({ obj_type: 'FanConstantVolume' }, context)
        unit_ventilator = OpenStudio::Model::ZoneHVACUnitVentilator.new(context.model, fan)
        max_flow = Quantities.resolve(spec, 'max_supply_airflow', :air_flow)
        checked(unit_ventilator).setMaximumSupplyAirFlowRate(max_flow) unless max_flow.nil?
        unit_ventilator
      end

      # @param spec [Hash] a ZoneHVACEnergyRecoveryVentilator spec. With explicit +hx+, +supply_fan+,
      #   and +exhaust_fan+ sub-hashes the components are built from them and a controller is attached;
      #   otherwise a default ERV is created.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACEnergyRecoveryVentilator] the ERV
      def self.build_energy_recovery_ventilator(spec, context)
        return OpenStudio::Model::ZoneHVACEnergyRecoveryVentilator.new(context.model) unless spec[:hx]

        missing = %i[supply_fan exhaust_fan].reject { |key| spec[key] }
        unless missing.empty?
          raise ArgumentError, "ZoneHVACEnergyRecoveryVentilator '#{spec[:name]}' gives hx without #{missing.join(' and ')}: " \
                               'an explicit ERV needs hx, supply_fan and exhaust_fan together'
        end

        hx = build(symbolize(spec[:hx]).merge(obj_type: 'HeatExchangerAirToAirSensibleAndLatent'), context)
        supply_fan = build(symbolize(spec[:supply_fan]), context)
        exhaust_fan = build(symbolize(spec[:exhaust_fan]), context)
        erv = OpenStudio::Model::ZoneHVACEnergyRecoveryVentilator.new(context.model, hx, supply_fan, exhaust_fan)

        controller = OpenStudio::Model::ZoneHVACEnergyRecoveryVentilatorController.new(context.model)
        context.name_object(controller, spec[:controller_name], 'controller_name') if spec[:controller_name]
        checked(controller).setControlHighIndoorHumidityBasedonOutdoorHumidityRatio(spec[:high_humidity_control]) unless spec[:high_humidity_control].nil?
        checked(erv).setController(controller)

        supply_flow = Quantities.resolve(spec, 'supply_flow', :air_flow)
        checked(erv).setSupplyAirFlowRate(supply_flow) unless supply_flow.nil?
        exhaust_flow = Quantities.resolve(spec, 'exhaust_flow', :air_flow)
        checked(erv).setExhaustAirFlowRate(exhaust_flow) unless exhaust_flow.nil?
        checked(erv).setVentilationRateperUnitFloorArea(spec[:vent_per_area_m3s_m2]) if spec[:vent_per_area_m3s_m2]
        checked(erv).setVentilationRateperOccupant(spec[:vent_per_occupant_m3s]) unless spec[:vent_per_occupant_m3s].nil?
        erv
      end

      # @param spec [Hash] a ZoneHVACWindowAirConditioner spec (eer, shr)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACPackagedTerminalAirConditioner] a packaged terminal unit configured as a window AC
      # @note OpenStudio has no dedicated window air conditioner class; a window AC is modeled as a
      #   packaged terminal air conditioner with DX cooling and minimal electric heat.
      def self.build_window_ac(spec, context)
        fan = build({ obj_type: 'FanOnOff' }, context)
        cooling = build({ obj_type: 'CoilCoolingDXSingleSpeed' }, context)
        dx = cooling.to_CoilCoolingDXSingleSpeed.get
        checked(dx).setRatedCOP(OpenstudioStandards::HVAC.eer_to_cop(spec[:eer])) if spec[:eer]
        checked(dx).setRatedSensibleHeatRatio(spec[:shr]) if spec[:shr]
        heating = build({ obj_type: 'CoilHeatingElectric' }, context)
        OpenStudio::Model::ZoneHVACPackagedTerminalAirConditioner.new(context.model, context.model.alwaysOnDiscreteSchedule, fan, heating, cooling)
      end
    end
  end
end
