module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilCoolingDXMultiSpeed
    #
    #
    # @param coil_cooling_dx_multi_speed [OpenStudio::Model::CoilCoolingDXMultiSpeed] coil cooling dx multi speed object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_cooling_dx_multi_speed_get_capacity(coil_cooling_dx_multi_speed, multiplier: nil)
      capacity_w = nil
      clg_stages = coil_cooling_dx_multi_speed.stages
      if clg_stages.last.grossRatedTotalCoolingCapacity.is_initialized
        capacity_w = clg_stages.last.grossRatedTotalCoolingCapacity.get
      elsif (clg_stages.size == 1) && coil_cooling_dx_multi_speed.stages[0].autosizedSpeedRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_multi_speed.stages[0].autosizedSpeedRatedTotalCoolingCapacity.get
      elsif (clg_stages.size == 2) && coil_cooling_dx_multi_speed.stages[1].autosizedGrossRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_multi_speed.stages[1].autosizedGrossRatedTotalCoolingCapacity.get
      elsif (clg_stages.size == 3) && coil_cooling_dx_multi_speed.stages[2].autosizedGrossRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_multi_speed.stages[2].autosizedSpeedRatedTotalCoolingCapacity.get
      elsif (clg_stages.size == 4) && coil_cooling_dx_multi_speed.stages[3].autosizedGrossRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_multi_speed.stages[3].autosizedGrossRatedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_cooling_dx_multi_speed', "For #{coil_cooling_dx_multi_speed.name} capacity is not available.")
        return capacity_w
      end

      if !multiplier.nil? && multiplier > 1
        total_cap = capacity_w
        capacity_w /= multiplier
        OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.coil_cooling_dx_multi_speed', "For #{coil_cooling_dx_multi_speed.name}, total capacity of #{OpenStudio.convert(total_cap, 'W', 'kBtu/hr').get.round(2)}kBTU/hr was divided by the zone multiplier of #{multiplier} to give #{capacity_kbtu_per_hr = OpenStudio.convert(capacity_w, 'W', 'kBtu/hr').get.round(2)}kBTU/hr.")
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilCoolingDXMultiSpeed spec with a +stages+ list
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilCoolingDXMultiSpeed] the coil
      def self.build_coil_cooling_dx_multi_speed(spec, context)
        coil = OpenStudio::Model::CoilCoolingDXMultiSpeed.new(context.model)
        checked(coil).setCondenserType(spec[:condenser_type]) if spec[:condenser_type]
        checked(coil).setFuelType(spec[:fuel_type]) if spec[:fuel_type]
        min_oadb = Quantities.resolve(spec, 'min_oadb_temp', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        checked(coil).setApplyPartLoadFractiontoSpeedsGreaterthan1(spec[:apply_plf_to_speeds_above_1]) unless spec[:apply_plf_to_speeds_above_1].nil?
        checked(coil).setApplyLatentDegradationtoSpeedsGreaterthan1(spec[:apply_latent_degradation_above_1]) unless spec[:apply_latent_degradation_above_1].nil?
        apply_crankcase(coil, spec[:crankcase], context) if spec[:crankcase]

        (spec[:stages] || []).each do |raw|
          stage = symbolize(raw)
          data = OpenStudio::Model::CoilCoolingDXMultiSpeedStageData.new(context.model)
          checked(data).setGrossRatedTotalCoolingCapacity(stage[:capacity_w]) if stage[:capacity_w]
          checked(data).setGrossRatedSensibleHeatRatio(stage[:shr]) if stage[:shr]
          checked(data).setGrossRatedCoolingCOP(stage[:cop]) if stage[:cop]
          checked(data).setRatedAirFlowRate(stage[:flow_m3s]) if stage[:flow_m3s]
          checked(data).setEvaporativeCondenserEffectiveness(stage[:evap_cond_effectiveness]) if stage[:evap_cond_effectiveness]
          checked(data).setRatedEvaporatorFanPowerPerVolumeFlowRate2017(stage[:evap_fan_power_2017_w_per_m3s]) unless stage[:evap_fan_power_2017_w_per_m3s].nil?
          # latent degradation: the condensate on the coil re-evaporates when the compressor cycles off
          checked(data).setNominalTimeforCondensateRemovaltoBegin(stage[:condensate_begin_s]) unless stage[:condensate_begin_s].nil?
          checked(data).setRatioofInitialMoistureEvaporationRateandSteadyStateLatentCapacity(stage[:init_moisture_ratio]) unless stage[:init_moisture_ratio].nil?
          checked(data).setLatentCapacityTimeConstant(stage[:latent_time_constant_s]) unless stage[:latent_time_constant_s].nil?
          apply_cooling_stage_curves(data, stage[:curves], context) if stage[:curves]
          checked(coil).addStage(data)
        end
        coil
      end

      # Apply the per-stage curves to a cooling multi-speed stage data object.
      #
      # @param data [OpenStudio::Model::CoilCoolingDXMultiSpeedStageData] the stage data
      # @param curves [Hash] the curves spec (cap_ft, cap_ff, eir_ft, eir_ff, plf_fplr)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_cooling_stage_curves(data, curves, context)
        curves = symbolize(curves)
        checked(data).setTotalCoolingCapacityFunctionofTemperatureCurve(context.curve(curves[:cap_ft])) if curves[:cap_ft]
        checked(data).setTotalCoolingCapacityFunctionofFlowFractionCurve(context.curve(curves[:cap_ff])) if curves[:cap_ff]
        checked(data).setEnergyInputRatioFunctionofTemperatureCurve(context.curve(curves[:eir_ft])) if curves[:eir_ft]
        checked(data).setEnergyInputRatioFunctionofFlowFractionCurve(context.curve(curves[:eir_ff])) if curves[:eir_ff]
        checked(data).setPartLoadFractionCorrelationCurve(context.curve(curves[:plf_fplr])) if curves[:plf_fplr]
        nil
      end
    end
  end
end
