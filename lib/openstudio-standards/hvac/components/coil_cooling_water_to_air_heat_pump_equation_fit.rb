module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Return the capacity in W of a CoilCoolingWaterToAirHeatPumpEquationFit
    #
    # @param coil_cooling_water_to_air_heat_pump [OpenStudio::Model::CoilCoolingWaterToAirHeatPumpEquationFit] coil cooling object
    # @param multiplier [Double] zone multiplier, if applicable
    # @return [Double] capacity in W
    def self.coil_cooling_water_to_air_heat_pump_get_capacity(coil_cooling_water_to_air_heat_pump, multiplier: nil)
      capacity_w = nil
      if coil_cooling_water_to_air_heat_pump.ratedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_water_to_air_heat_pump.ratedTotalCoolingCapacity.get
      elsif coil_cooling_water_to_air_heat_pump.autosizedRatedTotalCoolingCapacity.is_initialized
        capacity_w = coil_cooling_water_to_air_heat_pump.autosizedRatedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.coil_cooling_water_to_air_heat_pump_equation_fit', "For #{coil_cooling_water_to_air_heat_pump.name} capacity is not available.")
        return capacity_w
      end

      if !multiplier.nil? && multiplier > 1
        total_cap = capacity_w
        capacity_w /= multiplier
        OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.coil_cooling_water_to_air_heat_pump', "For #{coil_cooling_dx_twcoil_cooling_water_to_air_heat_pumpo_speed.name}, total capacity of #{OpenStudio.convert(total_cap, 'W', 'kBtu/hr').get.round(2)}kBTU/hr was divided by the zone multiplier of #{multiplier} to give #{capacity_kbtu_per_hr = OpenStudio.convert(capacity_w, 'W', 'kBtu/hr').get.round(2)}kBTU/hr.")
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::ModelObject] the cooling water-to-air heat pump coil
      def self.build_coil_cooling_wahp(spec, context)
        if spec[:obj_type] == 'CoilCoolingWaterToAirHeatPumpVariableSpeed'
          return OpenStudio::Model::CoilCoolingWaterToAirHeatPumpVariableSpeedEquationFit.new(context.model)
        end

        # A preset applies the packaged curve set, whose curves every water-to-air coil in the model
        # shares, and the rated COP; a curve_type replaces the capacity and power curves with a named
        # set, and the curve keys apply on top. The water side is connected by apply_common like any water coil.
        coil = OpenStudio::Model::CoilCoolingWaterToAirHeatPumpEquationFit.new(context.model)
        apply_coil_preset(coil, spec, context)
        apply_curve_type(coil, spec, context)
        checked(coil).setRatedCoolingCoefficientofPerformance(spec[:rated_cop]) if spec[:rated_cop]
        total = Quantities.resolve(spec, 'cooling_cap_total', :capacity)
        checked(coil).setRatedTotalCoolingCapacity(total) unless total.nil?
        sensible = Quantities.resolve(spec, 'cooling_cap_sens', :capacity)
        checked(coil).setRatedSensibleCoolingCapacity(sensible) unless sensible.nil?
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        checked(coil).setRatedAirFlowRate(air_flow) unless air_flow.nil?
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(coil).setRatedWaterFlowRate(water_flow) unless water_flow.nil?
        dry_bulb = Quantities.resolve(spec, 'rated_eat_db', :temperature)
        checked(coil).setRatedEnteringAirDryBulbTemperature(dry_bulb) unless dry_bulb.nil?
        wet_bulb = Quantities.resolve(spec, 'rated_eat_wb', :temperature)
        checked(coil).setRatedEnteringAirWetBulbTemperature(wet_bulb) unless wet_bulb.nil?
        water = Quantities.resolve(spec, 'rated_ewt', :temperature)
        checked(coil).setRatedEnteringWaterTemperature(water) unless water.nil?
        checked(coil, 'total_cap_curve').setTotalCoolingCapacityCurve(context.curve(spec[:total_cap_curve])) if spec[:total_cap_curve]
        checked(coil, 'sens_cap_curve').setSensibleCoolingCapacityCurve(context.curve(spec[:sens_cap_curve])) if spec[:sens_cap_curve]
        checked(coil, 'power_curve').setCoolingPowerConsumptionCurve(context.curve(spec[:power_curve])) if spec[:power_curve]
        coil
      end
    end
  end
end
