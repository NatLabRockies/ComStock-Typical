module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilHeatingDXMultiSpeed spec with a +stages+ list
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingDXMultiSpeed] the coil
      def self.build_coil_heating_dx_multi_speed(spec, context)
        coil = OpenStudio::Model::CoilHeatingDXMultiSpeed.new(context.model)
        checked(coil).setFuelType(spec[:fuel_type]) if spec[:fuel_type]
        min_oadb = Quantities.resolve(spec, 'min_oadb_temp', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        checked(coil).setApplyPartLoadFractiontoSpeedsGreaterthan1(spec[:apply_plf_to_speeds_above_1]) unless spec[:apply_plf_to_speeds_above_1].nil?
        apply_crankcase(coil, spec[:crankcase], context) if spec[:crankcase]
        apply_defrost(coil, spec[:defrost], context) if spec[:defrost]

        (spec[:stages] || []).each do |raw|
          stage = symbolize(raw)
          data = OpenStudio::Model::CoilHeatingDXMultiSpeedStageData.new(context.model)
          checked(data).setGrossRatedHeatingCapacity(stage[:capacity_w]) if stage[:capacity_w]
          checked(data).setGrossRatedHeatingCOP(stage[:cop]) if stage[:cop]
          checked(data).setRatedAirFlowRate(stage[:flow_m3s]) if stage[:flow_m3s]
          checked(data).setRatedSupplyAirFanPowerPerVolumeFlowRate2017(stage[:supply_fan_power_2017_w_per_m3s]) unless stage[:supply_fan_power_2017_w_per_m3s].nil?
          apply_heating_stage_curves(data, stage[:curves], context) if stage[:curves]
          checked(coil).addStage(data)
        end
        coil
      end

      # Apply defrost fields to a heating multi-speed DX coil.
      #
      # @param coil [OpenStudio::Model::CoilHeatingDXMultiSpeed] the coil
      # @param defrost [Hash] the defrost spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_defrost(coil, defrost, context)
        defrost = symbolize(defrost)
        max_oat = Quantities.resolve(defrost, 'max_oat_defrost', :temperature)
        checked(coil).setMaximumOutdoorDryBulbTemperatureforDefrostOperation(max_oat) unless max_oat.nil?
        checked(coil).setDefrostStrategy(defrost[:strategy]) if defrost[:strategy]
        checked(coil).setDefrostControl(defrost[:control]) if defrost[:control]
        checked(coil).setDefrostTimePeriodFraction(defrost[:time_period_fraction]) if defrost[:time_period_fraction]
        checked(coil).setDefrostEnergyInputRatioFunctionofTemperatureCurve(context.curve(defrost[:eir_curve])) if defrost[:eir_curve]
        nil
      end

      # Apply the per-stage curves to a heating multi-speed stage data object.
      #
      # @param data [OpenStudio::Model::CoilHeatingDXMultiSpeedStageData] the stage data
      # @param curves [Hash] the curves spec (cap_ft, cap_ff, eir_ft, eir_ff, plf_fplr)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_heating_stage_curves(data, curves, context)
        curves = symbolize(curves)
        checked(data).setHeatingCapacityFunctionofTemperatureCurve(context.curve(curves[:cap_ft])) if curves[:cap_ft]
        checked(data).setHeatingCapacityFunctionofFlowFractionCurve(context.curve(curves[:cap_ff])) if curves[:cap_ff]
        checked(data).setEnergyInputRatioFunctionofTemperatureCurve(context.curve(curves[:eir_ft])) if curves[:eir_ft]
        checked(data).setEnergyInputRatioFunctionofFlowFractionCurve(context.curve(curves[:eir_ff])) if curves[:eir_ff]
        checked(data).setPartLoadFractionCorrelationCurve(context.curve(curves[:plf_fplr])) if curves[:plf_fplr]
        nil
      end
    end
  end
end
