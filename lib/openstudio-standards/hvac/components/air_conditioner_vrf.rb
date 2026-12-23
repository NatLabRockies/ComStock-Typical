module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:VRF
    # Methods to create, modify, and get information about VRF systems

    # Return the cooling capacity in W of a AirConditionerVariableRefrigerantFlow
    #
    # @param air_conditioner_variable_refrigerant_flow [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] vrf unit
    # @return [Double] cooling capacity in W
    def self.air_conditioner_variable_refrigerant_flow_get_cooling_capacity(air_conditioner_variable_refrigerant_flow)
      capacity_w = nil
      if air_conditioner_variable_refrigerant_flow.grossRatedTotalCoolingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.grossRatedTotalCoolingCapacity.get
      elsif air_conditioner_variable_refrigerant_flow.autosizedGrossRatedTotalCoolingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.autosizedGrossRatedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.air_conditioner_vrf', "For #{air_conditioner_variable_refrigerant_flow.name} cooling capacity is not available.")
        return 0.0
      end

      return capacity_w
    end

    # Return the heating capacity in W of a AirConditionerVariableRefrigerantFlow
    #
    # @param air_conditioner_variable_refrigerant_flow [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] vrf unit
    # @return [Double] heating capacity in W
    def self.air_conditioner_variable_refrigerant_flow_get_heating_capacity(air_conditioner_variable_refrigerant_flow)
      capacity_w = nil
      if air_conditioner_variable_refrigerant_flow.grossRatedHeatingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.grossRatedHeatingCapacity.get
      elsif air_conditioner_variable_refrigerant_flow.autosizedGrossRatedHeatingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.autosizedGrossRatedHeatingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.air_conditioner_vrf', "For #{air_conditioner_variable_refrigerant_flow.name} heating capacity is not available.")
        return 0.0
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # Build a variable refrigerant flow condensing unit from a vrf_info (vrfSystem) spec. Not in the
      # component registry: vrf_info is its own section of the spec, and VrfBuilder registers the unit
      # by name so the terminals can find it.
      #
      # The packaged preset named by curve_type (default 'default') supplies the performance curves,
      # rated COPs, operating temperature limits and piping correction lengths; explicit keys apply on
      # top.
      #
      # @param spec [Hash] a vrfSystem spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @raise [ArgumentError] for a water-cooled unit, whose condenser loop vrf_info cannot name
      def self.build_air_conditioner_vrf(spec, context)
        obj_type = 'AirConditionerVariableRefrigerantFlow'
        unit = OpenStudio::Model::AirConditionerVariableRefrigerantFlow.new(context.model)
        unit.setName(spec[:name] || Coefficients.preset_default_name(obj_type))
        Coefficients.apply_preset(context, unit, obj_type, spec[:curve_type] || 'default')

        checked(unit).setAvailabilitySchedule(context.schedule(spec[:schedule_name])) if spec[:schedule_name]
        checked(unit).setGrossRatedCoolingCOP(spec[:cooling_cop]) if spec[:cooling_cop]
        checked(unit).setRatedHeatingCOP(spec[:heating_cop]) if spec[:heating_cop]
        checked(unit).setHeatPumpWasteHeatRecovery(spec[:heat_recovery]) unless spec[:heat_recovery].nil?
        condenser_type = spec[:condenser_type] || 'AirCooled'
        if condenser_type == 'WaterCooled'
          raise ArgumentError, "VRF condensing unit '#{unit.name}' is WaterCooled, but vrf_info has no key for its condenser loop"
        end

        checked(unit).setCondenserType(condenser_type) unless condenser_type == 'AirCooled'
        if spec[:master_zone_name]
          checked(unit).setZoneforMasterThermostatLocation(context.zone(spec[:master_zone_name]))
          checked(unit, stated: !spec[:priority_control_type].nil?).setMasterThermostatPriorityControlType(spec[:priority_control_type] || 'LoadPriority')
        end
        apply_vrf_capacities(unit, spec)
        apply_vrf_temperatures(unit, spec)
        unit
      end

      # Apply rated cooling and heating capacities.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @return [void]
      def self.apply_vrf_capacities(unit, spec)
        cooling = Quantities.resolve(spec, 'cooling_rated_total_capacity', :capacity)
        checked(unit).setGrossRatedTotalCoolingCapacity(cooling) unless cooling.nil?
        heating = Quantities.resolve(spec, 'heating_rated_total_capacity', :capacity)
        checked(unit).setGrossRatedHeatingCapacity(heating) unless heating.nil?
        nil
      end

      # Apply minimum outdoor operating temperatures.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @return [void]
      def self.apply_vrf_temperatures(unit, spec)
        cooling = Quantities.resolve(spec, 'min_oa_temp_cooling', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinCoolingMode(cooling) unless cooling.nil?
        heating = Quantities.resolve(spec, 'min_oa_temp_heating', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinHeatingMode(heating) unless heating.nil?
        recovery = Quantities.resolve(spec, 'min_oa_temp_hr', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinHeatRecoveryMode(recovery) unless recovery.nil?
        nil
      end
    end
  end
end
