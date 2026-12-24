module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilHeatingDXSingleSpeed
    #
    # @param coil_heating_dx_single_speed [OpenStudio::Model::CoilHeatingDXSingleSpeed] coil heating dx single speed object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_heating_dx_single_speed_get_capacity(coil_heating_dx_single_speed, multiplier: 1.0)
      capacity_w = nil
      if coil_heating_dx_single_speed.ratedTotalHeatingCapacity.is_initialized
        capacity_w = coil_heating_dx_single_speed.ratedTotalHeatingCapacity.get
      elsif coil_heating_dx_single_speed.autosizedRatedTotalHeatingCapacity.is_initialized
        capacity_w = coil_heating_dx_single_speed.autosizedRatedTotalHeatingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_heating_dx_single_speed', "For #{coil_heating_dx_single_speed.name} capacity is not available.")
        return capacity_w
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoilHeatingDXSingleSpeed] the coil (default curves)
      def self.build_coil_heating_dx_single_speed(spec, context)
        # A preset applies a packaged curve set and the heat pump defaults (rated COP, reverse-cycle
        # on-demand defrost); 'default' is the packaged air-source heat pump set. Explicit keys apply on top.
        # A curve_type then gives the coil the five curves of a named unit.
        coil = OpenStudio::Model::CoilHeatingDXSingleSpeed.new(context.model)
        apply_coil_preset(coil, spec, context)
        apply_curve_type(coil, spec, context)
        checked(coil).setRatedCOP(spec[:rated_cop]) if spec[:rated_cop]
        capacity = Quantities.resolve(spec, 'rated_capacity', :capacity)
        checked(coil).setRatedTotalHeatingCapacity(capacity) unless capacity.nil?
        airflow = Quantities.resolve(spec, 'rated_airflow', :air_flow)
        checked(coil).setRatedAirFlowRate(airflow) unless airflow.nil?
        apply_dx_single_speed_heating_overrides(coil, spec)
        checked(coil).setTotalHeatingCapacityFunctionofTemperatureCurve(context.curve(spec[:cap_ft])) if spec[:cap_ft]
        checked(coil).setTotalHeatingCapacityFunctionofFlowFractionCurve(context.curve(spec[:cap_ff])) if spec[:cap_ff]
        checked(coil).setEnergyInputRatioFunctionofTemperatureCurve(context.curve(spec[:eir_ft])) if spec[:eir_ft]
        checked(coil).setEnergyInputRatioFunctionofFlowFractionCurve(context.curve(spec[:eir_ff])) if spec[:eir_ff]
        checked(coil).setPartLoadFractionCorrelationCurve(context.curve(spec[:plf_fplr])) if spec[:plf_fplr]
        apply_defrost(coil, spec[:defrost], context) if spec[:defrost]
        coil
      end

      # Apply the optional single-speed DX heating coil overrides (compressor/defrost operating limits,
      # crankcase heater, defrost time-period reset) a minisplit heat pump sets.
      #
      # @param coil [OpenStudio::Model::CoilHeatingDXSingleSpeed] the coil
      # @param spec [Hash] the coil spec
      # @return [void]
      def self.apply_dx_single_speed_heating_overrides(coil, spec)
        min_oadb = Quantities.resolve(spec, 'min_oadb_compressor', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        max_defrost = Quantities.resolve(spec, 'max_oadb_defrost', :temperature)
        checked(coil).setMaximumOutdoorDryBulbTemperatureforDefrostOperation(max_defrost) unless max_defrost.nil?
        checked(coil).setCrankcaseHeaterCapacity(spec[:crankcase_heater_capacity_w]) unless spec[:crankcase_heater_capacity_w].nil?
        crankcase_max = Quantities.resolve(spec, 'crankcase_max_oat', :temperature)
        checked(coil).setMaximumOutdoorDryBulbTemperatureforCrankcaseHeaterOperation(crankcase_max) unless crankcase_max.nil?
        checked(coil).setRatedSupplyFanPowerPerVolumeFlowRate2017(spec[:supply_fan_power_w_per_m3s]) unless spec[:supply_fan_power_w_per_m3s].nil?
        coil.resetDefrostTimePeriodFraction if spec[:reset_defrost_time]
        nil
      end
    end
  end
end
