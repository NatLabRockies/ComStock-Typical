module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Radiant
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::ZoneHVACHighTemperatureRadiant] the radiant heater
      def self.build_high_temperature_radiant(spec, context)
        radiant = OpenStudio::Model::ZoneHVACHighTemperatureRadiant.new(context.model)
        checked(radiant).setFuelType(spec[:heating_type]) if spec[:heating_type]
        checked(radiant).setCombustionEfficiency(spec[:combustion_efficiency]) if spec[:combustion_efficiency]
        checked(radiant).setFractionofInputConvertedtoRadiantEnergy(spec[:radiant_fraction]) if spec[:radiant_fraction]
        checked(radiant).setHeatingSetpointTemperatureSchedule(context.schedule(spec[:heating_setpoint_sch_name])) if spec[:heating_setpoint_sch_name]
        checked(radiant).setTemperatureControlType(spec[:control_type]) if spec[:control_type]
        throttling = Quantities.resolve(spec, 'throttling_range', :temperature_difference)
        checked(radiant).setHeatingThrottlingRange(throttling) unless throttling.nil?
        radiant
      end

      # @param spec [Hash] a ZoneHVACLowTemperatureRadiantElectric spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTemperatureRadiantElectric] the radiant panel
      # @note The radiant surfaces (internal-source constructions) are applied by the system-level
      #   radiant setup, not this component builder.
      def self.build_low_temperature_radiant_electric(spec, context)
        heating_schedule = OpenstudioStandards::Schedules.create_constant_schedule_ruleset(
          context.model, 20.0, name: 'Radiant Electric Heating Control Temp', schedule_type_limit: 'Temperature'
        )
        radiant = OpenStudio::Model::ZoneHVACLowTemperatureRadiantElectric.new(context.model, context.model.alwaysOnDiscreteSchedule, heating_schedule)
        checked(radiant).setRadiantSurfaceType(spec[:surface_type]) if spec[:surface_type]
        checked(radiant).setMaximumElectricalPowertoPanel(spec[:max_elec_w]) if spec[:max_elec_w]
        radiant
      end

      # @param spec [Hash] a ZoneHVACLowTempRadiantVarFlow spec (chilled/hot water loop names)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @note The radiant surfaces (internal-source constructions) and control strategy are applied
      #   by the system-level radiant setup, not this component builder.
      # @param spec [Hash] a ZoneHVACLowTempRadiantVarFlow spec. The heating and cooling coils are
      #   connected to the named loops; a full spec sets named coil control-temperature schedules, the
      #   control throttling range, hydronic tubing / circuit layout, availability, and temperature /
      #   setpoint control types (matching model_add_low_temp_radiant's per-zone loop). Absent fields
      #   keep the simplified defaults.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant loop
      def self.build_low_temp_radiant_var_flow(spec, context)
        heating_schedule = spec[:heating_control_temp_sch_name] ? context.schedule(spec[:heating_control_temp_sch_name]) : OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, 20.0, name: 'Radiant Heating Control Temp', schedule_type_limit: 'Temperature')
        cooling_schedule = spec[:cooling_control_temp_sch_name] ? context.schedule(spec[:cooling_control_temp_sch_name]) : OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, 26.0, name: 'Radiant Cooling Control Temp', schedule_type_limit: 'Temperature')
        throttling = Quantities.resolve(spec, 'throttling_range', :temperature_difference)

        heating_coil = OpenStudio::Model::CoilHeatingLowTempRadiantVarFlow.new(context.model, heating_schedule)
        heating_coil.setName(spec[:heating_coil_name]) if spec[:heating_coil_name]
        checked(heating_coil).setHeatingControlThrottlingRange(throttling) unless throttling.nil?
        checked(context.plant_loop(spec[:hot_water_loop_name])).addDemandBranchForComponent(heating_coil) if spec[:hot_water_loop_name]

        cooling_coil = OpenStudio::Model::CoilCoolingLowTempRadiantVarFlow.new(context.model, cooling_schedule)
        cooling_coil.setName(spec[:cooling_coil_name]) if spec[:cooling_coil_name]
        checked(cooling_coil).setCoolingControlThrottlingRange(throttling) unless throttling.nil?
        checked(context.plant_loop(spec[:chilled_water_loop_name])).addDemandBranchForComponent(cooling_coil) if spec[:chilled_water_loop_name]

        availability = spec[:schedule_name] ? context.schedule(spec[:schedule_name]) : context.model.alwaysOnDiscreteSchedule
        radiant = OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow.new(context.model, availability, heating_coil, cooling_coil)
        checked(radiant).setRadiantSurfaceType(spec[:radiant_type] == 'ceiling' ? 'Ceilings' : 'Floors') if spec[:radiant_type]
        checked(radiant).setHydronicTubingInsideDiameter(spec[:tubing_inside_diameter_m]) if spec[:tubing_inside_diameter_m]
        checked(radiant).setNumberofCircuits(spec[:number_of_circuits]) if spec[:number_of_circuits]
        checked(radiant).setCircuitLength(spec[:circuit_length_m]) if spec[:circuit_length_m]
        checked(radiant).setTemperatureControlType(spec[:temperature_control_type]) if spec[:temperature_control_type]
        checked(radiant).setSetpointControlType(spec[:setpoint_control_type]) if spec[:setpoint_control_type]
        radiant
      end
    end
  end
end
