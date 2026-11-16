module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilCoolingDXTwoSpeed
    #
    # @param coil_cooling_dx_two_speed [OpenStudio::Model::CoilCoolingDXTwoSpeed] coil cooling dx two speed object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_cooling_dx_two_speed_get_capacity(coil_cooling_dx_two_speed, multiplier: nil)
      capacity_w = nil
      if coil_cooling_dx_two_speed.ratedHighSpeedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_two_speed.ratedHighSpeedTotalCoolingCapacity.get
      elsif coil_cooling_dx_two_speed.autosizedRatedHighSpeedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_dx_two_speed.autosizedRatedHighSpeedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_cooling_dx_two_speed', "For #{coil_cooling_dx_two_speed.name} capacity is not available.")
        return capacity_w
      end

      if !multiplier.nil? && multiplier > 1
        total_cap = capacity_w
        capacity_w /= multiplier
        OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.coil_cooling_dx_two_speed', "For #{coil_cooling_dx_two_speed.name}, total capacity of #{OpenStudio.convert(total_cap, 'W', 'kBtu/hr').get.round(2)}kBTU/hr was divided by the zone multiplier of #{multiplier} to give #{capacity_kbtu_per_hr = OpenStudio.convert(capacity_w, 'W', 'kBtu/hr').get.round(2)}kBTU/hr.")
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoilCoolingDXTwoSpeed] the coil (default curves)
      def self.build_coil_cooling_dx_two_speed(spec, context)
        # A preset applies a packaged curve set and its low-speed and basin heater settings; 'default'
        # is the packaged two-speed set. A curve_type then gives the coil the seven curves of a named
        # set. Explicit keys apply on top.
        coil = OpenStudio::Model::CoilCoolingDXTwoSpeed.new(context.model)
        apply_coil_preset(coil, spec, context)
        apply_curve_type(coil, spec, context)
        high = Quantities.resolve(spec, 'hs_rated_capacity', :capacity)
        checked(coil).setRatedHighSpeedTotalCoolingCapacity(high) unless high.nil?
        checked(coil).setRatedHighSpeedCOP(spec[:hs_rated_cop]) if spec[:hs_rated_cop]
        low = Quantities.resolve(spec, 'ls_rated_capacity', :capacity)
        checked(coil).setRatedLowSpeedTotalCoolingCapacity(low) unless low.nil?
        checked(coil).setRatedLowSpeedCOP(spec[:ls_rated_cop]) if spec[:ls_rated_cop]
        checked(coil).setRatedHighSpeedSensibleHeatRatio(spec[:hs_shr]) if spec[:hs_shr]
        checked(coil).setRatedLowSpeedSensibleHeatRatio(spec[:ls_shr]) if spec[:ls_shr]
        coil
      end
    end
  end
end
