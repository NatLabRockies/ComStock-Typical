module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilHeatingGas
    #
    # @param coil_heating_gas [OpenStudio::Model::CoilHeatingGas] coil heating gas object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_heating_gas_get_capacity(coil_heating_gas, multiplier: nil)
      capacity_w = nil
      if coil_heating_gas.nominalCapacity.is_initialized
        capacity_w = coil_heating_gas.nominalCapacity.get
      elsif coil_heating_gas.autosizedNominalCapacity.is_initialized
        capacity_w = coil_heating_gas.autosizedNominalCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_heating_gas', "For #{coil_heating_gas.name} capacity is not available.")
        return capacity_w
      end

      if !multiplier.nil? && multiplier > 1
        total_cap = capacity_w
        capacity_w /= multiplier
        OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.coil_heating_gas', "For #{coil_heating_gas.name}, total capacity of #{OpenStudio.convert(total_cap, 'W', 'kBtu/hr').get.round(2)}kBTU/hr was divided by the zone multiplier of #{multiplier} to give #{capacity_kbtu_per_hr = OpenStudio.convert(capacity_w, 'W', 'kBtu/hr').get.round(2)}kBTU/hr.")
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilHeatingGas spec (an optional +plf_curve_coeffs+ four-element cubic
      #   sets a part-load fraction correlation curve)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingGas] the coil
      def self.build_coil_heating_gas(spec, context)
        coil = OpenStudio::Model::CoilHeatingGas.new(context.model)
        efficiency = spec[:eff_percent]
        efficiency /= 100.0 if efficiency && efficiency > 1.0
        checked(coil, stated: !efficiency.nil?).setGasBurnerEfficiency(efficiency || 0.80)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(coil).setNominalCapacity(capacity) unless capacity.nil?
        checked(coil).setFuelType(spec[:fuel_type]) if spec[:fuel_type]
        if spec[:plf_curve_coeffs]
          coeffs = spec[:plf_curve_coeffs]
          curve = OpenStudio::Model::CurveCubic.new(context.model)
          checked(curve).setCoefficient1Constant(coeffs[0])
          checked(curve).setCoefficient2x(coeffs[1])
          checked(curve).setCoefficient3xPOW2(coeffs[2])
          checked(curve).setCoefficient4xPOW3(coeffs[3])
          checked(curve).setMinimumValueofx(spec[:plf_curve_min_x] || 0.0)
          checked(curve).setMaximumValueofx(spec[:plf_curve_max_x] || 1.0)
          checked(coil).setPartLoadFractionCorrelationCurve(curve)
        end
        coil
      end
    end
  end
end
