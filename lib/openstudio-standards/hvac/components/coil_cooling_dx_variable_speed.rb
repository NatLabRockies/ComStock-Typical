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
        # A curve_type gives the coil's part load fraction curve and each speed's four curves; the
        # plf_curve and per-speed curves of the spec apply on top.
        curve_set = variable_speed_curve_set(spec, context) if spec[:curve_type]
        Coefficients.apply_curves(context, coil, curve_set['curves']) if curve_set
        rated_capacity = Quantities.resolve(spec, 'rated_total_capacity', :capacity)
        rated_airflow = Quantities.resolve(spec, 'rated_airflow', :air_flow)
        min_oadb = Quantities.resolve(spec, 'min_oadb_temp', :temperature)
        checked(coil).setMinimumOutdoorDryBulbTemperatureforCompressorOperation(min_oadb) unless min_oadb.nil?
        checked(coil).setEnergyPartLoadFractionCurve(context.curve(spec[:plf_curve])) if spec[:plf_curve]
        checked(coil).setBasinHeaterCapacity(spec[:basin_heater_capacity_w]) if spec[:basin_heater_capacity_w]
        basin_setpoint = Quantities.resolve(spec, 'basin_heater_setpoint', :temperature)
        checked(coil).setBasinHeaterSetpointTemperature(basin_setpoint) unless basin_setpoint.nil?

        (spec[:speeds] || []).each_with_index do |raw, index|
          speed = symbolize(raw)
          data = OpenStudio::Model::CoilCoolingDXVariableSpeedSpeedData.new(context.model)
          checked(data).setReferenceUnitGrossRatedCoolingCOP(speed[:cop]) if speed[:cop]
          checked(data).setReferenceUnitGrossRatedSensibleHeatRatio(speed[:shr]) if speed[:shr]
          capacity = speed[:capacity_w] || (speed[:capacity_frac] && rated_capacity ? speed[:capacity_frac] * rated_capacity : nil)
          checked(data).setReferenceUnitGrossRatedTotalCoolingCapacity(capacity) unless capacity.nil?
          flow = speed[:flow_m3s] || (speed[:flow_frac] && rated_airflow ? speed[:flow_frac] * rated_airflow : nil)
          checked(data).setReferenceUnitRatedAirFlowRate(flow) unless flow.nil?
          Coefficients.apply_curves(context, data, curve_set['speeds'][index]) if curve_set
          apply_variable_speed_curves(data, speed[:curves], context) if speed[:curves]
          checked(coil).addSpeed(data)
        end

        level = spec[:nominal_speed_level] || coil.speeds.size
        checked(coil).setNominalSpeedLevel(level) if level.positive?
        checked(coil).setGrossRatedTotalCoolingCapacityAtSelectedNominalSpeedLevel(rated_capacity) unless rated_capacity.nil?
        checked(coil).setRatedAirFlowRateAtSelectedNominalSpeedLevel(rated_airflow) unless rated_airflow.nil?
        coil
      end

      # The packaged curve set a variable-speed coil's curve_type names. A set holds the curves of a
      # unit with a given number of speeds, so the coil must have that many. A set the packaged data
      # does not hold is a warning, and the coil keeps its default curves.
      #
      # @param spec [Hash] the coil spec, with a curve_type
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Hash, nil] the curve set: 'curves' for the coil and 'speeds', one curve map per
      #   speed; nil when the set is not available
      # @raise [ArgumentError] when the speed counts differ
      def self.variable_speed_curve_set(spec, context)
        set = Coefficients.curve_set(context, spec[:obj_type], spec[:curve_type], "#{spec[:obj_type]} '#{spec[:name]}'")
        return nil if set.nil?

        speeds = (spec[:speeds] || []).size
        return set if set['speeds'].size == speeds

        raise ArgumentError, "#{spec[:obj_type]} '#{spec[:name]}': curve_type '#{spec[:curve_type]}' holds the curves of a " \
                             "#{set['speeds'].size}-speed coil, and the spec gives #{speeds} speeds"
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
