module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilHeatingWaterToAirHeatPumpEquationFit
    #
    # @param coil_heating_water_to_air_heat_pump [OpenStudio::Model::CoilHeatingWaterToAirHeatPumpEquationFit] coil coheating water to air heat pump object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_heating_water_to_air_heat_pump_equation_fit_get_capacity(coil_heating_water_to_air_heat_pump, multiplier: 1.0)
      capacity_w = nil
      if coil_heating_water_to_air_heat_pump.ratedHeatingCapacity.is_initialized
        capacity_w = coil_heating_water_to_air_heat_pump.ratedHeatingCapacity.get
      elsif coil_heating_water_to_air_heat_pump.autosizedRatedHeatingCapacity.is_initialized
        capacity_w = coil_heating_water_to_air_heat_pump.autosizedRatedHeatingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_heating_water_to_air_heat_pump_equation_fit', "For #{coil_heating_water_to_air_heat_pump.name} capacity is not available.")
        return capacity_w
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoilHeatingWaterToAirHeatPumpEquationFit] the heating coil
      def self.build_coil_heating_wahp(spec, context)
        # A preset applies the packaged, model-shared curve set and the rated COP; a curve_type
        # replaces the capacity and power curves with a named set, and the curve keys apply on top. The water side is connected by
        # apply_common.
        coil = OpenStudio::Model::CoilHeatingWaterToAirHeatPumpEquationFit.new(context.model)
        apply_coil_preset(coil, spec, context)
        apply_curve_type(coil, spec, context)
        checked(coil).setRatedHeatingCoefficientofPerformance(spec[:rated_cop]) if spec[:rated_cop]
        capacity = Quantities.resolve(spec, 'heating_cap', :capacity)
        checked(coil).setRatedHeatingCapacity(capacity) unless capacity.nil?
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        checked(coil).setRatedAirFlowRate(air_flow) unless air_flow.nil?
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(coil).setRatedWaterFlowRate(water_flow) unless water_flow.nil?
        dry_bulb = Quantities.resolve(spec, 'rated_eat_db', :temperature)
        checked(coil).setRatedEnteringAirDryBulbTemperature(dry_bulb) unless dry_bulb.nil?
        water = Quantities.resolve(spec, 'rated_ewt', :temperature)
        checked(coil).setRatedEnteringWaterTemperature(water) unless water.nil?
        checked(coil, 'cap_curve').setHeatingCapacityCurve(context.curve(spec[:cap_curve])) if spec[:cap_curve]
        checked(coil, 'power_curve').setHeatingPowerConsumptionCurve(context.curve(spec[:power_curve])) if spec[:power_curve]
        coil
      end
    end
  end
end
