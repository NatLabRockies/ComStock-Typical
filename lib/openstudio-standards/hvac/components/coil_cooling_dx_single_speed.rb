module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilCoolingDXSingleSpeed
    #
    # @param coil_cooling_dx_single_speed [OpenStudio::Model::CoilCoolingDXSingleSpeed] coil cooling dx single speed object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_cooling_dx_single_speed_get_capacity(coil_cooling_dx_single_speed, multiplier: nil)
      capacity_w = nil
      if coil_cooling_dx_single_speed.ratedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_single_speed.ratedTotalCoolingCapacity.get
      elsif coil_cooling_dx_single_speed.autosizedRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_single_speed.autosizedRatedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_cooling_dx_single_speed', "For #{coil_cooling_dx_single_speed.name} capacity is not available.")
        return capacity_w
      end

      if !multiplier.nil? && multiplier > 1
        total_cap = capacity_w
        capacity_w /= multiplier
        OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.coil_cooling_dx_single_speed', "For #{coil_cooling_dx_single_speed.name}, total capacity of #{OpenStudio.convert(total_cap, 'W', 'kBtu/hr').get.round(2)}kBTU/hr was divided by the zone multiplier of #{multiplier} to give #{capacity_kbtu_per_hr = OpenStudio.convert(capacity_w, 'W', 'kBtu/hr').get.round(2)}kBTU/hr.")
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilCoolingDXSingleSpeed spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilCoolingDXSingleSpeed] the coil (with default performance curves)
      def self.build_coil_cooling_dx_single_speed(spec, context)
        # A preset applies a packaged curve set for the coil application (for example PSZ-AC or Heat
        # Pump); without one the constructor's default curves stand. A curve_type then gives the coil
        # the five curves of a named unit. Explicit keys apply on top.
        coil = OpenStudio::Model::CoilCoolingDXSingleSpeed.new(context.model)
        apply_coil_preset(coil, spec, context)
        apply_curve_type(coil, spec, context)
        checked(coil).setRatedCOP(spec[:rated_cop]) if spec[:rated_cop]
        capacity = Quantities.resolve(spec, 'rated_capacity', :capacity)
        checked(coil).setRatedTotalCoolingCapacity(capacity) unless capacity.nil?
        airflow = Quantities.resolve(spec, 'rated_airflow', :air_flow)
        checked(coil).setRatedAirFlowRate(airflow) unless airflow.nil?
        min_oadb = Quantities.resolve(spec, 'min_oadb_temp', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        # A capacity-vs-temperature curve in the spec (named or user-entered) overrides the preset's.
        checked(coil).setTotalCoolingCapacityFunctionOfTemperatureCurve(context.curve(spec[:cap_ft])) if spec[:cap_ft]
        checked(coil).setTotalCoolingCapacityFunctionOfFlowFractionCurve(context.curve(spec[:cap_ff])) if spec[:cap_ff]
        checked(coil).setEnergyInputRatioFunctionOfTemperatureCurve(context.curve(spec[:eir_ft])) if spec[:eir_ft]
        checked(coil).setEnergyInputRatioFunctionOfFlowFractionCurve(context.curve(spec[:eir_ff])) if spec[:eir_ff]
        checked(coil).setPartLoadFractionCorrelationCurve(context.curve(spec[:plf_fplr])) if spec[:plf_fplr]
        apply_dx_single_speed_cooling_overrides(coil, spec)
        coil
      end

      # Apply the optional performance/detail overrides shared by all single-speed DX cooling coils
      # (sensible heat ratio, condenser type, evaporator fan power, latent-degradation parameters,
      # and crankcase heater). Each is applied only when present so it works on preset and bare coils.
      #
      # @param coil [OpenStudio::Model::CoilCoolingDXSingleSpeed] the coil
      # @param spec [Hash] the coil spec
      # @return [void]
      def self.apply_dx_single_speed_cooling_overrides(coil, spec)
        checked(coil).setRatedSensibleHeatRatio(spec[:sens_heat_ratio]) if spec[:sens_heat_ratio]
        checked(coil).setCondenserType(spec[:condenser_type]) if spec[:condenser_type]
        checked(coil).setRatedEvaporatorFanPowerPerVolumeFlowRate(spec[:evap_fan_power_w_per_m3s]) if spec[:evap_fan_power_w_per_m3s]
        checked(coil).setRatedEvaporatorFanPowerPerVolumeFlowRate2017(spec[:evap_fan_power_2017_w_per_m3s]) unless spec[:evap_fan_power_2017_w_per_m3s].nil?
        checked(coil).setNominalTimeForCondensateRemovalToBegin(spec[:condensate_removal_time_s]) if spec[:condensate_removal_time_s]
        checked(coil).setRatioOfInitialMoistureEvaporationRateAndSteadyStateLatentCapacity(spec[:moisture_evap_ratio]) if spec[:moisture_evap_ratio]
        checked(coil).setMaximumCyclingRate(spec[:max_cycling_rate]) if spec[:max_cycling_rate]
        checked(coil).setLatentCapacityTimeConstant(spec[:latent_capacity_time_constant_s]) if spec[:latent_capacity_time_constant_s]
        checked(coil).setCrankcaseHeaterCapacity(spec[:crankcase_heater_capacity_w]) if spec[:crankcase_heater_capacity_w]
        crankcase_max = Quantities.resolve(spec, 'crankcase_max_oat', :temperature)
        checked(coil).setMaximumOutdoorDryBulbTemperatureForCrankcaseHeaterOperation(crankcase_max) unless crankcase_max.nil?
        checked(coil).setEvaporativeCondenserEffectiveness(spec[:evap_condenser_effectiveness]) if spec[:evap_condenser_effectiveness]
        basin_setpoint = Quantities.resolve(spec, 'basin_heater_setpoint', :temperature)
        checked(coil).setBasinHeaterSetpointTemperature(basin_setpoint) unless basin_setpoint.nil?
        nil
      end
    end
  end
end
