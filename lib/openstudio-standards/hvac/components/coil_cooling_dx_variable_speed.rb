module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilCoolingDXVariableSpeed spec with a +speeds+ list
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilCoolingDXVariableSpeed] the coil
      def self.build_coil_cooling_dx_variable_speed(spec, context)
        coil = OpenStudio::Model::CoilCoolingDXVariableSpeed.new(context.model)
        rated_capacity = Quantities.resolve(spec, 'rated_total_capacity', :capacity)
        rated_airflow = Quantities.resolve(spec, 'rated_airflow', :air_flow)
        min_oadb = Quantities.resolve(spec, 'min_oadb_temp', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        checked(coil).setEnergyPartLoadFractionCurve(context.curve(spec[:plf_curve])) if spec[:plf_curve]
        checked(coil).setBasinHeaterCapacity(spec[:basin_heater_capacity_w]) if spec[:basin_heater_capacity_w]
        basin_setpoint = Quantities.resolve(spec, 'basin_heater_setpoint', :temperature)
        checked(coil).setBasinHeaterSetpointTemperature(basin_setpoint) unless basin_setpoint.nil?

        (spec[:speeds] || []).each do |raw|
          speed = symbolize(raw)
          data = OpenStudio::Model::CoilCoolingDXVariableSpeedSpeedData.new(context.model)
          checked(data).setReferenceUnitGrossRatedCoolingCOP(speed[:cop]) if speed[:cop]
          checked(data).setReferenceUnitGrossRatedSensibleHeatRatio(speed[:shr]) if speed[:shr]
          capacity = speed[:capacity_w] || (speed[:capacity_frac] && rated_capacity ? speed[:capacity_frac] * rated_capacity : nil)
          checked(data).setReferenceUnitGrossRatedTotalCoolingCapacity(capacity) unless capacity.nil?
          flow = speed[:flow_m3s] || (speed[:flow_frac] && rated_airflow ? speed[:flow_frac] * rated_airflow : nil)
          checked(data).setReferenceUnitRatedAirFlowRate(flow) unless flow.nil?
          apply_variable_speed_curves(data, speed[:curves], context) if speed[:curves]
          checked(coil).addSpeed(data)
        end

        level = spec[:nominal_speed_level] || coil.speeds.size
        checked(coil).setNominalSpeedLevel(level) if level.positive?
        checked(coil).setGrossRatedTotalCoolingCapacityAtSelectedNominalSpeedLevel(rated_capacity) unless rated_capacity.nil?
        checked(coil).setRatedAirFlowRateAtSelectedNominalSpeedLevel(rated_airflow) unless rated_airflow.nil?
        coil
      end

      # Apply the per-speed curves to a variable-speed cooling speed data object.
      #
      # @param data [OpenStudio::Model::CoilCoolingDXVariableSpeedSpeedData] the speed data
      # @param curves [Hash] the curves spec (cap_ft, cap_ff, eir_ft, eir_ff)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_variable_speed_curves(data, curves, context)
        curves = symbolize(curves)
        checked(data).setTotalCoolingCapacityFunctionofTemperatureCurve(context.curve(curves[:cap_ft])) if curves[:cap_ft]
        checked(data).setTotalCoolingCapacityFunctionofAirFlowFractionCurve(context.curve(curves[:cap_ff])) if curves[:cap_ff]
        checked(data).setEnergyInputRatioFunctionofTemperatureCurve(context.curve(curves[:eir_ft])) if curves[:eir_ft]
        checked(data).setEnergyInputRatioFunctionofAirFlowFractionCurve(context.curve(curves[:eir_ff])) if curves[:eir_ff]
        nil
      end
    end
  end
end
